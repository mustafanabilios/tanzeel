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

        var errorDescription: String? {
            switch self {
            case .missingSegment: return tr("جزء من الفيديو مفقود — سيُعاد نقله", "A segment is missing — it will be transferred again")
            case .missingKey: return tr("مفتاح الفيديو مفقود — حدّث الرابط", "The video key is missing — refresh the link")
            case .decrypt: return tr("تعذّر فك ترميز أجزاء الفيديو", "Couldn't decode the video segments")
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

    /// Runs off the main thread. Segment files are deleted as they are consumed.
    static func assemble(tracks: [SegmentTrack], work: URL, audioOnly: Bool, output: URL) async throws {
        // Check everything is here before consuming (deleting) any segment.
        let fm = FileManager.default
        for (t, track) in tracks.enumerated() {
            if track.initSegment != nil, !fm.fileExists(atPath: segmentURL(work: work, track: t, index: -1).path) {
                throw AssemblyError.missingSegment(track: t, index: -1)
            }
            for i in track.segments.indices where !fm.fileExists(atPath: segmentURL(work: work, track: t, index: i).path) {
                throw AssemblyError.missingSegment(track: t, index: i)
            }
        }
        var produced: [(role: SegmentTrack.Role, url: URL)] = []
        for (t, track) in tracks.enumerated() {
            let joined = try join(track: track, index: t, work: work)
            let container = track.container == .unknown ? sniff(joined) : track.container
            // AVFoundation identifies files by extension.
            let ext = container == .ts ? "ts" : (container == .packedAudio ? "aac" : "mp4")
            let file = joined.appendingPathExtension(ext)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: joined, to: file)
            switch container {
            case .ts:
                let mp4 = work.appendingPathComponent("\(t)-remux.mp4")
                let keepVideo = !audioOnly && track.role != .audio
                try TSRemuxer.remux(ts: file, to: mp4, includeVideo: keepVideo)
                try? FileManager.default.removeItem(at: file)
                produced.append((track.role, mp4))
            case .packedAudio:
                let m4a = work.appendingPathComponent("\(t)-remux.m4a")
                try TSRemuxer.remux(adts: file, to: m4a)
                try? FileManager.default.removeItem(at: file)
                produced.append((.audio, m4a))
            case .fmp4, .unknown:
                produced.append((track.role, file))
            }
        }
        try await mux(produced, audioOnly: audioOnly, to: output)
        for item in produced { try? FileManager.default.removeItem(at: item.url) }
    }

    /// Decrypts (when needed) and concatenates init + segments of one track.
    private static func join(track: SegmentTrack, index t: Int, work: URL) throws -> URL {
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
    private static func sniff(_ url: URL) -> SegmentContainer {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 400) else { return .fmp4 }
        try? handle.close()
        let b = [UInt8](head)
        if b.count > 188, b[0] == 0x47, b[188] == 0x47 { return .ts }
        if b.count > 3, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 { return .packedAudio }
        if b.count > 2, b[0] == 0xFF, b[1] & 0xF0 == 0xF0 { return .packedAudio }
        return .fmp4
    }

    // MARK: Mux

    /// Joins separate video and audio files into one MP4 (or exports audio to M4A). Passthrough.
    static func mux(_ files: [(role: SegmentTrack.Role, url: URL)], audioOnly: Bool, to output: URL) async throws {
        // A single muxed file that is already MP4: just move it.
        if !audioOnly, files.count == 1, files[0].role == .muxed || files[0].role == .video,
           files[0].url.pathExtension == "mp4" {
            try? FileManager.default.removeItem(at: output)
            try FileManager.default.moveItem(at: files[0].url, to: output)
            return
        }

        let composition = AVMutableComposition()
        var sources: [AVURLAsset] = [] // the composition only references their tracks
        var hasVideo = false
        var hasAudio = false

        func insert(_ type: AVMediaType, from url: URL) async throws -> Bool {
            let asset = AVURLAsset(url: url)
            sources.append(asset)
            guard let track = try await asset.loadTracks(withMediaType: type).first else { return false }
            let range = try await track.load(.timeRange)
            guard let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
            try target.insertTimeRange(range, of: track, at: .zero)
            if type == .video { target.preferredTransform = try await track.load(.preferredTransform) }
            return true
        }

        if !audioOnly {
            for file in files where file.role != .audio && !hasVideo {
                hasVideo = try await insert(.video, from: file.url)
            }
            guard hasVideo else { throw TSRemuxError.noMedia }
        }
        // Prefer a separate audio track; fall back to the audio inside the video file.
        for file in files where file.role == .audio && !hasAudio {
            hasAudio = try await insert(.audio, from: file.url)
        }
        for file in files where file.role != .audio && !hasAudio {
            hasAudio = try await insert(.audio, from: file.url)
        }
        if audioOnly && !hasAudio { throw TSRemuxError.noMedia }

        let fileType: AVFileType = audioOnly ? .m4a : .mp4
        let presets = audioOnly ? [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A]
                                : [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        let temporary = output.deletingLastPathComponent()
            .appendingPathComponent(output.deletingPathExtension().lastPathComponent + (audioOnly ? ".export.m4a" : ".export.mp4"))
        var lastError: Error = TSRemuxError.noMedia
        for preset in presets {
            try? FileManager.default.removeItem(at: temporary)
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            exporter.shouldOptimizeForNetworkUse = true
            do {
                try await exporter.export(to: temporary, as: fileType)
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: temporary, to: output)
                withExtendedLifetime(sources) {}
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
