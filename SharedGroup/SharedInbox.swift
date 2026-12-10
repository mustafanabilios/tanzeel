import Foundation
import Security

/// A link handed to the app by an extension, with the context needed to download it.
struct InboxEntry: Codable, Hashable {
    var url: String
    /// Referer, Cookie, User-Agent captured from the page.
    var headers: [String: String]?
    /// "file" (default) or "stream" (HLS .m3u8 or DASH .mpd → the app shows the quality picker).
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

/// Hand-off between the extensions and the app.
/// The extensions drop links here; the app picks them up when it becomes active.
///
/// Two stores, the app drains both:
/// - App Group defaults: used by TanzeelShare (has the App Group entitlement).
/// - Shared keychain items: used by TanzeelAction and TanzeelSafari, which only have a keychain access
///   group (`$(AppIdentifierPrefix)com.mustafanabil.tanzeel.inbox`). Keychain sharing
///   needs no App ID configuration, so its profile can be created fully by the API.
enum SharedInbox {
    static let appGroupID = "group.com.mustafanabil.tanzeel"
    private static let key = "tanzeel.pendingLinks"
    private static let entriesKey = "tanzeel.pendingEntries"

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

    /// Rich entries (headers, stream kind). Stored in the App Group when the process has it,
    /// otherwise in the shared keychain item (Safari extension: no App ID setup needed).
    static func enqueue(entries: [InboxEntry]) {
        guard !entries.isEmpty else { return }
        guard hasAppGroup, let defaults else {
            KeychainInbox.append(entries: entries)
            return
        }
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
        var result = drain().map { InboxEntry(url: $0.absoluteString) }
        for entry in KeychainInbox.drainEntries() where !result.contains(entry) {
            result.append(entry)
        }
        if let defaults {
            let stored = storedEntries(in: defaults)
            if !stored.isEmpty {
                defaults.removeObject(forKey: entriesKey)
                result.append(contentsOf: stored)
            }
        }
        return result
    }

    private static func storedEntries(in defaults: UserDefaults) -> [InboxEntry] {
        guard let data = defaults.data(forKey: entriesKey) else { return [] }
        return (try? JSONDecoder().decode([InboxEntry].self, from: data)) ?? []
    }
}

/// Generic-password items holding JSON arrays of pending links / entries.
/// No access group is passed: writes go to the first group in the entitlements
/// (the shared inbox group), and reads/deletes search every group the process has.
private enum KeychainInbox {
    private static let service = "com.mustafanabil.tanzeel.inbox"
    private static let linksAccount = "pendingLinks"
    private static let entriesAccount = "pendingEntries"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func read<T: Decodable>(_ account: String, as type: [T].Type) -> [T] {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let list = try? JSONDecoder().decode([T].self, from: data) else { return [] }
        return list
    }

    private static func write<T: Encodable>(_ account: String, _ list: [T]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query(account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func take<T: Codable>(_ account: String, as type: [T].Type) -> [T] {
        let list = read(account, as: type)
        if !list.isEmpty { SecItemDelete(query(account) as CFDictionary) }
        return list
    }

    // Plain links (Share / Action extensions)
    static func append(_ strings: [String]) {
        write(linksAccount, read(linksAccount, as: [String].self) + strings)
    }

    static func drain() -> [String] {
        take(linksAccount, as: [String].self)
    }

    // Rich entries with headers / kind (Safari extension)
    static func append(entries: [InboxEntry]) {
        var current = read(entriesAccount, as: [InboxEntry].self)
        for entry in entries where !current.contains(entry) { current.append(entry) }
        write(entriesAccount, current)
    }

    static func drainEntries() -> [InboxEntry] {
        take(entriesAccount, as: [InboxEntry].self)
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
