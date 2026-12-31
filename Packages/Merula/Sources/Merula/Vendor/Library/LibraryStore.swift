import Foundation
import Observation
import SahraCore
import SwiftData
import UIKit

nonisolated enum ImportProblem: Error, Equatable, Sendable {
    case notMedia(String)
    case unreadable(String)
    case badLink
}

/// The library: adding, recognising, refreshing and removing titles. Works on the main context;
/// everything slow happens elsewhere and comes back as plain values.
@Observable
final class LibraryStore {
    struct Progress: Equatable { var done: Int; var total: Int; var name: String }

    private(set) var progress: Progress?
    /// Shown once, then cleared by the view that presented it.
    var problem: ImportProblem?

    @ObservationIgnored let context: ModelContext
    /// A context does not keep its container alive, and using it afterwards crashes.
    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let artworkFinder: ArtworkFinder
    @ObservationIgnored private var inspectionQueue: [UUID] = []
    @ObservationIgnored private var inspectionTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?

    init(context: ModelContext, preferences: Preferences, artworkFinder: ArtworkFinder) {
        self.context = context
        container = context.container
        self.preferences = preferences
        self.artworkFinder = artworkFinder
    }

    // MARK: Lookup

    func item(_ id: UUID) -> MediaItem? {
        var request = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    func items(_ predicate: Predicate<MediaItem>? = nil) -> [MediaItem] {
        (try? context.fetch(FetchDescriptor(predicate: predicate))) ?? []
    }

    private func item(fingerprint: String) -> MediaItem? {
        var request = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.fingerprint == fingerprint })
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    var folderBookmarks: [UUID: Data] {
        let folders = (try? context.fetch(FetchDescriptor<LinkedFolder>())) ?? []
        return Dictionary(folders.map { ($0.id, $0.bookmark) }, uniquingKeysWith: { a, _ in a })
    }

    private func linkedFolder(_ id: UUID) -> LinkedFolder? {
        try? context.fetch(FetchDescriptor<LinkedFolder>(predicate: #Predicate { $0.id == id })).first
    }

    func save() {
        do { try context.save() } catch { Log.library.error("Saving failed: \(error.localizedDescription, privacy: .public)") }
    }

    /// Applies the position of a session that never got to close properly.
    func restore(_ checkpoint: PlaybackCheckpoint?) {
        guard let checkpoint, let item = self.item(checkpoint.id), checkpoint.position > item.position || checkpoint.date > (item.lastPlayedAt ?? .distantPast) else { return }
        item.position = checkpoint.position
        item.lastPlayedAt = checkpoint.date
        if checkpoint.duration > 0 { item.duration = checkpoint.duration }
        save()
        PlaybackCheckpoint.clear()
    }

    /// Finding a file again can take seconds when it lives on a drive or a server that is away, so the screen does not wait for it.
    func open(_ item: MediaItem) async throws -> FileLease {
        guard let location = item.location else { throw FileAccessError.missing }
        let id = item.id
        do {
            let opened = try await FileLocator.open(location, folders: folderBookmarks)
            // The entry may have been removed meanwhile.
            guard let item = self.item(id) else { throw FileAccessError.missing }
            if let fresh = opened.refreshedBookmark { item.location = .bookmark(fresh) }
            if item.isMissing { item.isMissing = false }
            return opened.lease
        } catch {
            if let item = self.item(id) {
                item.isMissing = true
                save()
            }
            throw error
        }
    }

    // MARK: Adding

    /// Adds files from the picker, a drop or another app. Nothing is copied.
    @discardableResult
    func add(_ urls: [URL]) async -> [MediaItem] {
        var added: [MediaItem] = []
        let subtitles = urls.filter { MediaExtensions.subtitle.contains($0.pathExtension.lowercased()) }
        let media = urls.filter { !subtitles.contains($0) }
        for (index, url) in media.enumerated() {
            if media.count > 1 { progress = Progress(done: index, total: media.count, name: url.lastPathComponent) }
            let scope = url.startAccessingSecurityScopedResource() ? url : nil
            defer { scope?.stopAccessingSecurityScopedResource() }
            do {
                added.append(try await register(url, inFolder: nil))
            } catch let failure as ImportProblem {
                problem = failure
            } catch {
                problem = .unreadable(url.lastPathComponent)
            }
        }
        for url in subtitles { await attach(url, to: added) }
        progress = nil
        save()
        startInspecting()
        return added
    }

    func addLink(_ text: String) throws -> MediaItem {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.contains("://") { cleaned = "https://" + cleaned }
        guard let url = URL(string: cleaned), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), host.contains(".") || host == "localhost" else { throw ImportProblem.badLink }
        if let known = items().first(where: { $0.location == .remote(url) }) { return known }
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let identity = FilenameParser.parse(name.count > 3 && name != "/" ? name : host)
        let item = MediaItem(title: identity.title, fileName: name, kind: identity.isEpisode ? .episode : .video, location: .remote(url))
        apply(identity, to: item)
        context.insert(item)
        save()
        return item
    }

    /// A file another app handed over. A copy in the inbox moves into Merula's folder instead of being copied again.
    func receive(_ url: URL) async -> MediaItem? {
        var target = url
        if let path = AppFolders.ownPath(of: url), path.hasPrefix("Inbox/") {
            let print = try? await Self.fingerprint(url)
            if let print, let known = self.item(fingerprint: print.fingerprint), (try? await open(known)) != nil {
                // The same video, shared again: keep the one that is already here.
                try? FileManager.default.removeItem(at: url)
                return known
            }
            target = Self.freeName(for: url.lastPathComponent, in: AppFolders.own)
            do { try FileManager.default.moveItem(at: url, to: target) } catch { target = url }
        }
        return await add([target]).first
    }

    private func register(_ url: URL, inFolder folder: (id: UUID, root: URL)?) async throws -> MediaItem {
        let name = url.lastPathComponent
        guard MediaExtensions.isMedia(url) || ContainerSniffer.sniff(fileAt: url) != .unknown else { throw ImportProblem.notMedia(name) }
        let location: MediaLocation
        if let path = AppFolders.ownPath(of: url) {
            location = .ownFolder(path: path)
            unignore(path)
        } else if let folder {
            location = .linkedFolder(id: folder.id, path: Self.relative(url, to: folder.root))
        } else {
            do { location = .bookmark(try FileLocator.bookmark(for: url)) } catch { throw ImportProblem.unreadable(name) }
        }
        let print = try? await Self.fingerprint(url)
        if let print, let known = self.item(fingerprint: print.fingerprint) {
            known.location = location
            known.isMissing = false
            if let folder { known.folderID = folder.id }
            return known
        }

        let identity = FilenameParser.parse(name)
        let isAudio = MediaExtensions.audio.contains(url.pathExtension.lowercased())
        let item = MediaItem(title: identity.title, fileName: name, kind: identity.kind(duration: 0, hasVideo: !isAudio), location: location)
        apply(identity, to: item)
        item.fingerprint = print?.fingerprint
        item.movieHash = print?.movieHash
        item.fileSize = print?.size ?? 0
        item.folderID = folder?.id
        context.insert(item)
        inspectionQueue.append(item.id)
        return item
    }

    private func apply(_ identity: MediaIdentity, to item: MediaItem) {
        item.year = identity.year
        guard identity.isEpisode else { return }
        item.seriesName = identity.title
        item.season = identity.season
        item.episode = identity.episode
        item.title = identity.episodeTitle ?? identity.title
    }

    /// Points an entry whose file moved at its new place.
    func relocate(_ item: MediaItem, to url: URL) async {
        let scope = url.startAccessingSecurityScopedResource() ? url : nil
        defer { scope?.stopAccessingSecurityScopedResource() }
        guard let bookmark = try? FileLocator.bookmark(for: url) else {
            problem = .unreadable(url.lastPathComponent)
            return
        }
        item.location = AppFolders.ownPath(of: url).map { .ownFolder(path: $0) } ?? .bookmark(bookmark)
        item.isMissing = false
        let print = try? await Self.fingerprint(url)
        if print?.fingerprint != item.fingerprint {
            item.fingerprint = print?.fingerprint
            item.movieHash = print?.movieHash
            item.fileSize = print?.size ?? 0
            item.provenEngine = nil
            inspectionQueue.append(item.id)
        }
        save()
        startInspecting()
    }

    // MARK: Folders

    func link(folder url: URL) async {
        let scope = url.startAccessingSecurityScopedResource() ? url : nil
        defer { scope?.stopAccessingSecurityScopedResource() }
        guard let bookmark = try? FileLocator.bookmark(for: url) else {
            problem = .unreadable(url.lastPathComponent)
            return
        }
        let folder = LinkedFolder(name: url.lastPathComponent, bookmark: bookmark)
        context.insert(folder)
        save()
        await sync(folder)
    }

    func unlink(_ folder: LinkedFolder) {
        let id = folder.id
        remove(items(#Predicate { $0.folderID == id }), deletingFiles: false)
        context.delete(folder)
        save()
    }

    /// Looks for new files in Merula's folder and in every linked one.
    func refresh() {
        guard syncTask == nil else { return }
        syncTask = Task {
            await syncOwnFolder()
            // One at a time by number: a folder can leave the library while another one is being read.
            for id in folderBookmarks.keys { if let folder = linkedFolder(id) { await sync(folder) } }
            queueUninspected()
            startInspecting()
            syncTask = nil
        }
    }

    func waitForRefresh() async { await syncTask?.value }

    private func syncOwnFolder() async {
        let found = await Self.mediaFiles(in: AppFolders.own)
        let known = Set(items().compactMap { item -> String? in if case .ownFolder(let path) = item.location { path } else { nil } })
        let ignored = ignoredPaths
        var moved: [URL] = []
        for url in found {
            guard let path = AppFolders.ownPath(of: url), !known.contains(path), !ignored.contains(path) else { continue }
            moved.append(url)
        }
        for url in moved { _ = try? await register(url, inFolder: nil) }
        if !moved.isEmpty { save() }
    }

    private func sync(_ folder: LinkedFolder) async {
        let id = folder.id
        // The folder may have been taken out of the library while a slow drive answered.
        guard let lease = try? await FileLocator.openFolder(folder.bookmark),
              linkedFolder(id) != nil else { return }
        let found = await Self.mediaFiles(in: lease.url)
        let entries = items(#Predicate { $0.folderID == id })
        let known = Dictionary(entries.compactMap { item -> (String, MediaItem)? in
            if case .linkedFolder(_, let path) = item.location { (path, item) } else { nil }
        }, uniquingKeysWith: { a, _ in a })
        let ignored = ignoredPaths
        let fresh = found.filter {
            let path = Self.relative($0, to: lease.url)
            return known[path] == nil && !ignored.contains("\(id)/\(path)")
        }
        for (index, url) in fresh.enumerated() {
            if fresh.count > 1 { progress = Progress(done: index, total: fresh.count, name: url.lastPathComponent) }
            _ = try? await register(url, inFolder: (id, lease.url))
            if index % 20 == 19 { save() }
        }
        progress = nil
        // An empty listing usually means the drive or server is away, not that everything was deleted.
        if !found.isEmpty {
            let present = Set(found.map { Self.relative($0, to: lease.url) })
            for (path, item) in known where !present.contains(path) { item.isMissing = true }
            for (path, item) in known where present.contains(path) && item.isMissing { item.isMissing = false }
        }
        save()
    }

    // MARK: Inspecting

    private func queueUninspected() {
        let waiting = items(#Predicate { !$0.isInspected && !$0.isMissing }).filter { !$0.isRemote }.map(\.id)
        inspectionQueue += waiting.filter { !inspectionQueue.contains($0) }
    }

    private func startInspecting() {
        guard inspectionTask == nil, !inspectionQueue.isEmpty else { return }
        inspectionTask = Task(priority: .utility) {
            while !inspectionQueue.isEmpty, !Task.isCancelled {
                let id = inspectionQueue.removeFirst()
                await inspect(id)
            }
            inspectionTask = nil
            if !inspectionQueue.isEmpty { startInspecting() }
        }
    }

    func waitForInspection() async { await inspectionTask?.value }

    private func inspect(_ id: UUID) async {
        guard let item = self.item(id), let lease = try? await open(item) else { return }
        let interval = Log.signposter.beginInterval("Inspect")
        defer { Log.signposter.endInterval("Inspect", interval) }
        do {
            let facts = try await MediaInspector.inspect(lease.url)
            // The entry may have been removed meanwhile.
            guard let item = self.item(id) else { return }
            apply(facts, to: item)
            if let artwork = facts.artwork, await ArtworkStore.shared.save(artwork, for: id) {
                self.item(id)?.hasArtwork = true
            } else if facts.hasVideo, let frame = await MediaInspector.thumbnail(of: lease.url, facts: facts),
                      await ArtworkStore.shared.save(frame, for: id) {
                self.item(id)?.hasArtwork = true
            }
        } catch {
            Log.library.notice("Nothing readable inside a file: \(error.localizedDescription, privacy: .public)")
            self.item(id)?.isInspected = true
        }
        save()
        await findArtworkOnline(id)
    }

    private func apply(_ facts: MediaFacts, to item: MediaItem) {
        item.container = facts.container
        item.duration = facts.duration
        item.width = facts.width
        item.height = facts.height
        item.frameRate = facts.frameRate
        item.videoCodec = facts.videoCodec
        item.dynamicRange = facts.dynamicRange
        item.audioTracks = facts.audioTracks
        item.subtitleTracks = facts.subtitleTracks
        item.isInspected = true
        let identity = FilenameParser.parse(item.fileName)
        item.kind = identity.kind(duration: facts.duration, hasVideo: facts.hasVideo)
        if item.kind == .audio {
            if let title = facts.title, !title.isEmpty { item.title = title }
            item.artist = facts.artist
            item.album = facts.album
        }
    }

    private func findArtworkOnline(_ id: UUID) async {
        guard preferences.library.findsArtworkOnline, artworkFinder.isConfigured, let item = self.item(id),
              item.kind == .movie || item.kind == .episode, !item.onlineArtworkChecked else { return }
        let match: ArtworkFinder.Match?
        // Offline or refused: ask again another day. "Nothing found" is an answer and is remembered.
        do { match = try await artworkFinder.find(for: item.identity) } catch { return }
        guard let item = self.item(id) else { return }
        item.onlineArtworkChecked = true
        if let match {
            item.overview = match.overview
            if item.kind == .movie { item.title = match.title } else { item.seriesName = match.title }
            item.year = item.year ?? match.year
            if let image = match.image, await ArtworkStore.shared.save(image, for: id) { self.item(id)?.hasArtwork = true }
        }
        save()
    }

    // MARK: Subtitle files

    /// Copies a subtitle next to the library, since it is small and the original may go away.
    @discardableResult
    func store(_ data: Data, named name: String, language: String?, origin: StoredSubtitle.Origin, reference: String? = nil,
               for item: MediaItem) throws -> StoredSubtitle {
        if let reference, let known = item.subtitleFiles.first(where: { $0.reference == reference }) { return known }
        let id = UUID()
        let ext = (name as NSString).pathExtension.lowercased()
        let folder = AppFolders.subtitles.appending(path: item.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stored = StoredSubtitle(id: id, fileName: "\(item.id.uuidString)/\(id.uuidString).\(ext.isEmpty ? "srt" : ext)", name: name,
                                    language: language, origin: origin, reference: reference)
        try data.write(to: AppFolders.subtitles.appending(path: stored.fileName), options: .atomic)
        item.subtitleFiles.append(stored)
        save()
        return stored
    }

    func delete(_ subtitle: StoredSubtitle, from item: MediaItem) {
        try? FileManager.default.removeItem(at: AppFolders.subtitles.appending(path: subtitle.fileName))
        item.subtitleFiles.removeAll { $0.id == subtitle.id }
        if item.subtitleChoice == .file(subtitle.id) { item.subtitleChoice = .off }
        if item.secondSubtitle == .file(subtitle.id) { item.secondSubtitle = .off }
        save()
    }

    /// A subtitle picked together with videos goes to the one it names.
    private func attach(_ url: URL, to candidates: [MediaItem]) async {
        let scope = url.startAccessingSecurityScopedResource() ? url : nil
        defer { scope?.stopAccessingSecurityScopedResource() }
        let pool = candidates.isEmpty ? items(#Predicate { $0.kindRaw != "audio" }) : candidates
        let owner = pool.first { !SidecarMatcher.matches(for: URL(filePath: "/" + $0.fileName), among: [url]).isEmpty }
            ?? (candidates.count == 1 ? candidates.first : nil)
        guard let owner, let data = try? Data(contentsOf: url) else {
            problem = .notMedia(url.lastPathComponent)
            return
        }
        let language = SidecarMatcher.matches(for: URL(filePath: "/" + owner.fileName), among: [url]).first?.language
        _ = try? store(data, named: url.lastPathComponent, language: language, origin: .imported, for: owner)
    }

    // MARK: Removing

    /// Takes titles out of the library. Files outside Merula are never touched.
    func remove(_ items: [MediaItem], deletingFiles: Bool) {
        for item in items {
            switch item.location {
            case .ownFolder(let path):
                if deletingFiles { try? FileManager.default.removeItem(at: AppFolders.own.appending(path: path)) } else { ignore(path) }
            case .linkedFolder(let id, let path): ignore("\(id)/\(path)")
            default: break
            }
            ArtworkStore.shared.remove(item.id)
            try? FileManager.default.removeItem(at: AppFolders.subtitles.appending(path: item.id.uuidString))
            context.delete(item)
        }
        save()
    }

    private var ignoredPaths: Set<String> { Set(UserDefaults.merula.stringArray(forKey: "library.ignored") ?? []) }
    private func ignore(_ path: String) { UserDefaults.merula.set(Array(ignoredPaths.union([path])), forKey: "library.ignored") }
    private func unignore(_ path: String) {
        guard ignoredPaths.contains(path) else { return }
        UserDefaults.merula.set(Array(ignoredPaths.subtracting([path])), forKey: "library.ignored")
    }

    func clearHistory() {
        for item in items() where item.lastPlayedAt != nil || item.position > 0 {
            item.lastPlayedAt = nil
            item.position = 0
            item.isWatched = false
            item.playCount = 0
        }
        save()
    }

    // MARK: Off the main thread

    @concurrent
    private nonisolated static func fingerprint(_ url: URL) async throws -> FileFingerprint.Result { try FileFingerprint.compute(fileAt: url) }

    @concurrent
    private nonisolated static func mediaFiles(in folder: URL) async -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        while let url = files.nextObject() as? URL {
            if !url.path.contains("/Documents/Inbox/"), Merula.plays(url), (try? url.resourceValues(forKeys: Set(keys)).isRegularFile) == true { found.append(url) }
        }
        return found
    }

    private nonisolated static func relative(_ url: URL, to root: URL) -> String {
        let base = root.standardizedFileURL.path + "/", path = url.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
    }

    private nonisolated static func freeName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }
}
