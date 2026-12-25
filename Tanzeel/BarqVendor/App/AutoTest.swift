#if DEBUG
import Network
import SwiftUI

/// Plays one side of real transfers between two simulated iPhones: `-auto receive` or `-auto send`.
/// scripts/two_phones.sh drives it and reads Documents/auto.log.
@MainActor
enum AutoTest {
    static var role: String? { UserDefaults.standard.string(forKey: "auto") }
    private static var running = false
    private static let start = Date()

    static func run(_ flow: Flow) {
        guard let role, !running else { return }
        running = true
        BarqSettings.shared.onboarded = true
        BarqSettings.shared.sawIntro = true
        BarqSettings.shared.saveMediaToPhotos = false
        BarqSettings.shared.deviceName = role == "send" ? "Sender" : "Receiver"
        Task {
            if role == "send" { await send(flow) } else { await receive(flow) }
        }
    }

    private static func log(_ text: String) {
        let url = FileStore.documents.appendingPathComponent("auto.log")
        let line = String(format: "%7.2f ", Date().timeIntervalSince(start)) + text + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private static func wait(_ seconds: Double, until ready: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if ready() { return true }
            await pause(0.05)
        }
        return ready()
    }

    /// Says yes to everything. Stays on "Done!" until the app has been left and opened again, as a person would.
    private static func receive(_ flow: Flow) async {
        let center = TransferCenter.shared
        flow.go(.receive)
        _ = await wait(10, until: { PeerService.shared.isVisible })
        log("ready, visible: \(PeerService.shared.isVisible), denied: \(PeerService.shared.localNetworkDenied)")
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                await pause(0.7)
                if center.active?.isFinal == true { center.dismissActive() }
                log("opened again")
            }
        }
        var reported: Date?
        while true {
            if let request = center.incoming {
                log("asked \(request.files.count) files")
                DotPipeline.isOff = request.files.first?.name.contains("plain") == true
                // A person can only say yes to a question that is on the screen.
                if await wait(5, until: { center.shownQuestion == request.id }) { log("the question is on the screen") } else { log("the question DID NOT APPEAR") }
                await pause(0.4)
                center.answer(accept: true)
            }
            if let active = center.active, active.isFinal, let at = active.finishedAt, at != reported {
                reported = at
                log(active.phase == .done ? "done \(active.fileCount)" : "failed \(active.phase)")
            }
            await pause(0.05)
        }
    }

    /// Sends a small batch each time the script drops a "go" file in Documents.
    private static func send(_ flow: Flow) async {
        let center = TransferCenter.shared
        // The script closes the app now and then. Go on with the round after the last one.
        let before = (try? String(contentsOf: FileStore.documents.appendingPathComponent("auto.log"), encoding: .utf8)) ?? ""
        let first = before.split(separator: "\n").filter { $0.contains(" round ") }.count + 1
        log("ready")
        for round in first... {
            let go = FileStore.documents.appendingPathComponent("go\(round)")
            while !FileManager.default.fileExists(atPath: go.path) { await pause(0.1) }
            let folder = FileStore.newFolder(in: FileStore.outgoingRoot)
            var files: [OutgoingFile] = []
            // After the first five rounds: big files, every other time without the moving picture.
            let measuring = round > 5
            DotPipeline.isOff = measuring && round % 2 == 0
            let kind = DotPipeline.isOff ? "plain" : "report"
            let sizes: [Int] = measuring ? [600_000_000] : [30_000_000, 1_200_000, 0, 77]
            for (index, size) in sizes.enumerated() {
                let url = folder.appendingPathComponent("\(kind) \(round)-\(index).pdf")
                FileManager.default.createFile(atPath: url.path, contents: measuring ? nil : Data(repeating: UInt8(round & 255), count: size))
                if measuring, let handle = try? FileHandle(forWritingTo: url) {
                    try? handle.truncate(atOffset: UInt64(size))
                    try? handle.close()
                }
                files.append(OutgoingFile(url: url))
            }
            flow.go(.sendWhat)
            await pause(0.2)
            flow.selection.restore(files)
            flow.go(.sendWho)
            var peer: PeerDevice
            if await wait(8, until: { !PeerService.shared.peers.isEmpty }), let found = PeerService.shared.peers.first {
                peer = found
            } else {
                // Some test machines don't let simulators discover each other. The script then says where the other one listens.
                log("not discovered (denied: \(PeerService.shared.localNetworkDenied)), using the address")
                let port = (try? String(contentsOf: go, encoding: .utf8)).flatMap { UInt16($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard let port else {
                    log("round \(round) FAILED nobody is listening")
                    flow.goHome()
                    continue
                }
                peer = PeerDevice(id: "R", name: "Receiver", endpoint: NWEndpointBox(endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)))
            }
            let began = Date()
            center.send(flow.selection.take(), to: peer)
            _ = await wait(75, until: { center.active?.isFinal ?? true })
            let phase = center.active?.phase
            let took = String(format: "%.1f s", Date().timeIntervalSince(began))
            if phase != .done || ConnectionLog.text.contains("newer address") { log("connection log:\n" + ConnectionLog.text.suffix(1500)) }
            log("round \(round) " + (phase == .done ? "OK " : "FAILED \(String(describing: phase)) ") + took
                + (measuring ? (DotPipeline.isOff ? ", 600 MB without dots" : ", 600 MB with dots") : ""))
            if center.active?.isFinal == true { center.dismissActive() } else { center.cancelActive() }
            flow.goHome()
        }
    }
}
#endif
