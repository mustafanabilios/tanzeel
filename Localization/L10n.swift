import Foundation
import SwiftUI

/// App language: follows the system by default, or a choice made inside the app.
/// Stored in the App Group so the share extension uses the same language.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case arabic = "ar"
    case english = "en"

    var id: String { rawValue }
}

enum L10n {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    static let storageKey = "app.language"

    /// Shared store (falls back to the app's own defaults if the App Group isn't set up).
    static let defaults: UserDefaults = UserDefaults(suiteName: appGroupID) ?? .standard

    static var choice: AppLanguage {
        AppLanguage(rawValue: defaults.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Resolved language code: "ar" or "en".
    static var current: String { resolve(choice.rawValue) }

    static func resolve(_ raw: String) -> String {
        switch raw {
        case "ar": return "ar"
        case "en": return "en"
        default:
            let preferred = Bundle.preferredLocalizations(from: ["en", "ar"],
                                                          forPreferences: Locale.preferredLanguages).first
            return preferred == "ar" ? "ar" : "en"
        }
    }

    static var isArabic: Bool { current == "ar" }

    static func direction(for code: String) -> LayoutDirection {
        code == "ar" ? .rightToLeft : .leftToRight
    }

    static func locale(for code: String) -> Locale {
        Locale(identifier: code == "ar" ? "ar" : "en")
    }

    /// Pick the string for an explicit language (used by the Live Activity and onboarding).
    static func text(_ arabic: String, _ english: String, lang: String) -> String {
        lang == "ar" ? arabic : english
    }
}

/// Inline translation: `tr("مرحبا", "Hello")`.
func tr(_ arabic: String, _ english: String) -> String {
    L10n.isArabic ? arabic : english
}
