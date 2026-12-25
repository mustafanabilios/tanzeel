import PhotosUI
import SwiftUI

/// The files the person picked and hasn't sent yet.
@MainActor
final class SendSelection: ObservableObject {
    struct Preparing: Equatable {
        var done: Int
        var total: Int
    }

    @Published private(set) var files: [OutgoingFile] = [] {
        didSet { Poster.prepare(files) }
    }
    @Published private(set) var preparing: Preparing?
    /// Something was picked but none of it could be read. Never go back to the buttons without a word.
    @Published var nothingCame = false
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
            await PickLoader.load(documents: urls, into: folder) { done, total in
                self.preparing = Preparing(done: done, total: total)
            }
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
            // The picker is still sliding away. Let it finish: a new screen in the middle of that can get lost.
            await Pickers.shared.closed()
            ConnectionLog.add("pick: \(loaded.count) of \(count) ready\(Task.isCancelled ? ", but not wanted any more" : "")")
            guard !Task.isCancelled else { return }
            files = loaded
            if loaded.isEmpty {
                preparing = nil
                nothingCame = true
                return
            }
            // One thing at a time. When the ring gave way to the two buttons in the very instant the screen
            // changed, SwiftUI kept the old screen: the files were ready, but nobody saw them. So the ring
            // stays until the next screen is there.
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            then()
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            preparing = nil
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
        if preparing != nil { preparing = nil }
        if !files.isEmpty { files = [] }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    #if DEBUG
    func showDemo(_ demo: [OutgoingFile]) { files = demo }
    #endif
}
