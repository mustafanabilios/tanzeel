import Foundation

/// Byte-level decisions the assembler makes before AVFoundation opens a file.
/// YouTube's HLS segments start with an ID3 timestamp and then MPEG-TS. Stopping at
/// the ID3 tag classified that video as raw AAC, and the ADTS remuxer then reported
/// that no audio or video was inside.
enum StreamBytes {

    /// What the leading bytes are, after any ID3 tags. Nil means this is not media
    /// (an HTML or JSON error page, or an empty file).
    static func container(prefix data: Data) -> SegmentContainer? {
        let payload = skippingID3(data)
        if payload.isEmpty { return data.isEmpty ? nil : .packedAudio }
        if isMPEGTS(payload) { return .ts }
        if boxType(payload) == "ftyp" || boxType(payload) == "styp" || boxType(payload) == "moof" {
            return .fmp4
        }
        if isADTS(payload) { return .packedAudio }
        if looksLikeErrorPage(data) || looksLikeErrorPage(payload) { return nil }
        // A short read that is only an ID3 tag: the media bytes are past the window.
        if payload.count < 188, data.count >= 10, boxType(data) == nil, !isADTS(data) {
            return nil
        }
        return .fmp4
    }

    static func container(ofFile url: URL) -> SegmentContainer? {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 256 * 1024) else { return nil }
        try? handle.close()
        return container(prefix: head)
    }

    /// A short reason the bytes cannot be a video, or nil when they look like media.
    static func problem(in data: Data) -> String? {
        if data.isEmpty { return "empty file" }
        if looksLikeErrorPage(data) { return "the server returned a page, not media" }
        if container(prefix: data) == nil { return "unrecognized data (\(hex(data.prefix(8))))" }
        return nil
    }

    /// A ranged download sometimes comes back as HTTP 200 with the whole file.
    /// Keeping that whole body for every piece and concatenating them corrupts the MP4.
    /// Returns nil when the body cannot be the requested range.
    static func rangedBody(_ body: Data, status: Int, rangeHeader: String?, contentRange: String?) -> Data? {
        guard let want = byteRange(rangeHeader) else { return body }
        let length = want.upperBound - want.lowerBound
        if status == 206 {
            if let served = byteRange(contentRange), served.count != body.count, body.count != length {
                return nil
            }
            return body
        }
        guard status == 200 else { return nil }
        if body.count == length { return body }
        // The server ignored Range and sent the resource from byte 0.
        guard want.lowerBound <= body.count, want.upperBound <= body.count else { return nil }
        return Data(body[want])
    }

    /// Rewrites a fragmented MP4 (init + moof/mdat) into one progressive MP4 whose sample
    /// table AVFoundation can open. Returns nil when the file is already progressive or
    /// isn't a simple fragmented movie. The original file is left in place.
    static func flattenIfFragmented(_ url: URL) -> URL? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let rewritten = flatten(data) else { return nil }
        let output = url.deletingPathExtension().appendingPathExtension("flat." + (url.pathExtension.isEmpty ? "mp4" : url.pathExtension))
        do {
            try? FileManager.default.removeItem(at: output)
            try rewritten.write(to: output, options: .atomic)
            return output
        } catch {
            return nil
        }
    }

    // MARK: - Identification

    static func skippingID3(_ data: Data) -> Data {
        var rest = data
        while rest.count >= 10,
              rest[rest.startIndex] == 0x49, rest[rest.startIndex + 1] == 0x44, rest[rest.startIndex + 2] == 0x33 {
            let size = synchsafe(rest, at: 6)
            let footer = (rest[rest.startIndex + 5] & 0x10) != 0 ? 10 : 0
            let total = 10 + size + footer
            guard total >= 10, total <= rest.count else { break }
            rest = rest.dropFirst(total)
        }
        return rest
    }

    private static func synchsafe(_ data: Data, at offset: Int) -> Int {
        guard offset + 4 <= data.count else { return 0 }
        let b = data.dropFirst(offset).prefix(4)
        var value = 0
        for byte in b { value = (value << 7) | Int(byte & 0x7F) }
        return value
    }

    private static func isMPEGTS(_ data: Data) -> Bool {
        data.count > 188 && data[data.startIndex] == 0x47 && data[data.startIndex + 188] == 0x47
    }

    private static func isADTS(_ data: Data) -> Bool {
        data.count > 2 && data[data.startIndex] == 0xFF && (data[data.startIndex + 1] & 0xF0) == 0xF0
    }

    private static func boxType(_ data: Data) -> String? {
        guard data.count >= 8 else { return nil }
        let type = data.dropFirst(4).prefix(4)
        guard type.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(bytes: type, encoding: .ascii)
    }

    private static func looksLikeErrorPage(_ data: Data) -> Bool {
        guard let text = String(bytes: data.prefix(64), encoding: .utf8)?.lowercased() else { return false }
        return text.hasPrefix("<!doctype") || text.hasPrefix("<html") || text.hasPrefix("{") || text.hasPrefix("<?xml")
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    struct ADTSFrame {
        var objectType: Int
        var frequencyIndex: Int
        var channels: Int
        var payload: Data
    }

    /// AAC frames in an ADTS stream. A false sync whose length runs past the buffer used to
    /// abort the scan, which dropped the rest of a long audio track.
    static func scanADTS(_ data: Data) -> (frames: [ADTSFrame], remainder: Data) {
        let b = [UInt8](data)
        var frames: [ADTSFrame] = []
        var i = 0
        while i + 7 <= b.count {
            guard b[i] == 0xFF, b[i + 1] & 0xF0 == 0xF0 else { i += 1; continue }
            let protectionAbsent = b[i + 1] & 0x1 == 1
            let profile = Int((b[i + 2] >> 6) & 0x3)
            let frequencyIndex = Int((b[i + 2] >> 2) & 0xF)
            let channels = Int(((b[i + 2] & 0x1) << 2) | (b[i + 3] >> 6))
            let frameLength = (Int(b[i + 3] & 0x3) << 11) | (Int(b[i + 4]) << 3) | Int((b[i + 5] & 0xE0) >> 5)
            let header = protectionAbsent ? 7 : 9
            guard frameLength > header, frameLength <= 8191, frequencyIndex < 13 else { i += 1; continue }
            if i + frameLength > b.count {
                // A real frame can be cut off at the end of the buffer. A header in the middle
                // of a long buffer that claims to extend past the end is a false sync.
                if b.count - i >= 8192 { i += 1; continue }
                break
            }
            if i + frameLength < b.count, b[i + frameLength] != 0xFF {
                i += 1
                continue
            }
            let payload = Data(b[(i + header)..<(i + frameLength)])
            frames.append(ADTSFrame(objectType: profile + 1, frequencyIndex: frequencyIndex, channels: channels, payload: payload))
            i += frameLength
        }
        return (frames, i < b.count ? Data(b[i...]) : Data())
    }

    /// Presentation time for the next AAC frame. A step of a second or more backward is a
    /// clock glitch: dropping every frame until the old time catches up silences the ending.
    static func audioPTS(proposed: Int64, lastQueued: Int64?) -> Int64? {
        guard let lastQueued else { return proposed }
        if proposed > lastQueued { return proposed }
        if lastQueued - proposed > 90_000 { return lastQueued + 1 }
        return nil
    }

    /// "bytes=START-END" or a Content-Range "bytes START-END/TOTAL" → start..<end+1.
    static func byteRange(_ header: String?) -> Range<Int>? {
        guard var text = header?.lowercased() else { return nil }
        if text.hasPrefix("bytes") { text = String(text.dropFirst(5)) }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("=") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        let span = text.split(separator: "/").first.map(String.init) ?? text
        let parts = span.split(separator: "-")
        guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]), end >= start else { return nil }
        return start..<(end + 1)
    }

    // MARK: - Fragmented MP4 → progressive

    static func flatten(_ data: Data) -> Data? {
        let top = parseBoxes(data, at: 0)
        guard top.contains(where: { $0.type == "moof" }),
              let moov = top.first(where: { $0.type == "moov" }) else { return nil }
        let traks = parseBoxes(Data(data[moov.range]), at: moov.range.lowerBound).filter { $0.type == "trak" }
        guard !traks.isEmpty else { return nil }

        var tracks: [BuiltTrack] = []
        for trak in traks {
            guard let built = build(trak, fragments: top, file: data) else { return nil }
            if built.samples.isEmpty { return nil }
            tracks.append(built)
        }

        return write(tracks: tracks)
    }

    private struct Atom {
        var type: String
        var start: Int
        var header: Int
        var size: Int
        /// Payload range inside the original file.
        var range: Range<Int>
    }

    private struct Sample {
        var data: Data
        var duration: UInt32
        var composition: Int32
        var flags: UInt32
    }

    private struct BuiltTrack {
        var handler: String
        var timescale: UInt32
        var width: UInt32
        var height: UInt32
        var stsd: Data
        var samples: [Sample]
    }

    private static func parseBoxes(_ data: Data, at base: Int) -> [Atom] {
        var atoms: [Atom] = []
        var offset = 0
        while offset + 8 <= data.count {
            let size32 = u32(data, offset)
            let type = ascii(data, offset + 4)
            var header = 8
            var size = Int(size32)
            if size32 == 1, offset + 16 <= data.count {
                size = Int(u64(data, offset + 8))
                header = 16
            } else if size32 == 0 {
                size = data.count - offset
            }
            guard size >= header, offset + size <= data.count, type.count == 4 else { break }
            atoms.append(Atom(type: type, start: base + offset, header: header, size: size,
                              range: (base + offset + header)..<(base + offset + size)))
            offset += size
        }
        return atoms
    }

    private static func build(_ trak: Atom, fragments top: [Atom], file: Data) -> BuiltTrack? {
        let body = Data(file[trak.range])
        let kids = parseBoxes(body, at: trak.range.lowerBound)
        guard let mdia = kids.first(where: { $0.type == "mdia" }) else { return nil }
        let mdiaKids = parseBoxes(Data(file[mdia.range]), at: mdia.range.lowerBound)
        guard let mdhd = mdiaKids.first(where: { $0.type == "mdhd" }),
              let hdlr = mdiaKids.first(where: { $0.type == "hdlr" }),
              let minf = mdiaKids.first(where: { $0.type == "minf" }) else { return nil }
        let timescale = timescaleOf(Data(file[mdhd.range]))
        let handler = handlerOf(Data(file[hdlr.range]))
        let minfKids = parseBoxes(Data(file[minf.range]), at: minf.range.lowerBound)
        guard let stbl = minfKids.first(where: { $0.type == "stbl" }) else { return nil }
        let stblKids = parseBoxes(Data(file[stbl.range]), at: stbl.range.lowerBound)
        guard let stsd = stblKids.first(where: { $0.type == "stsd" }) else { return nil }
        // Already a progressive sample table: leave the file alone.
        if let stsz = stblKids.first(where: { $0.type == "stsz" }), sampleCount(Data(file[stsz.range])) > 0,
           !top.contains(where: { $0.type == "moof" }) {
            return nil
        }
        let tkhd = kids.first(where: { $0.type == "tkhd" })
        let (width, height) = tkhd.map { dimensions(Data(file[$0.range])) } ?? (0, 0)
        let stsdBox = file[stsdStart(stsd)..<stsd.range.upperBound]
        let trackID = tkhd.flatMap { trackIDOf(Data(file[$0.range])) } ?? 1

        var samples: [Sample] = []
        var index = 0
        while index < top.count {
            let atom = top[index]
            if atom.type == "moof" {
                let moofStart = atom.start
                let next = index + 1 < top.count ? top[index + 1] : nil
                let mdat = next?.type == "mdat" ? next : top.dropFirst(index + 1).first(where: { $0.type == "mdat" })
                guard mdat != nil else { return nil }
                let moof = Data(file[atom.range])
                samples.append(contentsOf: samplesIn(moof: moof, payloadStart: atom.range.lowerBound,
                                                     moofBoxStart: moofStart, file: file, trackID: trackID))
            }
            index += 1
        }
        guard !samples.isEmpty else { return nil }
        return BuiltTrack(handler: handler, timescale: timescale == 0 ? 1000 : timescale,
                          width: width, height: height, stsd: Data(stsdBox), samples: samples)
    }

    private static func stsdStart(_ atom: Atom) -> Int { atom.start }

    private static func samplesIn(moof: Data, payloadStart: Int, moofBoxStart: Int, file: Data, trackID: UInt32) -> [Sample] {
        let atoms = parseBoxes(moof, at: payloadStart)
        var samples: [Sample] = []
        for traf in atoms where traf.type == "traf" {
            let kids = parseBoxes(Data(file[traf.range]), at: traf.range.lowerBound)
            guard let tfhd = kids.first(where: { $0.type == "tfhd" }) else { continue }
            let header = tfhdFields(Data(file[tfhd.range]))
            guard header.trackID == trackID || header.trackID == 0 else { continue }
            let baseTime = kids.first(where: { $0.type == "tfdt" }).map { tfdtTime(Data(file[$0.range])) } ?? 0
            _ = baseTime
            for trun in kids where trun.type == "trun" {
                samples.append(contentsOf: trunSamples(Data(file[trun.range]), moofStart: moofBoxStart, header: header, file: file))
            }
        }
        return samples
    }

    private struct TFHD {
        var trackID: UInt32
        var baseOffset: Int?
        var defaultIsMoof: Bool
        var defaultDuration: UInt32
        var defaultSize: UInt32
        var defaultFlags: UInt32
    }

    private static func tfhdFields(_ payload: Data) -> TFHD {
        guard payload.count >= 8 else { return TFHD(trackID: 0, baseOffset: nil, defaultIsMoof: true, defaultDuration: 0, defaultSize: 0, defaultFlags: 0) }
        let flags = u32(payload, 0) & 0x00FF_FFFF
        var cursor = 4
        let trackID = u32(payload, cursor); cursor += 4
        var base: Int?
        if flags & 0x000001 != 0, cursor + 8 <= payload.count { base = Int(u64(payload, cursor)); cursor += 8 }
        if flags & 0x000002 != 0 { cursor += 4 }
        var duration: UInt32 = 0, size: UInt32 = 0, sampleFlags: UInt32 = 0
        if flags & 0x000008 != 0, cursor + 4 <= payload.count { duration = u32(payload, cursor); cursor += 4 }
        if flags & 0x000010 != 0, cursor + 4 <= payload.count { size = u32(payload, cursor); cursor += 4 }
        if flags & 0x000020 != 0, cursor + 4 <= payload.count { sampleFlags = u32(payload, cursor) }
        return TFHD(trackID: trackID, baseOffset: base, defaultIsMoof: flags & 0x020000 != 0 || base == nil,
                    defaultDuration: duration, defaultSize: size, defaultFlags: sampleFlags)
    }

    private static func trunSamples(_ payload: Data, moofStart: Int, header: TFHD, file: Data) -> [Sample] {
        guard payload.count >= 8 else { return [] }
        let version = payload[payload.startIndex]
        let flags = u32(payload, 0) & 0x00FF_FFFF
        let count = Int(u32(payload, 4))
        var cursor = 8
        var dataOffset = 0
        if flags & 0x000001 != 0, cursor + 4 <= payload.count {
            dataOffset = Int(Int32(bitPattern: u32(payload, cursor)))
            cursor += 4
        }
        if flags & 0x000004 != 0 { cursor += 4 }
        let base = header.baseOffset ?? (header.defaultIsMoof ? moofStart : 0)
        var position = base + dataOffset
        var samples: [Sample] = []
        for _ in 0..<count {
            var duration = header.defaultDuration
            var size = header.defaultSize
            var sampleFlags = header.defaultFlags
            var composition: Int32 = 0
            if flags & 0x000100 != 0, cursor + 4 <= payload.count { duration = u32(payload, cursor); cursor += 4 }
            if flags & 0x000200 != 0, cursor + 4 <= payload.count { size = u32(payload, cursor); cursor += 4 }
            if flags & 0x000400 != 0, cursor + 4 <= payload.count { sampleFlags = u32(payload, cursor); cursor += 4 }
            if flags & 0x000800 != 0, cursor + 4 <= payload.count {
                composition = version == 1 ? Int32(bitPattern: u32(payload, cursor)) : Int32(u32(payload, cursor))
                cursor += 4
            }
            let end = position + Int(size)
            guard size > 0, position >= 0, end <= file.count else { return samples }
            samples.append(Sample(data: Data(file[position..<end]), duration: duration == 0 ? 1 : duration,
                                  composition: composition, flags: sampleFlags))
            position = end
        }
        return samples
    }

    private static func tfdtTime(_ payload: Data) -> UInt64 {
        guard payload.count >= 8 else { return 0 }
        if payload[payload.startIndex] == 1, payload.count >= 12 { return u64(payload, 4) }
        return UInt64(u32(payload, 4))
    }

    private static func timescaleOf(_ payload: Data) -> UInt32 {
        guard payload.count >= 16 else { return 1000 }
        let version = payload[payload.startIndex]
        return version == 1 ? (payload.count >= 24 ? u32(payload, 20) : 1000) : u32(payload, 12)
    }

    private static func handlerOf(_ payload: Data) -> String {
        guard payload.count >= 12 else { return "vide" }
        return ascii(payload, 8)
    }

    private static func trackIDOf(_ payload: Data) -> UInt32? {
        guard payload.count >= 16 else { return nil }
        let version = payload[payload.startIndex]
        return version == 1 ? (payload.count >= 24 ? u32(payload, 20) : nil) : u32(payload, 12)
    }

    private static func dimensions(_ payload: Data) -> (UInt32, UInt32) {
        guard payload.count >= 8 else { return (0, 0) }
        let version = payload[payload.startIndex]
        let offset = version == 1 ? payload.count - 8 : payload.count - 8
        guard offset >= 0, offset + 8 <= payload.count else { return (0, 0) }
        return (u32(payload, offset) >> 16, u32(payload, offset + 4) >> 16)
    }

    private static func sampleCount(_ payload: Data) -> UInt32 {
        guard payload.count >= 12 else { return 0 }
        return u32(payload, 8)
    }

    private static func write(tracks: [BuiltTrack]) -> Data? {
        let ftyp = box("ftyp", Data("isom".utf8) + be32(0) + Data("isommp42".utf8))
        var durationSum: UInt64 = 0
        let movieScale: UInt32 = 1000
        var mdatPayload = Data()
        var trackBoxes: [Data] = []
        for (index, track) in tracks.enumerated() {
            let duration = track.samples.reduce(UInt64(0)) { $0 + UInt64($1.duration) }
            let movieDuration = duration * UInt64(movieScale) / UInt64(max(1, track.timescale))
            durationSum += movieDuration
            var offsets: [UInt32] = []
            for sample in track.samples {
                offsets.append(UInt32(mdatPayload.count))
                mdatPayload.append(sample.data)
            }
            trackBoxes.append(trakBox(track, id: UInt32(index + 1), movieScale: movieScale,
                                      movieDuration: movieDuration, sampleStart: offsets, payload: mdatPayload))
        }
        let mvhd = mvhdBox(scale: movieScale, duration: durationSum)
        var moovPayload = mvhd
        for trak in trackBoxes { moovPayload.append(trak) }
        let moov = box("moov", moovPayload)
        let mdat = box("mdat", mdatPayload)
        // stco holds offsets within the mdat payload. The samples themselves begin after ftyp + moov + the mdat header.
        let base = UInt32(ftyp.count + moov.count + 8)
        return patch(ftyp + moov + mdat, base: base)
    }

    /// `trakBox` writes stco as offsets within the mdat payload. Add the file position of that payload.
    private static func patch(_ file: Data, base: UInt32) -> Data {
        var out = file
        var offset = 0
        while offset + 8 <= out.count {
            let size = Int(u32(out, offset))
            let type = ascii(out, offset + 4)
            guard size >= 8, offset + size <= out.count else { break }
            if type == "stco" {
                let count = Int(u32(out, offset + 12))
                for i in 0..<count {
                    let at = offset + 16 + i * 4
                    let value = u32(out, at)
                    put32(&out, at, base &+ value)
                }
            }
            if type != "mdat" && type != "ftyp" && ["moov", "trak", "mdia", "minf", "stbl"].contains(type) {
                // descend
                offset += 8
                continue
            }
            offset += size
        }
        return out
    }

    private static func trakBox(_ track: BuiltTrack, id: UInt32, movieScale: UInt32, movieDuration: UInt64,
                                sampleStart: [UInt32], payload: Data) -> Data {
        let tkhd = tkhdBox(id: id, duration: movieDuration, width: track.width, height: track.height)
        let mdhd = mdhdBox(scale: track.timescale, duration: track.samples.reduce(UInt64(0)) { $0 + UInt64($1.duration) })
        let hdlr = hdlrBox(track.handler)
        let mediaHeader: Data = track.handler == "soun" ? box("smhd", be32(0) + be16(0) + be16(0)) : box("vmhd", be32(1) + Data(count: 8))
        let dref = box("dref", be32(0) + be32(1) + box("url ", be32(1)))
        let dinf = box("dinf", dref)
        let stts = sttsBox(track.samples)
        let stsc = box("stsc", be32(0) + be32(1) + be32(1) + be32(1) + be32(1))
        let stsz = stszBox(track.samples)
        let stco = stcoBox(sampleStart)
        let ctts = cttsBox(track.samples)
        let stss = stssBox(track.samples)
        var stbl = track.stsd + stts
        if let stss { stbl.append(stss) }
        if let ctts { stbl.append(ctts) }
        stbl.append(stsc + stsz + stco)
        let minf = box("minf", mediaHeader + dinf + box("stbl", stbl))
        let mdia = box("mdia", mdhd + hdlr + minf)
        return box("trak", tkhd + mdia)
    }

    private static func mvhdBox(scale: UInt32, duration: UInt64) -> Data {
        var payload = Data([0]) + be24(0)
        payload.append(be32(0) + be32(0))
        payload.append(be32(scale) + be32(UInt32(min(duration, UInt64(UInt32.max)))))
        payload.append(be32(0x00010000) + be16(0x0100))
        payload.append(Data(count: 10))
        payload.append(be32(0x00010000) + be32(0) + be32(0))
        payload.append(be32(0) + be32(0x00010000) + be32(0))
        payload.append(be32(0) + be32(0) + be32(0x40000000))
        payload.append(Data(count: 24))
        payload.append(be32(2))
        return box("mvhd", payload)
    }

    private static func tkhdBox(id: UInt32, duration: UInt64, width: UInt32, height: UInt32) -> Data {
        var payload = Data([0]) + be24(7) // enabled, in movie, in preview
        payload.append(be32(0) + be32(0) + be32(id) + be32(0))
        payload.append(be32(UInt32(min(duration, UInt64(UInt32.max)))))
        payload.append(Data(count: 8))
        payload.append(be16(0) + be16(0) + be16(0) + be16(0))
        payload.append(be32(0x00010000) + be32(0) + be32(0))
        payload.append(be32(0) + be32(0x00010000) + be32(0))
        payload.append(be32(0) + be32(0) + be32(0x40000000))
        payload.append(be32(width << 16) + be32(height << 16))
        return box("tkhd", payload)
    }

    private static func mdhdBox(scale: UInt32, duration: UInt64) -> Data {
        var payload = Data([0]) + be24(0)
        payload.append(be32(0) + be32(0) + be32(scale) + be32(UInt32(min(duration, UInt64(UInt32.max)))))
        payload.append(be16(0x55C4) + be16(0))
        return box("mdhd", payload)
    }

    private static func hdlrBox(_ handler: String) -> Data {
        var payload = be32(0) + be32(0)
        payload.append(Data((handler.isEmpty ? "vide" : handler).utf8.prefix(4)))
        if payload.count < 8 { payload.append(Data(count: 8 - payload.count)) }
        payload.append(Data(count: 12))
        payload.append(Data([0]))
        return box("hdlr", payload)
    }

    private static func sttsBox(_ samples: [Sample]) -> Data {
        var runs: [(UInt32, UInt32)] = []
        for sample in samples {
            if let last = runs.last, last.1 == sample.duration {
                runs[runs.count - 1].0 += 1
            } else {
                runs.append((1, sample.duration))
            }
        }
        var payload = be32(0) + be32(UInt32(runs.count))
        for run in runs { payload.append(be32(run.0) + be32(run.1)) }
        return box("stts", payload)
    }

    private static func stszBox(_ samples: [Sample]) -> Data {
        var payload = be32(0) + be32(0) + be32(UInt32(samples.count))
        for sample in samples { payload.append(be32(UInt32(sample.data.count))) }
        return box("stsz", payload)
    }

    private static func stcoBox(_ offsets: [UInt32]) -> Data {
        var payload = be32(0) + be32(UInt32(offsets.count))
        for offset in offsets { payload.append(be32(offset)) }
        return box("stco", payload)
    }

    private static func cttsBox(_ samples: [Sample]) -> Data? {
        guard samples.contains(where: { $0.composition != 0 }) else { return nil }
        var payload = be32(0) + be32(UInt32(samples.count))
        for sample in samples { payload.append(be32(1) + be32(UInt32(bitPattern: sample.composition))) }
        return box("ctts", payload)
    }

    private static func stssBox(_ samples: [Sample]) -> Data? {
        var keys: [UInt32] = []
        for (index, sample) in samples.enumerated() where sample.flags & 0x00010000 == 0 || index == 0 {
            // sample_is_non_sync_sample is bit 16. Absent means a sync sample.
            if sample.flags & 0x010000 == 0 { keys.append(UInt32(index + 1)) }
        }
        guard !keys.isEmpty, keys.count < samples.count else { return nil }
        var payload = be32(0) + be32(UInt32(keys.count))
        for key in keys { payload.append(be32(key)) }
        return box("stss", payload)
    }

    // MARK: - Integers

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let b = data.dropFirst(offset).prefix(4)
        return b.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func u64(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        let b = data.dropFirst(offset).prefix(8)
        return b.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private static func ascii(_ data: Data, _ offset: Int) -> String {
        guard offset + 4 <= data.count else { return "" }
        return String(bytes: data.dropFirst(offset).prefix(4), encoding: .ascii) ?? ""
    }

    private static func be32(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 4)
    }

    private static func be16(_ value: UInt16) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 2)
    }

    private static func be24(_ value: UInt32) -> Data {
        Data([UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private static func put32(_ data: inout Data, _ offset: Int, _ value: UInt32) {
        let bytes = be32(value)
        data.replaceSubrange(offset..<(offset + 4), with: bytes)
    }

    private static func box(_ type: String, _ payload: Data) -> Data {
        be32(UInt32(8 + payload.count)) + Data(type.utf8.prefix(4)) + payload
    }
}
