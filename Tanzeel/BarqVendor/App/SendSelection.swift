import PhotosUI
import SwiftUI

/// The files the person picked and hasn't sent yet.
@MainActor
final class SendSelection: ObservableObject {
    struct Preparing: Equatable {
        var done: Int
        var total: Int
    }

    @Published private(set) var files: [OutgoingFile] = []
    @Published private(set) var preparing: Preparing?
    private var folder: URL?
    private var work: Task<Void, Never>?

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    var summary: String { Format.summary(count: files.count, bytes: totalBytes, allMedia: files.allSatisfy(\.isMedia)) }

    /// Calls `then` once everything is ready to send.
    func add(media results: [PHPickerResult], then: @escaping () -> Void) {
        guard !results.isEmpty else { return }
        load(count: results.count, then: then) { folder in
            await PickLoader.load(media: results, into: folder) { done, total in
                self.preparing = Preparing(done: done, total: total)
            }
        }
    }

    func add(documents urls: [URL], then: @escaping () -> Void) {
        guard !urls.isEmpty else { return }
        load(count: urls.count, then: then) { folder in
            await Task.detached(priority: .userInitiated) { PickLoader.load(documents: urls, into: folder) }.value
        }
    }

    func addShared(_ url: URL) -> Bool {
        let folder = newFolder()
        guard let file = try? FileStore.importForSending(url, move: false, into: folder) else { return false }
        files = [file]
        return true
    }

    private func load(count: Int, then: @escaping () -> Void, using loader: @escaping (URL) async -> [OutgoingFile]) {
        clear()
        let folder = newFolder()
        preparing = Preparing(done: 0, total: count)
        work = Task {
            let loaded = await loader(folder)
            guard !Task.isCancelled else { return }
            files = loaded
            preparing = nil
            if !loaded.isEmpty { then() }
        }
    }

    private func newFolder() -> URL {
        let url = FileStore.newFolder(in: FileStore.outgoingRoot)
        folder = url
        return url
    }

    func restore(_ old: [OutgoingFile]) {
        clear()
        files = old
        folder = old.first?.url.deletingLastPathComponent()
    }

    /// Hands the files to a transfer, which deletes the copies when it is finished.
    func take() -> [OutgoingFile] {
        defer { files = []; folder = nil }
        return files
    }

    func clear() {
        work?.cancel()
        work = nil
        preparing = nil
        files = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    #if DEBUG
    func showDemo(_ demo: [OutgoingFile]) { files = demo }
    #endif
}
