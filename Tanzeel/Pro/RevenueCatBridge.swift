import Foundation
import RevenueCat
import StoreKit

/// RevenueCat runs next to Tanzeel's native StoreKit 2 purchase flow, for analytics only
/// (revenue, trials, renewals, restores). `ProStore` still buys, finishes transactions and
/// decides what is unlocked, so the paywall and the A/B test behave exactly as before.
///
/// The public iOS SDK key comes from Info.plist (`RevenueCatAPIKey`, filled from the
/// `REVENUECAT_API_KEY` build setting that CI passes in). With no key (local runs, the
/// simulator, Codemagic) every call here does nothing.
enum RevenueCatBridge {
    private static let plistKey = "RevenueCatAPIKey"
    private static let backfillKey = "rc.backfillDone"
    nonisolated(unsafe) private static var configured = false

    /// Call once at launch, before `ProStore` starts listening for transactions.
    static func configure() {
        guard !configured else { return }
        let raw = Bundle.main.object(forInfoDictionaryKey: plistKey) as? String
        let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Only a public iOS SDK key (appl_...) is ever accepted, never a secret key.
        guard key.hasPrefix("appl_") else {
            note(key.isEmpty ? "off: no API key in this build" : "off: the key is not an iOS public SDK key")
            return
        }
        #if DEBUG
        Purchases.logLevel = .debug
        #else
        Purchases.logLevel = .warn
        #endif
        // The same keychain-backed id ProStore already sends as the StoreKit appAccountToken,
        // so a reinstall keeps the same RevenueCat customer.
        Purchases.configure(with: Configuration.Builder(withAPIKey: key)
            .with(appUserID: ExperimentStore.accountToken.uuidString)
            .with(purchasesAreCompletedBy: .myApp, storeKitVersion: .storeKit2)
            .build())
        configured = true
        Purchases.shared.attribution.setAttributes(["paywall_variant": ExperimentStore.variant.rawValue])
        note("on")
    }

    /// Tell RevenueCat about a purchase `ProStore` just made with StoreKit 2.
    /// Fire and forget: it never delays the unlock and never throws.
    static func record(_ result: Product.PurchaseResult) {
        guard configured else { return }
        Task.detached(priority: .utility) {
            do { _ = try await Purchases.shared.recordPurchase(result) } catch {
                note("record failed: \(error.localizedDescription)")
            }
        }
    }

    /// After a restore: post what this Apple ID owns to RevenueCat. Fire and forget.
    static func syncPurchases() {
        guard configured else { return }
        Task.detached(priority: .utility) {
            do { _ = try await Purchases.shared.syncPurchases() } catch {
                note("sync failed: \(error.localizedDescription)")
            }
        }
    }

    /// One time per install, for people who already own Pro: send their existing purchase to
    /// RevenueCat. Only runs when an entitlement is active, so it never asks anyone to sign in.
    static func backfillOnce() {
        guard configured, !UserDefaults.standard.bool(forKey: backfillKey) else { return }
        UserDefaults.standard.set(true, forKey: backfillKey)
        Task.detached(priority: .utility) {
            do { _ = try await Purchases.shared.syncPurchases() } catch {
                UserDefaults.standard.set(false, forKey: backfillKey)
                note("backfill failed: \(error.localizedDescription)")
            }
        }
    }

    private static func note(_ message: String) {
        DiagnosticsLog.add("RevenueCat \(message)")
        #if DEBUG
        print("[RevenueCat] \(message)")
        #endif
    }
}
