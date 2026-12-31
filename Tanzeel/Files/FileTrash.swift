import Foundation

/// Deleted files wait here for a few seconds, so one tap brings them back. Out of the Files app and off the lists meanwhile.
@MainActor
enum FileTrash {
    static let seconds = 7.0

    private struct Batch {
        var files: [(home: URL, kept: URL)] = []
        var rows: [DownloadManager.TakenRow] = []
    }
    private static var waiting: [UUID: Batch] = [:]

    private static var folder: URL { DownloadPaths.support.appendingPathComponent("Deleted", isDirectory: true) }

    // MARK: Deleting

    /// Files or folders of My Files, with the finished transfers that point at them.
    static func delete(_ urls: [URL]) {
        let manager = DownloadManager.shared
        var batch = Batch()
        let id = UUID()
        var problem: String?
        for url in urls {
            do {
                batch.files.append((url, try keep(url, in: id)))
            } catch {
                problem = error.localizedDescription
            }
        }
        if let problem { manager.post(tr("تعذّر الحذف", "Couldn't delete"), problem, isError: true) }
        guard !batch.files.isEmpty else { return }
        batch.rows = manager.takeRows(at: batch.files.map(\.home))
        // (After a problem the message stays; the files that went can still come back from the next one.)
        offer(batch, id, title: tr("انحذف", "Deleted"),
              message: batch.files.count == 1 ? batch.files[0].home.lastPathComponent : tr(ArabicCount.files(batch.files.count), "\(batch.files.count) files"),
              quietly: problem != nil)
    }

    /// A finished transfer, with its file or only from the list.
    static func delete(_ item: DownloadItem, withFile: Bool) {
        let manager = DownloadManager.shared
        var batch = Batch()
        let id = UUID()
        if withFile, let url = item.localURL, FileManager.default.fileExists(atPath: url.path) {
            do { batch.files.append((url, try keep(url, in: id))) } catch {
                manager.post(tr("تعذّر الحذف", "Couldn't delete"), error.localizedDescription, isError: true)
                return
            }
        }
        batch.rows = manager.takeRows([item.id])
        offer(batch, id, title: withFile ? tr("انحذف", "Deleted") : tr("انشال من القائمة", "Removed from the list"),
              message: item.fileName)
    }

    /// "Clear completed from list": the files stay where they are.
    static func clearList() {
        let batch = Batch(rows: DownloadManager.shared.takeFinished())
        guard !batch.rows.isEmpty else { return }
        offer(batch, UUID(), title: tr("انمسحت المكتملة من القائمة", "Completed files cleared from the list"),
              message: tr("ملفاتك بضلها في «ملفاتي»", "Your files stay in My Files"))
    }

    // MARK: The way back

    private static func offer(_ batch: Batch, _ id: UUID, title: String, message: String, quietly: Bool = false) {
        waiting[id] = batch
        if !quietly {
            DownloadManager.shared.post(title, message, isError: false, undo: { putBack(id) })
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard waiting.removeValue(forKey: id) != nil else { return }
            erase([folder.appendingPathComponent(id.uuidString)])
        }
    }

    private static func putBack(_ id: UUID) {
        guard let batch = waiting.removeValue(forKey: id) else { return }
        let manager = DownloadManager.shared
        manager.putBack(batch.rows)
        var problem: String?
        for file in batch.files {
            var home = file.home.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: home.path) { home = DownloadPaths.documents }
            let place = FileNamer.uniqueURL(in: home, for: file.home.lastPathComponent)
            do {
                try FileManager.default.moveItem(at: file.kept, to: place)
                if place.standardizedFileURL != file.home.standardizedFileURL { manager.fileMoved(from: file.home, to: place) }
            } catch {
                problem = error.localizedDescription
            }
        }
        if let problem {
            manager.post(tr("تعذّر إرجاع الملف", "Couldn't bring it back"), problem, isError: true)
        } else {
            erase([folder.appendingPathComponent(id.uuidString)])
        }
    }

    private static func keep(_ url: URL, in id: UUID) throws -> URL {
        // One folder for each file: two with the same name can be deleted together.
        let place = folder.appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let kept = place.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: kept)
        return kept
    }

    /// What was still waiting when the app was closed.
    static func empty() {
        let left = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if !left.isEmpty { erase(left) }
    }

    private static func erase(_ urls: [URL]) {
        Task.detached(priority: .utility) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }
}
