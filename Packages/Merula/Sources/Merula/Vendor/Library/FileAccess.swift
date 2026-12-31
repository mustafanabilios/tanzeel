import Foundation
import SahraCore

/// Keeps a file readable for as long as it is held.
nonisolated final class FileLease: @unchecked Sendable {
    let url: URL
    private let scope: URL?

    init(url: URL, scope: URL? = nil) {
        self.url = url
        self.scope = scope
    }

    deinit { scope?.stopAccessingSecurityScopedResource() }
}

nonisolated enum FileAccessError: Error { case missing, denied }

nonisolated enum AppFolders {
    /// Visible to people as "Merula" in the Files app.
    static var own: URL { URL.documentsDirectory }
    static var inbox: URL { own.appending(path: "Inbox", directoryHint: .isDirectory) }
    static var artwork: URL { made(URL.applicationSupportDirectory.appending(path: "Artwork", directoryHint: .isDirectory)) }
    static var subtitles: URL { made(URL.applicationSupportDirectory.appending(path: "Subtitles", directoryHint: .isDirectory)) }

    private static func made(_ url: URL) -> URL {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    /// Path of a file inside Merula's own folder. The container moves between installs, so only this part is stored.
    static func ownPath(of url: URL) -> String? {
        let root = own.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : nil
    }

    static func size(of folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
        var total: Int64 = 0
        while let url = files?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}

/// Turns a stored location back into a readable file.
nonisolated enum FileLocator {
    nonisolated struct Opened: Sendable {
        let lease: FileLease
        /// A bookmark that aged and should be stored again.
        let refreshedBookmark: Data?
    }

    @concurrent
    static func open(_ location: MediaLocation, folders: [UUID: Data]) async throws -> Opened {
        switch location {
        case .remote(let url): return Opened(lease: FileLease(url: url), refreshedBookmark: nil)
        case .ownFolder(let path): return try checked(FileLease(url: AppFolders.own.appending(path: path)))
        case .bookmark(let data):
            let (url, stale) = try resolve(data)
            let lease = FileLease(url: url, scope: url.startAccessingSecurityScopedResource() ? url : nil)
            return try checked(lease, refreshed: stale ? try? bookmark(for: url) : nil)
        case .linkedFolder(let id, let path):
            guard let data = folders[id] else { throw FileAccessError.missing }
            let (folder, _) = try resolve(data)
            return try checked(FileLease(url: folder.appending(path: path), scope: folder.startAccessingSecurityScopedResource() ? folder : nil))
        }
    }

    @concurrent
    static func openFolder(_ bookmark: Data) async throws -> FileLease {
        let (url, _) = try resolve(bookmark)
        return FileLease(url: url, scope: url.startAccessingSecurityScopedResource() ? url : nil)
    }

    static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func checked(_ lease: FileLease, refreshed: Data? = nil) throws -> Opened {
        // Files on a server or in iCloud can exist without being here yet; only a clear "no such file" is a miss.
        guard FileManager.default.fileExists(atPath: lease.url.path) else { throw FileAccessError.missing }
        return Opened(lease: lease, refreshedBookmark: refreshed)
    }

    private static func resolve(_ data: Data) throws -> (URL, Bool) {
        var stale = false
        do { return (try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale), stale) } catch { throw FileAccessError.missing }
    }
}
