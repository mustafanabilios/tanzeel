import Foundation

/// A link handed to the app by an extension, with the context needed to download it.
struct InboxEntry: Codable, Hashable {
    var url: String
    /// Referer, Cookie, User-Agent captured from the page.
    var headers: [String: String]?
    /// "file" (default) or "stream" (HLS .m3u8 → the app shows the quality picker).
    var kind: String?
    /// Page / video title, used to name stream downloads.
    var title: String?

    init(url: String, headers: [String: String]? = nil, kind: String? = nil, title: String? = nil) {
        self.url = url
        self.headers = headers
        self.kind = kind
        self.title = title
    }

    var isStream: Bool { kind == "stream" }
}

/// Hand-off between the extensions (Share, Safari) and the app through the App Group.
/// Extensions drop links here; the app picks them up when it becomes active.
enum SharedInbox {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    private static let key = "tanzeel.pendingLinks"
    private static let entriesKey = "tanzeel.pendingEntries"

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

    static func enqueue(entries: [InboxEntry]) {
        guard let defaults, !entries.isEmpty else { return }
        var current = storedEntries(in: defaults)
        for entry in entries where !current.contains(entry) {
            current.append(entry)
        }
        if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: entriesKey)
        }
    }

    /// Legacy plain links (as entries without a kind) followed by rich entries. Clears both.
    static func drainEntries() -> [InboxEntry] {
        guard let defaults else { return [] }
        var result = drain().map { InboxEntry(url: $0.absoluteString) }
        let stored = storedEntries(in: defaults)
        if !stored.isEmpty {
            defaults.removeObject(forKey: entriesKey)
            result.append(contentsOf: stored)
        }
        return result
    }

    private static func storedEntries(in defaults: UserDefaults) -> [InboxEntry] {
        guard let data = defaults.data(forKey: entriesKey) else { return [] }
        return (try? JSONDecoder().decode([InboxEntry].self, from: data)) ?? []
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
