import AVFoundation
import CommonCrypto
import CryptoKit
import Foundation

/// Turns the downloaded segments of a stream into one MP4 (or M4A): AES-128 decryption
/// (HLS clear key), joining, TS → MP4 remux and the final video + audio mux. No re-encoding.
///
/// Folder layout (inside the job's work folder):
/// `<track>/init`, `<track>/000000`…  and `keys/<hash>.key`.
enum StreamAssembler {

    enum AssemblyError: LocalizedError {
        case missingSegment(track: Int, index: Int)
        case missingKey
        case decrypt
        case notMedia(String)
        case shortAudio

        var errorDescription: String? {
            switch self {
            case .missingSegment: return tr("جزء من الفيديو مفقود — سيُعاد نقله", "A segment is missing — it will be transferred again")
            case .missingKey: return tr("مفتاح الفيديو مفقود — حدّث الرابط", "The video key is missing — refresh the link")
            case .decrypt: return tr("تعذّر فك ترميز أجزاء الفيديو", "Couldn't decode the video segments")
            case .notMedia(let detail):
                return tr("الملف الذي وصل ليس فيديو (\(detail))", "The download isn't a video file (\(detail))")
            case .shortAudio:
                return tr("الصوت أقصر من الفيديو — أعد المحاولة", "The audio track is shorter than the video — try again")
            }
        }
    }

    // MARK: Paths

    static func segmentURL(work: URL, track: Int, index: Int) -> URL {
        work.appendingPathComponent("\(track)", isDirectory: true)
            .appendingPathComponent(index < 0 ? "init" : String(format: "%06d", index))
    }

    static func keyURL(work: URL, key: SegmentKey) -> URL {
        let digest = SHA256.hash(data: Data(key.uri.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return work.appendingPathComponent("keys", isDirectory: true).appendingPathComponent(digest + ".key")
    }

    // MARK: Assemble

    /// Which mux path the last assembly used (the self-test checks it).
    nonisolated(unsafe) static var lastMuxPath = ""

    /// Runs off the main thread. Segment files are deleted as they are consumed, and every
    /// finished step leaves a file behind, so an assembly cut short (the app suspended or
    /// closed) continues from the last finished step instead of fetching segments again:
    /// `<t>-joined.<ext>` = the track is joined; `<t>-remux.*` without its joined file = remuxed.
    static func assemble(tracks: [SegmentTrack], work: URL, audioOnly: Bool, output: URL,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let fm = FileManager.default
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func joinedFile(_ t: Int) -> URL? {
            ["ts", "aac", "m4a", "mp4"].map { work.appendingPathComponent("\(t)-joined").appendingPathExtension($0) }.first(where: exists)
        }
        func remuxedFile(_ t: Int) -> URL? {
            guard joinedFile(t) == nil else { return nil }
            return ["mp4", "m4a"].map { work.appendingPathComponent("\(t)-remux.\($0)") }.first(where: exists)
        }
        func size(_ url: URL) -> Int64 { (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0 }

        // Check everything is here before consuming (deleting) any segment.
        var trackBytes: [Int64] = []
        for (t, track) in tracks.enumerated() {
            if let done = remuxedFile(t) ?? joinedFile(t) { trackBytes.append(size(done)); continue }
            var bytes: Int64 = 0
            if track.initSegment != nil {
                let url = segmentURL(work: work, track: t, index: -1)
                guard exists(url) else { throw AssemblyError.missingSegment(track: t, index: -1) }
                bytes += size(url)
            }
            for i in track.segments.indices {
                let url = segmentURL(work: work, track: t, index: i)
                guard exists(url) else { throw AssemblyError.missingSegment(track: t, index: i) }
                bytes += size(url)
            }
            trackBytes.append(bytes)
        }

        // Progress: join + remux of each track, then the final mux, weighted by size.
        let total = Double(max(1, trackBytes.reduce(0, +))) * 3
        var finished = 0.0
        func report(_ weight: Double, _ fraction: Double) {
            progress?(min(1, (finished + weight * min(1, max(0, fraction))) / total))
        }

        var produced: [(role: SegmentTrack.Role, url: URL)] = []
        for (t, track) in tracks.enumerated() {
            let weight = Double(trackBytes[t])
            if let done = remuxedFile(t) {
                produced.append((done.pathExtension == "m4a" ? .audio : track.role, done))
                finished += weight * 2
                continue
            }
            let file: URL
            if let joined = joinedFile(t) {
                file = joined
            } else {
                let joined = try join(track: track, index: t, work: work) { report(weight, $0) }
                // The bytes win over the playlist's guess. YouTube prefixes MPEG-TS with an ID3
                // timestamp; treating that as raw AAC made the remuxer find no audio or video.
                guard let container = sniff(joined) else {
                    throw AssemblyError.notMedia(StreamBytes.problem(in: header(of: joined)) ?? "unrecognized")
                }
                let ext: String
                switch container {
                case .ts: ext = "ts"
                case .packedAudio: ext = "aac"
                case .fmp4, .unknown: ext = track.role == .audio ? "m4a" : "mp4"
                }
                file = joined.appendingPathExtension(ext)
                try? fm.removeItem(at: file)
                try fm.moveItem(at: joined, to: file)
            }
            finished += weight
            switch file.pathExtension {
            case "ts":
                let mp4 = work.appendingPathComponent("\(t)-remux.mp4")
                let keepVideo = !audioOnly && track.role != .audio
                try TSRemuxer.remux(ts: file, to: mp4, includeVideo: keepVideo) { report(weight, $0) }
                try? fm.removeItem(at: file)
                produced.append((track.role, mp4))
            case "aac":
                let m4a = work.appendingPathComponent("\(t)-remux.m4a")
                try TSRemuxer.remux(adts: file, to: m4a)
                try? fm.removeItem(at: file)
                produced.append((.audio, m4a))
            default:
                var media = file
                if let flat = StreamBytes.flattenIfFragmented(file) { media = flat }
                produced.append((track.role == .audio || file.pathExtension == "m4a" ? .audio : track.role, media))
            }
            finished += weight
        }
        let muxWeight = total - finished
        try await mux(produced, audioOnly: audioOnly, to: output) { report(muxWeight, $0) }
        for item in produced { try? fm.removeItem(at: item.url) }
        progress?(1)
    }

    /// Decrypts (when needed) and concatenates init + segments of one track.
    private static func join(track: SegmentTrack, index t: Int, work: URL, progress: (Double) -> Void) throws -> URL {
        let fm = FileManager.default
        let out = work.appendingPathComponent("\(t)-joined")
        try? fm.removeItem(at: out)
        fm.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        if track.initSegment != nil {
            let url = segmentURL(work: work, track: t, index: -1)
            guard let data = try? Data(contentsOf: url) else { throw AssemblyError.missingSegment(track: t, index: -1) }
            try handle.write(contentsOf: data)
        }
        var keyCache: [Int: Data] = [:]
        for (i, segment) in track.segments.enumerated() {
            let url = segmentURL(work: work, track: t, index: i)
            guard var data = try? Data(contentsOf: url) else { throw AssemblyError.missingSegment(track: t, index: i) }
            if let keyIndex = segment.keyIndex, track.keys.indices.contains(keyIndex) {
                let key: Data
                if let cached = keyCache[keyIndex] {
                    key = cached
                } else {
                    guard let loaded = try? Data(contentsOf: keyURL(work: work, key: track.keys[keyIndex])), loaded.count == 16 else {
                        throw AssemblyError.missingKey
                    }
                    keyCache[keyIndex] = loaded
                    key = loaded
                }
                data = try decrypt(data, key: key, iv: iv(for: segment, key: track.keys[keyIndex]))
            }
            try autoreleasepool { try handle.write(contentsOf: data) }
            try? fm.removeItem(at: url)
            if i % 20 == 0 {
                try Task.checkCancellation()
                progress(Double(i + 1) / Double(max(1, track.segments.count)))
            }
        }
        return out
    }

    private static func iv(for segment: StreamSegment, key: SegmentKey) -> Data {
        if var hex = key.iv?.lowercased() {
            if hex.hasPrefix("0x") { hex.removeFirst(2) }
            hex = String(repeating: "0", count: max(0, 32 - hex.count)) + hex
            var bytes = Data()
            var index = hex.startIndex
            while index < hex.endIndex, bytes.count < 16 {
                let next = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
                index = next
            }
            if bytes.count == 16 { return bytes }
        }
        var value = UInt64(max(0, segment.sequence)).bigEndian
        return Data(count: 8) + Data(bytes: &value, count: 8)
    }

    /// AES-128-CBC with PKCS#7 padding (HLS METHOD=AES-128).
    static func decrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, kCCKeySizeAES128, ivBytes.baseAddress,
                                inBytes.baseAddress, data.count, outBytes.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw AssemblyError.decrypt }
        out.count = moved
        return out
    }

    /// Decides the container from the first bytes of the joined file.
    private static func sniff(_ url: URL) -> SegmentContainer? {
        StreamBytes.container(ofFile: url)
    }

    private static func header(of url: URL) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 64) else { return Data() }
        try? handle.close()
        return head
    }

    // MARK: Mux

    /// Joins separate video and audio files into one MP4 (or audio into M4A), copying the
    /// samples as they are (no re-encoding). Uses AVAssetReader → AVAssetWriter, which keeps
    /// working in the background and reports progress; AVAssetExportSession (passthrough) is
    /// only a fallback — iOS interrupts it when the app goes to the background, and its
    /// re-encoding presets could take most of an hour on a long film.
    static func mux(_ files: [(role: SegmentTrack.Role, url: URL)], audioOnly: Bool, to output: URL,
                    progress: ((Double) -> Void)? = nil) async throws {
        // A single muxed file that is already MP4: just move it.
        if !audioOnly, files.count == 1, files[0].role == .muxed || files[0].role == .video,
           files[0].url.pathExtension == "mp4" {
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.moveItem(at: files[0].url, to: output)
            lastMuxPath = "move"
            try await requireFullAudio(output, audioOnly: audioOnly)
            return
        }

        // Video from the first non-audio file; audio preferably from a separate audio file.
        var picks: [(type: AVMediaType, url: URL)] = []
        if !audioOnly {
            for file in files where file.role != .audio {
                if try await hasTrack(.video, in: file.url) { picks.append((.video, file.url)); break }
            }
            guard !picks.isEmpty else {
                let detail = files.map { StreamBytes.problem(in: header(of: $0.url)) ?? "no playable track" }.joined(separator: "; ")
                throw AssemblyError.notMedia(detail)
            }
        }
        var audioSource: URL?
        for file in files where file.role == .audio && audioSource == nil {
            if try await hasTrack(.audio, in: file.url) { audioSource = file.url }
        }
        for file in files where file.role != .audio && audioSource == nil {
            if try await hasTrack(.audio, in: file.url) { audioSource = file.url }
        }
        if let audioSource { picks.append((.audio, audioSource)) }
        if audioOnly && audioSource == nil { throw TSRemuxError.noMedia }

        let fileType: AVFileType = audioOnly ? .m4a : .mp4
        let temporary = output.deletingLastPathComponent()
            .appendingPathComponent(output.deletingPathExtension().lastPathComponent + (audioOnly ? ".export.m4a" : ".export.mp4"))
        do {
            try? FileManager.default.removeItem(at: temporary)
            try await PassthroughMux(picks: picks).write(to: temporary, fileType: fileType, progress: progress)
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.moveItem(at: temporary, to: output)
            lastMuxPath = "writer"
            try await requireFullAudio(output, audioOnly: audioOnly)
            return
        } catch {
            TSRemuxer.debug?("writer mux failed: \(error)")
        }
        try await exportMux(picks: picks, audioOnly: audioOnly, fileType: fileType, temporary: temporary, output: output)
    }

    private static func hasTrack(_ type: AVMediaType, in url: URL) async throws -> Bool {
        !(try await open(url, as: type).loadTracks(withMediaType: type).isEmpty)
    }

    /// Refuses a movie whose audio ends early. A truncated AAC track used to be saved anyway,
    /// so the last several minutes of a long video were silent.
    private static func requireFullAudio(_ url: URL, audioOnly: Bool) async throws {
        if audioOnly { return }
        let asset = open(url, as: .video)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let audio = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let videoDuration = try await video.load(.timeRange).duration.seconds
        let audioDuration = try await audio.load(.timeRange).duration.seconds
        guard videoDuration.isFinite, audioDuration.isFinite, videoDuration > 30 else { return }
        if audioDuration + 5 < videoDuration * 0.9 { throw AssemblyError.shortAudio }
    }

    /// A `.mp4` extension is not enough: audio-only M4A and fragmented MP4 need an explicit MIME type
    /// or AVURLAsset reports that the file has no tracks.
    static func open(_ url: URL, as type: AVMediaType) -> AVURLAsset {
        let mime = type == .audio || url.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "video/mp4"
        return AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mime])
    }

    /// Fallback: AVAssetExportSession, passthrough only for video (audio may become AAC).
    private static func exportMux(picks: [(type: AVMediaType, url: URL)], audioOnly: Bool, fileType: AVFileType,
                                  temporary: URL, output: URL) async throws {
        let composition = AVMutableComposition()
        var sources: [AVURLAsset] = [] // the composition only references their tracks
        for pick in picks {
            let asset = StreamAssembler.open(pick.url, as: pick.type)
            sources.append(asset)
            guard let track = try await asset.loadTracks(withMediaType: pick.type).first,
                  let target = composition.addMutableTrack(withMediaType: pick.type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            let range = try await track.load(.timeRange)
            try target.insertTimeRange(range, of: track, at: .zero)
            if pick.type == .video { target.preferredTransform = try await track.load(.preferredTransform) }
        }
        let presets = audioOnly ? [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] : [AVAssetExportPresetPassthrough]
        var lastError: Error = TSRemuxError.noMedia
        for preset in presets {
            try? FileManager.default.removeItem(at: temporary)
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            do {
                try await exporter.export(to: temporary, as: fileType)
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: temporary, to: output)
                withExtendedLifetime(sources) {}
                lastMuxPath = "export"
                try await requireFullAudio(output, audioOnly: audioOnly)
                return
            } catch {
                lastError = error
            }
        }
        try? FileManager.default.removeItem(at: temporary)
        withExtendedLifetime(sources) {}
        throw lastError
    }
}

/// Copies compressed samples from one or more files into a new MP4/M4A with AVAssetWriter.
/// Each track is lined up to start at the beginning (like inserting it at zero in a
/// composition); B-frame decode times that fall before that are kept valid by starting the
/// writer's session at the first presentation time.
private final class PassthroughMux: @unchecked Sendable {
    private struct Feed {
        let type: AVMediaType
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        let shift: CMTime
        let start: CMTime
        let duration: Double
        var pending: CMSampleBuffer?
    }

    private let picks: [(type: AVMediaType, url: URL)]
    private let lock = NSLock()
    private var feeds: [Feed] = []
    private var position: [Double] = []
    private var remaining = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    init(picks: [(type: AVMediaType, url: URL)]) { self.picks = picks }

    func write(to url: URL, fileType: AVFileType, progress: ((Double) -> Void)?) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = false

        // Set up readers and read each track's first sample to learn its timing.
        var prepared: [(type: AVMediaType, reader: AVAssetReader, output: AVAssetReaderTrackOutput,
                        input: AVAssetWriterInput, first: CMSampleBuffer, offset: CMTime, duration: Double)] = []
        for pick in picks {
            let asset = StreamAssembler.open(pick.url, as: pick.type)
            guard let track = try await asset.loadTracks(withMediaType: pick.type).first else { continue }
            let formats = try await track.load(.formatDescriptions)
            let range = try await track.load(.timeRange)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw TSRemuxError.writer("reader") }
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: pick.type, outputSettings: nil, sourceFormatHint: formats.first)
            input.expectsMediaDataInRealTime = false
            if pick.type == .video { input.transform = try await track.load(.preferredTransform) }
            guard writer.canAdd(input) else { throw TSRemuxError.writer("input") }
            writer.add(input)
            guard reader.startReading(), let first = output.copyNextSampleBuffer() else {
                throw TSRemuxError.writer(reader.error?.localizedDescription ?? "read")
            }
            let firstPTS = CMSampleBufferGetPresentationTimeStamp(first)
            let offset = range.start.isValid && range.start.isNumeric ? range.start : firstPTS
            prepared.append((pick.type, reader, output, input, first, offset, max(0.001, range.duration.seconds)))
        }
        guard !prepared.isEmpty else { throw TSRemuxError.noMedia }

        // Shift every track to start at zero, then move everything later by the largest
        // amount a decode time would fall below zero (frames decoded before they're shown).
        var lowest = CMTime.zero
        for p in prepared {
            let dts = CMSampleBufferGetDecodeTimeStamp(p.first)
            let first = (dts.isValid ? dts : CMSampleBufferGetPresentationTimeStamp(p.first)) - p.offset
            if first < lowest { lowest = first }
        }
        let lift = CMTime.zero - lowest
        feeds = prepared.map { p in
            Feed(type: p.type, reader: p.reader, output: p.output, input: p.input,
                 shift: p.offset - lift, start: lift, duration: p.duration, pending: p.first)
        }
        position = Array(repeating: 0, count: feeds.count)
        remaining = feeds.count

        guard writer.startWriting() else { throw TSRemuxError.writer(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: lift)

        do {
            try await withTaskCancellationHandler {
              try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let early = failure {
                    lock.unlock()
                    continuation.resume(throwing: early)
                    return
                }
                self.continuation = continuation
                let inputs = feeds.map(\.input)
                lock.unlock()
                for (index, input) in inputs.enumerated() {
                    let queue = DispatchQueue(label: "tanzeel.mux.\(index)")
                    input.requestMediaDataWhenReady(on: queue) { [self] in
                        self.pump(index, writer: writer, progress: progress)
                    }
                }
              }
            } onCancel: {
                self.stop(CancellationError())
            }
        } catch {
            writer.cancelWriting()
            throw error
        }

        await writer.finishWriting()
        if writer.status != .completed {
            throw TSRemuxError.writer(writer.error?.localizedDescription ?? "finish")
        }
    }

    private func pump(_ index: Int, writer: AVAssetWriter, progress: ((Double) -> Void)?) {
        lock.lock()
        var feed = feeds[index]
        let stopped = failure != nil
        lock.unlock()
        if stopped { return }

        var appended = 0
        while feed.input.isReadyForMoreMediaData {
            let next = feed.pending ?? feed.output.copyNextSampleBuffer()
            feed.pending = nil
            guard let sample = next else {
                // Only a reader that read to the end means the track is complete.
                if feed.reader.status == .completed {
                    finish(index, feed: feed, error: nil)
                } else {
                    finish(index, feed: feed, error: feed.reader.error ?? CancellationError())
                }
                return
            }
            guard let moved = Self.shifted(sample, by: feed.shift) else { continue }
            if !feed.input.append(moved) {
                finish(index, feed: feed, error: writer.error ?? TSRemuxError.writer("append"))
                return
            }
            appended += 1
            if appended % 200 == 0, let progress {
                let seconds = (CMSampleBufferGetPresentationTimeStamp(moved) - feed.start).seconds
                lock.lock()
                position[index] = min(1, max(0, seconds / feed.duration))
                let overall = position.reduce(0, +) / Double(position.count)
                lock.unlock()
                progress(overall)
            }
        }
        lock.lock()
        feeds[index].pending = feed.pending
        lock.unlock()
    }

    /// Stops every reader; the pumps then end with `error`.
    private func stop(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        let readers = feeds.map(\.reader)
        let resume = continuation
        continuation = nil
        lock.unlock()
        readers.forEach { $0.cancelReading() }
        resume?.resume(throwing: error)
    }

    private func finish(_ index: Int, feed: Feed, error: Error?) {
        feed.input.markAsFinished()
        lock.lock()
        feeds[index].pending = nil
        position[index] = 1
        if let error, failure == nil {
            failure = error
            for other in feeds.indices where other != index { feeds[other].reader.cancelReading() }
        }
        remaining -= 1
        let resume = remaining == 0 || error != nil ? continuation : nil
        if resume != nil { continuation = nil }
        let result = failure
        lock.unlock()
        if let resume {
            if let result { resume.resume(throwing: result) } else { resume.resume() }
        }
    }

    private static func shifted(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard offset != .zero else { return sample }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sample }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in 0..<count {
            if timing[i].presentationTimeStamp.isValid { timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - offset }
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - offset }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }
}
