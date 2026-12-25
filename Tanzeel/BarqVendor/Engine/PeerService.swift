import Foundation
import Network

/// Finds other iPhones and lets them find this one, over Wi-Fi and over Apple's direct link,
/// so no router is needed.
///
/// The direct link makes the radio hop between channels, which cripples ordinary Wi-Fi. So it is
/// only on while someone is on the Send or Receive screen, and always off for Android transfers.
@MainActor
final class PeerService: ObservableObject {
    static let shared = PeerService()

    enum Mode { case off, receive, send }

    @Published private(set) var peers: [PeerDevice] = []
    @Published private(set) var isVisible = false
    @Published private(set) var localNetworkDenied = false

    private(set) var mode = Mode.off
    private var listener: NWListener?
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "barq.peers")
    private var restart: DispatchWorkItem?
    private var portFailures = 0

    private init() {}

    func set(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        restart?.cancel()
        if mode != .receive { stopListener() }
        if mode != .send { stopBrowser() }
        switch mode {
        case .off: break
        case .receive: startListener()
        case .send: startBrowser()
        }
    }

    /// iOS closes the listening socket of an app that was away for a while, without telling it. The
    /// iPhone then still looks reachable to others but nothing arrives. So start fresh after every return.
    func refresh() {
        guard mode != .off else { return }
        stopListener()
        stopBrowser()
        retry(after: 0.2)
    }

    // MARK: Being found

    private func startListener() {
        guard listener == nil else { return }
        do {
            let params = NetConfig.tcpParameters(peerToPeer: true)
            params.allowLocalEndpointReuse = true
            // iOS sometimes keeps the fixed port taken for a moment after a restart. If it stays taken, any other works too.
            let port = portFailures < 3 ? NWEndpoint.Port(rawValue: NetConfig.peerPort)! : .any
            let listener = try NWListener(using: params, on: port)
            var txt = NWTXTRecord()
            txt["n"] = String(BarqSettings.shared.displayName.prefix(60))
            txt["i"] = BarqSettings.shared.deviceID
            txt["v"] = String(NetConfig.protocolVersion)
            let now = Int(Date().timeIntervalSince1970)
            txt["s"] = String(now)
            // A new name every time. Under the old name the other iPhone would answer itself from memory,
            // with the port and address from last time, and never ask this one.
            let name = "Barq-" + String(BarqSettings.shared.deviceID.prefix(8)) + "-" + String(now, radix: 36)
            listener.service = NWListener.Service(name: name, type: NetConfig.serviceType, domain: nil, txtRecord: txt.data)
            listener.newConnectionHandler = { connection in
                IncomingRouter.handle(connection) { await TransferCenter.shared.handleOffer($0) }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    self.listenerChanged(state)
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            portFailures += 1
            ConnectionLog.add("listen: could not start, \(error)")
            retry(after: 0.3)
        }
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
        isVisible = false
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            localNetworkDenied = false
            isVisible = true
            portFailures = 0
            ConnectionLog.add("listen: ready on \(listener?.port?.rawValue ?? 0)")
        case .waiting(let error):
            ConnectionLog.add("listen: waiting, \(error)")
            if Self.isDenied(error) { localNetworkDenied = true }
            if Self.isPortTaken(error) { tryAnotherPort() }
        case .failed(let error):
            ConnectionLog.add("listen: failed, \(error)")
            if Self.isDenied(error) { localNetworkDenied = true }
            if Self.isPortTaken(error) { return tryAnotherPort() }
            stopListener()
            retry()
        default:
            break
        }
    }

    private func tryAnotherPort() {
        portFailures += 1
        stopListener()
        retry(after: 0.1 * Double(min(portFailures, 3)))
    }

    private static func isPortTaken(_ error: NWError) -> Bool {
        if case .posix(let code) = error { return code == .EADDRINUSE }
        return false
    }

    // MARK: Finding others

    private func startBrowser() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: NetConfig.serviceType, domain: nil), using: params)
        let myID = BarqSettings.shared.deviceID
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [String: PeerDevice] = [:]
            for result in results {
                guard case .bonjour(let txt) = result.metadata, let id = txt["i"], id != myID else { continue }
                let name = txt["n"].flatMap { $0.isEmpty ? nil : $0 } ?? "iPhone"
                let direct = result.interfaces.first { NetConfig.isDirect($0) }
                let since = txt["s"].flatMap { Int($0) } ?? 0
                if let known = found[id], known.since > since || (known.since == since && direct == nil) { continue }
                found[id] = PeerDevice(id: id, name: name, endpoint: NWEndpointBox(endpoint: result.endpoint), direct: direct, since: since)
            }
            let sorted = found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            Task { @MainActor in
                guard let self, self.browser != nil else { return }
                self.peers = sorted
                ConnectionLog.add("look: " + (sorted.isEmpty ? "nobody" : sorted.map {
                    "\($0.id.prefix(4)) since \($0.since % 100_000)\($0.direct == nil ? "" : " direct")"
                }.joined(separator: ", ")) + " in \(results.count) answers")
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.localNetworkDenied = false
                case .waiting(let error):
                    if Self.isDenied(error) { self.localNetworkDenied = true }
                case .failed(let error):
                    if Self.isDenied(error) { self.localNetworkDenied = true }
                    self.stopBrowser()
                    self.retry()
                default:
                    break
                }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func stopBrowser() {
        browser?.cancel()
        browser = nil
        peers = []
    }

    private func retry(after delay: TimeInterval = 1.5) {
        restart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                switch self.mode {
                case .receive: self.startListener()
                case .send: self.startBrowser()
                case .off: break
                }
            }
        }
        restart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The person said no to "find devices on your local network".
    private static func isDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error, code == -65570 { return true }
        return false
    }

    #if DEBUG
    func showDemo(_ demo: [PeerDevice]) { peers = demo; isVisible = true }
    #endif
}
