import Foundation
import Observation
import Security
import StoreKit
import UIKit
import UserNotifications

/// Which paywall a person sees. Assigned once per Apple ID / device and kept in the keychain,
/// so deleting and reinstalling the app doesn't move someone to the other group.
///
/// A: annual (7-day trial) · monthly · lifetime $29.99 — free tier with soft paywalls.
/// B: one lifetime purchase $9.99 — hard paywall for new installs.
///
/// No analytics: each group has its own product IDs, so App Store Connect's sales
/// reports show which group earns more.
enum PaywallVariant: String {
    case a = "A"
    case b = "B"
}

enum ProProduct {
    static let annual = "com.mustafanabil.tanzeel.pro.annual"
    static let monthly = "com.mustafanabil.tanzeel.pro.monthly"
    static let lifetimeA = "com.mustafanabil.tanzeel.pro.lifetime"
    static let lifetimeB = "com.mustafanabil.tanzeel.pro.lifetime.b"

    static let all = [annual, monthly, lifetimeA, lifetimeB]
    static func ids(for variant: PaywallVariant) -> [String] {
        variant == .a ? [annual, monthly, lifetimeA] : [lifetimeB]
    }
}

/// Synchronous view of the Pro state for code that can't await (the download engine,
/// settings defaults). Updated by `ProStore` whenever entitlements change.
enum ProAccess {
    private static let key = "pro.unlocked"
    private static let legacyKey = "pro.legacyUser"

    static var isPro: Bool {
        #if DEBUG
        if DemoDirector.isActive { return true }
        #endif
        return UserDefaults.standard.bool(forKey: key)
    }

    static func set(_ value: Bool) { UserDefaults.standard.set(value, forKey: key) }

    /// People who used Tanzeel before Pro existed never meet the hard paywall.
    static var isLegacyUser: Bool { UserDefaults.standard.bool(forKey: legacyKey) }
    static func markLegacy() { UserDefaults.standard.set(true, forKey: legacyKey) }

    /// Free tier limits.
    static let freeConnections = 4
    static let proConnections = 16
    static let freeSimultaneousFiles = 2
}

@MainActor
@Observable
final class ProStore {
    static let shared = ProStore()

    private(set) var products: [String: Product] = [:]
    private(set) var isPro = ProAccess.isPro
    private(set) var variant: PaywallVariant = ExperimentStore.variant
    private(set) var isLegacy = ProAccess.isLegacyUser
    /// TestFlight / sandbox: shows the tester switches in Settings.
    private(set) var isTestEnvironment = false
    private(set) var isLoading = false
    private(set) var purchaseError: String?
    /// Set to show the paywall from anywhere (the reason drives its headline).
    var presentedReason: PaywallReason?

    private var updates: Task<Void, Never>?

    private init() {}

    /// Call once at launch.
    func start() {
        detectLegacyUser()
        updates = Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refreshEntitlements()
            }
        }
        Task {
            await detectEnvironment()
            await loadProducts()
            await refreshEntitlements()
        }
    }

    /// The hard wall applies to new installs in group B that haven't bought yet.
    var needsHardPaywall: Bool {
        variant == .b && !isPro && !isLegacy
    }

    func product(_ id: String) -> Product? { products[id] }

    func loadProducts() async {
        guard products.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await Product.products(for: ProProduct.all)
            products = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        } catch {
            purchaseError = tr("تعذّر تحميل الأسعار. تحقق من الاتصال وحاول مرة أخرى.",
                               "Couldn't load prices. Check your connection and try again.")
        }
    }

    func purchase(_ id: String) async -> Bool {
        purchaseError = nil
        if products.isEmpty { await loadProducts() }
        guard let product = products[id] else {
            purchaseError = tr("المنتج غير متاح حالياً.", "This option isn't available right now.")
            return false
        }
        do {
            let result = try await product.purchase(options: [.appAccountToken(ExperimentStore.accountToken)])
            switch result {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    purchaseError = tr("تعذّر التحقق من عملية الشراء.", "The purchase couldn't be verified.")
                    return false
                }
                await transaction.finish()
                await refreshEntitlements()
                scheduleTrialReminder(for: transaction)
                return isPro
            case .userCancelled, .pending:
                return false
            @unknown default:
                return false
            }
        } catch {
            purchaseError = error.localizedDescription
            return false
        }
    }

    func restore() async {
        purchaseError = nil
        do { try await AppStore.sync() } catch {
            purchaseError = tr("تعذّرت الاستعادة. حاول لاحقاً.", "Restore failed. Please try again later.")
        }
        await refreshEntitlements()
        if !isPro {
            purchaseError = tr("لم نجد مشتريات سابقة على هذا الحساب.", "No previous purchases were found for this Apple ID.")
        }
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  ProProduct.all.contains(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            if let expiry = transaction.expirationDate, expiry < Date() { continue }
            unlocked = true
        }
        if testerProOverride == true { unlocked = true }
        if testerProOverride == false { unlocked = false }
        let changed = unlocked != isPro
        isPro = unlocked
        ProAccess.set(unlocked)
        if changed { DownloadManager.shared.proStatusChanged() }
    }

    // MARK: Tester switches (TestFlight / sandbox only)

    var testerProOverride: Bool? {
        get {
            guard isTestEnvironment, let v = UserDefaults.standard.object(forKey: "tester.proOverride") as? Bool else { return nil }
            return v
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "tester.proOverride")
            Task { await refreshEntitlements() }
        }
    }

    func setTesterVariant(_ value: PaywallVariant) {
        guard isTestEnvironment else { return }
        ExperimentStore.override(value)
        variant = value
    }

    func setTesterLegacy(_ legacy: Bool) {
        guard isTestEnvironment else { return }
        UserDefaults.standard.set(legacy, forKey: "pro.legacyUser")
        isLegacy = legacy
    }

    // MARK: Private

    private func detectEnvironment() async {
        if let result = try? await AppTransaction.shared, case .verified(let app) = result {
            isTestEnvironment = app.environment != .production
            // Production: people who first installed a build before Pro (build < 25) keep a soft paywall.
            if app.environment == .production, let build = Int(app.originalAppVersion), build < 25 {
                ProAccess.markLegacy()
                isLegacy = true
            }
        }
        #if DEBUG
        isTestEnvironment = true
        #endif
    }

    /// Anyone who finished onboarding before this version existed is a legacy user.
    private func detectLegacyUser() {
        let firstRunKey = "pro.firstRunSeen"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: firstRunKey) else { return }
        defaults.set(true, forKey: firstRunKey)
        if defaults.bool(forKey: OnboardingView.completedKey) || !DownloadStore.load().isEmpty {
            ProAccess.markLegacy()
            isLegacy = true
        }
    }

    /// One day before a free trial turns into a paid year, a local reminder.
    private func scheduleTrialReminder(for transaction: Transaction) {
        guard transaction.offer?.type == .introductory, let end = transaction.expirationDate else { return }
        let fire = end.addingTimeInterval(-24 * 3600)
        guard fire > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = tr("تجربة Pro تنتهي غداً", "Your Pro trial ends tomorrow")
        content.body = tr("إذا ما بدك تكمل، ألغِ من إعدادات Apple ID › الاشتراكات قبل الموعد.",
                          "If you don't want to continue, cancel in Settings › Apple ID › Subscriptions before then.")
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire),
            repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "pro.trial.reminder", content: content, trigger: trigger))
    }
}

/// Why the paywall opened — sets its headline.
enum PaywallReason: String, Identifiable {
    case onboarding, speed, simultaneous, schedule, unzip, vault, autoSort, refreshLink, settings, firstSuccess
    var id: String { rawValue }

    var headline: String {
        switch self {
        case .speed, .firstSuccess: return tr("اسحب السرعة كاملة", "Get the full speed")
        case .simultaneous: return tr("ملفات بلا حد بنفس الوقت", "Unlimited files at once")
        case .schedule: return tr("خلّي النقل يشتغل وقت ما بدك", "Transfers on your schedule")
        case .unzip: return tr("افتح ملفات ZIP داخل التطبيق", "Open ZIP files right here")
        case .vault: return tr("مجلد خاص بـ Face ID", "A private folder with Face ID")
        case .autoSort: return tr("ملفاتك مرتبة لحالها", "Files that sort themselves")
        case .refreshLink: return tr("الرابط انتهى؟ كمّل من مكانك", "Link expired? Keep going")
        case .onboarding, .settings: return tr("Tanzeel Pro", "Tanzeel Pro")
        }
    }
}

/// Group assignment + a stable account token, stored in the keychain.
enum ExperimentStore {
    private static let service = "com.mustafanabil.tanzeel.experiment"

    static var variant: PaywallVariant {
        if let raw = read("variant"), let v = PaywallVariant(rawValue: raw) { return v }
        let v: PaywallVariant = Bool.random() ? .a : .b
        write("variant", v.rawValue)
        return v
    }

    static func override(_ v: PaywallVariant) { write("variant", v.rawValue) }

    static var accountToken: UUID {
        if let raw = read("token"), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        write("token", id.uuidString)
        return id
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ account: String, _ value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
