import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Files from other apps ("Open in Tanzeel", Import from Files)

@MainActor
enum FileImport {
    /// Copies files the user brought from another app into Tanzeel's folder.
    /// A single ZIP is opened straight away, which is why most people bring it here.
    static func receive(_ urls: [URL], openArchives: Bool = true) {
        drainInbox()
        var landed: [URL] = []
        for url in urls {
            if let copy = copyIn(url) { landed.append(copy) }
        }
        guard !landed.isEmpty else {
            DownloadManager.shared.post(tr("تعذّر استلام الملف", "Couldn't receive the file"),
                                        urls.first?.lastPathComponent ?? "", isError: true)
            return
        }
        AppRouter.shared.tab = .files
        if openArchives, landed.count == 1, let only = landed.first, ArchiveCenter.isArchive(only) {
            AppRouter.shared.reveal(only.deletingLastPathComponent())
            ArchiveCenter.shared.open(only)
        } else {
            AppRouter.shared.reveal(landed[0].deletingLastPathComponent())
            DownloadManager.shared.post(tr("انضاف لملفاتي ✓", "Added to My Files ✓"),
                                        landed.count == 1 ? landed[0].lastPathComponent : "\(landed.count)", isError: false)
        }
    }

    private static func copyIn(_ url: URL) -> URL? {
        let root = DownloadPaths.documents.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        // Already in Tanzeel's folder (opened from the Files app): use it where it is.
        if path.hasPrefix(root + "/"), !path.hasPrefix(root + "/Inbox/") { return url }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = FileNamer.sanitize(url.lastPathComponent)
        let target = FileNamer.uniqueURL(in: DownloadPaths.documents, for: name.isEmpty ? "File" : name)
        do {
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readable in
                do { try FileManager.default.copyItem(at: readable, to: target) } catch { copyError = error }
            }
            if let error = coordinationError ?? copyError { throw error }
            if path.hasPrefix(root + "/Inbox/") { try? FileManager.default.removeItem(at: url) }
            return target
        } catch {
            DiagnosticsLog.add("import failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// iOS sometimes hands files over through Documents/Inbox; move them where people can see them.
    static func drainInbox() {
        let inbox = DownloadPaths.documents.appendingPathComponent("Inbox", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return }
        for file in files {
            let target = FileNamer.uniqueURL(in: DownloadPaths.documents, for: file.lastPathComponent)
            try? FileManager.default.moveItem(at: file, to: target)
        }
        try? FileManager.default.removeItem(at: inbox)
    }
}

// MARK: - Model

struct FileEntry: Identifiable, Hashable {
    let url: URL
    let name: String
    let isFolder: Bool
    let size: Int64
    let modified: Date
    let childCount: Int
    var id: String { url.path }

    var countText: String {
        let n = childCount.formatted()
        return tr("\(n) عنصر", childCount == 1 ? "1 item" : "\(n) items")
    }

    /// "3 items · 12 Dec 2026" or "4 MB · 12 Dec 2026".
    var detail: String {
        let date = modified == .distantPast ? "" : modified.formatted(date: .abbreviated, time: .omitted)
        let what = isFolder ? countText : ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        return date.isEmpty ? what : "\(what) · \(date)"
    }

    var symbol: String {
        if isFolder { return "folder.fill" }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz": return "doc.zipper"
        case "pdf": return "doc.richtext.fill"
        case "epub": return "book.closed.fill"
        case "txt", "rtf", "md", "csv", "json", "srt", "vtt": return "doc.text.fill"
        case "ipa", "apk", "dmg", "iso", "exe", "msi": return "shippingbox.fill"
        default: break
        }
        guard let type = UTType(filenameExtension: ext) else { return "doc.fill" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film.fill" }
        if type.conforms(to: .audio) { return "music.note" }
        if type.conforms(to: .image) { return "photo.fill" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle.angled" }
        if type.conforms(to: .spreadsheet) { return "tablecells.fill" }
        return "doc.fill"
    }

    var tint: Color {
        switch symbol {
        case "folder.fill": return .teal
        case "doc.zipper": return .orange
        case "film.fill": return .purple
        case "music.note": return .pink
        case "photo.fill": return .green
        case "doc.richtext.fill", "book.closed.fill": return .red
        case "shippingbox.fill": return .brown
        default: return .blue
        }
    }
}

enum FileSort: String, CaseIterable, Identifiable {
    case name, date, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: return tr("الاسم", "Name")
        case .date: return tr("الأحدث", "Newest")
        case .size: return tr("الحجم", "Size")
        }
    }
}

enum FolderReader {
    #if DEBUG
    @MainActor static var reads = 0
    #endif

    static func entries(in folder: URL, sort: FileSort) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let isRoot = folder.standardizedFileURL.path == DownloadPaths.documents.standardizedFileURL.path
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var list: [FileEntry] = []
        for url in urls {
            if isRoot, url.lastPathComponent == "Inbox" { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isFolder = values?.isDirectory ?? false
            let count = isFolder
                ? ((try? FileManager.default.contentsOfDirectory(atPath: url.path))?.filter { !$0.hasPrefix(".") }.count ?? 0)
                : 0
            list.append(FileEntry(url: url, name: url.lastPathComponent, isFolder: isFolder,
                                  size: Int64(values?.fileSize ?? 0),
                                  modified: values?.contentModificationDate ?? .distantPast,
                                  childCount: count))
        }
        list.sort { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch sort {
            case .name: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date: return a.modified > b.modified
            case .size: return a.size > b.size
            }
        }
        return list
    }

    /// Bytes used by Tanzeel's folder and bytes left on the device.
    static func storage() -> (used: Int64, free: Int64) {
        let root = DownloadPaths.documents
        var used: Int64 = 0
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in walker {
                used += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return (used, free)
    }
}

/// Calls back whenever something is added, renamed or removed inside a folder.
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?

    func start(_ url: URL, onChange: @escaping () -> Void) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler(handler: onChange)
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}

// MARK: - My Files tab

struct MyFilesView: View {
    @Bindable private var router = AppRouter.shared

    var body: some View {
        NavigationStack(path: $router.filesPath) {
            FolderView(folder: DownloadPaths.documents, isRoot: true)
                .navigationDestination(for: URL.self) { url in
                    FolderView(folder: url, isRoot: false)
                }
        }
    }
}

struct FolderView: View {
    let folder: URL
    let isRoot: Bool

    @Environment(DownloadManager.self) private var manager
    @AppStorage("files.sort") private var sortRaw = FileSort.name.rawValue
    @State private var entries: [FileEntry] = []
    @State private var loaded = false
    @State private var search = ""
    @State private var previewURL: URL?
    @State private var renaming: FileEntry?
    @State private var renameText = ""
    @State private var creatingFolder = false
    @State private var newFolderName = ""
    @State private var deleting: FileEntry?
    @State private var importing = false
    @State private var storage: (used: Int64, free: Int64)?
    @State private var watcher = FolderWatcher()
    @State private var reader = Reader()
    // Several files at once
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var moving: MoveRequest?
    @State private var deletingPicked = false
    // iPad: a grid with a preview beside it
    @State private var previewed: String?
    @Environment(\.pane) private var pane

    /// The reading of the folder that is under way, and how many times it was asked for.
    private final class Reader {
        var task: Task<Void, Never>?
        var wanted = 0
        /// Counting the space goes on beside it: with thousands of files it takes seconds, and new files shouldn't wait for it.
        var space: Task<Void, Never>?
        var spaceAgain = false

        func stop() {
            task?.cancel()
            task = nil
            space?.cancel()
            space = nil
        }
    }

    private struct MoveRequest: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    private var paneWidth: CGFloat { pane?.width ?? 0 }
    private var isGrid: Bool { paneWidth >= 600 }
    private var showsPreview: Bool { paneWidth >= 900 }
    private var previewWidth: CGFloat { min(400, paneWidth * 0.36) }
    /// As many tiles in a row as fit without getting narrower than 158 points.
    private var columns: Int { max(2, Int((paneWidth - 32 - (showsPreview ? previewWidth + 16 : 0) + 14) / 172)) }
    private var pickedURLs: [URL] { entries.filter { picked.contains($0.id) }.map(\.url) }

    private var firstArchive: URL? { entries.first { !$0.isFolder && ArchiveCenter.isArchive($0.url) }?.url }

    private var sort: FileSort { FileSort(rawValue: sortRaw) ?? .name }

    private var shown: [FileEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ZStack {
            AmbientBackground()
            if loaded && entries.isEmpty {
                emptyState
            } else if isGrid {
                HStack(spacing: 0) {
                    grid.frame(maxWidth: .infinity)
                    if showsPreview {
                        FilePreviewPanel(entry: shown.first { $0.id == previewed && !$0.isFolder }) { open($0) }
                            .frame(width: previewWidth)
                            .measured("preview")
                            .padding(EdgeInsets(top: 4, leading: 0, bottom: 16, trailing: 16))
                    }
                }
            } else {
                list
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { pickedBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .modifier(FolderDrop(folder: folder, isOn: pane != nil))
        .navigationTitle(isRoot ? tr("ملفاتي", "My Files") : folder.lastPathComponent)
        .toolbarTitleDisplayMode(isRoot ? (pane == nil ? .large : .inlineLarge) : .inline)
        .searchable(text: $search, placement: pane == nil ? .automatic : .navigationBarDrawer(displayMode: .always), prompt: tr("ابحث في هذا المجلد", "Search this folder"))
        .toolbar { toolbar }
        .quickLookPreview($previewURL)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                FileImport.receive(urls, openArchives: false)
                reload()
            }
        }
        .alert(tr("إعادة تسمية", "Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(tr("الاسم", "Name"), text: $renameText)
            Button(tr("حفظ", "Save")) { if let entry = renaming { rename(entry, to: renameText) } }
            Button(tr("إلغاء", "Cancel"), role: .cancel) {}
        }
        .alert(tr("مجلد جديد", "New folder"), isPresented: $creatingFolder) {
            TextField(tr("اسم المجلد", "Folder name"), text: $newFolderName)
            Button(tr("إنشاء", "Create")) { createFolder(named: newFolderName) }
            Button(tr("إلغاء", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            tr("حذف المجلد وكل ما فيه؟", "Delete the folder and everything in it?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { entry in
            Button(tr("حذف", "Delete"), role: .destructive) { delete(entry) }
            Button(tr("تراجع", "Keep"), role: .cancel) {}
        } message: { entry in
            Text(entry.name)
        }
        .sheet(item: $moving) { request in
            FolderPicker(moving: request.urls) { target in
                FileActions.move(request.urls, to: target)
                stopSelecting()
                reload()
            }
        }
        .confirmationDialog(tr("حذف العناصر المحددة؟", "Delete the selected items?"), isPresented: $deletingPicked, titleVisibility: .visible) {
            Button(tr("حذف", "Delete"), role: .destructive) {
                FileActions.delete(pickedURLs)
                stopSelecting()
                reload()
            }
            Button(tr("تراجع", "Keep"), role: .cancel) {}
        } message: {
            Text(tr("المحدد: \(picked.count.formatted())", "\(picked.count.formatted()) selected"))
        }
        .onChange(of: entries.map(\.id)) { _, ids in picked.formIntersection(ids) }
        .onAppear {
            reload()
            watcher.start(folder) { reload(after: 0.15) }
            #if DEBUG
            if DemoDirector.isActive, DemoDirector.scene == "pad-files", isRoot {
                previewed = folder.appendingPathComponent(DemoDirector.contractName).path
            }
            #endif
        }
        .onDisappear {
            watcher.stop()
            reader.stop()
        }
        .onChange(of: TransferBoard.shared.lastFinish) { _, _ in reload(after: 0.15) }
        .onChange(of: BarqHost.shared.filesVersion) { _, _ in reload() }
        .refreshable {
            reload()
            await reader.task?.value
        }
    }

    // MARK: List

    private var list: some View {
        List {
            if isRoot, let storage {
                StorageCapsule(used: storage.used, free: storage.free)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if isRoot, search.isEmpty, pane == nil {
                MerulaHeroCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                BarqHeroCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if search.isEmpty, !selecting, let archive = firstArchive {
                ArchiveTip(archive: archive)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(shown) { entry in
                row(entry)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !search.isEmpty && shown.isEmpty {
                Text(tr("لا شيء يطابق البحث", "Nothing matches"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.smooth, value: entries.map(\.id))
    }

    @ViewBuilder
    private func row(_ entry: FileEntry) -> some View {
        Group {
            // A plain button keeps the glass card full width (a NavigationLink adds a chevron outside it).
            Button { tap(entry) } label: {
                HStack(spacing: 10) {
                    if selecting {
                        Image(systemName: picked.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(picked.contains(entry.id) ? AnyShapeStyle(.teal) : AnyShapeStyle(.tertiary))
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    FileRow(entry: entry)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selecting && picked.contains(entry.id) ? .isSelected : [])
        }
        .modifier(DragFile(entry: entry, isOn: pane != nil && !selecting))
        .modifier(FolderDrop(folder: entry.url, radius: 20, isOn: pane != nil && entry.isFolder))
        .contextMenu { menu(for: entry) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { askToDelete(entry) } label: { Label(tr("حذف", "Delete"), systemImage: "trash") }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            ShareLink(item: entry.url) { Label(tr("مشاركة", "Share"), systemImage: "square.and.arrow.up") }
                .tint(.blue)
        }
    }

    // MARK: Grid (iPad)

    private var grid: some View {
        ScrollView {
            VStack(spacing: 14) {
                if isRoot, let storage { StorageCapsule(used: storage.used, free: storage.free) }
                if search.isEmpty, !selecting, let archive = firstArchive { ArchiveTip(archive: archive).frame(maxWidth: 560) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
                    ForEach(shown) { entry in
                        Button { tap(entry) } label: {
                            FileTile(entry: entry, isPicked: selecting && picked.contains(entry.id),
                                     isOpen: showsPreview && !selecting && !entry.isFolder && previewed == entry.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selecting && picked.contains(entry.id) ? .isSelected : [])
                        .contextMenu { menu(for: entry) }
                        .modifier(DragFile(entry: entry, isOn: !selecting))
                        .modifier(FolderDrop(folder: entry.url, radius: 24, isOn: entry.isFolder))
                        .measured("tile-" + (shown.first?.id == entry.id ? "first" : entry.name))
                    }
                }
                if !search.isEmpty && shown.isEmpty {
                    Text(tr("لا شيء يطابق البحث", "Nothing matches")).foregroundStyle(.secondary).padding(.vertical, 30)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .animation(.smooth, value: entries.map(\.id))
    }

    // MARK: Several at once

    private var pickedBar: some View {
        let urls = pickedURLs
        return HStack(spacing: 6) {
            Text(tr("المحدد: \(picked.count.formatted())", "\(picked.count.formatted()) selected"))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 8)
            Spacer(minLength: 4)
            // Words where they fit, symbols alone where they don't.
            ViewThatFits(in: .horizontal) {
                if isGrid { pickedActions(urls, words: true) }
                pickedActions(urls, words: false)
            }
            .disabled(urls.isEmpty)
        }
        .buttonStyle(.glass)
        .padding(8)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func pickedActions(_ urls: [URL], words: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                stopSelecting()
                BarqHost.shared.open(sending: urls)
            } label: { barLabel(tr("أرسل بواسطة برق", "Send with Barq"), "bolt.fill", words) }
            Button { moving = MoveRequest(urls: urls) } label: { barLabel(tr("نقل لمجلد", "Move to a folder"), "folder", words) }
            ShareLink(items: urls) { barLabel(tr("مشاركة", "Share"), "square.and.arrow.up", words) }
            Button { deletingPicked = true } label: { barLabel(tr("حذف", "Delete"), "trash", words) }.tint(.red)
        }
        .fixedSize()
    }

    @ViewBuilder
    private func barLabel(_ title: String, _ symbol: String, _ words: Bool) -> some View {
        if words {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).font(.subheadline.weight(.semibold)).lineLimit(1)
        } else {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 28, height: 30).accessibilityLabel(title)
        }
    }

    private func startSelecting(with entry: FileEntry? = nil) {
        withAnimation(.smooth(duration: 0.25)) {
            picked = entry.map { [$0.id] } ?? []
            selecting = true
        }
    }

    private func stopSelecting() {
        withAnimation(.smooth(duration: 0.25)) {
            selecting = false
            picked = []
        }
    }

    private func tap(_ entry: FileEntry) {
        if selecting {
            if picked.remove(entry.id) == nil { picked.insert(entry.id) }
        } else if showsPreview, !entry.isFolder, previewed != entry.id {
            // First tap: beside the grid. A second one opens it.
            withAnimation(.smooth(duration: 0.25)) { previewed = entry.id }
        } else {
            open(entry)
        }
    }

    @ViewBuilder
    private func menu(for entry: FileEntry) -> some View {
        if !entry.isFolder {
            Button { previewURL = entry.url } label: { Label(tr("معاينة", "Preview"), systemImage: "eye") }
            MerulaMenuButton(url: entry.url, among: shown.map(\.url))
        }
        if ArchiveCenter.isArchive(entry.url), !entry.isFolder {
            Button { ArchiveCenter.shared.open(entry.url) } label: { Label(tr("شوف المحتويات", "Look inside"), systemImage: "doc.zipper") }
            Button { ArchiveCenter.shared.unpackAll(entry.url) } label: { Label(tr("فك الكل", "Unzip all"), systemImage: "arrow.up.bin") }
        }
        ShareLink(item: entry.url) { Label(tr("مشاركة", "Share"), systemImage: "square.and.arrow.up") }
        Button { BarqHost.shared.open(sending: entry.url) } label: {
            Label(tr("أرسل بواسطة برق", "Send with Barq"), systemImage: "bolt.fill")
        }
        Button {
            renameText = entry.name
            renaming = entry
        } label: { Label(tr("إعادة تسمية", "Rename"), systemImage: "pencil") }
        Button { moving = MoveRequest(urls: [entry.url]) } label: {
            Label(tr("نقل لمجلد", "Move to a folder"), systemImage: "folder")
        }
        Button { startSelecting(with: entry) } label: {
            Label(tr("تحديد", "Select"), systemImage: "checkmark.circle")
        }
        Divider()
        Button(role: .destructive) { askToDelete(entry) } label: { Label(tr("حذف", "Delete"), systemImage: "trash") }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button(tr("تم", "Done")) { stopSelecting() }.fontWeight(.semibold)
            }
        } else if pane != nil, !entries.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button(tr("تحديد", "Select")) { startSelecting() }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { importing = true } label: {
                    Label(tr("استيراد من تطبيق الملفات", "Import from Files"), systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    newFolderName = ""
                    creatingFolder = true
                } label: { Label(tr("مجلد جديد", "New folder"), systemImage: "folder.badge.plus") }
                Button { startSelecting() } label: { Label(tr("تحديد أكثر من ملف", "Select several"), systemImage: "checkmark.circle") }
                    .disabled(entries.isEmpty)
                Divider()
                Picker(tr("الترتيب", "Sort by"), selection: $sortRaw) {
                    ForEach(FileSort.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: sortRaw) { _, _ in reload() }
                Divider()
                Button { FilesAppOpener.openDownloadsFolder() } label: {
                    Label(tr("فتح في تطبيق الملفات", "Open in the Files app"), systemImage: "folder")
                }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(tr("إضافة وترتيب", "Add and sort"))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: isRoot ? "folder" : "folder.badge.questionmark")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.teal)
                .frame(width: 120, height: 120)
                .glassEffect(.regular.tint(.teal.opacity(0.15)), in: .circle)
            VStack(spacing: 8) {
                Text(isRoot ? tr("ملفاتك بتظهر هون", "Your files show up here") : tr("المجلد فاضي", "This folder is empty"))
                    .font(.title3.bold())
                if isRoot {
                    Text(tr("افتح أي ملف ZIP أو RAR من واتساب أو تطبيق الملفات بـ Tanzeel، شوف شو جواته، وفك بس اللي بدك إياه.",
                            "Open any ZIP or RAR from WhatsApp, Mail or the Files app with Tanzeel, look inside, and unzip only what you need."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
            Button { importing = true } label: {
                Label(tr("استيراد من تطبيق الملفات", "Import from Files"), systemImage: "square.and.arrow.down.on.square")
                    .font(.headline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(.teal)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top) {
            if isRoot, pane == nil { BarqHeroCard().padding(.horizontal, 16).padding(.top, 4) }
        }
    }

    // MARK: Actions

    /// The list first; counting the space, which looks at every file, comes after it. Changes that come while the
    /// folder is being read are read together, once it's done.
    private func reload(after delay: Double = 0) {
        let reader = reader, folder = folder, isRoot = isRoot
        reader.wanted += 1
        guard reader.task == nil else { return }
        reader.task = Task {
            var done = 0
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            while done != reader.wanted {
                guard !Task.isCancelled else { return }
                done = reader.wanted
                let sort = FileSort(rawValue: UserDefaults.standard.string(forKey: "files.sort") ?? "") ?? .name
                let list = await Task.detached(priority: .userInitiated) { FolderReader.entries(in: folder, sort: sort) }.value
                guard !Task.isCancelled else { return }
                if entries != list { entries = list }
                loaded = true
                #if DEBUG
                FolderReader.reads += 1
                #endif
            }
            reader.task = nil
            if isRoot { countSpace() }
        }
    }

    private func countSpace() {
        let reader = reader
        reader.spaceAgain = true
        guard reader.space == nil else { return }
        reader.space = Task {
            while reader.spaceAgain {
                reader.spaceAgain = false
                let space = await Task.detached(priority: .utility) { FolderReader.storage() }.value
                guard !Task.isCancelled else { return }
                storage = space
            }
            reader.space = nil
        }
    }

    private func open(_ entry: FileEntry) {
        if entry.isFolder {
            AppRouter.shared.filesPath.append(entry.url)
        } else if ArchiveCenter.isArchive(entry.url) {
            ArchiveCenter.shared.open(entry.url)
        } else if !MerulaHost.shared.take(entry.url, among: shown.map(\.url)) {
            previewURL = entry.url
        }
    }

    private func rename(_ entry: FileEntry, to text: String) {
        var name = FileNamer.sanitize(text)
        guard !name.isEmpty, name != entry.name else { return }
        let oldExt = entry.url.pathExtension
        if !entry.isFolder, !oldExt.isEmpty, (name as NSString).pathExtension.isEmpty { name += "." + oldExt }
        let target = FileNamer.uniqueURL(in: entry.url.deletingLastPathComponent(), for: name)
        do {
            try FileManager.default.moveItem(at: entry.url, to: target)
            manager.fileMoved(from: entry.url, to: target)
            reload()
        } catch {
            manager.post(tr("تعذّرت إعادة التسمية", "Couldn't rename"), error.localizedDescription, isError: true)
        }
    }

    private func createFolder(named text: String) {
        let name = FileNamer.sanitize(text)
        let target = FileNamer.uniqueURL(in: folder, for: name.isEmpty ? tr("مجلد جديد", "New folder") : name)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            reload()
        } catch {
            manager.post(tr("تعذّر إنشاء المجلد", "Couldn't create the folder"), error.localizedDescription, isError: true)
        }
    }

    private func delete(_ entry: FileEntry) {
        FileTrash.delete([entry.url])
        reload()
    }

    /// One file goes at once, and the banner brings it back. A folder asks first.
    private func askToDelete(_ entry: FileEntry) {
        if entry.isFolder, entry.childCount > 0 { deleting = entry } else { delete(entry) }
    }
}

// MARK: - Pieces

/// Lets a file be dragged to a folder, to Barq or to another app (iPad).
private struct DragFile: ViewModifier {
    let entry: FileEntry
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn { content.onDrag { FileDrag.provider(for: entry) } } else { content }
    }
}

struct FileRow: View {
    let entry: FileEntry

    var body: some View {
        HStack(spacing: 14) {
            FilePicture(entry: entry, side: 46, radius: 13, symbolSize: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(entry.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            if entry.isFolder {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 6)
            } else if ArchiveCenter.isArchive(entry.url) {
                Text(tr("فتح", "Open"))
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.orange.opacity(0.18), in: .capsule)
                    .foregroundStyle(.orange)
            }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .contentShape(.rect(cornerRadius: 20))
    }
}

struct StorageCapsule: View {
    let used: Int64
    let free: Int64

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "internaldrive")
                .foregroundStyle(.teal)
            Text(tr("ملفاتك \(format(used))", "Your files \(format(used))"))
                .font(.subheadline.weight(.semibold))
            Spacer()
            Text(tr("المتاح \(format(free))", "\(format(free)) free"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular.tint(.teal.opacity(0.10)), in: .capsule)
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
