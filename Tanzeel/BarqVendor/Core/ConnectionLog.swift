import Foundation

/// What happened between the phones lately, to find out why a send didn't arrive. Stays on this iPhone.
/// Never holds names, file names or addresses. Settings: touch and hold the version to copy it.
enum ConnectionLog {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let limit = 400
    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "MM-dd HH:mm:ss.SSS"
        return format
    }()
    private static var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("connections.log")
    }

    static func add(_ text: String) {
        lock.withLock {
            if lines.isEmpty { lines = old() }
            lines.append(clock.string(from: Date()) + " " + text)
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
            if let file { try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        }
    }

    static var text: String { lock.withLock { (lines.isEmpty ? old() : lines).joined(separator: "\n") } }

    private static func old() -> [String] {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }
}
