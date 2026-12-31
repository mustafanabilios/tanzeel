import Foundation

nonisolated enum WebError: Error, Equatable, Sendable {
    case offline
    case limitReached(retryAfter: TimeInterval?)
    case unauthorized
    case server(Int)
}

/// Small HTTPS requests with one set of errors.
nonisolated enum Web {
    static func data(for request: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut, .cannotFindHost, .cannotConnectToHost].contains(error.code)
                ? WebError.offline : WebError.server(error.errorCode)
        }
        guard let http = response as? HTTPURLResponse else { return data }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw WebError.unauthorized
        case 406, 429: throw WebError.limitReached(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        default: throw WebError.server(http.statusCode)
        }
    }
}

/// Keys for online services. A person's own key in the Keychain wins over the one the build was given.
/// Nothing is written in the source: builds receive theirs from GitHub secrets.
nonisolated enum ServiceKey: String, CaseIterable, Sendable {
    case openSubtitles = "OpenSubtitlesAPIKey"
    case subDL = "SubDLAPIKey"
    case tmdb = "TMDBAccessToken"

    var value: String? { personal ?? bundled }
    var personal: String? { Keychain.read(rawValue).flatMap { $0.isEmpty ? nil : $0 } }
    private var bundled: String? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: rawValue) as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("$(") ? nil : trimmed
    }
}

nonisolated enum Keychain {
    static func read(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty value deletes the entry.
    @discardableResult
    static func write(_ value: String, _ account: String) -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        guard !value.isEmpty else { return true }
        var query = base(account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.mustafanabil.sahra", kSecAttrAccount as String: account]
    }
}
