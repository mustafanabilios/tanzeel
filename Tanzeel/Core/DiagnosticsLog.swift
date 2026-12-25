import Foundation

/// A small on-device log of what the transfer engines did (no links, no file contents), so a
/// problem seen on a phone can be traced afterwards. Shared only when the user chooses to,
/// from Settings › Share diagnostics.
enum DiagnosticsLog {
    private static let queue = DispatchQueue(label: "tanzeel.diagnostics", qos: .utility)
    private static let limit = 1_500_000
    nonisolated(unsafe) private static var counts: [String: Int] = [:]

    static var url: URL { DownloadPaths.support.appendingPathComponent("diagnostics.log") }

    static func add(_ message: String) {
        let stamp = Date()
        queue.async {
            // Repetitive lines (per-sample notes) are capped per kind for each app run.
            let kind = String(message.prefix(24))
            let seen = counts[kind, default: 0]
            guard seen < 40 else { return }
            counts[kind] = seen + 1

            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate, .withFullTime, .withFractionalSeconds]
            // Never keep links (error descriptions can carry them).
            let clean = message.replacingOccurrences(of: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s,;}\)"']+"#,
                                                     with: "<link>", options: .regularExpression)
            let line = formatter.string(from: stamp) + " " + clean + "\n"
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            let end = (try? handle.seekToEnd()) ?? 0
            if end > UInt64(limit) {
                // Keep the newer half.
                try? handle.seek(toOffset: end / 2)
                let tail = (try? handle.readToEnd()) ?? Data()
                try? handle.truncate(atOffset: 0)
                try? handle.seek(toOffset: 0)
                try? handle.write(contentsOf: tail)
            }
            try? handle.write(contentsOf: data)
        }
    }

    /// A copy with a friendly name for the share sheet.
    static func exportCopy() -> URL? {
        queue.sync {}
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("Tanzeel-diagnostics.txt")
        try? FileManager.default.removeItem(at: copy)
        var text = "Tanzeel \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?") "
            + "(\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "?"))\n"
        if let body = try? String(contentsOf: url, encoding: .utf8) { text += body }
        // How the phones found each other: no names, file names or addresses in it.
        let barq = ConnectionLog.text
        if !barq.isEmpty { text += "\n--- Barq ---\n" + barq + "\n" }
        do {
            try text.write(to: copy, atomically: true, encoding: .utf8)
            return copy
        } catch {
            return nil
        }
    }
}
