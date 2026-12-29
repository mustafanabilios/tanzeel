import Foundation

/// User preferences (also bound to the Settings screen with @AppStorage).
enum AppSettings {
    enum Keys {
        static let allowsCellular = "settings.allowsCellular"
        static let maxConnections = "settings.maxConnectionsPerHost"
        static let liveActivity = "settings.liveActivity"
        static let continuedProcessing = "settings.continuedProcessing"
        static let notifications = "settings.notifications"
        static let autoCatch = "settings.browserAutoCatch"
        static let batchStartedAt = "state.batchStartedAt"
        static let autoSort = "settings.autoSort"
        static let successfulTransfers = "state.successfulTransfers"
        static let firstSuccessShown = "state.firstSuccessShown"
        /// How many files transfer at the same time: 1 = one by one, 0 = all together.
        static let filesAtOnce = "settings.filesAtOnce"
        static let transferFirst = "state.transferFirstID"
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Keys.allowsCellular: true,
            Keys.maxConnections: 8,
            Keys.liveActivity: true,
            Keys.continuedProcessing: true,
            Keys.notifications: true,
            Keys.autoCatch: true
        ])
    }

    static var allowsCellular: Bool { UserDefaults.standard.bool(forKey: Keys.allowsCellular) }

    /// 1 = one file at a time, 2…5 = that many together, 0 = all together.
    static var filesAtOnce: Int { max(0, UserDefaults.standard.integer(forKey: Keys.filesAtOnce)) }

    /// Parallel connections per server — the "acceleration" level of the piece engine.
    static var connectionsPerServer: Int {
        let value = UserDefaults.standard.integer(forKey: Keys.maxConnections)
        let cap = ProAccess.isPro ? ProAccess.proConnections : ProAccess.freeConnections
        return min(cap, max(1, value == 0 ? 8 : value))
    }

    static var liveActivityEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.liveActivity) }
    static var continuedProcessingEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.continuedProcessing) }
    static var autoCatchEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.autoCatch) }
    static var notificationsEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.notifications) }
    /// Pro: put finished files in Videos / Audio / Documents / Archives / Images folders.
    static var autoSortEnabled: Bool { ProAccess.isPro && UserDefaults.standard.bool(forKey: Keys.autoSort) }

    static var batchStartedAt: Date {
        get {
            let t = UserDefaults.standard.double(forKey: Keys.batchStartedAt)
            return t > 0 ? Date(timeIntervalSince1970: t) : .distantPast
        }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: Keys.batchStartedAt) }
    }

    // MARK: Sites that limit parallel connections

    private static let hostLimitsKey = "hostConnectionLimits"

    /// Builds before 1.3.1 (31) could mistake a weak network for a site limiting connections and
    /// remember that. Forget those once; a site that really limits connections is detected again.
    static let clearedOldConnectionLimits: Bool = {
        // 48: one stray error answer used to be enough to slow a site down for good.
        let flag = "hostConnectionLimitsCleared48"
        guard !UserDefaults.standard.bool(forKey: flag) else { return false }
        UserDefaults.standard.set(true, forKey: flag)
        UserDefaults.standard.removeObject(forKey: hostLimitsKey)
        return true
    }()

    /// A busy evening isn't forever: full speed is tried again a day later.
    private static let hostLimitLifetime: TimeInterval = 24 * 60 * 60

    private static func hostLimits() -> [String: [Double]] {
        let all = (UserDefaults.standard.dictionary(forKey: hostLimitsKey) as? [String: [Double]]) ?? [:]
        let now = Date().timeIntervalSince1970
        return all.filter { $0.value.count == 2 && now - $0.value[1] < hostLimitLifetime }
    }

    /// The number of connections a site accepted in the last day (nil = no limit seen).
    static func connectionLimit(for host: String) -> Int? {
        hostLimits()[host.lowercased()].map { Int($0[0]) }
    }

    static func forgetConnectionLimit(for host: String) {
        var limits = hostLimits()
        limits[host.lowercased()] = nil
        UserDefaults.standard.set(limits, forKey: hostLimitsKey)
    }

    static func rememberConnectionLimit(_ limit: Int, for host: String) {
        var limits = hostLimits()
        let key = host.lowercased()
        limits[key] = [min(Double(limit), limits[key]?[0] ?? .infinity), Date().timeIntervalSince1970]
        if limits.count > 300 { limits = Dictionary(uniqueKeysWithValues: limits.prefix(300).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(limits, forKey: hostLimitsKey)
    }
}
