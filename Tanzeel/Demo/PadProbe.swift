#if DEBUG
import SwiftUI
import UIKit

/// Debug builds only: `-PadProbe YES` tries the iPad layout, drag and drop, moving several files and sending
/// several with Barq in the running app, and writes `pad.log`.
@MainActor
enum PadProbe {
    nonisolated static var isRunning: Bool { UserDefaults.standard.bool(forKey: "PadProbe") }
    /// Where each tab really is on the screen.
    static var frames: [String: CGRect] = [:]

    private static var lines: [String] = []
    private static func write(_ line: String) {
        lines.append(line)
        try? lines.joined(separator: "\n").appending("\n")
            .write(to: DownloadPaths.support.appendingPathComponent("pad.log"), atomically: true, encoding: .utf8)
    }
    private static func check(_ what: String, _ ok: Bool, _ detail: String = "") {
        write((ok ? "OK " : "FAILED ") + what + (detail.isEmpty ? "" : " | " + detail))
    }
    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private static func until(_ seconds: Double, _ ready: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ready() { return true }; await pause(0.2) }
        return ready()
    }
    private static var window: CGSize {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.bounds.size ?? .zero
    }

    static func runIfAsked() async {
        if UserDefaults.standard.bool(forKey: "WindowSize") {
            await pause(2)
            try? "\(Int(window.width))x\(Int(window.height))".write(to: FileManager.default.temporaryDirectory.appendingPathComponent("window.txt"),
                                                                atomically: true, encoding: .utf8)
        }
        if UserDefaults.standard.bool(forKey: "PadScene") {
            // One of the demo scenes: what is on the screen, and where.
            // A slow machine draws late: wait for what this scene is about.
            let wide = window.width - (window.height > window.width ? 28 : 128) >= 900
            let expected: [String] = switch DemoDirector.scene {
            case "pad-two": wide ? ["browser", "downloads"] : ["browser"]
            case "pad-three": ["browser"]
            case "pad-transfers": wide ? ["detail"] : ["downloads"]
            case "pad-files": wide ? ["tile-first", "preview"] : ["tile-first"]
            case "player": ["player"]
            case "barq": ["barq-home"]
            default: []
            }
            let came = Date()
            let all = await until(60) { expected.allSatisfy { frames[$0] != nil } }
            await pause(3)
            write(all ? "all there after \(Int(Date().timeIntervalSince(came)) - 3) s" : "FAILED missing: \(expected.filter { frames[$0] == nil }.joined(separator: ", "))")
            write("window \(Int(window.width))x\(Int(window.height))")
            for (name, at) in frames.sorted(by: { $0.key < $1.key }) where !name.hasPrefix("tile-") || name == "tile-first" {
                write("\(name) x\(Int(at.minX)) y\(Int(at.minY)) \(Int(at.width))x\(Int(at.height))")
            }
            write("tiles \(frames.keys.filter { $0.hasPrefix("tile-") }.count)")
            write("FINISHED")
            return
        }
        guard isRunning else { return }
        write("STARTED \(UIDevice.current.model) window \(window)")
        await pause(2)
        numbers()
        if Device.isPad {
            await screen(window.width > window.height ? "sideways" : "upright")
        }
        await files()
        await archives()
        await drops()
        await barq()
        write("FINISHED")
    }

    /// The arithmetic behind the panes, for every size an iPad window can have.
    private static func numbers() {
        var bad: [String] = []
        for width in stride(from: 300.0, through: 1_500, by: 7) {
            let count = PadLayout.capacity(width)
            for share in [[1.0], [0.62, 0.38], [0.95, 0.05], [0.4, 0.31, 0.29], [0.9, 0.05, 0.05]] where share.count <= count {
                let out = PadLayout.widths(share: share, in: width)
                let sum = out.reduce(0, +) + PadLayout.gap * CGFloat(out.count - 1)
                if abs(sum - width) > 0.6 || (out.count > 1 && out.contains { $0 < 279 }) { bad.append("\(width) \(share) → \(out)") }
            }
        }
        check("pane widths add up and stay usable", bad.isEmpty, bad.prefix(3).joined(separator: "; "))
    }

    private static func screen(_ name: String) async {
        let layout = PadLayout.shared
        for wanted in 1...3 {
            layout.wanted = wanted
            for tab in PadLayout.order {
                AppRouter.shared.tab = tab
                await pause(0.9)
                let size = window
                let side: CGFloat = size.height > size.width ? 0 : 100
                let shown = layout.shown(in: size.width - 28 - side)
                let places = shown.compactMap { frames[$0.rawValue] }
                let apart = zip(places, places.dropFirst()).allSatisfy { !$0.intersects($1) }
                let inside = places.allSatisfy { $0.minX >= 0 && $0.maxX <= size.width + 0.5 && $0.maxY <= size.height + 0.5 && $0.width >= 279 && $0.height > 300 }
                check("\(name) \(Int(size.width))x\(Int(size.height)), \(wanted) wanted, \(tab.rawValue) picked",
                      shown.contains(tab) && places.count == shown.count && apart && inside,
                      zip(shown, places).map { "\($0.rawValue) x\(Int($1.minX)) y\(Int($1.minY)) \(Int($1.width))x\(Int($1.height))" }.joined(separator: ", "))
            }
        }
        layout.wanted = 2
        AppRouter.shared.tab = .downloads
        await pause(0.8)
        let tabs = layout.shown(in: window.width - (window.height > window.width ? 28 : 128))
        if tabs.count == 2, let first = frames[tabs[0].rawValue], let second = frames[tabs[1].rawValue] {
            layout.moveDivider(0, of: tabs, from: [first.width, second.width], by: -80)
            await pause(0.8)
            let now = frames[tabs[0].rawValue]?.width ?? 0
            check("\(name): dragging the line", abs(now - max(PadLayout.minimumPane, first.width - 80)) < 3, "\(Int(first.width)) → \(Int(now))")
            layout.resetWidths(of: tabs)
        }
    }

    private static let root = DownloadPaths.documents
    private static func make(_ name: String, _ text: String = "x") -> URL {
        let url = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }
    private static func there(_ name: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) }

    /// Opening a ZIP, taking one file out, then the rest.
    private static func archives() async {
        let manager = FileManager.default, root = DownloadPaths.documents
        let source = manager.temporaryDirectory.appendingPathComponent("Trip"), zip = root.appendingPathComponent("Trip.zip"), out = root.appendingPathComponent("Trip")
        for old in [source, zip, out] { try? manager.removeItem(at: old) }
        UserDefaults.standard.removeObject(forKey: ArchiveCenter.knownKey)
        do {
            for (name, size) in [("صور/one.jpg", 300_000), ("صور/two.jpg", 200_000), ("notes.txt", 5_000), ("film.mp4", 9_000_000)] {
                let file = source.appendingPathComponent(name)
                try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 7) }).write(to: file)
            }
            var trouble: NSError?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .forUploading, error: &trouble) { try? manager.copyItem(at: $0, to: zip) }
        } catch { check("archive: made", false, "\(error)"); return }
        func here() -> [String] { (manager.enumerator(atPath: out.path)?.allObjects as? [String] ?? []).filter { !$0.hasPrefix(".") }.sorted() }

        AppRouter.shared.reveal(root)
        check("archive: the tip shows up beside a ZIP", await until(25) { frames["archive-tip"] != nil })
        ArchiveCenter.shared.open(zip)
        guard let model = ArchiveCenter.shared.showing else { check("archive: opens", false); return }
        check("archive: opens", await until(25) { model.phase == .ready && frames["archive-bar"] != nil }, "\(model.phase) \(model.allFiles.count) files, \(model.totalSize) bytes")
        check("archive: the list is on the screen, inside its only folder", await until(20) { frames["archive-file"] != nil }, "\(model.firstFolder) \(frames["archive-bar"] ?? .zero)")
        check("archive: looking inside unpacks nothing", here().isEmpty, "\(here())")
        guard let note = model.allFiles.first(where: { $0.name == "notes.txt" }), let film = model.allFiles.first(where: { $0.name == "film.mp4" }) else { check("archive: names", false); return }
        model.unpack(note.files)
        check("archive: one file alone", await until(20) { !model.isWorking && model.outCount == 1 } && here() == ["notes.txt"], "\(here())")
        check("archive: identical", (try? Data(contentsOf: out.appendingPathComponent("notes.txt"))) == (try? Data(contentsOf: source.appendingPathComponent("notes.txt"))))
        let photos = model.children.values.flatMap { $0 }.first { $0.isFolder && $0.name == "صور" }
        model.unpack(photos?.files ?? [])
        check("archive: a folder", await until(20) { !model.isWorking && model.outCount == 3 }, "\(here())")
        try? Data("mine".utf8).write(to: out.appendingPathComponent("film.mp4"))
        ArchiveCenter.shared.showing = nil
        await pause(2)
        ArchiveCenter.shared.unpackAll(zip)
        check("archive: the rest, nothing overwritten", await until(30) { here().contains("film (1).mp4") }
              && (try? String(contentsOf: out.appendingPathComponent("film.mp4"), encoding: .utf8)) == "mine", "\(here())")
        check("archive: the tip is gone once it's known", await until(10) { frames["archive-tip"] == nil })
        check("archive: size of the film", film.size == 9_000_000)
        for old in [source, zip, out] { try? manager.removeItem(at: old) }
        AppRouter.shared.reveal(root)
        await pause(1)
    }

    private static func files() async {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
        let a = make("probe-a.txt", "a"), b = make("probe-b.txt", "b")
        _ = make("Probe/probe-a.txt", "older")
        let folder = root.appendingPathComponent("Probe")
        check("two files moved", FileActions.move([a, b], to: folder) == 2 && !there("probe-a.txt") && there("Probe/probe-b.txt"))
        let kept = (try? String(contentsOf: folder.appendingPathComponent("probe-a.txt"), encoding: .utf8)) == "older"
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        check("a file with the same name is kept", kept && inside.count == 3, inside.sorted().joined(separator: ", "))
        check("a folder can't go into itself", FileActions.move([folder], to: folder) == 0 && there("Probe"))
        let deep = root.appendingPathComponent("Probe/Deep")
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        check("nor into a folder inside it", FileActions.move([folder], to: deep) == 0 && there("Probe/Deep"))
        FileActions.delete([deep])
        check("deleted", !there("Probe/Deep"))
    }

    private static func drops() async {
        let file = make("probe-drag.txt", "drag")
        let entry = FolderReader.entries(in: root, sort: .name).first { $0.name == "probe-drag.txt" }
        check("listed", entry != nil)
        if let entry {
            let took = FileDrag.receive([FileDrag.provider(for: entry)], into: root.appendingPathComponent("Probe"))
            let moved = await until(6) { there("Probe/probe-drag.txt") }
            check("dragged onto a folder: moved, not copied", took && moved && !FileManager.default.fileExists(atPath: file.path))
        }
        // A file from another app.
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Report from Mail.pdf")
        try? Data("%PDF-1.4".utf8).write(to: outside)
        if let provider = NSItemProvider(contentsOf: outside) {
            provider.suggestedName = "Report from Mail"
            let took = FileDrag.receive([provider], into: root)
            let landed = await until(6) { there("Report from Mail.pdf") }
            check("dropped from another app: copied in with its name", took && landed)
        }
        // A link.
        let link = URL(string: "http://127.0.0.1:9/probe-file.zip")!
        let before = DownloadManager.shared.items.count
        let took = LinkDrop.receive([NSItemProvider(object: link as NSURL)])
        let added = await until(6) { DownloadManager.shared.items.contains { $0.url == link } }
        check("a dropped link becomes a transfer", took && added, "\(before) → \(DownloadManager.shared.items.count)")
        if let item = DownloadManager.shared.items.first(where: { $0.url == link }) { DownloadManager.shared.remove(item.id, deleteFile: true) }
        let onFolder = FileDrag.receive([NSItemProvider(object: link as NSURL)], into: root)
        let again = await until(6) { DownloadManager.shared.items.contains { $0.url == link } }
        check("a link dropped on My Files goes to the transfers", onFolder && again)
        if let item = DownloadManager.shared.items.first(where: { $0.url == link }) { DownloadManager.shared.remove(item.id, deleteFile: true) }
        // An app can't be installed this way either.
        let bad = URL(string: "itms" + "-services://?action=x")!
        _ = LinkDrop.receive([NSItemProvider(object: bad as NSURL)])
        await pause(1)
        check("an install link is not taken", !DownloadManager.shared.items.contains { $0.url.scheme?.hasPrefix("itms") == true })
    }

    private static func barq() async {
        guard ProStore.shared.isPro else { write("SKIPPED barq: no Pro"); return }
        UserDefaults.standard.set(true, forKey: "barq.onboardingSeen")
        BarqSettings.shared.onboarded = true
        BarqSettings.shared.deviceName = "Probe"
        let host = BarqHost.shared
        host.open(sending: [root.appendingPathComponent("Probe/probe-b.txt"), root.appendingPathComponent("Probe")])
        let ready = await until(15) { host.stage == .transfer && host.flow?.screen == .sendWho }
        check("several files ready in Barq", ready && host.flow?.selection.files.count == 2,
              host.flow?.selection.files.map(\.name).joined(separator: ", ") ?? "-")
        check("the originals stay", there("Probe/probe-b.txt"))
        await pause(1)
        host.close()
        check("Barq closed", await until(8) { host.flow == nil })
    }
}
#endif
