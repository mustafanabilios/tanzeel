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
        await rars()
        await limit()
        await drops()
        await undo()
        await redraws()
        await paste()
        await barq()
        await vault()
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

    /// RAR through the same screen, with passwords. (Two tiny archives, password "password".)
    private static func rars() async {
        let root = DownloadPaths.documents, center = ArchiveCenter.shared, manager = FileManager.default
        let samples = ["Locked files": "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",
                       "Locked names.part1": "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"]
        for (name, text) in samples {
            let rar = root.appendingPathComponent(name + ".rar"), out = root.appendingPathComponent(name.replacingOccurrences(of: ".part1", with: ""))
            for old in [rar, out] { try? manager.removeItem(at: old) }
            try? Data(base64Encoded: text)?.write(to: rar)
            center.open(rar)
            guard let model = center.showing else { check("rar: opens", false); continue }
            if name == "Locked files" {
                check("rar: opens, names visible", await until(20) { model.phase == .ready } && model.allFiles.map(\.name) == ["stest1.txt", "stest2.txt"], "\(model.phase)")
                model.unpack(model.allFiles[1].files)
                check("rar: asks for the password", await until(10) { model.lock?.wasWrong == false })
            } else {
                check("rar: hidden names ask first", await until(20) { model.phase == .locked && model.lock?.wasWrong == false }, "\(model.phase)")
            }
            await pause(1)
            model.unlock(with: "wrong")
            check("rar: says a wrong one is wrong", await until(20) { model.lock?.wasWrong == true }, "\(model.phase)")
            await pause(1)
            model.unlock(with: "password")
            if name != "Locked files" {
                check("rar: opens with the right one", await until(20) { model.phase == .ready }, "\(model.phase)")
                model.unpack(model.allFiles.last?.files ?? [])
            }
            check("rar: one file alone", await until(20) { !model.isWorking && model.outCount == 1 }
                  && (try? manager.contentsOfDirectory(atPath: out.path)) == ["stest2.txt"], "\((try? manager.contentsOfDirectory(atPath: out.path)) ?? [])")
            check("rar: the screen shows it", await until(10) { frames["archive-bar"] != nil })
            center.showing = nil
            await pause(2)
            for old in [rar, out] { try? manager.removeItem(at: old) }
        }
    }

    /// The speed limit: its page, and that it and Turbo never apply together.
    private static func limit() async {
        let limiter = SpeedLimiter.shared, defaults = UserDefaults.standard
        AppRouter.shared.tab = .downloads
        await pause(1)
        NotificationCenter.default.post(name: .tanzeelDemoShowLimit, object: true)
        check("limit: its page opens", await until(15) { frames["limit-slider"] != nil }, "\(frames["limit-slider"] ?? .zero)")
        defaults.set(true, forKey: AppSettings.turboKey)
        limiter.set(500 * 1024)
        check("limit: on, with few connections, Turbo off", limiter.isOn && limiter.lane == 1 && !defaults.bool(forKey: AppSettings.turboKey) && !AppSettings.turboEnabled)
        await pause(1)
        limiter.set(5120 * 1024)
        check("limit: a high one needs the usual connections", limiter.lane == 0)
        limiter.set(0)
        check("limit: off again", !limiter.isOn && defaults.integer(forKey: SpeedLimiter.key) == 0)
        NotificationCenter.default.post(name: .tanzeelDemoShowLimit, object: false)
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

    // MARK: Undo, private files, redraws, pasting (daily session 1)

    private static func finished(_ name: String, isPrivate: Bool = false) -> DownloadItem {
        var item = DownloadItem(id: UUID(), url: URL(string: "http://127.0.0.1:9/\(name)")!, fileName: (name as NSString).lastPathComponent,
                                hasCustomName: false, state: .completed)
        item.localFileName = name
        item.completedAt = Date()
        item.totalBytes = 4
        if isPrivate { item.isPrivate = true }
        return item
    }

    private static func undo() async {
        let manager = DownloadManager.shared
        func has(_ item: DownloadItem) -> Bool { manager.items.contains { $0.id == item.id } }
        for item in manager.items { manager.remove(item.id, deleteFile: false) }

        let file = make("undo-1.txt", "one")
        let below = finished("undo-below.txt"), row = finished("undo-1.txt"), above = finished("undo-above.txt")
        for item in [below, row, above] { manager.probePut(item) }
        FileActions.delete([file])
        check("undo: deleted, with its row", !there("undo-1.txt") && !has(row) && manager.notice?.undo != nil)
        manager.notice?.undo?()
        check("undo: back with its row in its place", (try? String(contentsOf: file, encoding: .utf8)) == "one"
              && manager.items.map(\.id) == [above.id, row.id, below.id])

        FileActions.delete([file])
        let back = manager.notice?.undo
        _ = make("undo-1.txt", "new")
        back?()
        let place = manager.items.first { $0.id == row.id }?.localURL
        check("undo: a new file with that name stays", (try? String(contentsOf: file, encoding: .utf8)) == "new"
              && place.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "one", place?.lastPathComponent ?? "-")

        _ = make("Undo folder/inside.txt", "in")
        let inside = finished("Undo folder/inside.txt")
        manager.probePut(inside)
        FileActions.delete([root.appendingPathComponent("Undo folder"), file])
        let first = manager.notice?.undo
        check("undo: a folder and a file together", !there("Undo folder") && !there("undo-1.txt") && !has(inside))
        FileTrash.delete(above, withFile: false)
        check("undo: only off the list", !has(above) && manager.notice?.undo != nil)
        first?()
        check("undo: the one before still works", there("Undo folder/inside.txt") && there("undo-1.txt") && has(inside) && !has(above))

        let kept = DownloadPaths.support.appendingPathComponent("Deleted")
        FileActions.delete([file])
        let late = manager.notice?.undo
        await pause(FileTrash.seconds + 2)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: kept.path)) ?? []
        late?()
        check("undo: gone for good after a while", left.isEmpty && !there("undo-1.txt"), "\(left.count) left")

        // Private files: only the list leads to them.
        let secret = finished("probe-private.txt", isPrivate: true)
        try? Data("shh".utf8).write(to: DownloadPaths.privateFolder.appendingPathComponent("probe-private.txt"))
        manager.probePut(secret)
        manager.probePut(finished("undo-below.txt"))
        FileTrash.clearList()
        check("private: clearing the list leaves them", has(secret) && !manager.items.contains { $0.state == .completed && $0.isPrivate != true })
        manager.notice?.undo?()
        check("private: the cleared list comes back", manager.items.contains { $0.fileName == "undo-below.txt" })
        manager.remove(secret.id, deleteFile: false) // what 2.1 did
        manager.recoverPrivateFiles()
        manager.recoverPrivateFiles()
        let found = manager.items.filter { $0.isPrivate == true && $0.fileName == "probe-private.txt" }
        check("private: a lost one is found again, once", found.count == 1 && found.first?.localURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        for item in manager.items { manager.remove(item.id, deleteFile: true) }
    }

    /// 64 reports a second, like one file on 16 connections, with a full list on the screen.
    private static func redraws() async {
        let manager = DownloadManager.shared, board = TransferBoard.shared
        AppRouter.shared.tab = .downloads
        for n in 1...24 { manager.probePut(finished("row-\(n).zip")) }
        var item = DownloadItem(id: UUID(), url: URL(string: "http://127.0.0.1:9/storm.mp4")!, fileName: "storm.mp4", hasCustomName: false, state: .downloading)
        item.totalBytes = 16_000_000_000
        item.pieces = DownloadManager.demoPieces(total: item.totalBytes, count: 16)
        manager.probePut(item)
        await pause(1.5)
        let pill = frames["speed-pill"] ?? .zero
        check("transfers: the page is as wide as the screen", pill.width > 60 && pill.minX >= 0 && pill.maxX <= window.width, "x\(Int(pill.minX)) \(Int(pill.width)) of \(Int(window.width))")
        let changes = board.changes, publishes = board.publishes, draws = TransferBoard.rowDraws, start = Date()
        var n = 0
        while Date().timeIntervalSince(start) < 6 {
            n += 1
            manager.probeArrive(item.id, piece: n % 16, bytes: Int64(n) * 100_000)
            try? await Task.sleep(for: .milliseconds(13))
        }
        let seconds = Date().timeIntervalSince(start)
        let was = Double(board.changes - changes) / seconds, now = Double(board.publishes - publishes) / seconds
        let rows = Double(TransferBoard.rowDraws - draws) / seconds
        check("redraws: at most four a second", now <= 4.6 && was > now * 2, String(format: "%d reports, %.0f changes a second → %.1f, rows drawn %.1f a second", n, was, now, rows))
        check("redraws: the numbers arrive", board.row(item.id)?.item.bytesWritten == manager.items.first { $0.id == item.id }?.bytesWritten
              || board.row(item.id)?.item.bytesWritten ?? 0 > 0)
        manager.probeState(item.id, .paused)
        let asked = Date()
        let quick = await until(2) { board.entries.first { $0.id == item.id }?.state == .paused }
        check("redraws: a pause shows at once", quick && Date().timeIntervalSince(asked) < 1)
        manager.probeState(item.id, .downloading)
        await pause(0.5)

        if !Device.isPad {
            NotificationCenter.default.post(name: .tanzeelDemoShowDetails, object: item.id)
            let open = await until(15) { frames["sheet-detail"] != nil }
            await pause(1.5)
            let at = frames["sheet-detail"] ?? .zero
            check("details: open in a sheet, inside the screen", open && at.minX >= 0 && at.maxX <= window.width + 0.5 && at.height > 250,
                  "x\(Int(at.minX)) y\(Int(at.minY)) \(Int(at.width))x\(Int(at.height))")
            NotificationCenter.default.post(name: .tanzeelDemoShowDetails, object: nil)
            check("details: closed", await until(10) { frames["sheet-detail"] == nil })
        }
        for item in manager.items { manager.remove(item.id, deleteFile: false) }

        // A folder that changes 150 times in a moment.
        AppRouter.shared.tab = .files
        await pause(1.5)
        let reads = FolderReader.reads
        for n in 1...150 {
            _ = make("burst-\(n).txt")
            if n % 10 == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        }
        await pause(3)
        check("my files: a burst is read a few times", (1...30).contains(FolderReader.reads - reads), "\(FolderReader.reads - reads) readings of 150 changes")
        for n in 1...150 { try? FileManager.default.removeItem(at: root.appendingPathComponent("burst-\(n).txt")) }

        // A picture of a picture.
        let photo = root.appendingPathComponent("probe-photo.png")
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { $0.cgContext.setFillColor(UIColor.systemTeal.cgColor); $0.fill(CGRect(x: 0, y: 0, width: 400, height: 300)) }
        try? drawn.pngData()?.write(to: photo)
        let small = await Thumbnails.shared.make(photo, key: "probe", side: 46, scale: 3)
        check("pictures: a photo has one, a text doesn't need one", small != nil && FilePicture.hasPicture(photo) && !FilePicture.hasPicture(root.appendingPathComponent("a.txt")),
              small.map { "\(Int($0.size.width * $0.scale))x\(Int($0.size.height * $0.scale))" } ?? "none")

        // Looking up a text.
        func time(_ work: () -> Void) -> Double {
            let start = Date()
            for _ in 1...2_000 { work() }
            return Date().timeIntervalSince(start) * 1_000 / 2
        }
        let before = time { _ = L10n.resolve(L10n.choice.rawValue) }, after = time { _ = L10n.current }
        let german = time { _ = L10n.text("", "Paused • 12 MB of 40 MB", lang: "de") }
        write(String(format: "texts: the language %.1f → %.2f µs each, a German one with numbers %.1f µs", before, after, german))
        check("texts: German with numbers", L10n.text("", "3 files", lang: "de") == "3 Dateien", L10n.text("", "3 files", lang: "de"))
        check("texts: counting in Arabic", ArabicCount.files(2) == "ملفين" && ArabicCount.files(5) == "5 ملفات" && ArabicCount.files(12) == "12 ملف" && ArabicCount.files(103) == "103 ملفات")
    }

    private static func paste() async {
        let offer = ClipboardOffer.shared, link = URL(string: "https://example.com/files/film.mp4")!
        AppRouter.shared.tab = .downloads
        UIPasteboard.general.string = "see " + link.absoluteString
        let came = await until(30) { offer.hasLink }
        check("paste: a copied link is noticed", came)
        let shown = await until(10) { frames["paste-offer"] != nil }
        await pause(1)
        let at = frames["paste-offer"] ?? .zero
        check("paste: the offer is on the screen", shown && at.minX >= 0 && at.maxX <= window.width + 0.5 && at.maxY < window.height,
              "x\(Int(at.minX)) y\(Int(at.minY)) \(Int(at.width))x\(Int(at.height))")
        offer.dismiss()
        await offer.look()
        check("paste: closed means closed", !offer.hasLink)
        UIPasteboard.general.string = "hello"
        await pause(1.5)
        check("paste: a word is no link", !offer.hasLink)
        UIPasteboard.general.url = link
        check("paste: a link copied as a link", await until(15) { offer.hasLink })
        offer.dismiss()
        let one = await PastedLinks.text([NSItemProvider(object: link as NSURL)]), two = await PastedLinks.text([NSItemProvider(object: "a \(link) b" as NSString)])
        check("paste: read from a link and from a text", LinkExtractor.extract(from: one) == [link] && LinkExtractor.extract(from: two) == [link], one + " | " + two)
        func file(_ text: String) -> Bool { PastedLinks.looksLikeFile(URL(string: text)!) }
        check("paste: files and pages", file("https://a.com/x.zip") && file("https://a.com/x.mp4?t=1") && file("https://a.com/x.pdf")
              && !file("https://a.com/news") && !file("https://a.com/index.html") && !file("https://a.com/watch.php?v=1") && !file("https://a.com"))
        UIPasteboard.general.items = []
    }

    /// Leaving the app closes the private folder. (`run.sh` brings the app back.)
    private static func vault() async {
        PrivateVault.shared.probeUnlock()
        await pause(0.5)
        check("private folder: open", PrivateVault.shared.isUnlocked)
        write("LEAVING")
        UIApplication.shared.perform(#selector(URLSessionTask.suspend))
        let left = await until(40) { !PrivateVault.shared.isUnlocked }
        check("private folder: closed after leaving the app", left)
        _ = await until(40) { UIApplication.shared.applicationState == .active }
        await pause(1)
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
