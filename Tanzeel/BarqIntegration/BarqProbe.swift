#if DEBUG
import Network
import SwiftUI

/// Debug builds only: plays Barq inside Tanzeel for the "Barq interop" workflow and writes what happened
/// to `Application Support/barq-probe.log`. Never part of an App Store build.
///
///   -auto receive|send        Barq's own two-phone test, inside Tanzeel
///   -barqProbe gate           without Pro: every door leads to the tour, then the paywall
///   -barqProbe send           My Files › Send with Barq, for `-barqItem <name>`, to a phone on `-barqPort <n>`
///   -barqProbe android        pairs with `-barqCode barq://l?…`, sends `-barqItem`, then waits for files
///   -barqProbe web            the browser page, offering `-barqItem`
///   -barqProbe screens        the lightning, the pickers and the moving picture, as they work inside Tanzeel
///   -barqHasPro YES           counts as Pro
@MainActor
enum BarqProbe {
    nonisolated static var isActive: Bool { scenario != nil || UserDefaults.standard.string(forKey: "auto") != nil }
    nonisolated static var hasPro: Bool { UserDefaults.standard.bool(forKey: "barqHasPro") }
    private nonisolated static var scenario: String? { UserDefaults.standard.string(forKey: "barqProbe") }

    private static let start = Date()
    private static var log: URL { URL.applicationSupportDirectory.appendingPathComponent("barq-probe.log") }

    private static func write(_ text: String) {
        let line = String(format: "%6.1f ", Date().timeIntervalSince(start)) + text + "\n"
        if let handle = try? FileHandle(forWritingTo: log) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(line.utf8).write(to: log)
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func wait(_ seconds: Double, until ready: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if ready() { return true }
            await pause(0.1)
        }
        return ready()
    }

    private static func check(_ what: String, _ ok: Bool) { write((ok ? "OK " : "FAILED ") + what) }

    static func runIfAsked() async {
        guard isActive else { return }
        let host = BarqHost.shared
        guard let scenario else {
            // `-auto`: Barq's own test takes over as soon as its screen appears.
            UserDefaults.standard.set(true, forKey: "barq.onboardingSeen")
            host.open()
            return
        }
        try? FileManager.default.removeItem(at: log)
        write("scenario \(scenario), pro: \(ProStore.shared.isPro)")
        if scenario != "gate" {
            UserDefaults.standard.set(true, forKey: "barq.onboardingSeen")
            BarqSettings.shared.onboarded = true
            BarqSettings.shared.deviceName = "Tanzeel"
        }
        switch scenario {
        case "gate": await gate(host)
        case "send": await send(host)
        case "android": await android(host)
        case "web": await web(host)
        case "screens": await screens(host)
        default: write("unknown scenario")
        }
        write("END")
    }

    private static var item: URL? {
        UserDefaults.standard.string(forKey: "barqItem").map { DownloadPaths.documents.appendingPathComponent($0) }
    }

    /// A file waiting in Documents/Inbox must survive Barq's cleanup.
    private static func plantInInbox() -> URL {
        let inbox = DownloadPaths.documents.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("keep.txt")
        try? Data("keep".utf8).write(to: file)
        return file
    }

    private static func closed(_ host: BarqHost) async {
        host.close()
        _ = await wait(4, until: { host.flow == nil })
        await pause(1.5)
        check("closed: nobody is looking for phones", PeerService.shared.mode == .off)
        check("closed: Android link is off", AndroidLink.shared.state == .idle)
        check("closed: browser page is off", WebShareCenter.shared.status == .stopped)
        check("closed: the screen may sleep", !UIApplication.shared.isIdleTimerDisabled)
        write("CLOSED")
        await pause(6) // the script looks for open ports now
    }

    private static func gate(_ host: BarqHost) async {
        for key in ["barq.onboardingSeen", "barq.tourShown"] { UserDefaults.standard.removeObject(forKey: key) }
        check("starts without Pro", !ProStore.shared.isPro)
        host.open()
        await pause(1.2)
        check("first open shows the tour", host.isOpen && host.stage == .tour)
        host.tourFinished()
        await pause(1.2)
        check("then the paywall", host.stage == .paywall && host.flow == nil)
        check("not marked as seen without Pro", !UserDefaults.standard.bool(forKey: "barq.onboardingSeen"))
        host.paywallClosed()
        _ = await wait(4, until: { !host.isOpen })
        await pause(1.2)
        check("saying no closes it", !host.isOpen)
        for (door, url) in [("card", nil), ("long press", DownloadPaths.documents.appendingPathComponent("x"))] as [(String, URL?)] {
            host.open(sending: url.map { [$0] } ?? [])
            await pause(1.2)
            check("\(door): straight to the paywall next time (open \(host.isOpen), \(host.stage.rawValue))",
                  await wait(5, until: { host.isOpen && host.stage == .paywall && host.flow == nil }))
            check("\(door): nothing of Barq runs", PeerService.shared.mode == .off && WebShareCenter.shared.status == .stopped)
            // Closed and tapped again at once: the second tap must not get lost.
            host.close()
            host.open(sending: url.map { [$0] } ?? [])
            check("\(door): a tap while it closes still opens it", await wait(8, until: { host.isOpen && host.stage == .paywall }))
            await pause(1.2)
            host.close()
            await pause(1.2)
        }
    }

    private static func send(_ host: BarqHost) async {
        guard let item else { return write("FAILED no item") }
        // Tanzeel itself moves Inbox files into My Files when it becomes active. Let that pass first,
        // so whatever happens to this file afterwards is Barq's doing.
        _ = await wait(20, until: { UIApplication.shared.applicationState == .active })
        await pause(2)
        let kept = plantInInbox()
        check("a file waits in Documents/Inbox", FileManager.default.fileExists(atPath: kept.path))
        host.open(sending: item)
        let ready = await wait(30, until: { host.stage == .transfer && host.flow?.screen == .sendWho })
        check("opened on Who gets it", ready)
        check("no lightning on the way to a picked file", !host.playsSplash)
        write("ready to send \(host.flow?.selection.files.map(\.name) ?? [])")
        check("the original is still there", FileManager.default.fileExists(atPath: item.path))
        let moved = FileManager.default.fileExists(atPath: DownloadPaths.documents.appendingPathComponent("keep.txt").path)
        check("Documents/Inbox was not touched (moved to My Files: \(moved))", FileManager.default.fileExists(atPath: kept.path))
        let port = UInt16(UserDefaults.standard.integer(forKey: "barqPort"))
        if let flow = host.flow, port > 0 {
            let peer = PeerDevice(id: "R", name: "Receiver", endpoint: NWEndpointBox(endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)))
            TransferCenter.shared.send(flow.selection.take(), to: peer)
            _ = await wait(120, until: { TransferCenter.shared.active?.isFinal ?? true })
            check("sent: \(String(describing: TransferCenter.shared.active?.phase))", TransferCenter.shared.active?.phase == .done)
        }
        await closed(host)
        check("the original is still there after sending", FileManager.default.fileExists(atPath: item.path))
    }

    private static func android(_ host: BarqHost) async {
        guard let code = UserDefaults.standard.string(forKey: "barqCode").flatMap(AndroidCode.init) else { return write("FAILED bad code") }
        host.open()
        await pause(1)
        host.flow?.go(.android)
        AndroidLink.shared.connect(code)
        check("paired with \(AndroidLink.shared.name)", await wait(20, until: { AndroidLink.shared.state == .linked }))
        await pause(1)
        let center = TransferCenter.shared
        if let item, let copy = try? FileStore.importForSending(item, move: false, into: FileStore.newFolder(in: FileStore.outgoingRoot)) {
            center.sendToAndroid([copy])
            _ = await wait(120, until: { center.active?.isFinal ?? true })
            check("sent to Android: \(String(describing: center.active?.phase))", center.active?.phase == .done)
            center.dismissActive()
        }
        write("WAITING FOR FILES")
        let came = await wait(60, until: { center.active?.direction == .received && center.active?.isFinal == true })
        check("received from Android: \(String(describing: center.active?.phase))", came && center.active?.phase == .done)
        check("files went to files, not Photos", center.active?.savedToPhotos == 0 && (center.active?.savedToFiles ?? 0) > 0)
        // "See the files"
        openReceivedFolder()
        await pause(2)
        check("See the files opens My Files at Received",
              !host.isOpen && AppRouter.shared.tab == .files && AppRouter.shared.filesPath.last?.lastPathComponent == "Received")
        await closed(host)
    }

    /// What Barq 1.2 brought, where Tanzeel's side matters.
    private static func screens(_ host: BarqHost) async {
        check("nothing of the moving picture is made before Barq opens", DotPipeline.shared == nil)
        host.open()
        check("the lightning plays the first time", host.playsSplash)
        check("the moving picture gets ready", await wait(20, until: { DotPipeline.shared != nil }))
        await pause(4)
        check("Barq's own first pages stay out", BarqSettings.shared.sawIntro)

        for name in ["files", "photos"] {
            var answered = false
            if name == "files" { Pickers.shared.files { _ in answered = true } } else { Pickers.shared.photos { _ in answered = true } }
            check("\(name): the picker opens over Barq", await wait(10, until: { BarqHost.isPickerOpen }))
            await pause(2)
            let began = Date()
            topmost()?.dismiss(animated: true)
            _ = await wait(10, until: { !BarqHost.isPickerOpen })
            let gone = Date()
            await Pickers.shared.closed()
            let waited = Date().timeIntervalSince(gone)
            check("\(name): Barq goes on as soon as the picker has gone (\(String(format: "%.1f s, then %.2f s", gone.timeIntervalSince(began), waited)))",
                  !BarqHost.isPickerOpen && waited < 0.5 && host.isOpen && !answered)
        }
        host.flow?.go(.receive)
        check("the next screen appears after a picker", await wait(5, until: { ConnectionLog.text.contains("screen: receive") }))
        await closed(host)

        host.open()
        await pause(1.5)
        check("no lightning the second time", host.isOpen && !host.playsSplash)
        await closed(host)
        let shared = DiagnosticsLog.exportCopy().flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        check("Barq's log is part of Share diagnostics", shared.contains("--- Barq ---") && shared.contains("screen: receive"))
    }

    private static func topmost() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    private static func web(_ host: BarqHost) async {
        host.open(sending: item.map { [$0] } ?? [])
        _ = await wait(30, until: { host.stage == .transfer && host.flow?.screen == .sendWho })
        host.flow?.go(.web)
        let web = WebShareCenter.shared
        _ = await wait(15, until: { web.status == .running && web.url != nil })
        write("URL \(web.url?.absoluteString ?? "none")")
        let end = Date().addingTimeInterval(60)
        while Date() < end, web.uploads.first?.done != true {
            if web.pending != nil { web.resolvePending(allow: true); write("allowed the browser") }
            await pause(0.3)
        }
        check("a file came from the browser", web.uploads.first?.done == true)
        await pause(2)
        await closed(host)
    }
}
#endif
