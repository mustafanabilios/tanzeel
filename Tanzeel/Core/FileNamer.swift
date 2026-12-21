import Foundation
import UniformTypeIdentifiers

/// Works out clean, unique file names for downloads.
enum FileNamer {
    static func initialName(for url: URL) -> String {
        let raw = url.lastPathComponent
        let decoded = raw.removingPercentEncoding ?? raw
        let cleaned = sanitize(decoded)
        if cleaned.isEmpty || cleaned == "/" || cleaned == "_" {
            return (url.host ?? "file") + "-file"
        }
        return cleaned
    }

    static func sanitize(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let joined = name.components(separatedBy: forbidden).joined(separator: "_")
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        let noLeadingDot = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        return fitted(noLeadingDot)
    }

    /// iOS file names are limited to 255 bytes, and an Arabic letter takes 2 bytes in UTF-8.
    /// Shortens the base name (never the extension) to fit within `maxBytes`.
    static func fitted(_ name: String, maxBytes: Int = 230) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let ns = name as NSString
        var ext = ns.pathExtension
        if ext.utf8.count > 16 { ext = "" } // not a real extension
        var base = ext.isEmpty ? name : ns.deletingPathExtension
        let budget = maxBytes - (ext.isEmpty ? 0 : ext.utf8.count + 1)
        while base.utf8.count > budget, !base.isEmpty { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespaces)
        return ext.isEmpty ? base : base + "." + ext
    }

    /// Decides the final name once the server response is known.
    static func finalName(current: String, isCustom: Bool, suggested: String?, mimeType: String?) -> String {
        var serverName: String?
        if let suggested {
            let clean = sanitize(suggested)
            if !clean.isEmpty, clean.lowercased() != "unknown" { serverName = clean }
        }

        let mimeExtension = mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
        let serverExtension = serverName.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 }
        let currentHasExtension = !(current as NSString).pathExtension.isEmpty

        if isCustom {
            if !currentHasExtension, let ext = serverExtension ?? mimeExtension {
                return current + "." + ext
            }
            return current
        }

        if let serverName, serverExtension != nil {
            return serverName
        }
        if !currentHasExtension, let ext = mimeExtension {
            return current + "." + ext
        }
        return serverName ?? current
    }

    /// "name.ext" → "name (1).ext" if it already exists.
    static func uniqueURL(in folder: URL, for name: String) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }

        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var counter = 1
        repeat {
            let newName = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            candidate = folder.appendingPathComponent(newName)
            counter += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}
