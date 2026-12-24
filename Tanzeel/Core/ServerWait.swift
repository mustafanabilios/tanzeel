import Foundation

/// `Retry-After`: how long a server wants to be left alone, as seconds or as a date.
enum RetryAfter {
    /// Asked again at least this often, whatever the server says.
    static let longest: TimeInterval = 60 * 60

    static func seconds(_ value: String?, serverDate: String? = nil, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        let wait: TimeInterval
        if let number = Double(value) {
            wait = number
        } else if let date = httpDate(value) {
            // Measured on the server's own clock: the phone's may be wrong.
            wait = date.timeIntervalSince(serverDate.flatMap(httpDate) ?? now)
        } else {
            return nil
        }
        guard wait.isFinite, wait > 0 else { return nil }
        return min(wait, longest)
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

/// Which servers asked for a break, and until when. Kept across launches, and respected by every
/// request: files, streams, the fast lane, retries, opening the app and a returning network.
@MainActor
enum ServerWait {
    enum Kind { case new, known, again }
    private struct Entry: Codable { var until: Date }
    private static let key = "state.serverWaits"
    private static var entries: [String: Entry] = {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return saved.filter { $0.value.until > Date() }
    }()

    private static func name(_ url: URL?) -> String? {
        guard let url, let host = url.host?.lowercased() else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    static func sameServer(_ a: URL?, _ b: URL?) -> Bool { name(a) != nil && name(a) == name(b) }

    static func until(_ url: URL?) -> Date? {
        guard let name = name(url), let entry = entries[name], entry.until > Date() else { return nil }
        return entry.until
    }

    /// `known`: other answers from the same moment. `again`: it asked, we waited, and it still
    /// finds us too busy.
    static func note(_ url: URL?, seconds: TimeInterval) -> Kind {
        guard let name = name(url) else { return .known }
        let until = Date().addingTimeInterval(seconds + 0.5)
        let old = entries[name]?.until
        entries[name] = Entry(until: max(until, old ?? until))
        UserDefaults.standard.set(try? JSONEncoder().encode(entries.filter { $0.value.until > Date() }), forKey: key)
        guard let old else { return .new }
        if old > Date() { return until.timeIntervalSince(old) > 2 ? .new : .known }
        return Date().timeIntervalSince(old) < 60 ? .again : .new
    }

    static func text(_ until: Date) -> String {
        guard until.timeIntervalSinceNow > 90 else {
            return tr("الموقع طلب استراحة قصيرة — بنكمل لحالنا", "The site asked for a short break — continues by itself")
        }
        let time = until.formatted(date: .omitted, time: .shortened)
        return tr("الموقع طلب ننتظر — بنكمل لحالنا الساعة \(time)", "The site asked us to wait — continues by itself at \(time)")
    }
}
