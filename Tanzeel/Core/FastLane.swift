import Foundation

/// Extra connections that run only while the app is open.
///
/// Every missing part always stays queued in the system's background session too, so leaving the
/// app (or iOS closing it) loses nothing: the background queue simply carries on. Whichever copy
/// of a part arrives first is kept and the other one is cancelled.
///
/// The connections are spread over several sessions on purpose. Most servers speak HTTP/2 or
/// HTTP/3, where one session puts all its requests on a single connection — and a single
/// connection slows right down when a weak signal loses a packet. Separate sessions mean separate
/// connections, which together take a much bigger share of the line.
final class FastPool {
    static let firstLane = 10
    private static let count = 8
    private let delegate: URLSessionDownloadDelegate
    private var sessions: [URLSession] = []
    private var turn = 0

    init(delegate: URLSessionDownloadDelegate) { self.delegate = delegate }

    /// The next session in turn, and its lane number (used to tell its tasks apart).
    func next() -> (session: URLSession, lane: Int) {
        if sessions.isEmpty {
            sessions = (0..<Self.count).map { _ in
                let config = URLSessionConfiguration.default
                config.urlCache = nil
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.httpMaximumConnectionsPerHost = 3
                config.timeoutIntervalForRequest = 20
                config.networkServiceType = .responsiveData
                config.waitsForConnectivity = false
                return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            }
        }
        turn = (turn + 1) % sessions.count
        return (sessions[turn], Self.firstLane + turn)
    }
}

/// A site that turns the extra connections away gets a rest from them.
struct FastLaneManners {
    private var strikes = 0
    private var restUntil: TimeInterval = 0
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var isWelcome: Bool { Self.now >= restUntil }
    mutating func refused() {
        strikes += 1
        if strikes >= 3 {
            strikes = 0
            restUntil = Self.now + 90
        }
    }
    mutating func accepted() { strikes = 0 }
}

extension AppSettings {
    static let turboKey = "settings.turbo"
    /// Turbo: extra connections while the app is open, as long as they bring more (Pro);
    /// `TurboGovernor` decides how many, up to `turboConnections`.
    static var turboEnabled: Bool { ProAccess.isPro && UserDefaults.standard.bool(forKey: turboKey) && UserDefaults.standard.integer(forKey: SpeedLimiter.key) == 0 }
    static let turboConnections = 16
    /// Extra connections for the part someone is about to watch, for everyone.
    static let playbackConnections = 3
}
