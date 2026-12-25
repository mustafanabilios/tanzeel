import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Apple's photo and file pickers.
///
/// They are shown with UIKit and their answer comes to an object that always exists. Inside a SwiftUI sheet
/// the Files picker closes itself first and answers afterwards. By then SwiftUI has thrown away whoever was
/// supposed to hear the answer, and the chosen files were lost, most of the time but not always.
@MainActor
final class Pickers: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    static let shared = Pickers()

    private var onPhotos: (([PHPickerResult]) -> Void)?
    private var onFiles: (([URL]) -> Void)?

    /// Original files: HEIC stays HEIC, 4K stays 4K.
    func photos(_ done: @escaping ([PHPickerResult]) -> Void) {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 0
        config.filter = .any(of: [.images, .videos, .livePhotos])
        config.preferredAssetRepresentationMode = .current
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        onPhotos = done
        show(picker)
    }

    /// Without a copy made by iOS: the answer comes at once, however big the files are, and Barq shows how
    /// far it is with getting them.
    func files(_ done: @escaping ([URL]) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        onFiles = done
        show(picker)
    }

    /// Waits until nothing covers the app any more, but never for long.
    func closed() async {
        for _ in 0..<60 {
            if !BarqHost.isPickerOpen { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private func show(_ picker: UIViewController) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        // A quick second tap on the button.
        if top is PHPickerViewController || top is UIDocumentPickerViewController { return ConnectionLog.add("pick: a picker is open already") }
        ConnectionLog.add("pick: \(picker is PHPickerViewController ? "photos" : "files") shown on \(top.map { String(describing: type(of: $0)).prefix(40) } ?? "nothing")")
        top?.present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        MainActor.assumeIsolated {
            let done = onPhotos
            onPhotos = nil
            ConnectionLog.add("pick: \(results.count) photos chosen\(done == nil ? ", nobody is listening" : "")")
            picker.dismiss(animated: true)
            done?(results)
        }
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        MainActor.assumeIsolated {
            let done = onFiles
            onFiles = nil
            ConnectionLog.add("pick: \(urls.count) files chosen\(done == nil ? ", nobody is listening" : "")")
            done?(urls)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        MainActor.assumeIsolated {
            ConnectionLog.add("pick: files cancelled")
            onFiles = nil
        }
    }
}

/// Turns picker results into local files ready to send.
enum PickLoader {
    static func load(media results: [PHPickerResult], into folder: URL,
                     progress: @escaping @MainActor (Int, Int) -> Void) async -> [OutgoingFile] {
        var files: [OutgoingFile] = []
        for (index, result) in results.enumerated() {
            await MainActor.run { progress(index, results.count) }
            if let file = await loadOne(result.itemProvider, into: folder) {
                files.append(file)
            }
        }
        return files
    }

    static func load(documents urls: [URL], into folder: URL,
                     progress: @escaping @MainActor (Int, Int) -> Void) async -> [OutgoingFile] {
        // Permission for all of them first, before iOS can take it back.
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        var files: [OutgoingFile] = []
        for (index, url) in urls.enumerated() {
            await MainActor.run { progress(index, urls.count) }
            if let file = await loadOne(url, into: folder) { files.append(file) }
        }
        return files
    }

    /// Asks for the file the polite way, which also downloads it if it is only in iCloud.
    private static func loadOne(_ url: URL, into folder: URL) async -> OutgoingFile? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var file: OutgoingFile?
                var problem: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &problem) { ready in
                    file = try? FileStore.importForSending(ready, preferredName: url.lastPathComponent, move: false, into: folder)
                }
                if file == nil { file = try? FileStore.importForSending(url, move: false, into: folder) }
                cont.resume(returning: file)
            }
        }
    }

    private static func pickType(_ provider: NSItemProvider) -> String? {
        let types = provider.registeredTypeIdentifiers
        // Still photos (including the photo part of a Live Photo) first, then videos.
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let image = types.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            return image
        }
        if let movie = types.first(where: { UTType($0)?.conforms(to: .movie) == true }) {
            return movie
        }
        return types.first
    }

    private static func loadOne(_ provider: NSItemProvider, into folder: URL) async -> OutgoingFile? {
        guard let typeID = pickType(provider) else { return nil }
        if let file = await loadOne(provider, typeID, into: folder) { return file }
        // The first try fails now and then, for example while a photo is still coming from iCloud.
        try? await Task.sleep(nanoseconds: 500_000_000)
        if let file = await loadOne(provider, typeID, into: folder) { return file }
        for other in provider.registeredTypeIdentifiers where other != typeID {
            if let file = await loadOne(provider, other, into: folder) { return file }
        }
        return nil
    }

    private static func loadOne(_ provider: NSItemProvider, _ typeID: String, into folder: URL) async -> OutgoingFile? {
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { (cont: CheckedContinuation<OutgoingFile?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, _ in
                guard let url else {
                    cont.resume(returning: nil)
                    return
                }
                var name = suggestedName ?? url.deletingPathExtension().lastPathComponent
                let fileExt = url.pathExtension.isEmpty
                    ? (UTType(typeID)?.preferredFilenameExtension ?? "")
                    : url.pathExtension
                if !fileExt.isEmpty, (name as NSString).pathExtension.isEmpty {
                    name += "." + fileExt
                }
                // The provided file is deleted when this block returns, so copy it now.
                let file = try? FileStore.importForSending(url, preferredName: name, move: false, into: folder)
                cont.resume(returning: file)
            }
        }
    }
}
