import AVFoundation
import Foundation

// Self-test for DASHManifest: inspect public manifests, build plans, fetch a short track
// end to end, join the fMP4 segments and mux them with AVFoundation (as the app does).
let cases: [(String, String)] = [
    ("Akamai BBB · SegmentTemplate $Number$", "https://dash.akamaized.net/akamai/bbb_30fps/bbb_30fps.mpd"),
    ("Shaka Angel One · multi-language audio", "https://storage.googleapis.com/shaka-demo-assets/angel-one/dash.mpd"),
    ("Shaka Angel One Widevine · must be protected", "https://storage.googleapis.com/shaka-demo-assets/angel-one-widevine/dash.mpd"),
    ("DASH-IF Envivio · SegmentTemplate", "https://dash.akamaized.net/envivio/EnvivioDash3/manifest.mpd"),
    ("Shaka Sintel · SegmentTimeline", "https://storage.googleapis.com/shaka-demo-assets/sintel/dash.mpd"),
]
var failures = 0

func fetch(_ seg: DASHSegment, to url: URL) async throws {
    var req = URLRequest(url: seg.url)
    if let r = seg.range { req.setValue("bytes=\(r)", forHTTPHeaderField: "Range") }
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
    try data.write(to: url)
}

func join(_ plan: DASHTrackPlan, limit: Int, into file: URL) async throws {
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let h = try FileHandle(forWritingTo: file); defer { try? h.close() }
    var parts = [DASHSegment]()
    if let i = plan.initialization { parts.append(i) }
    parts += plan.segments.prefix(limit)
    for (n, p) in parts.enumerated() {
        let tmp = file.deletingLastPathComponent().appendingPathComponent("part\(n)")
        try await fetch(p, to: tmp)
        try h.write(contentsOf: try Data(contentsOf: tmp))
    }
}

func mux(video: URL?, audio: URL?, out: URL) async throws -> (Double, Int) {
    let comp = AVMutableComposition()
    var sources: [AVURLAsset] = []
    for (url, type) in [(video, AVMediaType.video), (audio, .audio)] {
        guard let url else { continue }
        let asset = AVURLAsset(url: url); sources.append(asset)
        guard let t = try await asset.loadTracks(withMediaType: type).first else { continue }
        let r = try await t.load(.timeRange)
        try comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(r, of: t, at: .zero)
    }
    try? FileManager.default.removeItem(at: out)
    let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough)!
    try await ex.export(to: out, as: .mp4)
    withExtendedLifetime(sources) {}
    let a = AVURLAsset(url: out)
    return (try await a.load(.duration).seconds, try await a.load(.tracks).count)
}

for (name, link) in cases {
    print("\n== \(name)")
    do {
        let info = try await DASHManifest.inspect(url: URL(string: link)!, headers: [:])
        print("protected=\(info.isProtected) live=\(info.isLive) duration=\(info.duration.map { String(format: "%.0fs", $0) } ?? "?")")
        print("qualities:", info.variants.map { "\($0.label)[\($0.codecName ?? "?")]" }.joined(separator: ", "))
        print("audio tracks:", info.audioTracks.map { "\($0.label)(\($0.id))" }.joined(separator: ", "))
        if name.contains("must be protected") {
            if !info.isProtected { print("FAIL: DRM not detected"); failures += 1 } else { print("OK: DRM detected") }
            continue
        }
        guard !info.isProtected else { print("FAIL: unexpected protected"); failures += 1; continue }
        let video = info.variants.filter { !$0.isAudioOnly }.last   // lightest video for speed
        let audio = info.audioTracks.first
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var vFile: URL?, aFile: URL?
        if let video {
            let plan = try await DASHManifest.plan(url: URL(string: link)!, headers: [:], representationID: video.id)
            print("video plan \(video.label): init=\(plan.initialization != nil) segments=\(plan.segments.count) first=\(plan.segments.first?.url.lastPathComponent ?? "-")")
            vFile = dir.appendingPathComponent("v.mp4"); try await join(plan, limit: 4, into: vFile!)
        }
        if let audio {
            let plan = try await DASHManifest.plan(url: URL(string: link)!, headers: [:], representationID: audio.id)
            print("audio plan: init=\(plan.initialization != nil) segments=\(plan.segments.count)")
            aFile = dir.appendingPathComponent("a.mp4"); try await join(plan, limit: 4, into: aFile!)
        }
        let (dur, tracks) = try await mux(video: vFile, audio: aFile, out: dir.appendingPathComponent("out.mp4"))
        print(String(format: "OK: muxed %.1fs, %d tracks", dur, tracks))
        if dur <= 0 || tracks == 0 { failures += 1; print("FAIL: empty output") }
    } catch {
        print("FAIL:", error); failures += 1
    }
}
print("\nfailures: \(failures)")
exit(failures == 0 ? 0 : 1)
