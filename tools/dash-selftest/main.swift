import AVFoundation
import CommonCrypto
import Foundation

// Self-test for the stream engine's planning + assembly code on real public streams:
// plan → fetch the first segments → StreamAssembler (AES-128, TS→MP4, packed audio, mux)
// → prove the output plays by decoding real frames.
var failures = 0
TSRemuxer.debug = { print("    · " + $0) }
func check(_ ok: Bool, _ what: String) { print(ok ? "  OK  \(what)" : "  FAIL \(what)"); if !ok { failures += 1 } }

func fetch(_ seg: StreamSegment, to url: URL) async throws {
    var req = URLRequest(url: seg.url)
    if let r = seg.range { req.setValue("bytes=\(r)", forHTTPHeaderField: "Range") }
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

func download(_ tracks: [SegmentTrack], work: URL) async throws {
    for (t, track) in tracks.enumerated() {
        if let i = track.initSegment { try await fetch(i, to: StreamAssembler.segmentURL(work: work, track: t, index: -1)) }
        for (i, s) in track.segments.enumerated() { try await fetch(s, to: StreamAssembler.segmentURL(work: work, track: t, index: i)) }
        for key in track.keys {
            let (data, _) = try await URLSession.shared.data(from: key.uri)
            let url = StreamAssembler.keyURL(work: work, key: key)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }
}

/// Decodes up to `limit` samples of a track; returns how many decoded.
func decoded(_ url: URL, _ type: AVMediaType, limit: Int = 20) async throws -> Int {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: type).first else { return 0 }
    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = type == .video
        ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        : [AVFormatIDKey: kAudioFormatLinearPCM]
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(out)
    guard reader.startReading() else { print("    reader start failed: \(reader.error.map { "\($0)" } ?? "-")"); return 0 }
    var n = 0
    while n < limit, let _ = out.copyNextSampleBuffer() { n += 1 }
    if n < limit, reader.status == .failed { print("    reader failed after \(n): \(reader.error.map { "\($0)" } ?? "-")") }
    reader.cancelReading()
    return n
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
    var last: Double { lock.lock(); defer { lock.unlock() }; return values.last ?? 0 }
    var rising: Bool {
        lock.lock(); defer { lock.unlock() }
        return zip(values, values.dropFirst()).allSatisfy { $1 >= $0 - 0.0001 }
    }
}

func run(_ name: String, master: String, segments: Int, audioOnly: Bool = false) async {
    print("\n== \(name)\(audioOnly ? " (audio only)" : "")")
    do {
        let info = try await HLSInspector.inspect(url: URL(string: master)!, headers: [:])
        let videos = info.variants.filter { !$0.isAudioOnly }
        guard let variant = (audioOnly ? info.variants.last : videos.last) else { check(false, "variants"); return }
        print("  qualities: \(info.variants.map(\.label).joined(separator: ", ")) · audio tracks: \(info.audioTracks.map(\.label).joined(separator: ", "))")
        let group = info.audioRenditions.filter { $0.group == variant.audioGroup }
        let audioURL = (group.first { $0.isDefault } ?? group.first)?.uri
        var tracks: [SegmentTrack] = []
        if audioOnly, let audioURL {
            tracks.append(try await HLSPlanner.plan(mediaPlaylist: audioURL, headers: [:], role: .audio))
        } else {
            tracks.append(try await HLSPlanner.plan(mediaPlaylist: variant.url, headers: [:], role: audioURL == nil ? .muxed : .video))
            if let audioURL, !audioOnly { tracks.append(try await HLSPlanner.plan(mediaPlaylist: audioURL, headers: [:], role: .audio)) }
        }
        for i in tracks.indices { tracks[i].segments = Array(tracks[i].segments.prefix(segments)) }
        print("  tracks: " + tracks.map { "\($0.role.rawValue)/\($0.container.rawValue) keys=\($0.keys.count)" }.joined(separator: ", "))
        let expected = tracks.map(\.duration).max() ?? 0
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try await download(tracks, work: work)
        let output = work.appendingPathComponent(audioOnly ? "out.m4a" : "out.mp4")
        let seen = ProgressLog()
        try await StreamAssembler.assemble(tracks: tracks, work: work, audioOnly: audioOnly, output: output) { seen.add($0) }
        check(seen.rising && seen.last > 0.99, "merge progress rises to 100% (\(seen.count) reports)")
        if tracks.count > 1 || audioOnly {
            check(StreamAssembler.lastMuxPath == "writer", "mux copies samples, no re-encoding (path: \(StreamAssembler.lastMuxPath))")
        }
        let asset = AVURLAsset(url: output)
        if !audioOnly, tracks.count > 1,
           let v = try await asset.loadTracks(withMediaType: .video).first,
           let a = try await asset.loadTracks(withMediaType: .audio).first {
            let vs = try await v.load(.timeRange).start.seconds, as_ = try await a.load(.timeRange).start.seconds
            check(abs(vs - as_) < 0.25, String(format: "audio and video start together (%.3f / %.3f)", vs, as_))
        }
        for t in try await asset.load(.tracks) {
            let fds = try await t.load(.formatDescriptions)
            let sub = fds.first.map { String(describing: CMFormatDescriptionGetMediaSubType($0)) } ?? "-"
            print("    track \(t.mediaType.rawValue) subtype=\(sub) range=\(try await t.load(.timeRange).duration.seconds)")
        }
        let duration = try await asset.load(.duration).seconds
        print(String(format: "  output %.1fs (expected ~%.1fs), %@", duration, expected,
                     ByteCountFormatter.string(fromByteCount: Int64((try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)))
        check(abs(duration - expected) < max(2.5, expected * 0.1), "duration matches")
        if !audioOnly { check(try await decoded(output, .video) >= 10, "video frames decode") }
        check(try await decoded(output, .audio) >= 5, "audio decodes")
    } catch {
        check(false, "error: \(error)")
    }
}

// An assembly cut short after the join (the app suspended / closed): the next run must pick
// up from the joined file — the segments are already gone — instead of asking for them again.
do {
    print("\n== Resume an interrupted merge")
    let info = try await HLSInspector.inspect(url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!, headers: [:])
    let variant = info.variants.filter { !$0.isAudioOnly }.first!
    let group = info.audioRenditions.filter { $0.group == variant.audioGroup }
    var tracks = [try await HLSPlanner.plan(mediaPlaylist: variant.url, headers: [:], role: .video)]
    if let audio = (group.first { $0.isDefault } ?? group.first)?.uri {
        tracks.append(try await HLSPlanner.plan(mediaPlaylist: audio, headers: [:], role: .audio))
    }
    for i in tracks.indices { tracks[i].segments = Array(tracks[i].segments.prefix(3)) }
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try await download(tracks, work: work)
    // Track 0 was joined before the interruption: its segments are consumed.
    let joined = work.appendingPathComponent("0-joined.ts")
    FileManager.default.createFile(atPath: joined.path, contents: nil)
    let h = try FileHandle(forWritingTo: joined)
    for i in tracks[0].segments.indices {
        let url = StreamAssembler.segmentURL(work: work, track: 0, index: i)
        try h.write(contentsOf: try Data(contentsOf: url))
        try FileManager.default.removeItem(at: url)
    }
    try h.close()
    // A half-written remux from the interrupted run must not be taken as finished.
    try Data([0, 1, 2]).write(to: work.appendingPathComponent("0-remux.mp4"))
    let output = work.appendingPathComponent("out.mp4")
    try await StreamAssembler.assemble(tracks: tracks, work: work, audioOnly: false, output: output)
    let duration = try await AVURLAsset(url: output).load(.duration).seconds
    let expected = tracks.map(\.duration).max() ?? 0
    check(abs(duration - expected) < max(2.5, expected * 0.1), String(format: "resumed merge has the full length (%.1fs / %.1fs)", duration, expected))
    check(try await decoded(output, .video) >= 10, "resumed merge: video frames decode")
} catch { check(false, "resume: \(error)") }

// AES-128 round trip (the exact decrypt path used for METHOD=AES-128 segments).
do {
    print("\n== AES-128 round trip")
    let key = Data((0..<16).map { UInt8($0 * 7 & 0xFF) }), iv = Data(count: 8) + Data([0, 0, 0, 0, 0, 0, 0, 42])
    let plain = Data((0..<10_000).map { UInt8($0 & 0xFF) })
    var cipher = Data(count: plain.count + 16); var moved = 0; let cap = cipher.count
    _ = cipher.withUnsafeMutableBytes { o in plain.withUnsafeBytes { i in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), k.baseAddress, 16, v.baseAddress, i.baseAddress, plain.count, o.baseAddress, cap, &moved) } } } }
    cipher.count = moved
    check(try StreamAssembler.decrypt(cipher, key: key, iv: iv) == plain, "decrypt(encrypt(x)) == x")
} catch { check(false, "aes \(error)") }

await run("Apple bipbop · TS, muxed AAC", master: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8", segments: 3)
await run("Apple bipbop · TS → audio only", master: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8", segments: 3, audioOnly: true)
await run("Apple advanced · fMP4 + separate audio", master: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8", segments: 3)
await run("Apple advanced · TS + packed audio", master: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8", segments: 3)
await run("Apple advanced · HEVC fMP4", master: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_adv_example_hevc/master.m3u8", segments: 2)
await run("JW Player oceans · AES-128 TS", master: "https://playertest.longtailvideo.com/adaptive/oceans_aes/oceans_aes.m3u8", segments: 3)

// Isolate the remux of the advanced TS video track (before any composition / export).
do {
    print("\n== Raw TS remux · Apple advanced video only")
    let info = try await HLSInspector.inspect(url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!, headers: [:])
    let variant = info.variants.filter { !$0.isAudioOnly }.last!
    var track = try await HLSPlanner.plan(mediaPlaylist: variant.url, headers: [:], role: .video)
    track.segments = Array(track.segments.prefix(2))
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try await download([track], work: work)
    let joined = work.appendingPathComponent("v.ts")
    FileManager.default.createFile(atPath: joined.path, contents: nil)
    let h = try FileHandle(forWritingTo: joined)
    for i in track.segments.indices { try h.write(contentsOf: try Data(contentsOf: StreamAssembler.segmentURL(work: work, track: 0, index: i))) }
    try h.close()
    do {
        let b = [UInt8](try Data(contentsOf: joined))
        print("    file size \(b.count) (\(b.count % 188) bytes past whole packets); first bytes \(b.prefix(4).map { String(format: "%02x", $0) }.joined())")
        var starts = 0; var o = 0; var lines: [String] = []
        while o + 188 <= b.count, lines.count < 40 {
            if b[o] != 0x47 { lines.append("desync@\(o)"); o += 1; continue }
            let pid = (Int(b[o+1] & 0x1F) << 8) | Int(b[o+2]); let us = b[o+1] & 0x40 != 0; let ad = (b[o+3] >> 4) & 3; let cc = b[o+3] & 0xF
            if pid == 257 {
                if us { starts += 1 }
                if starts > 3 { break }
                let adl = ad & 2 != 0 ? Int(b[o+4]) : -1
                let pay = ad & 1 != 0 ? 188 - 4 - (ad & 2 != 0 ? 1 + adl : 0) : 0
                lines.append("\(us ? "S" : "-")ad\(ad)l\(adl)p\(pay)c\(cc)")
            }
            o += 188
        }
        print("    pid257: " + lines.joined(separator: " "))
    }
    let out = work.appendingPathComponent("v.mp4")
    try TSRemuxer.remux(ts: joined, to: out)
    let asset = AVURLAsset(url: out)
    if let t = try await asset.loadTracks(withMediaType: .video).first, let fd = try await t.load(.formatDescriptions).first {
        let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
        let atoms = ext["SampleDescriptionExtensionAtoms"] as? [String: Any] ?? [:]
        print("    avcC bytes: \((atoms["avcC"] as? Data).map { $0.prefix(16).map { String(format: "%02x", $0) }.joined() } ?? "-")")
        let r = try AVAssetReader(asset: asset); let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil); r.add(o); r.startReading()
        var n = 0; while n < 3, let sb = o.copyNextSampleBuffer() {
            n += 1
            var len = 0; var ptr: UnsafeMutablePointer<CChar>?
            if let bb = CMSampleBufferGetDataBuffer(sb) { CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) }
            let head = ptr.map { p in (0..<min(12, len)).map { String(format: "%02x", UInt8(bitPattern: p[$0])) }.joined() } ?? "-"
            print("    sample \(n): size=\(len) head=\(head)")
        }
    }
    check(try await decoded(out, .video) >= 10, "raw remuxed video decodes")
    func sh(_ cmd: String) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-lc", cmd]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try? p.run(); p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
    print("    ffmpeg decode of ours: " + sh("ffmpeg -v error -i '\(out.path)' -f null - 2>&1 | head -5"))
    print("    ffprobe ours: " + sh("ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,profile,has_b_frames,nb_frames:stream_tags= -of compact '\(out.path)'"))
    print("    ours packets: " + sh("ffprobe -v error -select_streams v:0 -show_entries packet=pts,dts,size,flags -of csv '\(out.path)' | head -6 | tr '\\n' ' '"))
    let ref = work.appendingPathComponent("ref.mp4")
    _ = sh("ffmpeg -v error -y -i '\(joined.path)' -c copy -an '\(ref.path)'")
    print("    ref packets: " + sh("ffprobe -v error -select_streams v:0 -show_entries packet=pts,dts,size,flags -of csv '\(ref.path)' | head -6 | tr '\\n' ' '"))
    print("    ref avcC: " + sh("xxd -p '\(ref.path)' | tr -d '\\n' | grep -o '61766343.\\{60\\}' | head -1"))
    print("    our avcC: " + sh("xxd -p '\(out.path)' | tr -d '\\n' | grep -o '61766343.\\{60\\}' | head -1"))
    print("    ref NALs: " + sh("ffmpeg -v error -i '\(ref.path)' -frames:v 3 -c copy -bsf:v trace_headers -f null - 2>&1 | grep -E 'Packet:|NAL unit' | head -14 | tr -s ' ' | tr '\\n' '|'"))
    print("    our NALs: " + sh("ffmpeg -v error -i '\(out.path)' -frames:v 3 -c copy -bsf:v trace_headers -f null - 2>&1 | grep -E 'Packet:|NAL unit' | head -14 | tr -s ' ' | tr '\\n' '|'"))
    print("    ts PES sizes: " + sh("ffprobe -v error -select_streams v:0 -show_entries packet=size,pts -of csv '\(joined.path)' | head -4 | tr '\\n' ' '"))
    func nalList(_ file: URL) -> String {
        guard let d = try? Data(contentsOf: file) else { return "-" }
        let b = [UInt8](d); var out: [String] = []; var i = 0; var start = -1
        while i + 2 < b.count {
            if b[i] == 0, b[i+1] == 0, b[i+2] == 1 {
                if start >= 0 { var e = i; if b[e-1] == 0 { e -= 1 }; out.append("\(b[start] & 0x1F):\(e-start)") }
                i += 3; start = i
            } else { i += 1 }
        }
        if start >= 0 { out.append("\(b[start] & 0x1F):\(b.count-start)") }
        return out.prefix(24).joined(separator: " ")
    }
    let refH = work.appendingPathComponent("ref.h264"), ourH = work.appendingPathComponent("our.h264"), tsH = work.appendingPathComponent("ts.h264")
    _ = sh("ffmpeg -v error -y -i '\(ref.path)' -frames:v 4 -c:v copy -f h264 '\(refH.path)'")
    _ = sh("ffmpeg -v error -y -i '\(out.path)' -frames:v 4 -c:v copy -f h264 '\(ourH.path)'")
    _ = sh("ffmpeg -v error -y -i '\(joined.path)' -frames:v 4 -c:v copy -f h264 '\(tsH.path)'")
    print("    ts  NALs: " + nalList(tsH))
    print("    ref NALs: " + nalList(refH))
    print("    our NALs: " + nalList(ourH))
    let refDecoded = (try? await decoded(ref, .video)) ?? -1
    print("    AVFoundation decodes ffmpeg's remux: \(refDecoded) frames")
} catch { check(false, "raw remux \(error)") }

// DASH through the same assembler.
print("\n== DASH (Shaka Angel One) through StreamAssembler")
do {
    let url = URL(string: "https://storage.googleapis.com/shaka-demo-assets/angel-one/dash.mpd")!
    let info = try await DASHManifest.inspect(url: url, headers: [:])
    let v = try await DASHManifest.plan(url: url, headers: [:], representationID: info.variants.last!.id)
    let a = try await DASHManifest.plan(url: url, headers: [:], representationID: info.audioTracks.first!.id)
    let tracks = [v.segmentTrack(role: .video, source: url, duration: info.duration),
                  a.segmentTrack(role: .audio, source: url, duration: info.duration)]
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try await download(tracks, work: work)
    let output = work.appendingPathComponent("out.mp4")
    try await StreamAssembler.assemble(tracks: tracks, work: work, audioOnly: false, output: output)
    check(try await decoded(output, .video) >= 10, "video frames decode")
    check(try await decoded(output, .audio) >= 5, "audio decodes")
} catch { check(false, "dash \(error)") }

print("\nfailures: \(failures)")
exit(failures == 0 ? 0 : 1)
