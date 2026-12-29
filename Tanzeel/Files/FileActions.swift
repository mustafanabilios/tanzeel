import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Moving and deleting several files of My Files at once.
@MainActor
enum FileActions {
    /// Moves files or folders into `folder`. The transfers list follows them.
    @discardableResult
    static func move(_ urls: [URL], to folder: URL) -> Int {
        let manager = DownloadManager.shared
        let target = folder.standardizedFileURL.path
        var moved = 0
        var problem: String?
        for url in urls {
            let path = url.standardizedFileURL.path
            // Already there, or a folder into itself.
            if url.deletingLastPathComponent().standardizedFileURL.path == target || target == path || target.hasPrefix(path + "/") { continue }
            let place = FileNamer.uniqueURL(in: folder, for: url.lastPathComponent)
            do {
                try FileManager.default.moveItem(at: url, to: place)
                manager.fileMoved(from: url, to: place)
                moved += 1
            } catch {
                problem = error.localizedDescription
            }
        }
        if let problem {
            manager.post(tr("تعذّر النقل للمجلد", "Couldn't move to the folder"), problem, isError: true)
        } else if moved > 0 {
            let isTop = target == DownloadPaths.documents.standardizedFileURL.path
            manager.post(tr("انتقلت للمجلد ✓", "Moved ✓"), isTop ? tr("ملفاتي", "My Files") : folder.lastPathComponent, isError: false)
        }
        return moved
    }

    static func delete(_ urls: [URL]) {
        let manager = DownloadManager.shared
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
                manager.fileDeleted(url)
            } catch {
                manager.post(tr("تعذّر الحذف", "Couldn't delete"), error.localizedDescription, isError: true)
            }
        }
    }
}

// MARK: - Drag and drop

/// Files dragged inside Tanzeel carry their place, so dropping one on a folder moves it. Other apps get the file.
enum FileDrag {
    static let type = "com.mustafanabil.tanzeel.file"

    static func provider(for entry: FileEntry) -> NSItemProvider {
        let provider = NSItemProvider(contentsOf: entry.url) ?? NSItemProvider()
        provider.suggestedName = entry.name
        let path = Data(entry.url.path.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { done in
            done(path, nil)
            return nil
        }
        return provider
    }

    /// Hands over the files that were dragged from My Files. False if there were none.
    @MainActor
    static func ours(in providers: [NSItemProvider], then: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let mine = providers.filter { $0.hasItemConformingToTypeIdentifier(type) }
        guard !mine.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in mine {
                let path: String? = await withCheckedContinuation { cont in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        cont.resume(returning: data.map { String(decoding: $0, as: UTF8.self) })
                    }
                }
                guard let path else { continue }
                let url = URL(fileURLWithPath: path)
                if FileManager.default.fileExists(atPath: path) { urls.append(url) }
            }
            if !urls.isEmpty { then(urls) }
        }
        return true
    }

    /// A drop on a folder: ours are moved there, files from other apps are copied in, links go to Transfers.
    @MainActor
    static func receive(_ providers: [NSItemProvider], into folder: URL) -> Bool {
        if ours(in: providers, then: { FileActions.move($0, to: folder) }) { return true }
        var links: [NSItemProvider] = []
        var took = false
        for provider in providers {
            let types = provider.registeredTypeIdentifiers.filter { id in
                guard let kind = UTType(id) else { return false }
                return kind.conforms(to: .item) && !kind.conforms(to: .url)
            }
            guard let type = types.first else { links.append(provider); continue }
            took = true
            let name = provider.suggestedName
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                // The file is only there until this block returns.
                guard let url else {
                    DiagnosticsLog.add("drop failed: \(error?.localizedDescription ?? "-")")
                    return
                }
                let safe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do { try FileManager.default.copyItem(at: url, to: safe) } catch { return }
                let own = url.lastPathComponent
                Task { @MainActor in
                    var file = FileNamer.sanitize(name ?? own)
                    let ext = (own as NSString).pathExtension
                    if file.isEmpty { file = own }
                    if !ext.isEmpty, (file as NSString).pathExtension.isEmpty { file += "." + ext }
                    let place = FileNamer.uniqueURL(in: folder, for: file)
                    do {
                        try FileManager.default.moveItem(at: safe, to: place)
                        DownloadManager.shared.post(tr("انضاف لملفاتي ✓", "Added to My Files ✓"), place.lastPathComponent, isError: false)
                    } catch {
                        try? FileManager.default.removeItem(at: safe)
                        DownloadManager.shared.post(tr("تعذّر استلام الملف", "Couldn't receive the file"), file, isError: true)
                    }
                }
            }
        }
        if !links.isEmpty { took = LinkDrop.receive(links) || took }
        return took
    }
}

/// Makes a view a place to drop files on (iPad).
struct FolderDrop: ViewModifier {
    let folder: URL
    var radius: CGFloat = 28
    var isOn = true
    @State private var isOver = false

    func body(content: Content) -> some View {
        if isOn {
            content
                .overlay {
                    if isOver {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(.teal, lineWidth: 3)
                            .background(.teal.opacity(0.12), in: .rect(cornerRadius: radius))
                            .allowsHitTesting(false)
                    }
                }
                .animation(.smooth(duration: 0.2), value: isOver)
                .onDrop(of: [.item, .folder], isTargeted: $isOver) { FileDrag.receive($0, into: folder) }
        } else {
            content
        }
    }
}

// MARK: - iPad pieces

/// A file or folder in the grid.
struct FileTile: View {
    let entry: FileEntry
    var isPicked = false
    var isOpen = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: entry.symbol)
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(entry.tint)
                .frame(width: 76, height: 76)
                .background(entry.tint.opacity(0.17), in: .rect(cornerRadius: 22))
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(entry.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2, reservesSpace: true)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                Text(entry.isFolder ? entry.countText : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(.teal.opacity(isPicked || isOpen ? 0.15 : 0), in: .rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .overlay {
            if isPicked || isOpen {
                RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.teal.opacity(0.8), lineWidth: 2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isPicked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .teal)
                    .padding(9)
            }
        }
        .contentShape(.rect(cornerRadius: 24))
        .contentShape(.dragPreview, .rect(cornerRadius: 24))
        .hoverEffect(.highlight)
    }
}

/// The picked file beside the grid.
struct FilePreviewPanel: View {
    let entry: FileEntry?
    let open: (FileEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let entry {
                FileThumbnail(url: entry.url, symbol: entry.symbol, tint: entry.tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.name).font(.title3.bold()).lineLimit(3).truncationMode(.middle)
                    Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button { open(entry) } label: {
                        Text(ArchiveCenter.isArchive(entry.url) ? tr("شوف المحتويات", "Look inside") : tr("فتح", "Open")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.teal)
                    ShareLink(item: entry.url) { Text(tr("مشاركة", "Share")).frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                }
                .font(.subheadline.weight(.bold))
                .controlSize(.large)
                .lineLimit(1)
            } else {
                ContentUnavailableView(tr("اختار ملف", "Pick a file"), systemImage: "doc.viewfinder",
                                       description: Text(tr("معاينته بتظهر هون.", "Its preview shows up here.")))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}

/// Where should the picked files go? Every folder of My Files, except the ones being moved.
struct FolderPicker: View {
    let moving: [URL]
    let done: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [(url: URL, depth: Int)] = []

    var body: some View {
        NavigationStack {
            List {
                row(DownloadPaths.documents, name: tr("ملفاتي", "My Files"), symbol: "tray.full.fill", depth: 0)
                ForEach(folders, id: \.url) { folder in
                    row(folder.url, name: folder.url.lastPathComponent, symbol: "folder.fill", depth: folder.depth)
                }
            }
            .navigationTitle(tr("انقل إلى", "Move to"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("إلغاء", "Cancel")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .task { folders = await Self.folders(except: moving) }
    }

    private func row(_ url: URL, name: String, symbol: String, depth: Int) -> some View {
        let here = moving.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path }
        return Button {
            dismiss()
            done(url)
        } label: {
            Label(name, systemImage: symbol)
                .padding(.leading, CGFloat(depth) * 22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .foregroundStyle(here ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
        .disabled(here)
    }

    private static func folders(except moving: [URL]) async -> [(url: URL, depth: Int)] {
        let skip = moving.map { $0.standardizedFileURL.path }
        return await Task.detached(priority: .userInitiated) {
            var out: [(url: URL, depth: Int)] = []
            func walk(_ folder: URL, depth: Int) {
                guard depth < 8, out.count < 500 else { return }
                let inside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                           options: [.skipsHiddenFiles])) ?? []
                let sorted = inside.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                for url in sorted where !skip.contains(url.standardizedFileURL.path) {
                    if depth == 0, url.lastPathComponent == "Inbox" { continue }
                    out.append((url, depth))
                    walk(url, depth: depth + 1)
                }
            }
            walk(DownloadPaths.documents, depth: 0)
            return out
        }.value
    }
}
