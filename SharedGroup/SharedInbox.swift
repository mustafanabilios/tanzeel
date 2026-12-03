import Foundation
import Security

/// Hand-off between the extensions and the app.
/// The extensions drop links here; the app picks them up when it becomes active.
///
/// Two stores, the app drains both:
/// - App Group defaults: used by TanzeelShare (has the App Group entitlement).
/// - Shared keychain item: used by TanzeelAction, which only has a keychain access
///   group (`$(AppIdentifierPrefix)com.mustafanabil.tanzeel.inbox`). Keychain sharing
///   needs no App ID configuration, so its profile can be created fully by the API.
enum SharedInbox {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    private static let key = "tanzeel.pendingLinks"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// True only when this process really has the App Group entitlement
    /// (UserDefaults(suiteName:) succeeds even without it, writing to a private plist).
    private static var hasAppGroup: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    static func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let strings = urls.map(\.absoluteString)
        if hasAppGroup, let defaults {
            var current = defaults.stringArray(forKey: key) ?? []
            current.append(contentsOf: strings)
            defaults.set(current, forKey: key)
        } else {
            KeychainInbox.append(strings)
        }
    }

    static func drain() -> [URL] {
        var list: [String] = []
        if let defaults, let stored = defaults.stringArray(forKey: key), !stored.isEmpty {
            list += stored
            defaults.removeObject(forKey: key)
        }
        list += KeychainInbox.drain()
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }.compactMap { URL(string: $0) }
    }
}

/// A single generic-password item holding a JSON array of pending link strings.
/// No access group is passed: writes go to the first group in the entitlements
/// (the shared inbox group), and reads/deletes search every group the process has.
private enum KeychainInbox {
    private static let service = "com.mustafanabil.tanzeel.inbox"
    private static let account = "pendingLinks"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read() -> [String] {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    static func append(_ strings: [String]) {
        guard let data = try? JSONEncoder().encode(read() + strings) else { return }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func drain() -> [String] {
        let list = read()
        if !list.isEmpty { SecItemDelete(baseQuery as CFDictionary) }
        return list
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


/// Major streaming and social platforms where the app will not offer to save media.
/// Browsing still works; capture on ordinary sites is unchanged.
enum StreamingHostBlocklist {
    static let suffixes: [String] = [
        "youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com",
        "netflix.com",
        "spotify.com",
        "disneyplus.com",
        "primevideo.com",
        "hulu.com",
        "hbomax.com", "max.com",
        "tiktok.com", "tiktokcdn.com", "tiktokv.com",
        "instagram.com", "cdninstagram.com",
        "facebook.com", "fb.com", "fb.watch", "fbcdn.net",
        "twitter.com", "x.com", "twimg.com",
        "soundcloud.com", "sndcdn.com",
        "music.apple.com",
        "deezer.com",
        "vimeo.com"
    ]

    static func host(of url: URL) -> String? {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }

    static func isBlocked(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// True when this URL, or the page it was found on, is a blocked streaming/social host.
    static func isBlocked(_ url: URL, page: URL?) -> Bool {
        isBlocked(url) || (page.map(isBlocked) ?? false)
    }

    static var javaScriptArray: String {
        "[" + suffixes.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }
}
