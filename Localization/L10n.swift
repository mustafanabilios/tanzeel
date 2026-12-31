import Foundation
import SwiftUI

/// App language: follows the system by default, or a choice made inside the app.
/// Stored in the App Group so the extensions use the same language.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case arabic = "ar"
    case english = "en"
    case spanish = "es"
    case portuguese = "pt"
    case french = "fr"
    case german = "de"
    case turkish = "tr"
    case indonesian = "id"

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .system: return tr("لغة الجهاز", "System")
        case .arabic: return "العربية"
        case .english: return "English"
        case .spanish: return "Español"
        case .portuguese: return "Português"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .turkish: return "Türkçe"
        case .indonesian: return "Bahasa Indonesia"
        }
    }
}

enum L10n {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    static let storageKey = "app.language"
    static let supported = AppLanguage.allCases.filter { $0 != .system }.map(\.rawValue)

    /// Shared store (falls back to the app's own defaults if the App Group isn't set up).
    static let defaults: UserDefaults = UserDefaults(suiteName: appGroupID) ?? .standard

    static var choice: AppLanguage {
        AppLanguage(rawValue: defaults.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Resolved language code: one of `supported`. Every text on the screen asks for it, so the answer is kept
    /// for as long as the choice is the same. (iOS restarts the app when the phone's own language changes.)
    static var current: String {
        let raw = defaults.string(forKey: storageKey) ?? ""
        kept.lock(); defer { kept.unlock() }
        if let last, last.raw == raw { return last.code }
        let code = resolve(raw)
        last = (raw, code)
        return code
    }
    private static let kept = NSLock()
    nonisolated(unsafe) private static var last: (raw: String, code: String)?

    static func resolve(_ raw: String) -> String {
        if supported.contains(raw) { return raw }
        let preferred = Bundle.preferredLocalizations(from: supported, forPreferences: Locale.preferredLanguages).first
        return preferred.flatMap { supported.contains($0) ? $0 : nil } ?? "en"
    }

    static var isArabic: Bool { current == "ar" }

    static func direction(for code: String) -> LayoutDirection {
        code == "ar" ? .rightToLeft : .leftToRight
    }

    static func locale(for code: String) -> Locale {
        Locale(identifier: code == "pt" ? "pt_BR" : code)
    }

    /// Pick the string for an explicit language (used by the Live Activity and onboarding).
    static func text(_ arabic: String, _ english: String, lang: String) -> String {
        switch lang {
        case "ar": return arabic
        case "en": return english
        default: return Translations.lookup(english, lang: lang) ?? english
        }
    }
}

/// Inline translation: `tr("مرحبا", "Hello")`. Arabic and English live in the code;
/// the other languages come from `tz-<lang>.json`, keyed by the English text
/// (`%@` marks an interpolated value).
func tr(_ arabic: String, _ english: String) -> String {
    L10n.text(arabic, english, lang: L10n.current)
}

enum Translations {
    private final class Table: @unchecked Sendable {
        let exact: [String: String]
        /// The words before and after the values rule out most templates without trying them.
        let templates: [(regex: NSRegularExpression, value: String, head: String, tail: String)]

        init(_ dict: [String: String]) {
            var exact: [String: String] = [:]
            var templates: [(regex: NSRegularExpression, value: String, head: String, tail: String)] = []
            for (key, value) in dict {
                if key.contains("%@") {
                    let words = key.components(separatedBy: "%@")
                    let pattern = "^" + words
                        .map { NSRegularExpression.escapedPattern(for: $0) }
                        .joined(separator: "(.*?)") + "$"
                    if let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) {
                        templates.append((regex, value, words[0], words[words.count - 1]))
                    }
                } else {
                    exact[key] = value
                }
            }
            self.exact = exact
            // Longer keys first, so the most specific template wins.
            self.templates = templates.sorted { $0.regex.pattern.count > $1.regex.pattern.count }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tables: [String: Table] = [:]

    private static func table(_ lang: String) -> Table? {
        lock.lock(); defer { lock.unlock() }
        if let t = tables[lang] { return t }
        guard let url = Bundle.main.url(forResource: "tz-\(lang)", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        let t = Table(dict)
        tables[lang] = t
        return t
    }

    static func lookup(_ english: String, lang: String) -> String? {
        guard let table = table(lang) else { return nil }
        if let hit = table.exact[english] { return hit }
        let range = NSRange(english.startIndex..., in: english)
        for (regex, value, head, tail) in table.templates {
            guard english.hasPrefix(head), english.hasSuffix(tail), let match = regex.firstMatch(in: english, range: range) else { continue }
            var out = value
            for i in 1..<match.numberOfRanges {
                guard let r = Range(match.range(at: i), in: english),
                      let slot = out.range(of: "%@") else { break }
                out.replaceSubrange(slot, with: String(english[r]))
            }
            return out
        }
        return nil
    }
}

/// Arabic counts change the word: ملف، ملفين، 3 ملفات، 11 ملف.
enum ArabicCount {
    static func files(_ count: Int) -> String {
        switch count {
        case 1: return "ملف"
        case 2: return "ملفين"
        default: return (3...10).contains(count % 100) ? "\(count) ملفات" : "\(count) ملف"
        }
    }
}
