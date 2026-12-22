import AVFoundation
import Foundation
// Plays media whose second half is still "arriving" and reports what AVPlayer really does.
func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
for (name, path) in [("HLS segments", "hls/media.m3u8"), ("MP4 index at start", "fast/fast.mp4"),
                     ("MP4 index at end, tail fetched first", "tail/slow.mp4"), ("MP4 index at end, no tail", "notail/slow.mp4")] {
    let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:8077/\(path)")!)
    let out = AVPlayerItemVideoOutput(pixelBufferAttributes: nil); item.add(out)
    let player = AVPlayer(playerItem: item); player.isMuted = true
    let t0 = Date(); player.play()
    var started: Double?; var frames = 0; var frozen = 0.0; var last = -1.0
    while Date().timeIntervalSince(t0) < 25 {
        spin(0.25)
        let t = player.currentTime()
        if t.seconds > 0.2, started == nil { started = Date().timeIntervalSince(t0) }
        if out.hasNewPixelBuffer(forItemTime: t), out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) != nil { frames += 1 }
        if started != nil, t.seconds == last { frozen += 0.25 }
        last = t.seconds
    }
    let atPlay = player.currentTime().seconds
    // Jump into a part that hasn't arrived yet: must wait, then continue by itself.
    let s0 = Date(); var resumed: Double?
    player.seek(to: CMTime(seconds: 88, preferredTimescale: 600)); player.play()
    while Date().timeIntervalSince(s0) < 45 { spin(0.25); if player.currentTime().seconds > 88.5 { resumed = Date().timeIntervalSince(s0); break } }
    print("PLAY \(name): status=\(item.status.rawValue) started=\(started.map { String(format: "%.1fs", $0) } ?? "never") at25s=\(String(format: "%.1f", atPlay)) frames=\(frames) frozen=\(frozen)s duration=\(item.duration.seconds) seekAhead=\(resumed.map { String(format: "continued after %.1fs", $0) } ?? "never") error=\(item.error?.localizedDescription ?? "-")")
    player.pause()
}
