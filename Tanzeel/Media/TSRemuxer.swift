import AVFoundation
import CoreMedia

enum TSRemuxError: LocalizedError {
    case noMedia
    case unsupportedAudio
    case writer(String)

    var errorDescription: String? {
        switch self {
        case .noMedia: return tr("ما لقينا صوت أو صورة داخل أجزاء الفيديو", "No audio or video was found inside the segments")
        case .unsupportedAudio: return tr("صيغة الصوت في هذا الفيديو غير مدعومة", "This video's audio format isn't supported")
        case .writer(let text): return tr("تعذّر تجهيز ملف MP4: ", "Couldn't build the MP4 file: ") + text
        }
    }
}

/// Converts MPEG-TS (joined HLS segments) or raw ADTS audio into MP4 / M4A **without
/// re-encoding**: H.264 / HEVC video and AAC audio are copied sample by sample into
/// `AVAssetWriter` (passthrough). AVFoundation can't open .ts files itself.
final class TSRemuxer {

    // MARK: Public

    /// - Parameters:
    ///   - includeVideo: false keeps only the audio (an M4A-style output).
    ///   - progress: share of the input read so far (0…1).
    static func remux(ts input: URL, to output: URL, includeVideo: Bool = true,
                      progress: ((Double) -> Void)? = nil) throws {
        let remuxer = TSRemuxer(output: output, includeVideo: includeVideo)
        remuxer.progress = progress
        try remuxer.runTS(input)
    }

    /// HLS "packed audio": ADTS frames, each segment starting with an ID3 tag.
    static func remux(adts input: URL, to output: URL) throws {
        let remuxer = TSRemuxer(output: output, includeVideo: false)
        try remuxer.runADTS(input)
    }

    /// Diagnostics hook for the self-test (nil in the app).
    nonisolated(unsafe) static var debug: ((String) -> Void)?
    private var loggedVideo = 0
    private var loggedAudio = 0

    // MARK: State

    private let output: URL
    private let includeVideo: Bool
    private var progress: ((Double) -> Void)?

    private var pmtPID: Int?
    private var videoPID: Int?
    private var videoIsHEVC = false
    private var audioPID: Int?
    private var sawUnsupportedAudio = false
    private var pes: [Int: Data] = [:]

    // Video
    /// Every distinct parameter set seen before the format is built (streams often carry
    /// several PPS, and frames pick one by id).
    private var vpsList: [Data] = [], spsList: [Data] = [], ppsList: [Data] = []
    private var videoFormat: CMFormatDescription?
    private var pendingVideo: (data: Data, pts: Int64, dts: Int64, key: Bool)?
    /// The access unit being collected: big frames span several PES packets, and only the
    /// first one carries a timestamp.
    private var pendingAU: (raw: Data, pts: Int64?, dts: Int64?)?
    /// Streams with access-unit delimiters are read as one continuous elementary stream and
    /// cut at each AUD: some muxers (Apple's segmenter among them) don't align PES packets
    /// with frames, so a PES can start with the tail of the previous frame.
    private var useAUD: Bool?
    private var es: [UInt8] = []
    private var marks: [(offset: Int, pts: Int64?, dts: Int64?)] = []
    private var auStart: Int?
    private var scanFrom = 0
    private var lastVideoDuration: Int64 = 3003
    private var videoClock = TimestampClock()
    private var lastQueuedVideoDTS: Int64?
    private var lastQueuedAudioPTS: Int64?

    // Audio
    private var audioFormat: CMFormatDescription?
    private var audioCarry = Data()
    private var audioNextPTS: Int64?
    private var audioSampleRate = 0
    private var audioClock = TimestampClock()

    // Writer
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var started = false
    private var videoQueue: [CMSampleBuffer] = []
    private var audioQueue: [CMSampleBuffer] = []
    /// Samples wait here until both formats are known (so the writer can be set up once).
    private var setupDeadline = 0

    private init(output: URL, includeVideo: Bool) {
        self.output = output
        self.includeVideo = includeVideo
    }

    // MARK: - MPEG-TS

    private func runTS(_ input: URL) throws {
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        let size = Double(max(1, (try? FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int64) ?? 1))
        var read: Int64 = 0
        var buffer = Data()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 188 * 8192) } ?? Data()
            if chunk.isEmpty { break }
            read += Int64(chunk.count)
            progress?(Double(read) / size)
            if Task.isCancelled { throw CancellationError() }
            buffer.append(chunk)
            var offset = 0
            let bytes = [UInt8](buffer)
            while offset + 188 <= bytes.count {
                if bytes[offset] != 0x47 {
                    // Lost sync: find the next 0x47 that repeats one packet later.
                    var next = offset + 1
                    while next + 188 < bytes.count, !(bytes[next] == 0x47 && bytes[next + 188] == 0x47) { next += 1 }
                    offset = next
                    continue
                }
                try packet(bytes, at: offset)
                offset += 188
            }
            buffer = offset < bytes.count ? Data(bytes[offset...]) : Data()
        }
        for pid in Array(pes.keys) { try flushPES(pid) }
        try finish()
    }

    private func packet(_ b: [UInt8], at o: Int) throws {
        let pid = (Int(b[o + 1] & 0x1F) << 8) | Int(b[o + 2])
        let unitStart = b[o + 1] & 0x40 != 0
        let adaptation = (b[o + 3] >> 4) & 0x3
        var p = o + 4
        if adaptation & 0x2 != 0 { p += 1 + Int(b[o + 4]) }
        guard adaptation & 0x1 != 0, p < o + 188 else { return }
        let payload = b[p..<(o + 188)]

        if pid == 0 {
            if unitStart { parsePAT(Array(payload)) }
            return
        }
        if pid == pmtPID {
            if unitStart { parsePMT(Array(payload)) }
            return
        }
        guard pid == videoPID || pid == audioPID else { return }
        if unitStart {
            try flushPES(pid)
            pes[pid] = Data(payload)
        } else if pes[pid] != nil {
            pes[pid]?.append(contentsOf: payload)
        }
    }

    private func parsePAT(_ p: [UInt8]) {
        guard !p.isEmpty else { return }
        let s = 1 + Int(p[0])                     // pointer field
        guard s + 8 <= p.count else { return }
        let length = (Int(p[s + 1] & 0x0F) << 8) | Int(p[s + 2])
        var i = s + 8
        let end = min(p.count, s + 3 + length - 4)
        while i + 4 <= end {
            let program = (Int(p[i]) << 8) | Int(p[i + 1])
            let pid = (Int(p[i + 2] & 0x1F) << 8) | Int(p[i + 3])
            if program != 0 { pmtPID = pid; return }
            i += 4
        }
    }

    private func parsePMT(_ p: [UInt8]) {
        guard !p.isEmpty else { return }
        let s = 1 + Int(p[0])
        guard s + 12 <= p.count, p[s] == 0x02 else { return }
        let length = (Int(p[s + 1] & 0x0F) << 8) | Int(p[s + 2])
        let infoLength = (Int(p[s + 10] & 0x0F) << 8) | Int(p[s + 11])
        var i = s + 12 + infoLength
        let end = min(p.count, s + 3 + length - 4)
        while i + 5 <= end {
            let type = p[i]
            let pid = (Int(p[i + 1] & 0x1F) << 8) | Int(p[i + 2])
            let esLength = (Int(p[i + 3] & 0x0F) << 8) | Int(p[i + 4])
            switch type {
            case 0x1B where videoPID == nil: videoPID = pid; videoIsHEVC = false
            case 0x24 where videoPID == nil: videoPID = pid; videoIsHEVC = true
            case 0x0F where audioPID == nil: audioPID = pid
            case 0x03, 0x04, 0x81, 0x87: sawUnsupportedAudio = true
            default: break
            }
            i += 5 + esLength
        }
        if !includeVideo { videoPID = nil }
        Self.debug?("PMT video=\(videoPID.map(String.init) ?? "-") hevc=\(videoIsHEVC) audio=\(audioPID.map(String.init) ?? "-") unsupportedAudio=\(sawUnsupportedAudio)")
    }

    private func flushPES(_ pid: Int) throws {
        guard let data = pes.removeValue(forKey: pid) else { return }
        if pid == videoPID, loggedVideo < 4 { Self.debug?("PES total=\(data.count) headerLen=\(data.count > 8 ? Int(data[data.startIndex + 8]) : -1) pesLen=\(data.count > 5 ? Int(data[data.startIndex + 4]) << 8 | Int(data[data.startIndex + 5]) : -1)") }
        let b = [UInt8](data)
        guard b.count >= 9, b[0] == 0, b[1] == 0, b[2] == 1 else { return }
        let flags = (b[7] >> 6) & 0x3
        let headerLength = Int(b[8])
        let start = 9 + headerLength
        guard start <= b.count else { return }
        var pts: Int64?
        var dts: Int64?
        if flags & 0x2 != 0, b.count >= 14 { pts = Self.timestamp(b, 9) }
        if flags == 0x3, b.count >= 19 { dts = Self.timestamp(b, 14) }
        let payload = Data(b[start...])
        if pid == videoPID {
            try handleVideo(payload, pts: pts, dts: dts ?? pts)
        } else if pid == audioPID {
            try handleAudio(payload, pts: pts)
        }
    }

    private static func timestamp(_ b: [UInt8], _ i: Int) -> Int64 {
        (Int64(b[i] >> 1) & 0x07) << 30
            | Int64(b[i + 1]) << 22
            | (Int64(b[i + 2] >> 1)) << 15
            | Int64(b[i + 3]) << 7
            | Int64(b[i + 4] >> 1)
    }

    // MARK: Video

    private func handleVideo(_ payload: Data, pts: Int64?, dts: Int64?) throws {
        if useAUD == nil { useAUD = Self.startsWithAUD(payload, hevc: videoIsHEVC) }
        if useAUD == true {
            if pts != nil { marks.append((es.count, pts, dts)) }
            es.append(contentsOf: payload)
            try cutAccessUnits(final: false)
            return
        }
        if pts == nil, pendingAU != nil {
            pendingAU?.raw.append(payload)
            return
        }
        if let au = pendingAU { try finalizeAU(au.raw, pts: au.pts, dts: au.dts) }
        pendingAU = (payload, pts, dts)
    }

    private static func isAUD(_ header: UInt8, hevc: Bool) -> Bool {
        hevc ? (header >> 1) & 0x3F == 35 : header & 0x1F == 9
    }

    private static func startsWithAUD(_ data: Data, hevc: Bool) -> Bool {
        let b = [UInt8](data.prefix(6))
        if b.count >= 4, b[0] == 0, b[1] == 0, b[2] == 1 { return isAUD(b[3], hevc: hevc) }
        if b.count >= 5, b[0] == 0, b[1] == 0, b[2] == 0, b[3] == 1 { return isAUD(b[4], hevc: hevc) }
        return false
    }

    /// Emits every complete access unit (AUD to next AUD) of the continuous stream. Each one
    /// takes the timestamps of the latest PES that started at or before it.
    private func cutAccessUnits(final: Bool) throws {
        var i = max(0, scanFrom)
        var cuts: [Int] = []
        while i + 3 < es.count {
            if es[i] == 0, es[i + 1] == 0, es[i + 2] == 1, Self.isAUD(es[i + 3], hevc: videoIsHEVC) {
                cuts.append(i)
                i += 4
            } else {
                i += 1
            }
        }
        scanFrom = max(0, es.count - 3)
        for cut in cuts {
            if let start = auStart, cut > start { try emitAccessUnit(from: start, to: cut) }
            auStart = cut
        }
        if final, let start = auStart, es.count > start {
            try emitAccessUnit(from: start, to: es.count)
            auStart = nil
        }
        // Drop what's been consumed.
        let consumed = auStart ?? (final ? es.count : 0)
        if consumed > 0 {
            es.removeFirst(consumed)
            scanFrom = max(0, scanFrom - consumed)
            if auStart != nil { auStart = 0 }
            // A PES that started before the cut (it began with the previous frame's tail) still
            // belongs to the unit at the cut: keep the newest such mark at offset 0.
            var shifted = marks.map { ($0.offset - consumed, $0.pts, $0.dts) }
            if let carried = shifted.lastIndex(where: { $0.0 < 0 }) {
                shifted[carried].0 = 0
                shifted.removeFirst(carried)
            }
            marks = shifted.map { (offset: $0.0, pts: $0.1, dts: $0.2) }
        }
    }

    private func emitAccessUnit(from start: Int, to end: Int) throws {
        var stamp: (pts: Int64?, dts: Int64?) = (nil, nil)
        // The newest unused PES timestamp at or before the unit's start belongs to it.
        if let index = marks.lastIndex(where: { $0.offset <= start }) {
            stamp = (marks[index].pts, marks[index].dts)
            marks.removeFirst(index + 1)
        }
        var bytes = Data(es[start..<end])
        // A trailing zero before the next start code belongs to that start code.
        while let last = bytes.last, last == 0, bytes.count > 1 { bytes.removeLast() }
        try finalizeAU(bytes, pts: stamp.pts, dts: stamp.dts)
    }

    private func finalizeAU(_ payload: Data, pts rawPTS: Int64?, dts rawDTS: Int64?) throws {
        if loggedVideo < 4 { Self.debug?("AU raw size=\(payload.count) pts=\(rawPTS ?? -1)") }
        var nals: [Data] = []
        var key = false
        for nal in Self.annexB(payload) where !nal.isEmpty {
            if videoIsHEVC {
                let type = (nal[nal.startIndex] >> 1) & 0x3F
                switch type {
                case 32: Self.collect(nal, into: &vpsList)
                case 33: Self.collect(nal, into: &spsList)
                case 34: Self.collect(nal, into: &ppsList)
                case 35: break
                default:
                    if (16...21).contains(type) { key = true }
                    nals.append(nal)
                }
            } else {
                let type = nal[nal.startIndex] & 0x1F
                switch type {
                case 7: Self.collect(nal, into: &spsList)
                case 8: Self.collect(nal, into: &ppsList)
                case 9: break
                default:
                    if type == 5 { key = true }
                    nals.append(nal)
                }
            }
        }
        guard !nals.isEmpty else { return }
        if loggedVideo < 2, let log = Self.debug {
            log("AU nals=" + nals.map { String(videoIsHEVC ? ($0[$0.startIndex] >> 1) & 0x3F : $0[$0.startIndex] & 0x1F) }.joined(separator: ","))
        }
        if videoFormat == nil {
            guard key else { return } // wait for the first keyframe + parameter sets
            videoFormat = makeVideoFormat()
            guard videoFormat != nil else { return }
        }
        var sample = Data()
        for nal in nals {
            var length = UInt32(nal.count).bigEndian
            sample.append(Data(bytes: &length, count: 4))
            sample.append(nal)
        }
        let dts: Int64
        if let rawDTS {
            dts = videoClock.unwrap(rawDTS, expectedStep: lastVideoDuration)
        } else {
            dts = (pendingVideo?.dts ?? 0) + lastVideoDuration
        }
        let pts = rawPTS.map { videoClock.shift($0, near: dts) } ?? dts

        if let previous = pendingVideo {
            let duration = dts - previous.dts
            if duration > 0 && duration < 90_000 { lastVideoDuration = duration }
            try enqueueVideo(previous, duration: lastVideoDuration)
        }
        pendingVideo = (sample, pts, dts, key)
    }

    private static func collect(_ nal: Data, into list: inout [Data]) {
        if list.count < 16, !list.contains(nal) { list.append(nal) }
    }

    private func makeVideoFormat() -> CMFormatDescription? {
        var format: CMFormatDescription?
        if videoIsHEVC {
            guard !vpsList.isEmpty, !spsList.isEmpty, !ppsList.isEmpty else { return nil }
            let sets = vpsList + spsList + ppsList
            let status: OSStatus = Self.withPointers(sets) { pointers, sizes in
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault,
                                                                    parameterSetCount: sets.count,
                                                                    parameterSetPointers: pointers,
                                                                    parameterSetSizes: sizes,
                                                                    nalUnitHeaderLength: 4,
                                                                    extensions: nil,
                                                                    formatDescriptionOut: &format)
            }
            return status == noErr ? format : nil
        }
        guard !spsList.isEmpty, !ppsList.isEmpty else { return nil }
        let sets = spsList + ppsList
        let status: OSStatus = Self.withPointers(sets) { pointers, sizes in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                                                                parameterSetCount: sets.count,
                                                                parameterSetPointers: pointers,
                                                                parameterSetSizes: sizes,
                                                                nalUnitHeaderLength: 4,
                                                                formatDescriptionOut: &format)
        }
        return status == noErr ? format : nil
    }

    private static func withPointers(_ sets: [Data], _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> OSStatus) -> OSStatus {
        let buffers = sets.map { data -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: p, count: data.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        return pointers.withUnsafeBufferPointer { p in
            sizes.withUnsafeBufferPointer { s in body(p.baseAddress!, s.baseAddress!) }
        }
    }

    /// Splits an Annex-B byte stream on 00 00 01 / 00 00 00 01 start codes.
    private static func annexB(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var units: [Data] = []
        var i = 0
        var start = -1
        while i + 2 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    if end > start, b[end - 1] == 0 { end -= 1 }
                    units.append(Data(b[start..<end]))
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < b.count { units.append(Data(b[start...])) }
        return units
    }

    private func enqueueVideo(_ incoming: (data: Data, pts: Int64, dts: Int64, key: Bool), duration: Int64) throws {
        guard let format = videoFormat else { return }
        // Decode times must strictly increase (segment joins can overlap by a frame).
        var frame = incoming
        if let last = lastQueuedVideoDTS, frame.dts <= last {
            Self.debug?("video dts fix \(frame.dts) -> \(last + 1)")
            frame.dts = last + 1
            if frame.pts < frame.dts { frame.pts = frame.dts }
        }
        lastQueuedVideoDTS = frame.dts
        if started && videoInput == nil { return } // the writer started without video
        var timing = CMSampleTimingInfo(duration: CMTime(value: duration, timescale: 90_000),
                                        presentationTimeStamp: CMTime(value: frame.pts, timescale: 90_000),
                                        decodeTimeStamp: CMTime(value: frame.dts, timescale: 90_000))
        guard let block = Self.blockBuffer(frame.data) else { return }
        var size = frame.data.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                  sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let sample else { return }
        if frame.data.count < 5 { Self.debug?("tiny video sample \(frame.data.count)") }
        if !frame.key, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if loggedVideo < 8, let log = Self.debug {
            loggedVideo += 1
            log("video pts=\(frame.pts) dts=\(frame.dts) dur=\(duration) size=\(frame.data.count) key=\(frame.key)")
        }
        videoQueue.append(sample)
        try pump(final: false)
    }

    // MARK: Audio (ADTS AAC)

    private func handleAudio(_ payload: Data, pts rawPTS: Int64?) throws {
        if audioCarry.isEmpty, let rawPTS {
            audioNextPTS = audioClock.unwrap(rawPTS, expectedStep: audioFrameTicks)
        }
        audioCarry.append(payload)
        try drainADTS()
    }

    private var audioFrameTicks: Int64 {
        audioSampleRate > 0 ? Int64(1024 * 90_000 / audioSampleRate) : 1920
    }

    private func drainADTS() throws {
        let b = [UInt8](audioCarry)
        var i = 0
        while i + 7 <= b.count {
            guard b[i] == 0xFF, b[i + 1] & 0xF0 == 0xF0 else { i += 1; continue }
            let protectionAbsent = b[i + 1] & 0x1 == 1
            let profile = Int((b[i + 2] >> 6) & 0x3)
            let frequencyIndex = Int((b[i + 2] >> 2) & 0xF)
            let channels = Int(((b[i + 2] & 0x1) << 2) | (b[i + 3] >> 6))
            let frameLength = (Int(b[i + 3] & 0x3) << 11) | (Int(b[i + 4]) << 3) | Int(b[i + 5] >> 5)
            let header = protectionAbsent ? 7 : 9
            guard frameLength > header else { i += 1; continue }
            guard i + frameLength <= b.count else { break }
            if audioFormat == nil {
                audioFormat = makeAudioFormat(objectType: profile + 1, frequencyIndex: frequencyIndex, channels: channels)
            }
            let frame = Data(b[(i + header)..<(i + frameLength)])
            let pts = audioNextPTS ?? 0
            audioNextPTS = pts + audioFrameTicks
            try enqueueAudio(frame, pts: pts)
            i += frameLength
        }
        audioCarry = i < b.count ? Data(b[i...]) : Data()
    }

    private static let sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    private func makeAudioFormat(objectType: Int, frequencyIndex: Int, channels: Int) -> CMFormatDescription? {
        guard frequencyIndex < Self.sampleRates.count else { return nil }
        audioSampleRate = Self.sampleRates[frequencyIndex]
        var asbd = AudioStreamBasicDescription(mSampleRate: Float64(audioSampleRate),
                                               mFormatID: kAudioFormatMPEG4AAC,
                                               mFormatFlags: AudioFormatFlags(objectType),
                                               mBytesPerPacket: 0,
                                               mFramesPerPacket: 1024,
                                               mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(max(1, channels)),
                                               mBitsPerChannel: 0,
                                               mReserved: 0)
        // AudioSpecificConfig: 5 bits object type, 4 bits frequency index, 4 bits channels.
        let config = UInt16(objectType << 11 | frequencyIndex << 7 | max(1, channels) << 3)
        let asc: [UInt8] = [UInt8(config >> 8), UInt8(config & 0xFF)]
        var format: CMFormatDescription?
        // CoreAudio's AAC magic cookie is an MPEG-4 ES descriptor (what an MP4 "esds" box holds).
        var cookie = Self.esds(asc)
        var status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: cookie.count, magicCookie: &cookie, extensions: nil,
                                                    formatDescriptionOut: &format)
        if status != noErr || format == nil {
            asbd.mFormatFlags = 0
            status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        }
        return format
    }

    /// ES_Descriptor ▸ DecoderConfigDescriptor (AAC, audio) ▸ DecoderSpecificInfo (ASC) + SLConfig.
    private static func esds(_ asc: [UInt8]) -> [UInt8] {
        func descriptor(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
            // Size in the 4-byte "expandable" form CoreAudio writes.
            let n = body.count
            return [tag, UInt8(0x80 | (n >> 21) & 0x7F), UInt8(0x80 | (n >> 14) & 0x7F), UInt8(0x80 | (n >> 7) & 0x7F), UInt8(n & 0x7F)] + body
        }
        let specific = descriptor(0x05, asc)
        let decoderConfig = descriptor(0x04, [0x40, 0x15, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00] + specific)
        let sl = descriptor(0x06, [0x02])
        return descriptor(0x03, [0x00, 0x00, 0x00] + decoderConfig + sl)
    }

    private func enqueueAudio(_ frame: Data, pts incoming: Int64) throws {
        guard let format = audioFormat, let block = Self.blockBuffer(frame) else { return }
        // A frame that overlaps the previous one (segment joins) is dropped, not reordered.
        if let last = lastQueuedAudioPTS, incoming <= last {
            Self.debug?("audio overlap dropped at \(incoming)")
            return
        }
        lastQueuedAudioPTS = incoming
        let pts = incoming
        if started && audioInput == nil { return } // the writer started without audio
        var packet = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.count))
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
                                                              formatDescription: format, sampleCount: 1,
                                                              presentationTimeStamp: CMTime(value: pts, timescale: 90_000),
                                                              packetDescriptions: &packet, sampleBufferOut: &sample)
        guard let sample else { return }
        if loggedAudio < 4, let log = Self.debug {
            loggedAudio += 1
            log("audio pts=\(pts) size=\(frame.count) rate=\(audioSampleRate)")
        }
        audioQueue.append(sample)
        try pump(final: false)
    }

    // MARK: - Raw ADTS (packed audio)

    private func runADTS(_ input: URL) throws {
        var data = try Data(contentsOf: input, options: .mappedIfSafe)
        data = Self.stripID3(data)
        audioNextPTS = 0
        audioCarry = data
        try drainADTS()
        try finish()
    }

    /// Removes the ID3 tags HLS puts at the start of every packed-audio segment.
    private static func stripID3(_ data: Data) -> Data {
        let b = [UInt8](data)
        var out = Data(capacity: b.count)
        var i = 0
        while i < b.count {
            if i + 10 <= b.count, b[i] == 0x49, b[i + 1] == 0x44, b[i + 2] == 0x33 {
                let size = (Int(b[i + 6] & 0x7F) << 21) | (Int(b[i + 7] & 0x7F) << 14) | (Int(b[i + 8] & 0x7F) << 7) | Int(b[i + 9] & 0x7F)
                i += 10 + size
                continue
            }
            // Copy up to the next possible tag.
            var j = i + 1
            while j + 2 < b.count, !(b[j] == 0x49 && b[j + 1] == 0x44 && b[j + 2] == 0x33) { j += 1 }
            if j + 2 >= b.count { j = b.count }
            out.append(contentsOf: b[i..<j])
            i = j
        }
        return out
    }

    // MARK: - Writer

    private static func blockBuffer(_ data: Data) -> CMBlockBuffer? {
        var block: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                        blockLength: data.count, blockAllocator: kCFAllocatorDefault,
                                                        customBlockSource: nil, offsetToData: 0, dataLength: data.count,
                                                        flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { return nil }
        let copied = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        return copied == noErr ? block : nil
    }

    /// Creates the writer once the formats are known (or once it's clear a stream is absent).
    private func setUpWriterIfReady(final: Bool) throws -> Bool {
        if started { return true }
        let wantsVideo = includeVideo && videoPID != nil
        let wantsAudio = audioPID != nil || pmtPID == nil // raw ADTS has no PMT
        let videoReady = !wantsVideo || videoFormat != nil
        let audioReady = !wantsAudio || audioFormat != nil
        // Don't wait forever for a stream that never shows up.
        setupDeadline += 1
        guard (videoReady && audioReady) || final || setupDeadline > 2000 else { return false }
        guard videoFormat != nil || audioFormat != nil else {
            if final { throw sawUnsupportedAudio && !includeVideo ? TSRemuxError.unsupportedAudio : TSRemuxError.noMedia }
            return false
        }

        try? FileManager.default.removeItem(at: output)
        let fileType: AVFileType = videoFormat == nil ? .m4a : .mp4
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: output, fileType: fileType) } catch { throw TSRemuxError.writer(error.localizedDescription) }
        if let videoFormat {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw TSRemuxError.writer("video") }
            writer.add(input)
            videoInput = input
        } else {
            videoQueue.removeAll()
        }
        if let audioFormat {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw TSRemuxError.writer("audio") }
            writer.add(input)
            audioInput = input
        } else {
            audioQueue.removeAll()
        }
        guard writer.startWriting() else { throw TSRemuxError.writer(Self.describe(writer.error, "start")) }
        let firstVideo = videoQueue.first.map { CMSampleBufferGetPresentationTimeStamp($0) }
        let firstAudio = audioQueue.first.map { CMSampleBufferGetPresentationTimeStamp($0) }
        let start = [firstVideo, firstAudio].compactMap { $0 }.min() ?? .zero
        writer.startSession(atSourceTime: start)
        self.writer = writer
        started = true
        return true
    }

    private func pump(final: Bool) throws {
        guard try setUpWriterIfReady(final: final) else { return }
        guard let writer else { return }
        var idleSpins = 0
        // Samples for a stream whose input was closed have nowhere to go.
        if started && videoInput == nil && !videoQueue.isEmpty { videoQueue.removeAll() }
        if started && audioInput == nil && !audioQueue.isEmpty { audioQueue.removeAll() }
        while !videoQueue.isEmpty || !audioQueue.isEmpty {
            if writer.status == .failed {
                Self.debug?("writer failed; next video dts=\(videoQueue.first.map { CMSampleBufferGetDecodeTimeStamp($0).value } ?? -1) audio pts=\(audioQueue.first.map { CMSampleBufferGetPresentationTimeStamp($0).value } ?? -1)")
                throw TSRemuxError.writer(Self.describe(writer.error, "failed"))
            }
            let videoReady = videoInput?.isReadyForMoreMediaData ?? false
            let audioReady = audioInput?.isReadyForMoreMediaData ?? false
            let videoTime = videoQueue.first.map { CMSampleBufferGetDecodeTimeStamp($0) }
            let audioTime = audioQueue.first.map { CMSampleBufferGetPresentationTimeStamp($0) }

            var pickVideo: Bool?
            if videoReady, let v = videoTime, audioReady, let a = audioTime {
                pickVideo = v <= a
            } else if videoReady, videoTime != nil {
                pickVideo = true
            } else if audioReady, audioTime != nil {
                pickVideo = false
            }

            if let pickVideo {
                idleSpins = 0
                if pickVideo {
                    let sample = videoQueue.removeFirst()
                    if writer.status == .failed || !(videoInput?.isReadyForMoreMediaData ?? false) {
                        Self.debug?("video append blocked status=\(writer.status.rawValue)")
                    }
                    if !(videoInput?.append(sample) ?? false) {
                        Self.debug?("video append failed at dts=\(CMSampleBufferGetDecodeTimeStamp(sample).value) pts=\(CMSampleBufferGetPresentationTimeStamp(sample).value)")
                        throw TSRemuxError.writer(Self.describe(writer.error, "video append"))
                    }
                } else {
                    let sample = audioQueue.removeFirst()
                    if !(audioInput?.append(sample) ?? false) {
                        Self.debug?("audio append failed at pts=\(CMSampleBufferGetPresentationTimeStamp(sample).value)")
                        throw TSRemuxError.writer(Self.describe(writer.error, "audio append"))
                    }
                }
                continue
            }

            // Nothing can be appended right now.
            if !final {
                // The writer is waiting for the stream we have nothing queued for (its data
                // comes later in the file): read on instead of waiting here.
                let waitingForOther = (videoQueue.isEmpty && videoInput != nil) || (audioQueue.isEmpty && audioInput != nil)
                if videoQueue.count + audioQueue.count < 600 { return }
                if waitingForOther {
                    // That stream stopped altogether (a long gap or an early end): close it so the
                    // other one can go on — and so the queue can't grow without bound.
                    if videoQueue.count + audioQueue.count > 20_000 {
                        if videoQueue.isEmpty, let input = videoInput { input.markAsFinished(); videoInput = nil }
                        if audioQueue.isEmpty, let input = audioInput { input.markAsFinished(); audioInput = nil }
                        continue
                    }
                    return
                }
            }
            if final {
                // One stream ran out: let the writer move on without it.
                if videoQueue.isEmpty, let input = videoInput { input.markAsFinished(); videoInput = nil }
                if audioQueue.isEmpty, let input = audioInput { input.markAsFinished(); audioInput = nil }
            }
            // Both queues have samples but the writer is busy: give it a moment.
            if (videoQueue.isEmpty || videoInput == nil) && (audioQueue.isEmpty || audioInput == nil) {
                videoQueue.removeAll()
                audioQueue.removeAll()
                break
            }
            idleSpins += 1
            if idleSpins > 30_000 { throw TSRemuxError.writer("stalled") }
            usleep(1000)
        }
    }

    private static func describe(_ error: Error?, _ step: String) -> String {
        guard let error = error as NSError? else { return step }
        let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { " [\($0.domain) \($0.code)]" } ?? ""
        return "\(step): \(error.localizedDescription) (\(error.code))\(underlying)"
    }

    private func finish() throws {
        if useAUD == true { try cutAccessUnits(final: true) }
        if let au = pendingAU {
            pendingAU = nil
            try finalizeAU(au.raw, pts: au.pts, dts: au.dts)
        }
        if let last = pendingVideo {
            pendingVideo = nil
            try enqueueVideo(last, duration: lastVideoDuration)
        }
        try pump(final: true)
        guard let writer else { throw TSRemuxError.noMedia }
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed {
            throw TSRemuxError.writer(Self.describe(writer.error, "finish"))
        }
    }
}

/// Keeps 90 kHz timestamps continuous across 33-bit wrap-around and HLS discontinuities.
private struct TimestampClock {
    private var offset: Int64 = 0
    private var last: Int64?

    mutating func unwrap(_ raw: Int64, expectedStep: Int64) -> Int64 {
        var value = raw + offset
        if let last {
            let delta = value - last
            if delta < -(1 << 32) {
                offset += 1 << 33               // 33-bit wrap
                value += 1 << 33
            } else if delta < -10 * 90_000 || delta > 30 * 90_000 {
                let fix = last + expectedStep - value // discontinuity: continue right after
                offset += fix
                value += fix
            }
        }
        last = value
        return value
    }

    /// Applies the current offset to a timestamp that belongs with the last unwrapped one.
    func shift(_ raw: Int64, near anchor: Int64) -> Int64 {
        var value = raw + offset
        while value - anchor > (1 << 32) { value -= 1 << 33 }
        while anchor - value > (1 << 32) { value += 1 << 33 }
        return value
    }
}
