#if DEBUG
import Foundation

/// Debug builds only: `-ReliabilityURL <link>` starts that link by itself and writes one line a
/// second to `reliability.log`, so CI can check the engines against a misbehaving local server.
@MainActor
enum ReliabilityProbe {
    /// The CI simulator has no working background-transfer service: `-ReliabilityForeground YES`
    /// runs the same engines on ordinary sessions.
    nonisolated static func configuration(_ identifier: String) -> URLSessionConfiguration {
        UserDefaults.standard.bool(forKey: "ReliabilityForeground") ? .default : .background(withIdentifier: identifier)
    }

    /// Notes after nearly every part when a test interrupts the join.
    nonisolated static var joinCommitEvery: Int64 {
        let defaults = UserDefaults.standard
        return defaults.double(forKey: "ReliabilitySlowMerge") > 0 || defaults.integer(forKey: "ReliabilityDiskFull") > 0
            ? 4 << 20 : PartJoiner.commitEvery
    }

    private nonisolated(unsafe) static var diskHasRoom = false
    /// Called while the parts are joined: makes it slow enough to close the app in the middle, or
    /// pretends the phone ran out of space at the given part.
    nonisolated static func whileJoining(part: Int) throws {
        let slow = UserDefaults.standard.double(forKey: "ReliabilitySlowMerge")
        if slow > 0 { Thread.sleep(forTimeInterval: slow) }
        let full = UserDefaults.standard.integer(forKey: "ReliabilityDiskFull")
        if full > 0, part >= full, !diskHasRoom { throw POSIXError(.ENOSPC) }
    }

    static func runIfAsked() async {
        // iOS can bring the app back by itself, without the launch arguments: `ReliabilityWatch`
        // is remembered from the first run and means "just watch what it does".
        let defaults = UserDefaults.standard
        let asked = defaults.string(forKey: "ReliabilityURL").flatMap(URL.init(string:))
        guard asked != nil || defaults.bool(forKey: "ReliabilityWatch") else { return }
        let continuing = asked == nil || defaults.bool(forKey: "ReliabilityContinue")
        let url = asked ?? URL(string: "about:blank")!
        defaults.set(true, forKey: "ReliabilityWatch")
        let log = DownloadPaths.support.appendingPathComponent("reliability.log")
        let playing = UserDefaults.standard.bool(forKey: "ReliabilityPlay")
        if !continuing {
            try? FileManager.default.removeItem(at: log)
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let started = Date()
        func write(_ line: String) {
            guard let handle = try? FileHandle(forWritingTo: log) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((String(format: "%.0f ", Date().timeIntervalSince(started)) + line + "\n").utf8))
        }
        let manager = DownloadManager.shared
        if continuing { write("RELAUNCHED") } else {
            for item in manager.items { manager.remove(item.id, deleteFile: true) }
        }
        if continuing {
        } else if url.pathExtension == "m3u8" {
            do {
                let info = try await StreamInspector.inspect(url: url, headers: [:])
                guard let best = info.variants.first else { write("state=failed no variants"); return }
                manager.addStream(StreamChoice(kind: .hls, streamURL: url, headers: [:], variant: best,
                                               audioOnly: false, title: "reliability", estimatedBytes: 6_500_000))
            } catch { write("state=failed inspect \(error)"); return }
        } else {
            _ = manager.add(urls: [url], customName: "reliability." + url.pathExtension)
            if defaults.bool(forKey: "ReliabilityTwo") {
                _ = manager.add(urls: [URL(string: url.absoluteString + "?2")!], customName: "second." + url.pathExtension)
            }
        }
        var refresh = continuing ? nil : defaults.string(forKey: "ReliabilityRefresh").flatMap(URL.init(string:))
        var full = 0
        while !Task.isCancelled {
            if let item = manager.items.first {
                if playing, item.state != .completed {
                    let center = PlaybackCenter.shared
                    if center.playing == nil, full == 0, center.canPlay(item) { center.open(item); write("OPENED") }
                    if center.playing != nil {
                        let live = LivePlayer.current
                        write("PLAY phase=\(live.map { "\($0.phase)" } ?? "-") at=\(String(format: "%.1f", live?.player.currentTime().seconds ?? -1)) rate=\(live?.player.rate ?? 0) error=\(live?.player.currentItem?.error?.localizedDescription ?? "-")")
                        // Everything arrived while watching: keep watching a little, then close.
                        if center.secondsReady(item.id, from: 0, duration: 96) == .infinity { full += 1 }
                        if full > 6 { center.close(); write("CLOSED") }
                    }
                }
                if let fresh = refresh, item.fraction > 0.4 {
                    refresh = nil
                    manager.pause(item.id)
                    try? await Task.sleep(for: .seconds(2))
                    var outcome = await manager.refreshLink(item.id, with: fresh)
                    // A test machine this busy can miss a time limit: that's an honest "try again".
                    for _ in 0..<8 {
                        guard case .failed(let why) = outcome else { break }
                        write("REFRESH again: \(why)")
                        try? await Task.sleep(for: .seconds(5))
                        outcome = await manager.refreshLink(item.id, with: fresh)
                    }
                    write("REFRESH outcome=\(String(describing: outcome).prefix { $0 != "(" })")
                    if case .refreshed = outcome {} else { manager.resume(item.id) }
                    continue
                }
                if item.state == .failed, defaults.integer(forKey: "ReliabilityDiskFull") > 0 {
                    if diskHasRoom { write("GAVE UP"); return }
                    write("FULL error=\(item.errorMessage ?? "-")")
                    _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8099/mark")!)
                    diskHasRoom = true
                    manager.resume(item.id)
                }
                write("extras=\(manager.extraConnections)")
                if manager.items.count > 1, manager.items.allSatisfy({ $0.state == .completed }) { write("ALL DONE") }
                write("state=\(item.state) percent=\(String(format: "%.1f", item.fraction * 100)) bytes=\(item.bytesWritten) speed=\(Int(manager.speeds[item.id] ?? 0)) lane=\(item.connectionLimit ?? 0) expired=\(item.linkExpired == true) note=\(item.note ?? "-") error=\(item.errorMessage ?? "-") file=\(item.localURL?.path ?? "-")")
                if item.state == .completed, manager.items.allSatisfy({ $0.state == .completed }) { defaults.set(false, forKey: "ReliabilityWatch"); return }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
#endif
