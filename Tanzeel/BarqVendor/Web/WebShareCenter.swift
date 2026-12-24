import Foundation
import UIKit

/// UI-facing state for sharing with Android and other browsers.
@MainActor
final class WebShareCenter: ObservableObject {
    static let shared = WebShareCenter()

    enum Status: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    @Published private(set) var status: Status = .stopped
    @Published private(set) var address: String?
    @Published private(set) var url: URL?
    /// Short enough to type on a computer that can't scan.
    @Published private(set) var typedAddress: String?
    @Published private(set) var offered: [OutgoingFile] = []
    @Published private(set) var uploads: [WebUpload] = []
    @Published private(set) var pending: WebClient?
    @Published private(set) var clients: [WebClient] = []
    @Published private(set) var receiveSpeed: Double = 0
    @Published private(set) var sendSpeed: Double = 0

    private var server: WebServer?
    private var ticker: Timer?
    private var upMeter = BarqSpeedMeter()
    private var downMeter = BarqSpeedMeter()
    private var startedAt = Date()
    private var lastUploadBytes: Int64 = 0
    private var lastDownloadBytes: Int64 = 0
    private var activeSince: Date?
    private var tickCount = 0

    private init() {}

    func start() {
        guard server == nil else { refreshAddress(); return }
        let server = WebServer(deviceName: BarqSettings.shared.displayName)
        self.server = server
        server.setOffered(offered)
        status = .starting
        startedAt = Date()
        upMeter.reset()
        downMeter.reset()
        Task {
            do {
                _ = try await server.start()
                guard self.server === server else { return }
                self.status = .running
                self.refreshAddress()
                self.startTicker()
            } catch {
                guard self.server === server else { return }
                self.status = .failed(BarqL10n.text("Couldn’t start sharing. Try again."))
                self.server = nil
            }
        }
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
        if let server {
            recordHistory(server.snapshot())
            server.stop()
        }
        server = nil
        status = .stopped
        url = nil
        typedAddress = nil
        address = nil
        pending = nil
        clients = []
        uploads = []
        receiveSpeed = 0
        sendSpeed = 0
        UIApplication.shared.isIdleTimerDisabled = false
        let folders = Set(offered.map { $0.url.deletingLastPathComponent() })
        for folder in folders where folder.path.hasPrefix(FileStore.outgoingRoot.path) {
            try? FileManager.default.removeItem(at: folder)
        }
        offered = []
    }

    /// Back from the background: iOS may have closed the server's door without saying so. Open it again.
    func refresh() {
        guard let server, status == .running else { return }
        Task {
            try? await server.reopen()
            self.refreshAddress()
        }
    }

    func refreshAddress() {
        guard let server, status == .running else { return }
        if let best = LocalAddress.best() {
            address = best.address
            let portPart = server.port == 80 ? "" : ":\(server.port)"
            url = URL(string: "http://\(best.address)\(portPart)/?k=\(server.token)")
            typedAddress = "\(best.address)\(portPart)/\(server.code)"
        } else {
            address = nil
            url = nil
            typedAddress = nil
        }
    }

    #if DEBUG
    func showDemo() {
        status = .running
        address = "192.168.1.5"
        url = URL(string: "http://192.168.1.5:8080/?k=demo")
        typedAddress = "192.168.1.5:8080/4821"
    }
    #endif

    func offer(_ files: [OutgoingFile]) {
        offered.append(contentsOf: files)
        server?.setOffered(offered)
    }

    func removeOffered(_ file: OutgoingFile) {
        offered.removeAll { $0.id == file.id }
        server?.setOffered(offered)
        if file.url.path.hasPrefix(FileStore.outgoingRoot.path) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    func resolvePending(allow: Bool) {
        server?.resolvePending(allow: allow)
        pending = nil
        tick()
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let server else { return }
        let snap = server.snapshot()
        if pending != snap.pending {
            pending = snap.pending
            if snap.pending != nil { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        }
        if clients != snap.approved { clients = snap.approved }
        if uploads != snap.uploads { uploads = snap.uploads }
        upMeter.sample(bytes: snap.uploadedBytes)
        downMeter.sample(bytes: snap.downloadedBytes)
        let moving = snap.uploadedBytes != lastUploadBytes || snap.downloadedBytes != lastDownloadBytes
        lastUploadBytes = snap.uploadedBytes
        lastDownloadBytes = snap.downloadedBytes
        receiveSpeed = moving || receiveSpeed > 0 ? upMeter.bytesPerSecond : 0
        sendSpeed = moving || sendSpeed > 0 ? downMeter.bytesPerSecond : 0
        if moving { activeSince = activeSince ?? Date() }
        // Keep the screen on while data is moving, so the phone doesn't lock mid-transfer.
        UIApplication.shared.isIdleTimerDisabled = moving
        // Wi-Fi may change while the sheet is open (e.g. the user turns on the hotspot).
        tickCount += 1
        if tickCount % 5 == 0 { refreshAddress() }
    }

    private func recordHistory(_ snap: WebServer.Snapshot) {
        let seconds = max(0.001, Date().timeIntervalSince(activeSince ?? startedAt))
        let peer = snap.approved.first?.label ?? BarqL10n.text("Browser")
        let received = snap.uploads.filter { $0.done }
        if !received.isEmpty {
            TransferCenter.shared.addHistory(TransferRecord(
                direction: .received, channel: .browser, peerName: peer, fileCount: received.count,
                totalBytes: received.reduce(0) { $0 + $1.size }, seconds: seconds,
                savedToPhotos: received.filter { $0.savedToPhotos }.count,
                savedToFiles: received.filter { !$0.savedToPhotos }.count))
        }
        if snap.completedDownloads > 0 {
            TransferCenter.shared.addHistory(TransferRecord(
                direction: .sent, channel: .browser, peerName: peer, fileCount: snap.completedDownloads,
                totalBytes: snap.downloadedBytes, seconds: seconds))
        }
    }
}
