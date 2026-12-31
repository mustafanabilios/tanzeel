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
    @State private var paywall: PaywallReason?
    @State private var showQueue = false
    @State private var showLimit = false
    @State private var showingPrivate = false
    /// The file whose details are open beside the list (wide iPad pane).
    @State private var selected: UUID?
    @Environment(\.pane) private var pane
    private var showsDetail: Bool { (pane?.width ?? 0) >= 860 }
    private var pro: ProStore { ProStore.shared }
    private var vault: PrivateVault { PrivateVault.shared }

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
        if showingPrivate && vault.isUnlocked { return manager.items.filter { $0.isPrivate == true } }
        let shown = manager.items.filter { $0.isPrivate != true }
        switch filter {
        case .all: return shown
        case .active: return shown.filter { $0.state != .completed }
        case .done: return shown.filter { $0.state == .completed }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                AmbientBackground()

                if manager.items.isEmpty {
                    EmptyStateView { showAdd = true }
                } else if showsDetail {
                    HStack(spacing: 0) {
                        downloadsList.frame(width: min(470, (pane?.width ?? 0) * 0.45))
                        detail.padding(EdgeInsets(top: 4, leading: 0, bottom: 16, trailing: 16))
                    }
                } else {
                    downloadsList
                }

                if pane == nil { addButton }
            }
            .navigationTitle(pane == nil ? tr("Tanzeel للملفات", "Tanzeel Files") : tr("النقل", "Transfers"))
            .toolbarTitleDisplayMode(pane == nil ? .automatic : .inlineLarge)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showAdd) {
                AddLinksSheet()
            }
            .sheet(isPresented: $showSettings, onDismiss: { BarqHost.shared.openIfAsked(); MerulaHost.shared.openIfAsked() }) {
                SettingsView()
            }
            .sheet(item: $refreshing) { item in
                RefreshLinkSheet(item: item)
                    .presentationDetents([.medium, .large])
            }
            .quickLookPreview($previewURL)
            .sheet(isPresented: $showQueue) {
                TransferQueueView()
            }
            .sheet(isPresented: $showLimit) { SpeedLimitSheet() }
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: .tanzeelDemoShowQueue)) { _ in showQueue = true }
            .onReceive(NotificationCenter.default.publisher(for: .tanzeelDemoShowLimit)) { showLimit = $0.object as? Bool ?? true }
            #endif
            .fullScreenCover(item: $paywall) { reason in
                PaywallView(reason: reason) { paywall = nil }
            }
            .sheet(item: Binding(get: { manager.firstSuccess }, set: { manager.firstSuccess = $0 })) { info in
                FirstSuccessCard(info: info) {
                    manager.firstSuccess = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        paywall = .firstSuccess
                    }
                } onClose: {
                    manager.firstSuccess = nil
                }
                .presentationDetents([.height(330)])
            }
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
        .modifier(LinkDrop())
    }

    // MARK: - List

    private var downloadsList: some View {
        List {
            Section {
                SummaryCard(snapshot: manager.snapshot) { showLimit = true }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                if showingPrivate && vault.isUnlocked {
                    HStack {
                        Label(tr("المجلد الخاص", "Private folder"), systemImage: "lock.open.fill")
                            .font(.headline)
                        Spacer()
                        Button(tr("قفل", "Lock")) {
                            withAnimation(.smooth) { showingPrivate = false; vault.lock() }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.green)
                    }
                    .padding(14)
                    .glassEffect(.regular.tint(.green.opacity(0.15)), in: .rect(cornerRadius: 20))
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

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
                        pace: manager.steadySpeeds[item.id],
                        pieceFractions: item.state == .completed ? [] : manager.pieceFractions(for: item),
                        connections: manager.activeConnections(for: item.id),
                        onUpgrade: { paywall = .speed },
                        queuePosition: item.isQueued ? manager.queuePosition(of: item.id) : nil,
                        isFirst: manager.transferFirstID == item.id,
                        onPlay: PlaybackCenter.shared.canPlay(item) ? { PlaybackCenter.shared.open(item) } : nil,
                        onPrimaryAction: { primaryAction(for: item) }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if showsDetail {
                            withAnimation(.smooth(duration: 0.25)) { selected = item.id }
                        } else if item.state == .completed, let url = item.localURL {
                            show(url)
                        }
                    }
                    .overlay {
                        if showsDetail, item.id == detailItem?.id {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(.teal.opacity(0.75), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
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

    private var detailItem: DownloadItem? {
        let shown = visibleItems
        return shown.first { $0.id == selected } ?? shown.first { $0.state == .downloading } ?? shown.first
    }

    @ViewBuilder
    private var detail: some View {
        if let item = detailItem {
            TransferDetail(
                item: item,
                isFirst: manager.transferFirstID == item.id,
                onPrimary: { primaryAction(for: item) },
                onFirst: {
                    if manager.transferFirstID == item.id { manager.endTransferFirst() }
                    else if pro.isPro { manager.transferFirst(item.id) } else { paywall = .queue }
                },
                onNewLink: item.canRefreshLink ? { startRefresh(item) } : nil,
                onPlay: PlaybackCenter.shared.canPlay(item) ? { PlaybackCenter.shared.open(item) } : nil
            )
            .contextMenu { contextMenu(for: item) }
            .measured("detail")
        } else {
            Color.clear
        }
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
        if pane == nil {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(tr("الإعدادات", "Settings"))
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Label(tr("إضافة رابط", "Add link"), systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.glassProminent)
                .tint(.teal)
                .keyboardShortcut("n", modifiers: .command)
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    FilesAppOpener.openDownloadsFolder()
                } label: {
                    Label(tr("فتح المجلد في تطبيق الملفات", "Open folder in Files"), systemImage: "folder")
                }
                Button {
                    openPrivateFolder()
                } label: {
                    Label(tr("المجلد الخاص", "Private folder"), systemImage: "lock.shield")
                }
                Divider()
                Button {
                    showQueue = true
                } label: {
                    Label(tr("ترتيب النقل", "Transfer order"), systemImage: "list.number")
                }
                Button {
                    showLimit = true
                } label: {
                    Label(tr("حد السرعة", "Speed limit"), systemImage: "gauge.with.dots.needle.33percent")
                }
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
        case .failed where item.needsNewLink: startRefresh(item)
        case .paused, .failed: manager.resume(item.id)
        case .completed:
            if let url = item.localURL {
                if item.isPrivate != true, ArchiveCenter.isArchive(url) { ArchiveCenter.shared.open(url) } else { show(url) }
            }
        }
    }

    /// Videos and songs go to Merula when it's its turn, everything else to Apple's preview.
    private func show(_ url: URL) {
        if !MerulaHost.shared.take(url) { previewURL = url }
    }

    /// Link refresh: Pro, or free for people who used Tanzeel before Pro.
    private func startRefresh(_ item: DownloadItem) {
        if pro.isPro || ProAccess.isLegacyUser { refreshing = item } else { paywall = .refreshLink }
    }

    private func openPrivateFolder() {
        guard pro.isPro else { paywall = .vault; return }
        Task {
            if await vault.unlock() {
                withAnimation(.smooth) { showingPrivate = true }
            }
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
            MerulaMenuButton(url: url)
            ShareLink(item: url) { Label(tr("مشاركة", "Share"), systemImage: "square.and.arrow.up") }
            if item.isPrivate != true {
                Button { AppRouter.shared.reveal(url.deletingLastPathComponent()) } label: {
                    Label(tr("إظهار في ملفاتي", "Show in My Files"), systemImage: "folder")
                }
            }
        } else if item.state.isActive {
            Button { manager.pause(item.id) } label: { Label(tr("إيقاف مؤقت", "Pause"), systemImage: "pause.fill") }
        } else {
            Button { manager.resume(item.id) } label: { Label(tr("استئناف", "Resume"), systemImage: "play.fill") }
        }
        if item.state != .completed {
            if manager.transferFirstID == item.id && item.state.isActive {
                Button { manager.endTransferFirst() } label: {
                    Label(tr("رجّعه للترتيب العادي", "Back to normal order"), systemImage: "arrow.uturn.down")
                }
            } else {
                Button {
                    if pro.isPro { manager.transferFirst(item.id) } else { paywall = .queue }
                } label: {
                    Label(tr("انقله أولاً", "Transfer first"), systemImage: "arrow.up.to.line")
                }
            }
            Button { showQueue = true } label: {
                Label(tr("ترتيب النقل…", "Transfer order…"), systemImage: "list.number")
            }
        }
        // Everyone: the store listing promises it.
        if item.state == .completed, item.isPrivate != true, let url = item.localURL, ArchiveCenter.isArchive(url) {
            Button { ArchiveCenter.shared.open(url) } label: { Label(tr("شوف المحتويات", "Look inside"), systemImage: "doc.zipper") }
            Button { ArchiveCenter.shared.unpackAll(url) } label: { Label(tr("فك الكل", "Unzip all"), systemImage: "arrow.up.bin") }
        }
        if item.state == .completed {
            Button {
                if !pro.isPro { paywall = .vault } else { manager.setPrivate(item.id, item.isPrivate != true) }
            } label: {
                Label(item.isPrivate == true ? tr("إخراج من المجلد الخاص", "Move out of Private") : tr("نقل إلى المجلد الخاص", "Move to Private"),
                      systemImage: item.isPrivate == true ? "lock.open" : "lock.shield")
            }
        }
        if item.canRefreshLink {
            Button { startRefresh(item) } label: {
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

/// Free tier, once: after the first sizeable file finishes.
struct FirstSuccessCard: View {
    let info: FirstSuccessInfo
    var onTryPro: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)
            Text(tr("انحفظ ملفك بـ \(TanzeelFormat.duration(info.seconds))",
                    "Saved in \(TanzeelFormat.duration(info.seconds))"))
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text(tr("مع Pro بيشتغل الملف على 16 اتصال بدل 4. على الخوادم اللي بتحدد سرعة كل اتصال، هذا ممكن يكون أسرع حتى 4 مرات.",
                    "Pro runs each file on 16 connections instead of 4. On servers that limit each connection, that can be up to 4× faster."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: onTryPro) {
                Label(tr("جرّب Pro", "Try Pro"), systemImage: "bolt.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .tint(.teal)
            Button(tr("لاحقاً", "Later"), action: onClose)
                .font(.subheadline)
        }
        .padding(24)
    }
}
