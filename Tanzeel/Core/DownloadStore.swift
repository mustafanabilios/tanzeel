import Foundation

/// File-system locations used by the app.
enum DownloadPaths {
    /// Shown in the Files app under "On My iPhone › Tanzeel"
    /// (UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace).
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Private app state — never shown in Files.
    static var support: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tanzeel", isDirectory: true)
        ensure(url)
        return url
    }

    static var resumeDataFolder: URL {
        let url = support.appendingPathComponent("ResumeData", isDirectory: true)
        ensure(url)
        return url
    }

    static var stagingFolder: URL {
        let url = support.appendingPathComponent("Staging", isDirectory: true)
        ensure(url)
        return url
    }

    /// Pro private folder (not visible in Files).
    static var privateFolder: URL {
        let url = support.appendingPathComponent("Private", isDirectory: true)
        ensure(url)
        return url
    }

    static var stateFile: URL { support.appendingPathComponent("downloads.json") }

    static func resumeDataURL(for id: UUID) -> URL {
        resumeDataFolder.appendingPathComponent(id.uuidString + ".resume")
    }

    static func stagedURL(for id: UUID) -> URL {
        stagingFolder.appendingPathComponent(id.uuidString + ".download")
    }

    private static func ensure(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}

/// Persistence for the download list and the resume data blobs.
enum DownloadStore {
    /// One writer, so a list never lands on top of a newer one.
    private static let writer = DispatchQueue(label: "Tanzeel.store", qos: .utility)
    /// The list as it was when the app last started, for the day the newest one can't be read.
    private static var spareFile: URL { DownloadPaths.support.appendingPathComponent("downloads.previous.json") }

    /// A row that can't be read costs that row, not the whole list.
    private struct Row: Decodable {
        let item: DownloadItem?
        init(from decoder: Decoder) throws { item = try? DownloadItem(from: decoder) }
    }

    /// Nil when it isn't a list at all.
    static func read(_ data: Data) -> (items: [DownloadItem], lost: Int)? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let rows = try? decoder.decode([Row].self, from: data) else { return nil }
        let items = rows.compactMap(\.item)
        return (items, rows.count - items.count)
    }

    static func load() -> [DownloadItem] {
        let file = DownloadPaths.stateFile
        if let data = try? Data(contentsOf: file), let found = read(data) {
            if found.lost > 0 {
                DiagnosticsLog.add("list: \(found.lost) rows couldn't be read")
                setAside(file)
            } else if !found.items.isEmpty {
                writer.async { try? data.write(to: spareFile, options: [.atomic]) }
            }
            return found.items
        }
        if FileManager.default.fileExists(atPath: file.path) {
            DiagnosticsLog.add("list: couldn't be read, taking the one from the last start")
            setAside(file)
        }
        return (try? Data(contentsOf: spareFile)).flatMap(read)?.items ?? []
    }

    /// Never overwritten: what can't be read today may still be wanted.
    private static func setAside(_ file: URL) {
        let place = file.deletingLastPathComponent().appendingPathComponent("downloads.damaged.json")
        try? FileManager.default.removeItem(at: place)
        try? FileManager.default.copyItem(at: file, to: place)
    }

    /// On disk when it returns.
    static func save(_ items: [DownloadItem]) { writer.sync { write(items) } }

    /// Written beside the screen's work: a long list takes a while to put into words.
    static func saveSoon(_ items: [DownloadItem]) { writer.async { write(items) } }

    private static func write(_ items: [DownloadItem]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: DownloadPaths.stateFile, options: [.atomic])
    }

    static func saveResumeData(_ data: Data, for id: UUID) {
        try? data.write(to: DownloadPaths.resumeDataURL(for: id), options: [.atomic])
    }

    static func resumeData(for id: UUID) -> Data? {
        try? Data(contentsOf: DownloadPaths.resumeDataURL(for: id))
    }

    static func hasResumeData(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: DownloadPaths.resumeDataURL(for: id).path)
    }

    static func deleteResumeData(for id: UUID) {
        try? FileManager.default.removeItem(at: DownloadPaths.resumeDataURL(for: id))
    }

    /// Total size of the files in the downloads folder.
    static func usedSpace() -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: DownloadPaths.documents,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        return files.reduce(Int64(0)) { sum, url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { return sum }
            return sum + Int64(values?.fileSize ?? 0)
        }
    }
}
