import Foundation
import Network
import UIKit

/// Shared rules that keep transfers moving, used by both engines (files and streams).
enum TransferHealth {
    /// A connection that was delivering bytes and has been silent this long is dead: replace it.
    static let quietConnection: TimeInterval = 15
    /// On a slow line a connection can legitimately pause much longer while the others move.
    static let quietConnectionOnSlowLine: TimeInterval = 45
    static let slowLine: Double = 300_000
    /// iOS itself retries a silent request after this long, also while the app is suspended.
    static let requestTimeout: TimeInterval = 45
    /// One odd answer is an accident; this many inside `refusalWindow` is the server pushing back.
    static let refusalsBeforeSlowingDown = 3
    static let refusalWindow: TimeInterval = 12
    /// Partial data smaller than this is cheaper to fetch again than to hand over.
    static let worthKeeping: Int64 = 32_000

    /// Whole transfer silent: 20 s, then a little more patience after each round.
    static func silenceLimit(round: Int) -> TimeInterval { min(60, 20 + Double(round) * 10) }

    /// How long one connection may be quiet. Only judged while others are moving: when all are
    /// quiet it's the network, and the whole-transfer rule above decides.
    static func quietLimit(speed: Double) -> TimeInterval {
        speed > slowLine ? quietConnection : quietConnectionOnSlowLine
    }

    /// Back-off before trying one failed part again. Someone looking at the screen never waits
    /// more than 15 seconds; in the background the system waits longer to save battery.
    static func retryDelay(attempt: Int, foreground: Bool) -> TimeInterval {
        let grown = min(foreground ? 15 : 60, pow(2, Double(min(max(attempt, 1), 7) - 1)))
        // Not all of them in the same instant again.
        return grown * Double.random(in: 0.8...1.2)
    }

    /// On screen, or behind an alert or Control Center (`.inactive`): anything but suspended.
    @MainActor static var inFront: Bool { UIApplication.shared.applicationState != .background }

    /// The clock of a request also runs while it waits in line for a free connection, so parts
    /// further back get more time — otherwise they'd "time out" before they even started.
    static func timeout(position: Int, connections: Int) -> TimeInterval {
        min(300, requestTimeout + 30 * Double(position / max(1, connections)))
    }

    static var reconnecting: String { tr("إعادة الاتصال…", "Reconnecting…") }
    static var offline: String { tr("بانتظار الإنترنت — بنكمل لحالنا", "Waiting for the internet — continues by itself") }
}

/// Knows whether there is a network, and says when it comes back so waiting parts start at once.
@MainActor
final class NetworkWatch {
    static let shared = NetworkWatch()
    private(set) var isOnline = true
    /// Low Data Mode is on for this network.
    private(set) var isConstrained = false
    var onBack: (() -> Void)?

    private let monitor = NWPathMonitor()
    private var lastInterface: NWInterface.InterfaceType?

    func start() {
        monitor.pathUpdateHandler = { path in
            let online = path.status != .unsatisfied
            let constrained = path.isConstrained
            let interface = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet].first { path.usesInterfaceType($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NetworkWatch.shared.update(online: online, interface: interface, constrained: constrained) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "tanzeel.network", qos: .utility))
    }

    private func update(online: Bool, interface: NWInterface.InterfaceType?, constrained: Bool) {
        if constrained != isConstrained { DiagnosticsLog.add("network: low data mode=\(constrained)") }
        isConstrained = constrained
        let cameBack = online && !isOnline
        let switched = online && isOnline && lastInterface != nil && interface != lastInterface
        if online != isOnline || switched {
            DiagnosticsLog.add("network: online=\(online) switched=\(switched)")
        }
        isOnline = online
        if online { lastInterface = interface }
        if cameBack || switched { onBack?() }
    }
}

/// Bytes arriving on every running segment, written from URLSession's queue and read on the
/// main actor. Lets the bar move inside a segment and shows which connections went silent.
final class SegmentMeter: @unchecked Sendable {
    struct Live {
        var written: Int64
        var expected: Int64
        var movedAt: TimeInterval
    }
    private let lock = NSLock()
    private var live: [UUID: [String: Live]] = [:]

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func move(_ tag: SegmentTag, written: Int64, expected: Int64) {
        lock.lock(); defer { lock.unlock() }
        live[tag.id, default: [:]][tag.meterKey] = Live(written: written, expected: expected, movedAt: Self.now)
    }

    func end(_ id: UUID, _ key: String) {
        lock.lock(); defer { lock.unlock() }
        live[id]?[key] = nil
    }

    func clear(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        live[id] = nil
    }

    func snapshot(_ id: UUID) -> [String: Live] {
        lock.lock(); defer { lock.unlock() }
        return live[id] ?? [:]
    }

    /// Time spent suspended isn't silence: start every clock again.
    func restartClocks() {
        lock.lock(); defer { lock.unlock() }
        let now = Self.now
        for id in live.keys { for key in live[id]!.keys { live[id]![key]!.movedAt = now } }
    }
}
