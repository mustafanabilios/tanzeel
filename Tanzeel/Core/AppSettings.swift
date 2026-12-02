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

    /// Parallel connections per server — the "acceleration" level of the piece engine.
    static var connectionsPerServer: Int {
        let value = UserDefaults.standard.integer(forKey: Keys.maxConnections)
        return min(16, max(1, value == 0 ? 8 : value))
    }

    static var liveActivityEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.liveActivity) }
    static var continuedProcessingEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.continuedProcessing) }
    static var autoCatchEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.autoCatch) }
    static var notificationsEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.notifications) }

    static var batchStartedAt: Date {
        get {
            let t = UserDefaults.standard.double(forKey: Keys.batchStartedAt)
            return t > 0 ? Date(timeIntervalSince1970: t) : .distantPast
        }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: Keys.batchStartedAt) }
    }
}
