import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Photos & videos picker that returns the original files (HEIC stays HEIC, 4K stays 4K).
struct MediaPicker: UIViewControllerRepresentable {
    let onPick: ([PHPickerResult]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 0
        config.filter = .any(of: [.images, .videos, .livePhotos])
        config.preferredAssetRepresentationMode = .current
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: ([PHPickerResult]) -> Void
        init(onPick: @escaping ([PHPickerResult]) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPick(results)
        }
    }
}

/// Files app picker. Picked items are copied into the app so they stay readable while sending.
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick([])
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

    static func load(documents urls: [URL], into folder: URL) -> [OutgoingFile] {
        urls.compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try? FileStore.importForSending(url, move: true, into: folder)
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
