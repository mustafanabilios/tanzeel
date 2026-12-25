import Foundation
import Network
import UIKit

struct ActiveTransfer: Equatable {
    enum Phase: Equatable {
        case waiting        // sender: the other person hasn't answered yet
        case transferring
        case done
        case failed(String)
    }

    var id = UUID()
    var direction: TransferDirection
    var peerName: String
    var isAndroid: Bool
    var fileCount: Int
    var totalBytes: Int64
    /// The other phone has been reached and is showing the question.
    var delivered = false
    var transferred: Int64 = 0
    var speed: Double = 0
    var phase: Phase
    var startedAt: Date?
    var finishedAt: Date?
    var savedToPhotos = 0
    var savedToFiles = 0
    /// The link dropped and is being brought back.
    var reconnecting = false
    /// Data goes through a router instead of straight across.
    var viaRouter = false
    /// The picture travels on screen. Settled at the start, so the screen never changes half way.
    var withDots = false
    /// Slow because this iPhone sits on a Wi-Fi network: worth telling the person.
    var suggestLeavingWiFi = false

    var fraction: Double {
        if phase == .done { return 1 }
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(transferred) / Double(totalBytes)))
    }

    /// Everything has arrived; the last photos are being saved.
    var isSaving: Bool { phase == .transferring && totalBytes > 0 && transferred >= totalBytes }

    var eta: Double? {
        guard speed > 50_000, phase == .transferring, !reconnecting else { return nil }
        return Double(max(0, totalBytes - transferred)) / speed
    }

    var isFinal: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

    var averageSpeed: Double {
        guard let start = startedAt else { return 0 }
        let seconds = (finishedAt ?? Date()).timeIntervalSince(start)
        return seconds > 0 ? Double(totalBytes) / seconds : 0
    }
}

struct IncomingRequest: Identifiable, Equatable {
    let id: String
    let senderName: String
    let files: [OfferFile]
    let totalBytes: Int64
}

/// Owns the current transfer and the "someone wants to send you files" question.
@MainActor
final class TransferCenter: ObservableObject {
    static let shared = TransferCenter()

    @Published var active: ActiveTransfer?
    @Published var incoming: IncomingRequest?
    @Published private(set) var history: [TransferRecord] = []
    @Published var notice: String?
    /// The picture shown while the current transfer runs.
    @Published var poster: Poster?

    private var sendSession: SendSession?
    private var receiveSession: ReceiveSession?
    private var pendingSession: ReceiveSession?
    private var decisionTimeout: DispatchWorkItem?
    private var ticker: Timer?
    private var meter = BarqSpeedMeter()
    private var slowSince: Date?

    private static let maxHistory = 100

    private init() {
        history = Self.loadHistory()
    }

    var isBusy: Bool {
        if pendingSession != nil { return true }
        if let active, !active.isFinal { return true }
        return false
    }

    // MARK: Sending

    func send(_ files: [OutgoingFile], to peer: PeerDevice) {
        send(files, target: .iphone(peer), name: peer.name, isAndroid: false)
    }

    func sendToAndroid(_ files: [OutgoingFile]) {
        guard let address = AndroidLink.shared.address else { return }
        send(files, target: .android(host: address.host, port: address.port, token: address.token),
             name: AndroidLink.shared.name, isAndroid: true)
    }

    private func send(_ files: [OutgoingFile], target: SendSession.Target, name: String, isAndroid: Bool) {
        guard !isBusy, !files.isEmpty else { return }
        let making = Poster.prepare(files)
        let session = SendSession(files: files, to: target, senderID: BarqSettings.shared.deviceID, senderName: BarqSettings.shared.displayName) {
            await making?.value.encoded
        }
        if case .iphone(let peer) = target {
            session.lookAgain = { await MainActor.run { PeerService.shared.peers.first { $0.id == peer.id } } }
        }
        ConnectionLog.add("send: \(files.count) files, \(session.totalBytes / 1_000_000) MB to \(isAndroid ? "an Android" : "an iPhone")")
        poster = nil
        Task {
            let made = await making?.value
            if self.sendSession === session { self.poster = made }
        }
        sendSession = session
        receiveSession = nil
        active = ActiveTransfer(direction: .sent, peerName: name, isAndroid: isAndroid, fileCount: files.count,
                                totalBytes: session.totalBytes, phase: .waiting)
        session.onStatus = { [weak self, weak session] status in
            Task { @MainActor in
                guard let self, let session, self.sendSession === session else { return }
                switch status {
                case .delivered: self.active?.delivered = true
                case .accepted: self.started()
                case .reconnecting(let on): self.active?.reconnecting = on
                case .route(let direct): self.active?.viaRouter = !direct
                }
            }
        }
        Task {
            do {
                let result = try await session.run()
                guard self.sendSession === session else { return }
                self.succeed(photos: result.savedToPhotos, files: result.savedToFiles)
            } catch {
                guard self.sendSession === session else { return }
                self.fail(error)
            }
        }
    }

    // MARK: Receiving

    func handleOffer(_ session: ReceiveSession) {
        let offer = session.offer
        ConnectionLog.add("receive: asked, \(offer.files.count) files")
        dropOlder(from: offer.senderID)
        if isBusy {
            ConnectionLog.add("receive: busy, so no")
            session.decline(.busy)
            return
        }
        if offer.totalBytes + 100 * 1024 * 1024 > FileStore.availableSpace() {
            session.decline(.space)
            notice = String(format: BarqL10n.text("%@ wanted to send %@, but this iPhone is full."),
                            offer.senderName, Format.bytes(offer.totalBytes))
            return
        }
        session.onEvent = { [weak self, weak session] event in
            Task { @MainActor in
                guard let self, let session else { return }
                self.handle(event, from: session)
            }
        }
        // This person scanned the Android's code, so its files are welcome.
        if AndroidLink.shared.trusts(offer.token) {
            receive(session, isAndroid: true)
            return
        }
        pendingSession = session
        let request = IncomingRequest(id: offer.sessionID, senderName: offer.senderName, files: offer.files, totalBytes: offer.totalBytes)
        incoming = request
        makeSureItShows(request)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.answer(accept: false) }
        }
        decisionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timeout)
    }

    /// The question that is really on the glass, as it says itself when it appears.
    var shownQuestion: String?
    /// Goes up when the question has to be drawn again.
    @Published private(set) var redraw = 0

    /// A question that nobody sees looks like an app that hangs. SwiftUI can forget to draw a screen when much
    /// changes in the same instant, so this looks, and draws it again if it isn't there.
    private func makeSureItShows(_ request: IncomingRequest) {
        Task {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard incoming?.id == request.id, shownQuestion != request.id else { return }
                guard UIApplication.shared.applicationState == .active else { continue }
                ConnectionLog.add("receive: the question did not appear, drawing again")
                redraw += 1
            }
        }
    }

    /// A phone sends one batch at a time. A new offer from it means its previous one is over, even if
    /// the goodbye never arrived, so the old one must not make this phone look busy.
    private func dropOlder(from senderID: String) {
        if let old = pendingSession, old.offer.senderID == senderID {
            decisionTimeout?.cancel()
            pendingSession = nil
            incoming = nil
            old.supersede()
        }
        if let old = receiveSession, old.offer.senderID == senderID, let active, !active.isFinal {
            receiveSession = nil
            stopTicker()
            BackgroundActivity.shared.end(success: false)
            self.active = nil
            old.supersede()
        }
    }

    func answer(accept: Bool) {
        decisionTimeout?.cancel()
        guard let session = pendingSession else { return }
        pendingSession = nil
        incoming = nil
        if accept {
            receive(session, isAndroid: false)
        } else {
            session.decline(.declined)
        }
    }

    private func receive(_ session: ReceiveSession, isAndroid: Bool) {
        receiveSession = session
        sendSession = nil
        poster = nil
        let (picture, name) = (session.offer.picture, session.offer.files.first?.name ?? "")
        Task {
            let made = await Task.detached(priority: .userInitiated) { Poster.received(picture, firstFile: name) }.value
            if self.receiveSession === session { self.poster = made }
        }
        active = ActiveTransfer(direction: .received, peerName: session.offer.senderName, isAndroid: isAndroid,
                                fileCount: session.offer.files.count, totalBytes: session.totalBytes, phase: .transferring)
        // Away from the screen's thread, so that "yes" leaves at once, whatever is being drawn.
        Task.detached(priority: .userInitiated) { await session.accept() }
        started()
    }

    private func handle(_ event: ReceiveSession.Event, from session: ReceiveSession) {
        if session === pendingSession {
            // The sender gave up before we answered.
            if case .failed = event {
                decisionTimeout?.cancel()
                pendingSession = nil
                incoming = nil
            }
            return
        }
        guard session === receiveSession else { return }
        switch event {
        case .reconnecting(let on): active?.reconnecting = on
        case .finished(let photos, let files): succeed(photos: photos, files: files)
        case .failed(let error): fail(error)
        }
    }

    /// How far the current transfer is right now, for the screen. Cheap enough to ask for every frame.
    var liveFraction: Double {
        guard let active else { return 0 }
        if active.phase == .done { return 1 }
        guard active.totalBytes > 0 else { return 0 }
        let raw = sendSession?.progress.value ?? receiveSession?.progress.value ?? 0
        return min(1, max(0, Double(max(raw, active.transferred)) / Double(active.totalBytes)))
    }

    // MARK: Lifecycle

    /// Stops the transfer and goes straight back: the person asked for it, so no error screen.
    func cancelActive() {
        let (sending, receiving) = (sendSession, receiveSession)
        sendSession = nil
        receiveSession = nil
        stopTicker()
        BackgroundActivity.shared.end(success: false)
        active = nil
        sending?.cancel()
        receiving?.cancel()
        clean(sending)
    }

    func dismissActive() {
        guard active?.isFinal ?? true else { return }
        clean(sendSession)
        active = nil
        sendSession = nil
        receiveSession = nil
    }

    /// Takes back the files of a send that failed, so they can be sent again without picking them again.
    func reclaimFiles() -> [OutgoingFile] {
        guard active?.isFinal ?? true else { return [] }
        let files = sendSession?.files ?? []
        active = nil
        sendSession = nil
        receiveSession = nil
        return files
    }

    private func started() {
        guard var current = active else { return }
        current.phase = .transferring
        current.withDots = DotPipeline.isReady
        current.startedAt = Date()
        active = current
        meter.reset()
        slowSince = nil
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        BackgroundActivity.shared.begin(title: current.direction == .sent
            ? String(format: BarqL10n.text("Sending to %@"), current.peerName)
            : String(format: BarqL10n.text("Receiving from %@"), current.peerName))
    }

    private func tick() {
        guard var current = active, current.phase == .transferring else { return }
        let raw = sendSession?.progress.value ?? receiveSession?.progress.value ?? 0
        let bytes = min(max(0, raw), current.totalBytes)
        meter.sample(bytes: bytes)
        current.transferred = max(current.transferred, bytes)
        current.speed = max(0, meter.bytesPerSecond)

        // Between iPhones, a joined Wi-Fi network steals radio time. If it is actually slow and
        // there is a lot left, show how to leave it. The transfer carries on either way.
        let slow = !current.isAndroid && !current.reconnecting && WiFiMonitor.shared.isOnWiFi && current.speed < 45_000_000
        if slow {
            slowSince = slowSince ?? Date()
            let left = Double(current.totalBytes - current.transferred) / max(current.speed, 100_000)
            if Date().timeIntervalSince(slowSince!) > 5, left > 20 { current.suggestLeavingWiFi = true }
        } else {
            slowSince = nil
            if !WiFiMonitor.shared.isOnWiFi { current.suggestLeavingWiFi = false }
        }
        active = current
        BackgroundActivity.shared.update(fraction: current.fraction,
                                         subtitle: "\(Format.bytes(current.transferred)) / \(Format.bytes(current.totalBytes)) · \(Format.speed(current.speed))")
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func succeed(photos: Int, files: Int) {
        stopTicker()
        guard var current = active else { return }
        current.phase = .done
        current.reconnecting = false
        current.suggestLeavingWiFi = false
        current.transferred = current.totalBytes
        current.finishedAt = Date()
        if current.startedAt == nil { current.startedAt = current.finishedAt }
        ConnectionLog.add(String(format: "done: %@, %.1f MB/s", current.direction == .sent ? "sent" : "received", current.averageSpeed / 1e6)
                          + (current.viaRouter ? ", through the router" : "") + (WiFiMonitor.shared.isOnWiFi ? ", on a Wi-Fi network" : ""))
        current.savedToPhotos = photos
        current.savedToFiles = files
        active = current
        BackgroundActivity.shared.end(success: true)
        // The transfer screen adds the success tap, at the moment the picture is whole.
        if !current.withDots { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        record(current, succeeded: true)
    }

    private func fail(_ error: Error) {
        stopTicker()
        BackgroundActivity.shared.end(success: false)
        ConnectionLog.add("failed: \(error)")
        guard var current = active, !current.isFinal else { return }
        current.phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        current.reconnecting = false
        current.finishedAt = Date()
        active = current
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if current.transferred > 0 { record(current, succeeded: false) }
    }

    /// Deletes the copies made for sending.
    private func clean(_ session: SendSession?) {
        guard let files = session?.files else { return }
        for folder in Set(files.map { $0.url.deletingLastPathComponent() }) where folder.path.hasPrefix(FileStore.outgoingRoot.path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: History

    private func record(_ transfer: ActiveTransfer, succeeded: Bool) {
        let seconds = (transfer.finishedAt ?? Date()).timeIntervalSince(transfer.startedAt ?? Date())
        addHistory(TransferRecord(direction: transfer.direction, channel: transfer.isAndroid ? .android : .iphone, peerName: transfer.peerName,
                                  fileCount: transfer.fileCount, totalBytes: succeeded ? transfer.totalBytes : transfer.transferred,
                                  seconds: max(seconds, 0.001), savedToPhotos: transfer.savedToPhotos,
                                  savedToFiles: transfer.savedToFiles, succeeded: succeeded))
    }

    func addHistory(_ entry: TransferRecord) {
        history.insert(entry, at: 0)
        if history.count > Self.maxHistory { history.removeLast(history.count - Self.maxHistory) }
        Self.saveHistory(history)
    }

    func clearHistory() {
        history = []
        Self.saveHistory(history)
    }

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("barq-history.json")
    }

    private static func loadHistory() -> [TransferRecord] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        return (try? JSONDecoder().decode([TransferRecord].self, from: data)) ?? []
    }

    private static func saveHistory(_ items: [TransferRecord]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }
}
