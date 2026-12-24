import Foundation
import Network
import NetworkExtension
import UIKit

/// What the code on the Android's screen says: which network to join and where to connect.
/// barq://l?s=<network>&p=<password>&a=<address>&o=<port>&k=<key>&n=<name>
struct AndroidCode: Equatable {
    var ssid: String
    var password: String
    var hosts: [String]
    var port: UInt16
    var token: String
    var name: String

    init?(_ text: String) {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "barq", parts.host == "l" else { return nil }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] { values[item.name] = item.value }
        guard let hosts = values["a"]?.split(separator: ",").map(String.init), !hosts.isEmpty,
              let port = values["o"].flatMap(UInt16.init), port > 0,
              let token = values["k"], !token.isEmpty else { return nil }
        self.ssid = values["s"] ?? ""
        self.password = values["p"] ?? ""
        self.hosts = hosts
        self.port = port
        self.token = token
        self.name = values["n"].flatMap { $0.isEmpty ? nil : $0 } ?? "Android"
    }
}

/// The pairing with an Android phone. The Android creates its own 5 GHz network, this iPhone
/// joins it, and files go straight across: no router, no internet.
@MainActor
final class AndroidLink: ObservableObject {
    static let shared = AndroidLink()

    enum State: Equatable {
        case idle
        case joining
        case linked
        case lost            // trying to get it back
        case failed(String)
        case blocked         // Local Network is switched off for Barq in Settings
    }

    @Published private(set) var state = State.idle
    @Published private(set) var name = "Android"

    /// Where to send files while linked.
    private(set) var address: (host: String, port: UInt16, token: String)?

    private var code: AndroidCode?
    private var listener: NWListener?
    private var link: ControlLink?
    private var work: Task<Void, Never>?
    private var joinedNetwork: String?

    private init() {}

    var isActive: Bool { state == .joining || state == .linked || state == .lost }

    /// The key that lets this Android send files here without asking.
    func trusts(_ token: String?) -> Bool {
        guard let token, let code else { return false }
        return token == code.token
    }

    func connect(_ code: AndroidCode) {
        disconnect()
        self.code = code
        name = code.name
        state = .joining
        PeerService.shared.set(.off)
        work = Task { await self.run(code) }
    }

    func disconnect() {
        work?.cancel()
        work = nil
        link?.post(.cancel, EmptyMessage())
        link?.closeSoon()
        link = nil
        listener?.cancel()
        listener = nil
        address = nil
        code = nil
        state = .idle
        leaveNetwork()
    }

    /// Back from the background. iOS may have closed the listener without saying so, and then the Android
    /// couldn't send anything here. Pairing again takes a moment and brings a fresh one.
    func refresh() {
        guard state == .linked else { return }
        link?.close()
    }

    /// Forget networks left over from a crash, so the iPhone goes back to its own Wi-Fi.
    nonisolated static func forgetOldNetworks() {
        NEHotspotConfigurationManager.shared.getConfiguredSSIDs { names in
            names.forEach { NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: $0) }
        }
    }

    private func leaveNetwork() {
        guard let joinedNetwork else { return }
        // Let the goodbye leave first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: joinedNetwork)
        }
        self.joinedNetwork = nil
    }

    // MARK: Pairing

    private func run(_ code: AndroidCode) async {
        do {
            var port = try await startListener()
            var current = try await firstConnection(code, port: port)
            while !Task.isCancelled {
                link = current
                state = .linked
                await keepAlive(current)
                if Task.isCancelled { return }
                // Dropped. Quietly try to get it back; running transfers resume by themselves.
                state = .lost
                // The listener may have died with it, for example while Barq was in the background.
                if let fresh = try? await startListener() { port = fresh }
                guard let again = await reconnect(code, port: port) else {
                    if Task.isCancelled { return }
                    throw BarqError.connectionClosed
                }
                current = again
            }
        } catch {
            guard !Task.isCancelled else { return }
            var message = ""
            if error is JoinDenied {
                message = BarqL10n.text("Tap Join when the iPhone asks, so the phones can connect.")
            } else {
                message = (error as? BarqError)?.errorDescription ?? BarqError.noRoute.errorDescription ?? ""
            }
            listener?.cancel()
            listener = nil
            address = nil
            leaveNetwork()
            state = error is LocalNetworkDenied ? .blocked : .failed(message)
        }
    }

    private func firstConnection(_ code: AndroidCode, port: Int) async throws -> ControlLink {
        guard !code.ssid.isEmpty else {
            if let link = try await reach(code.hosts, code, port: port, seconds: 10) { return link }
            throw BarqError.noRoute
        }
        // A one-time join is what Apple recommends. Some iPhones ignore it while they sit on
        // another network, so if nothing answers, join again as a saved network.
        for joinOnce in [true, false] {
            try await join(code, once: joinOnce)
            if let link = try await reach([code.hosts[0]], code, port: port, seconds: joinOnce ? 9 : 16) { return link }
            if localNetworkDenied { throw LocalNetworkDenied() }
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: code.ssid)
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        // Last resort: both phones may already share a router. Slower, but it works.
        if code.hosts.count > 1, let link = try await reach(Array(code.hosts.dropFirst()), code, port: port, seconds: 6) { return link }
        throw BarqError.noRoute
    }

    private func reconnect(_ code: AndroidCode, port: Int) async -> ControlLink? {
        if let link = try? await reach(code.hosts, code, port: port, seconds: 8) { return link }
        guard !Task.isCancelled, !code.ssid.isEmpty else { return nil }
        try? await join(code, once: false)
        return try? await reach(code.hosts, code, port: port, seconds: 25)
    }

    private func join(_ code: AndroidCode, once: Bool) async throws {
        let config = NEHotspotConfiguration(ssid: code.ssid, passphrase: code.password, isWEP: false)
        config.joinOnce = once
        joinedNetwork = code.ssid
        do {
            try await NEHotspotConfigurationManager.shared.apply(config)
        } catch let error as NSError {
            guard error.domain == NEHotspotConfigurationErrorDomain else { return }
            if error.code == NEHotspotConfigurationError.userDenied.rawValue { throw JoinDenied() }
            // Anything else: the join may still have worked, so go on and try to connect.
        }
    }

    private struct JoinDenied: Error {}
    private struct LocalNetworkDenied: Error {}
    private var localNetworkDenied = false

    /// Keeps trying every address until one answers our hello. Time spent behind one of iOS's own
    /// questions ("Allow Barq to find devices…") doesn't count, so nobody has to hurry.
    private func reach(_ hosts: [String], _ code: AndroidCode, port: Int, seconds: TimeInterval) async throws -> ControlLink? {
        var left = seconds
        var last = Date()
        while left > 0 {
            for host in hosts {
                try Task.checkCancellation()
                let params = NetConfig.tcpParameters(peerToPeer: false)
                let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: code.port)!, using: params)
                let denied = Flag()
                connection.pathUpdateHandler = { if $0.unsatisfiedReason == .localNetworkDenied { denied.set() } }
                defer { localNetworkDenied = denied.isSet }
                do {
                    try await connection.startAndWait(queue: DispatchQueue(label: "barq.link"), timeout: 2)
                    let link = ControlLink(connection)
                    try await link.send(.hello, HelloMessage(version: NetConfig.protocolVersion, token: code.token, id: BarqSettings.shared.deviceID,
                                                             name: BarqSettings.shared.displayName, port: port))
                    let (type, body) = try await link.read()
                    if type == .helloOK {
                        name = (try? Wire.decode(HelloReply.self, body).name) ?? code.name
                        address = (host, code.port, code.token)
                        return link
                    }
                    link.close()
                    if type == .decline, let reason = try? Wire.decode(DeclineMessage.self, body).reason {
                        throw reason == .update ? BarqError.needsUpdate : BarqError.declined
                    }
                } catch let error as BarqError where error.isFinal {
                    connection.cancel()
                    if case .cancelled = error { continue }     // the attempt was cut short, not the person
                    throw error
                } catch {
                    connection.cancel()
                }
            }
            try await Task.sleep(nanoseconds: 350_000_000)
            if UIApplication.shared.applicationState == .active { left -= min(4, Date().timeIntervalSince(last)) }
            last = Date()
        }
        return nil
    }

    /// Returns when the link closes. Steady pings also stop iOS from leaving a network without internet.
    private func keepAlive(_ link: ControlLink) async {
        link.startHeartbeat()
        while let (type, _) = try? await link.read() {
            if type == .cancel {
                // The Android said goodbye.
                if self.link === link { disconnect() }
                break
            }
        }
        link.close()
    }

    /// Where the Android connects to send files here. No direct-link flag: that would slow everything down.
    private func startListener() async throws -> Int {
        self.listener?.cancel()
        let listener = try NWListener(using: NetConfig.tcpParameters(peerToPeer: false))
        listener.newConnectionHandler = { connection in
            IncomingRouter.handle(connection) { await TransferCenter.shared.handleOffer($0) }
        }
        self.listener = listener
        return try await withCheckedThrowingContinuation { cont in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.fire() { cont.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                case .failed(let error): if once.fire() { cont.resume(throwing: error) }
                case .cancelled: if once.fire() { cont.resume(throwing: BarqError.noRoute) }
                default: break
                }
            }
            listener.start(queue: DispatchQueue(label: "barq.link.listener"))
        }
    }

    #if DEBUG
    func showDemo(_ state: State, name: String) { self.state = state; self.name = name }
    #endif
}
