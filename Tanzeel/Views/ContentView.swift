import QuickLook
import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(DownloadManager.self) private var manager

    @State private var showAdd = false
    @State private var showSettings = false
    @State private var previewURL: URL?
    @State private var pendingDelete: DownloadItem?
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all, active, done
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "الكل"
            case .active: return "قيد التنزيل"
            case .done: return "المكتملة"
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
            .navigationTitle("تنزيل")
            .toolbar { toolbarContent }
            .sheet(isPresented: $showAdd) {
                AddLinksSheet()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .quickLookPreview($previewURL)
            .confirmationDialog(
                "حذف التنزيل",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { item in
                if item.state == .completed {
                    Button("حذف الملف من الجهاز", role: .destructive) {
                        manager.remove(item.id, deleteFile: true)
                    }
                    Button("إزالة من القائمة فقط") {
                        manager.remove(item.id, deleteFile: false)
                    }
                } else {
                    Button("إلغاء التنزيل وحذفه", role: .destructive) {
                        manager.remove(item.id, deleteFile: true)
                    }
                }
                Button("تراجع", role: .cancel) {}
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

                Picker("التصنيف", selection: $filter) {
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
                            Label("حذف", systemImage: "trash")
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
                    Text(filter == .done ? "لا توجد ملفات مكتملة بعد" : "لا توجد تنزيلات جارية")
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
            Label("إضافة رابط", systemImage: "plus")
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
            .accessibilityLabel("الإعدادات")
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    FilesAppOpener.openDownloadsFolder()
                } label: {
                    Label("فتح المجلد في تطبيق الملفات", systemImage: "folder")
                }
                Divider()
                Button {
                    manager.resumeAll()
                } label: {
                    Label("استئناف الكل", systemImage: "play.fill")
                }
                .disabled(!manager.hasPausedOrFailed)
                Button {
                    manager.pauseAll()
                } label: {
                    Label("إيقاف الكل مؤقتاً", systemImage: "pause.fill")
                }
                .disabled(!manager.hasActive)
                Divider()
                Button(role: .destructive) {
                    manager.clearCompleted()
                } label: {
                    Label("مسح المكتملة من القائمة", systemImage: "checkmark.circle.badge.xmark")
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
        case .paused, .failed: manager.resume(item.id)
        case .completed:
            if let url = item.localURL { previewURL = url }
        }
    }

    @ViewBuilder
    private func leadingSwipe(for item: DownloadItem) -> some View {
        switch item.state {
        case .waiting, .downloading:
            Button { manager.pause(item.id) } label: { Label("إيقاف", systemImage: "pause.fill") }
                .tint(.orange)
        case .paused, .failed:
            Button { manager.resume(item.id) } label: { Label("استئناف", systemImage: "play.fill") }
                .tint(.green)
        case .completed:
            if let url = item.localURL {
                ShareLink(item: url) { Label("مشاركة", systemImage: "square.and.arrow.up") }
                    .tint(.blue)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for item: DownloadItem) -> some View {
        if item.state == .completed, let url = item.localURL {
            Button { previewURL = url } label: { Label("معاينة", systemImage: "eye") }
            ShareLink(item: url) { Label("مشاركة", systemImage: "square.and.arrow.up") }
            Button { FilesAppOpener.openDownloadsFolder() } label: {
                Label("إظهار في تطبيق الملفات", systemImage: "folder")
            }
        } else if item.state.isActive {
            Button { manager.pause(item.id) } label: { Label("إيقاف مؤقت", systemImage: "pause.fill") }
        } else {
            Button { manager.resume(item.id) } label: { Label("استئناف", systemImage: "play.fill") }
        }
        Button {
            UIPasteboard.general.url = item.url
        } label: {
            Label("نسخ الرابط", systemImage: "link")
        }
        Divider()
        Button(role: .destructive) { pendingDelete = item } label: { Label("حذف", systemImage: "trash") }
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
                Text("ابدأ أول تنزيل")
                    .font(.title2.bold())
                Text("الصق رابطاً أو أكثر، وتنزيل يكمل التحميل في الخلفية حتى النهاية ويحفظ الملفات في مجلده داخل تطبيق الملفات.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Button(action: onAdd) {
                Label("إضافة رابط", systemImage: "plus")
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
