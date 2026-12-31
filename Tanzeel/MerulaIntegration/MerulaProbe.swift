#if DEBUG
import Merula
import SwiftUI

/// Debug builds only: `-MerulaProbe pro|free` plays real files in the running app and writes `merula.log`.
@MainActor
enum MerulaProbe {
    nonisolated static var mode: String? { UserDefaults.standard.string(forKey: "MerulaProbe") }
    nonisolated static var isRunning: Bool { mode != nil }

    private static var lines: [String] = []
    private static func write(_ line: String) {
        lines.append(line)
        try? lines.joined(separator: "\n").appending("\n").write(to: DownloadPaths.support.appendingPathComponent("merula.log"), atomically: true, encoding: .utf8)
    }
    private static func check(_ what: String, _ ok: Bool, _ detail: String = "") { write((ok ? "OK " : "FAILED ") + what + (detail.isEmpty ? "" : " | " + detail)) }
    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private static func until(_ seconds: Double, _ ready: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ready() { return true }; await pause(0.2) }
        return ready()
    }
    private static var host: MerulaHost { .shared }
    private static var merula: Merula { .shared }
    private static func file(_ name: String) -> URL { DownloadPaths.documents.appendingPathComponent(name) }
    private static var now: String {
        let r = merula.report
        return "[\(host.isOpen ? "open" : "closed") \(host.stage)] \(r.phase) \(r.engine) at \(String(format: "%.1f", r.time)) of \(String(format: "%.0f", r.duration)), \(r.subtitles) subtitles, \(r.audio) sound tracks \(r.failure)"
    }

    static func runIfAsked() async {
        guard let mode else { return }
        write("STARTED \(mode), Merula \(Merula.version)")
        await pause(2)
        merula.resetTrial()
        if mode == "pro" { await pro() } else { await free() }
        write("FINISHED")
    }

    /// Opens it like a tap in My Files, and waits until the clock runs.
    private static func plays(_ name: String, among: [URL] = [], seconds: Double = 2) async -> Bool {
        guard host.take(file(name), among: among) else { write("  not taken: \(name)"); return false }
        let first = file(name).deletingPathExtension().lastPathComponent.prefix(4).lowercased()
        let runs = await until(60) { merula.nowPlaying?.title.lowercased().hasPrefix(first) == true && merula.report.phase == "playing" && merula.report.time > 0.5 }
        let from = merula.report.time
        await pause(seconds)
        // A busy test machine may need longer, but the clock has to move.
        return await until(20) { merula.report.time > from + seconds * 0.4 } && runs
    }

    private static func leave() async {
        let version = host.version
        host.close()
        _ = await until(20) { host.version != version }
        await pause(0.5)
    }

    private static func pro() async {
        let film = "Night Train 2024.mkv"
        check("mkv plays", await plays(film), now)
        check("mkv: its own subtitles are found", await until(15) { merula.report.subtitles >= 2 }, now)
        check("no countdown with Pro", merula.trialLeft == nil)
        merula.seek(to: 90)
        check("jumps", await until(20) { merula.report.phase == "playing" && merula.report.time > 91 }, now)
        let stopped = merula.report.time
        await leave()
        check("closing ends the film", merula.nowPlaying == nil)
        check("the card offers to go on", merula.unfinished().first?.url?.lastPathComponent == film, "\(merula.unfinished().first.map { "\($0.title) \($0.progress) \($0.remaining)" } ?? "nothing")")
        check("opens again", await plays(film), now)
        check("goes on where it stopped", merula.report.time > stopped - 15, "\(Int(stopped)) → \(now)")
        // The next one is tapped while the last one is still closing.
        host.close()
        check("webm plays, tapped while the film was closing", await plays("wide.webm"), now)
        await leave()
        check("avi plays", await plays("old.avi"), now)
        await leave()
        check("mp4 plays", await plays("clip.mp4"), now)
        check("mp4: the subtitle file next to it is found", await until(15) { merula.report.subtitles >= 1 }, now)
        await leave()

        let album = ["1 one.mp3", "2 two.flac", "3 three.ogg"].map { file("album/" + $0) }
        check("mp3 plays", await plays("album/1 one.mp3", among: album), now)
        await leave()
        let before = merula.report.time
        await pause(3)
        check("music goes on after closing", merula.nowPlaying?.isPlaying == true && merula.report.time > before + 1, now)
        merula.togglePlayPause()
        check("the bar pauses it", await until(5) { merula.nowPlaying?.isPlaying == false })
        host.showNowPlaying()
        check("the bar brings it back", await until(5) { host.isOpen })
        merula.togglePlayPause()
        merula.seek(to: 27)
        check("the next song follows", await until(25) { merula.nowPlaying?.title.contains("two") == true && merula.report.time > 0.5 }, "\(merula.nowPlaying?.title ?? "-") \(now)")
        await leave()
        merula.stop()
        check("stopped", merula.nowPlaying == nil)
        check("ogg plays", await plays("album/3 three.ogg"), now)
        await leave()
        merula.stop()

        check("a broken file is refused or explained", await broken())
        UserDefaults.standard.set(false, forKey: MerulaHost.opensMediaKey)
        check("switch off: Apple's preview", !host.take(file("clip.mp4")))
        UserDefaults.standard.set(true, forKey: MerulaHost.opensMediaKey)
        let hidden = DownloadPaths.privateFolder.appendingPathComponent("x.mkv")
        check("the private folder stays out", !MerulaHost.offers(hidden) && !host.take(hidden))

        host.openLibrary()
        check("first time: the page about Merula", host.isOpen && host.stage == .tour)
        await pause(1)
        host.tourFinished()
        check("the library opens", await until(5) { host.stage == .player && merula.isLibraryShown })
        check("everything in My Files is in it, no disc image", await until(30) { merula.libraryCount == 8 }, "\(merula.libraryCount)")
        await pause(3)
        await leave()
        await arriving()
    }

    private static func broken() async -> Bool {
        _ = host.take(file("broken.mkv"))
        let said = await until(40) { merula.report.phase == "failed" || DownloadManager.shared.notice?.isError == true }
        write("  \(now) notice=\(DownloadManager.shared.notice?.title ?? "-")")
        await leave()
        return said
    }

    /// An MKV that is watched while the rest of it arrives.
    private static func arriving() async {
        let manager = DownloadManager.shared
        manager.add(urls: [URL(string: "http://127.0.0.1:8099/capped/film.mkv")!], customName: "film.mkv")
        AppRouter.shared.tab = .downloads
        guard await until(60, { manager.items.first.map { PlaybackCenter.shared.canPlay($0) } == true }), let item = manager.items.first else { return check("arriving: offered", false) }
        PlaybackCenter.shared.open(item)
        let runs = await until(90) { merula.report.phase == "playing" && merula.report.time > 1 }
        let part = manager.items.first?.fraction ?? 0
        check("arriving: plays before it is complete", runs && part < 0.9, "\(Int(part * 100)) % here, \(now)")
        await pause(6)
        let at = merula.report.time
        check("arriving: goes on", at > 3, now)
        merula.seek(to: 60)
        check("arriving: jumps ahead of what is here", await until(60) { merula.report.phase == "playing" && merula.report.time > 61 }, "\(Int((manager.items.first?.fraction ?? 0) * 100)) %, \(now)")
        await leave()
        check("arriving: the entry left the library", merula.libraryCount == 8, "\(merula.libraryCount)")
        let done = await until(240) { manager.items.first?.state == .completed }
        check("arriving: the file completes", done, "\(manager.items.first?.state.rawValue ?? "-")")
        if done, let url = manager.items.first?.localURL {
            await pause(2)
            _ = host.take(url)
            check("the complete file goes on at the same place", await until(40) { merula.report.phase == "playing" && merula.report.time > 50 }, now)
            await leave()
        }
    }

    private static func free() async {
        check("mp4 stays with Apple's preview", !host.take(file("clip.mp4")))
        check("an mkv, which the preview can't play, may be tried", await plays("Night Train 2024.mkv"), now)
        check("the countdown shows", (merula.trialLeft ?? 0) > 100, "\(merula.trialLeft ?? -1)")
        merula.spendTrial(of: 4)
        check("the offer comes after the free minutes", await until(20) { host.stage == .paywall }, now)
        await pause(1)
        check("the film waits", merula.report.phase == "paused", now)
        var version = host.version
        host.paywallClosed()
        check("not now: back in Tanzeel", await until(20) { !host.isOpen && host.version != version } && merula.nowPlaying == nil)
        version = host.version
        _ = host.take(file("Night Train 2024.mkv"))
        check("the same film: the offer at once", await until(20) { host.isOpen && host.stage == .paywall }, now)
        host.paywallClosed()
        _ = await until(20) { host.version != version }
        check("another file has minutes of its own", await plays("old.avi"), now)
        await leave()
        host.open(file("clip.mp4"))
        check("an mp4 too, from the long-press menu", await until(40) { merula.nowPlaying?.title.lowercased().contains("clip") == true && merula.report.phase == "playing" && merula.report.time > 0.5 }, now)
        await leave()
    }
}
#endif
