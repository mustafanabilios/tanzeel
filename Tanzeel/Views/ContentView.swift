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
    /// The transfer whose details are open on the phone, and what to do once they are closed.
    @State private var details: TransferBoard.Row?
    @State private var afterDetails: (() -> Void)?
    @State private var addText = ""
    @State private var taps = 0
    @Environment(\.pane) private var pane
    private var showsDetail: Bool { (pane?.width ?? 0) >= 860 }
    private var pro: ProStore { ProStore.shared }
    private var vault: PrivateVault { PrivateVault.shared }
    /// The list and its rows come from here, not from the engine: see `TransferBoard`.
    private var board: TransferBoard { TransferBoard.shared }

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

    private var visible: [TransferBoard.Entry] {
        if showingPrivate && vault.isUnlocked { return board.entries.filter(\.isPrivate) }
        let shown = board.entries.filter { !$0.isPrivate }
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

                if board.entries.isEmpty {
                    EmptyStateView { showAdd = true }
                } else if showsDetail {
                    HStack(spacing: 0) {
                        downloadsList.frame(width: min(470, (pane?.width ?? 0) * 0.45))
                        detail.padding(EdgeInsets(top: 4, leading: 0, bottom: 16, trailing: 16))
                    }
                } else {
                    downloadsList
                }

                VStack(spacing: 12) {
                    PasteOffer { text in
                        addText = text
                        showAdd = true
                    }
                    if pane == nil { addButton }
                }
                .padding(.bottom, pane == nil ? 0 : 14)
            }
            .navigationTitle(pane == nil ? tr("Tanzeel للملفات", "Tanzeel Files") : tr("النقل", "Transfers"))
            .toolbarTitleDisplayMode(pane == nil ? .automatic : .inlineLarge)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showAdd, onDismiss: { addText = "" }) {
                AddLinksSheet(text: addText)
            }
            .sheet(item: $details, onDismiss: {
                afterDetails?()
                afterDetails = nil
            }) { row in
                TransferDetailHost(row: row, inSheet: true, actions: detailActions(for: row))
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sensoryFeedback(.selection, trigger: taps)
            // The private folder closes with the app, and so does what was open from it.
            .onChange(of: vault.isUnlocked) { _, open in
                guard !open else { return }
                showingPrivate = false
                if let url = previewURL, url.standardizedFileURL.path.hasPrefix(DownloadPaths.privateFolder.standardizedFileURL.path) { previewURL = nil }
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
            .onReceive(NotificationCenter.default.publisher(for: .tanzeelDemoShowDetails)) { details = ($0.object as? UUID).flatMap { board.row($0) } }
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
                        FileTrash.delete(item, withFile: true)
                    }
                    // (The list is the only way to a private file.)
                    if item.isPrivate != true {
                        Button(tr("إزالة من القائمة فقط", "Remove from list only")) { FileTrash.delete(item, withFile: false) }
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
                LiveSummary { showLimit = true }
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
                ForEach(visible) { entry in transfer(entry.row) }

                if visible.isEmpty {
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
                .frame(height: ClipboardOffer.shared.hasLink ? 145 : 80)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .animation(.smooth, value: board.entries)
    }

    private func transfer(_ row: TransferBoard.Row) -> some View {
        TransferRowHost(
            row: row,
            isFirst: board.firstID == row.id,
            isOpen: showsDetail && row.id == detailID,
            onUpgrade: { paywall = .speed },
            onPrimary: { act(on: row.item) },
            onTap: { tap(row) }
        ) { item in
            contextMenu(for: item)
        } leading: { item in
            leadingSwipe(for: item)
        } onDelete: { item in
            pendingDelete = item
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func tap(_ row: TransferBoard.Row) {
        if showsDetail {
            withAnimation(.smooth(duration: 0.25)) { selected = row.id }
        } else if row.item.state != .completed {
            details = row
        } else {
            act(on: row.item)
        }
    }

    private var detailID: UUID? {
        let shown = visible
        return (shown.first { $0.id == selected } ?? shown.first { $0.state == .downloading } ?? shown.first)?.id
    }

    @ViewBuilder
    private var detail: some View {
        if let id = detailID, let row = board.row(id) {
            TransferDetailHost(row: row, inSheet: false, actions: detailActions(for: row))
                .contextMenu { contextMenu(for: row.item) }
                .measured("detail")
        } else {
            Color.clear
        }
    }

    /// The same buttons beside the list and in the phone's sheet. What opens another screen closes the sheet first.
    private func detailActions(for row: TransferBoard.Row) -> TransferDetailHost.Actions {
        func leave(_ next: @escaping () -> Void) {
            if details == nil { next() } else {
                afterDetails = next
                details = nil
            }
        }
        return .init(
            primary: {
                let item = row.item
                if item.state == .completed || item.needsNewLink { leave { act(on: item) } } else { act(on: item) }
            },
            first: {
                if board.firstID == row.id { manager.endTransferFirst() }
                else if pro.isPro { manager.transferFirst(row.id) } else { leave { paywall = .queue } }
            },
            newLink: { leave { startRefresh(row.item) } },
            play: { leave { PlaybackCenter.shared.open(row.item) } },
            reveal: { url in leave { AppRouter.shared.reveal(url.deletingLastPathComponent()) } },
            barq: { url in leave { BarqHost.shared.open(sending: url) } },
            merula: { url in leave { MerulaHost.shared.open(url) } }
        )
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
        .opacity(board.entries.isEmpty ? 0 : 1)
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
                .disabled(!board.hasPausedOrFailed)
                Button {
                    manager.pauseAll()
                } label: {
                    Label(tr("إيقاف الكل مؤقتاً", "Pause all"), systemImage: "pause.fill")
                }
                .disabled(!board.hasActive)
                Divider()
                Button {
                    FileTrash.clearList()
                } label: {
                    Label(tr("مسح المكتملة من القائمة", "Clear completed from list"), systemImage: "checkmark.circle.badge.xmark")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
        }
    }

    // MARK: - Actions

    private func act(on item: DownloadItem) {
        taps += 1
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
            if board.firstID == item.id && item.state.isActive {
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
        if !item.url.isFileURL {
            Button {
                UIPasteboard.general.url = item.url
                ClipboardOffer.shared.dismiss()
            } label: {
                Label(tr("نسخ الرابط", "Copy link"), systemImage: "link")
            }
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

/// Soft colored backdrop so the Liquid Glass surfaces have something to refract. Drawn as gradients: blurring real
/// circles this wide is worked out again for every frame that moves over them.
struct AmbientBackground: View {
    /// How a disc looks after a blur, from its middle to where it has faded out.
    private static let fade: [Double] = [0.715, 0.675, 0.568, 0.42, 0.268, 0.146, 0.067, 0.026, 0]

    var body: some View {
        // An overlay: the glows are wider than the screen and must not make anything else as wide.
        Color(.systemGroupedBackground)
            .overlay {
                ZStack {
                    glow(.teal, 0.35, reach: 454, x: 140, y: -260)
                    glow(.indigo, 0.30, reach: 434, x: -150, y: 120)
                    glow(.cyan, 0.22, reach: 392, x: 120, y: 380)
                }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    private func glow(_ color: Color, _ strength: Double, reach: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        let stops = Self.fade.enumerated().map { step, amount in
            Gradient.Stop(color: color.opacity(strength * amount), location: Double(step) / Double(Self.fade.count - 1))
        }
        return Circle()
            .fill(RadialGradient(stops: stops, center: .center, startRadius: 0, endRadius: reach))
            .frame(width: reach * 2, height: reach * 2)
            .offset(x: x, y: y)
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
