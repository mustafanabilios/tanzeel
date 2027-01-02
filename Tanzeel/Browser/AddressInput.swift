import Foundation

/// What someone typed into the address field: an address, or words to search for.
enum AddressInput {
    /// `isGuess`: https was our idea. Some small servers only speak http, and get a second try that way.
    static func url(_ text: String) -> (url: URL, isGuess: Bool)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: text).flatMap { $0.host == nil ? nil : ($0, false) } }

        let place = String(text.prefix { !"/?#".contains($0) })
        let parts = place.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first.map(String.init), !host.isEmpty else { return nil }
        let hasPort = parts.count == 2 && Int(parts[1]).map { (1...65_535).contains($0) } == true
        guard parts.count == 1 || hasPort else { return nil }

        // A computer, a disk or a phone at home: they rarely speak https.
        if isLocal(host) || (hasPort && !host.contains(".")) { return URL(string: "http://" + text).map { ($0, false) } }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // ("2.5" or "iOS 26.1" is something to search for.)
        guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }), labels.last?.contains(where: \.isLetter) == true,
              let url = URL(string: "https://" + text), url.host != nil else { return nil }
        return (url, true)
    }

    private static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || [".local", ".lan", ".home", ".internal"].contains(where: host.hasSuffix) { return true }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false)
        return numbers.count == 4 && numbers.allSatisfy { Int($0).map { (0...255).contains($0) } == true }
    }

    static func search(_ text: String) -> URL? {
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: text)]
        return parts?.url
    }
}

/// Places to offer while someone types: their own sites first, then where they have been.
enum AddressSuggestions {
    static func find(_ text: String, sites: [HistoryEntry], history: [HistoryEntry], limit: Int = 5) -> [HistoryEntry] {
        func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
        let wanted = plain(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !wanted.isEmpty else { return Array(sites.prefix(limit)) }
        var seen: Set<URL> = []
        var found: [(entry: HistoryEntry, score: Int, order: Int)] = []
        for (order, entry) in (sites + history).enumerated() where seen.insert(entry.url).inserted {
            var host = plain(entry.url.host ?? "")
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let title = plain(entry.title)
            let score: Int
            if host.hasPrefix(wanted) { score = 4 }
            else if title.hasPrefix(wanted) || title.contains(" " + wanted) { score = 3 }
            else if host.contains(wanted) { score = 2 }
            else if title.contains(wanted) || (wanted.count > 2 && plain(entry.url.absoluteString).contains(wanted)) { score = 1 }
            else { continue }
            found.append((entry, score, order))
        }
        return found.sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }.prefix(limit).map(\.entry)
    }
}
