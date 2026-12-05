import QuickLook
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(DownloadManager.self) private var manager

    @State private var showAdd = false
    @State private var showSettings = false
    @State private var previewURL: URL?
    @State private var pendingDelete: DownloadItem?
    @State private var refreshing: DownloadItem?
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all, active, done
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return tr("الكل", "All")
            case .active: return tr("جارٍ النقل", "In progress")
            case .done: return tr("المكتملة", "Completed")
            }
        }
    }

    private var visibleItems: [DownloadItem] {
        switch filter {
        case .all: return manager.items
        case .active: return manager.items.filter { $0.state != .completed }
        case .done: return manager.items.filter { $0.state == .completed }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                AmbientBackground()

                if manager.items.isEmpty {
                    EmptyStateView { showAdd = true }
                } else {
                    downloadsList
                }

                addButton
            }
            .navigationTitle(tr("Tanzeel للملفات", "Tanzeel Files"))
            .toolbar { toolbarContent }
            .sheet(isPresented: $showAdd) {
                AddLinksSheet()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(item: $refreshing) { item in
                RefreshLinkSheet(item: item)
                    .presentationDetents([.medium, .large])
            }
            .quickLookPreview($previewURL)
            #if DEBUG
            .task {
                guard DemoDirector.isActive else { return }
                try? await Task.sleep(for: .seconds(0.8))
                switch DemoDirector.scene {
                case "settings": showSettings = true
                case "refresh": refreshing = manager.items.first { $0.needsNewLink }
                default: break
                }
            }
            #endif
            .confirmationDialog(
                tr("حذف الملف", "Delete file"),
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { item in
                if item.state == .completed {
                    Button(tr("حذف الملف من الجهاز", "Delete file from device"), role: .destructive) {
                        manager.remove(item.id, deleteFile: true)
                    }
                    Button(tr("إزالة من القائمة فقط", "Remove from list only")) {
                        manager.remove(item.id, deleteFile: false)
                    }
                } else {
                    Button(tr("إلغاء النقل وحذف الملف", "Cancel and delete file"), role: .destructive) {
                        manager.remove(item.id, deleteFile: true)
                    }
                }
                Button(tr("تراجع", "Keep"), role: .cancel) {}
            } message: { item in
                Text(item.fileName)
            }
        }
    }

    // MARK: - List

    private var downloadsList: some View {
        List {
            Section {
                SummaryCard(snapshot: manager.snapshot)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                Picker(tr("التصنيف", "Filter"), selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                ForEach(visibleItems) { item in
                    DownloadRow(
                        item: item,
                        speed: manager.speeds[item.id] ?? 0,
                        pieceFractions: item.state == .completed ? [] : manager.pieceFractions(for: item),
                        connections: manager.activeConnections(for: item.id),
                        onPrimaryAction: { primaryAction(for: item) }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if item.state == .completed, let url = item.localURL { previewURL = url }
                    }
                    .contextMenu { contextMenu(for: item) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = item
                        } label: {
                            Label(tr("حذف", "Delete"), systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        leadingSwipe(for: item)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                if visibleItems.isEmpty {
                    Text(filter == .done ? tr("لا توجد ملفات مكتملة بعد", "No completed files yet") : tr("لا توجد عمليات جارية", "No transfers in progress"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            Color.clear
                .frame(height: 80)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.smooth, value: manager.items.map(\.state))
    }

    private var addButton: some View {
        Button {
            showAdd = true
        } label: {
            Label(tr("إضافة رابط", "Add link"), systemImage: "plus")
                .font(.headline)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .tint(.teal)
        .padding(.bottom, 14)
        .opacity(manager.items.isEmpty ? 0 : 1)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel(tr("الإعدادات", "Settings"))
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    FilesAppOpener.openDownloadsFolder()
                } label: {
                    Label(tr("فتح المجلد في تطبيق الملفات", "Open folder in Files"), systemImage: "folder")
                }
                Divider()
                Button {
                    manager.resumeAll()
                } label: {
                    Label(tr("استئناف الكل", "Resume all"), systemImage: "play.fill")
                }
                .disabled(!manager.hasPausedOrFailed)
                Button {
                    manager.pauseAll()
                } label: {
                    Label(tr("إيقاف الكل مؤقتاً", "Pause all"), systemImage: "pause.fill")
                }
                .disabled(!manager.hasActive)
                Divider()
                Button(role: .destructive) {
                    manager.clearCompleted()
                } label: {
                    Label(tr("مسح المكتملة من القائمة", "Clear completed from list"), systemImage: "checkmark.circle.badge.xmark")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
        }
    }

    // MARK: - Actions

    private func primaryAction(for item: DownloadItem) {
        switch item.state {
        case .waiting, .downloading: manager.pause(item.id)
        case .failed where item.needsNewLink: refreshing = item
        case .paused, .failed: manager.resume(item.id)
        case .completed:
            if let url = item.localURL { previewURL = url }
        }
    }

    @ViewBuilder
    private func leadingSwipe(for item: DownloadItem) -> some View {
        switch item.state {
        case .waiting, .downloading:
            Button { manager.pause(item.id) } label: { Label(tr("إيقاف", "Pause"), systemImage: "pause.fill") }
                .tint(.orange)
        case .paused, .failed:
            Button { manager.resume(item.id) } label: { Label(tr("استئناف", "Resume"), systemImage: "play.fill") }
                .tint(.green)
        case .completed:
            if let url = item.localURL {
                ShareLink(item: url) { Label(tr("مشاركة", "Share"), systemImage: "square.and.arrow.up") }
                    .tint(.blue)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for item: DownloadItem) -> some View {
        if item.state == .completed, let url = item.localURL {
            Button { previewURL = url } label: { Label(tr("معاينة", "Preview"), systemImage: "eye") }
            ShareLink(item: url) { Label(tr("مشاركة", "Share"), systemImage: "square.and.arrow.up") }
            Button { FilesAppOpener.openDownloadsFolder() } label: {
                Label(tr("إظهار في تطبيق الملفات", "Show in Files"), systemImage: "folder")
            }
        } else if item.state.isActive {
            Button { manager.pause(item.id) } label: { Label(tr("إيقاف مؤقت", "Pause"), systemImage: "pause.fill") }
        } else {
            Button { manager.resume(item.id) } label: { Label(tr("استئناف", "Resume"), systemImage: "play.fill") }
        }
        if item.canRefreshLink {
            Button { refreshing = item } label: {
                Label(tr("تحديث الرابط", "Refresh link"), systemImage: "link.badge.plus")
            }
        }
        Button {
            UIPasteboard.general.url = item.url
        } label: {
            Label(tr("نسخ الرابط", "Copy link"), systemImage: "link")
        }
        Divider()
        Button(role: .destructive) { pendingDelete = item } label: { Label(tr("حذف", "Delete"), systemImage: "trash") }
    }
}

/// Opens the app's folder in the Files app.
enum FilesAppOpener {
    static func openDownloadsFolder() {
        let path = DownloadPaths.documents.path
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        if let url = URL(string: "shareddocuments://" + encoded) {
            UIApplication.shared.open(url)
        }
    }
}

/// Soft colored backdrop so the Liquid Glass surfaces have something to refract.
struct AmbientBackground: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            Circle()
                .fill(Color.teal.opacity(0.35))
                .frame(width: 380)
                .blur(radius: 120)
                .offset(x: 140, y: -260)
            Circle()
                .fill(Color.indigo.opacity(0.30))
                .frame(width: 340)
                .blur(radius: 120)
                .offset(x: -150, y: 120)
            Circle()
                .fill(Color.cyan.opacity(0.22))
                .frame(width: 300)
                .blur(radius: 110)
                .offset(x: 120, y: 380)
        }
        .ignoresSafeArea()
    }
}

struct EmptyStateView: View {
    var onAdd: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "arrow.down.circle.dotted")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.teal)
                .frame(width: 130, height: 130)
                .glassEffect(.regular.tint(.teal.opacity(0.15)), in: .circle)

            VStack(spacing: 8) {
                Text(tr("أضف أول ملف", "Add your first file"))
                    .font(.title2.bold())
                Text(tr("الصق رابطاً لملف تملك حق حفظه. Tanzeel يكمل النقل في الخلفية ويحفظ الملف في مجلده داخل تطبيق الملفات.", "Paste a link to a file you have the right to keep. Tanzeel can finish the transfer in the background and saves it to its folder in the Files app."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Button(action: onAdd) {
                Label(tr("إضافة رابط", "Add link"), systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(.teal)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
