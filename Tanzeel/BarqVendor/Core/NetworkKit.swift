import Foundation
import Network

/// Wraps an NWEndpoint so it can live inside Hashable models.
struct NWEndpointBox {
    let endpoint: NWEndpoint
}

/// Runs a block at most once, from any thread.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

/// Thread-safe byte counter, read by the UI a few times per second.
final class ByteCounter {
    private let lock = NSLock()
    private var _value: Int64 = 0

    func add(_ n: Int) {
        lock.lock(); _value += Int64(n); lock.unlock()
    }

    func set(_ n: Int64) {
        lock.lock(); _value = n; lock.unlock()
    }

    var value: Int64 {
        lock.lock(); defer { lock.unlock() }
        return _value
    }
}

/// Smooths instantaneous throughput into a stable number for display.
struct BarqSpeedMeter {
    private var lastBytes: Int64 = 0
    private var lastTime: CFAbsoluteTime = 0
    private(set) var bytesPerSecond: Double = 0

    mutating func reset(bytes: Int64 = 0) {
        lastBytes = bytes
        lastTime = CFAbsoluteTimeGetCurrent()
        bytesPerSecond = 0
    }

    mutating func sample(bytes: Int64) {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = now - lastTime
        guard dt >= 0.2 else { return }
        let instant = Double(bytes - lastBytes) / dt
        bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond * 0.7 + instant * 0.3
        lastBytes = bytes
        lastTime = now
    }
}

enum NetConfig {
    static let serviceType = "_barq._tcp"
    static let protocolVersion = 2
    /// Always the same port, so an address another iPhone remembers from last time is still right.
    static let peerPort: UInt16 = 47810
    /// The other phone answers a new connection within moments, even while its owner is still deciding.
    static let firstWordLimit: TimeInterval = 4
    /// How long to look for the other phone before saying it can't be reached.
    static let connectLimit: TimeInterval = 20
    /// Bytes per work unit. A segment is also the unit of retry.
    static let segmentSize = 4 * 1024 * 1024
    /// Unconfirmed bytes one data connection may have on the way.
    static let maxInFlight = 24 * 1024 * 1024
    static let pingInterval: TimeInterval = 1.5
    /// No word from the other phone for this long means the link is gone.
    static let silenceLimit: TimeInterval = 9
    /// How long a transfer waits for the link to come back before giving up.
    static let reconnectLimit: TimeInterval = 60
    /// Bytes per socket read/write.
    static let ioChunk = 1024 * 1024
    /// Parallel data connections per transfer.
    static let dataStreams = 4

    /// `peerToPeer` turns on Apple's direct iPhone-to-iPhone link. While it is on, the radio hops
    /// between channels and ordinary Wi-Fi slows to a crawl, so it must be off for Android transfers.
    static func tcpParameters(peerToPeer: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 15
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = peerToPeer
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }

    /// Apple's direct link shows up as awdl0 (or llw0).
    static func isDirect(_ interface: NWInterface?) -> Bool {
        guard let name = interface?.name else { return false }
        return name.hasPrefix("awdl") || name.hasPrefix("llw")
    }
}

extension NWConnection {
    /// Starts the connection and waits until it is ready.
    func startAndWait(queue: DispatchQueue, timeout: TimeInterval = 15) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            self.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume() }
                case .failed(let error):
                    if once.fire() { cont.resume(throwing: error) }
                case .waiting(let error):
                    // Nobody is listening there. Waiting won't help; asking again might.
                    if case .posix(let code) = error, code == .ECONNREFUSED, once.fire() {
                        self.cancel()
                        cont.resume(throwing: error)
                    }
                case .cancelled:
                    if once.fire() { cont.resume(throwing: BarqError.cancelled) }
                default:
                    break
                }
            }
            self.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    self.cancel()
                    cont.resume(throwing: BarqError.noRoute)
                }
            }
        }
    }

    func sendData(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    /// True when this connection runs over Apple's direct iPhone-to-iPhone link.
    var isDirect: Bool { NetConfig.isDirect(currentPath?.availableInterfaces.first) }

    /// Returns nil when the remote side closed the stream. `min` batches small arrivals together.
    func receiveChunk(min: Int = 1, max: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            self.receive(minimumIncompleteLength: min, maximumLength: max) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    func receiveExactly(_ count: Int) async throws -> Data {
        var out = Data()
        out.reserveCapacity(count)
        while out.count < count {
            guard let chunk = try await receiveChunk(min: Swift.min(count - out.count, 65_536), max: count - out.count) else {
                throw BarqError.connectionClosed
            }
            out.append(chunk)
        }
        return out
    }
}

// MARK: - Binary helpers

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    func readBE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        let size = MemoryLayout<T>.size
        let start = startIndex + offset
        for i in 0..<size {
            value = (value << 8) | T(self[start + i])
        }
        return value
    }
}

/// Small helper to read the device's local IPv4 addresses (Wi-Fi and Personal Hotspot).
enum LocalAddress {
    struct Entry {
        let interface: String
        let address: String
    }

    static func all() -> [Entry] {
        var result: [Entry] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(bitPattern: current.pointee.ifa_flags)
            if let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
                let name = String(cString: current.pointee.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254") {
                        result.append(Entry(interface: name, address: ip))
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    /// Prefers the Personal Hotspot bridge, then Wi-Fi.
    static func best() -> Entry? {
        let entries = all()
        if let hotspot = entries.first(where: { $0.interface.hasPrefix("bridge") }) { return hotspot }
        if let wifi = entries.first(where: { $0.interface == "en0" }) { return wifi }
        return entries.first(where: { $0.interface.hasPrefix("en") })
    }
}

/// A thread-safe one-way switch.
final class Flag {
    private let lock = NSLock()
    private var on = false
    var isSet: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}
