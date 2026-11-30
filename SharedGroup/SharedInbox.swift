import Foundation

/// Hand-off between the Share extension and the app through the App Group.
/// The extension drops links here; the app picks them up when it becomes active.
enum SharedInbox {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    private static let key = "tanzeel.pendingLinks"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    static func enqueue(_ urls: [URL]) {
        guard let defaults, !urls.isEmpty else { return }
        var current = defaults.stringArray(forKey: key) ?? []
        current.append(contentsOf: urls.map(\.absoluteString))
        defaults.set(current, forKey: key)
    }

    static func drain() -> [URL] {
        guard let defaults else { return [] }
        let list = defaults.stringArray(forKey: key) ?? []
        guard !list.isEmpty else { return [] }
        defaults.removeObject(forKey: key)
        return list.compactMap { URL(string: $0) }
    }
}

/// Pulls http(s) links out of any text (one per line, or mixed with other words).
enum LinkExtractor {
    static func extract(from text: String) -> [URL] {
        var results: [URL] = []
        var seen = Set<String>()

        func append(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  url.host != nil else { return }
            if seen.insert(url.absoluteString).inserted { results.append(url) }
        }

        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in detector.matches(in: text, options: [], range: range) {
                if let url = match.url { append(url) }
            }
        }

        // Fallback for links the detector skips (e.g. very long signed URLs).
        if results.isEmpty {
            for token in text.components(separatedBy: .whitespacesAndNewlines) where !token.isEmpty {
                if let url = URL(string: token) { append(url) }
            }
        }
        return results
    }
}
