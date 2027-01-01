import StoreKit
import SwiftUI

/// Transfers, My Files and the in-app browser, plus app-wide sheets and banners. Tabs on the phone and in a
/// narrow iPad window, `PadWorkspace` on the rest of the iPad.
struct RootView: View {
    @Environment(DownloadManager.self) private var manager
    @Bindable private var router = AppRouter.shared
    @Bindable private var review = ReviewPrompter.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var width

    enum AppTab: String, Hashable {
        case downloads
        case files
        case browser
    }

    var body: some View {
        @Bindable var bindable = manager

        Group {
            if Device.isPad, width != .compact { PadWorkspace().merulaPadBar() } else { tabs.merulaBar() }
        }
        .tint(.teal)
        // Streams from Safari, a pasted .m3u8 or a tanzeel:// link: pick a quality.
        .sheet(item: $bindable.pendingStream) { pending in
            VideoQualitySheet(streamURL: pending.url, headers: pending.headers, pageTitle: pending.title) { choice in
                manager.addStream(choice, pageURL: pending.pageURL)
                router.tab = .downloads
            }
        }
        .overlay(alignment: .top) {
            if let notice = manager.notice {
                NoticeBanner(notice: notice)
                    .id(notice.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { withAnimation(.smooth) { manager.notice = nil } }
                    .task(id: notice.id) {
                        // (With a way back, a little less than the file waits.)
                        try? await Task.sleep(for: .seconds(notice.undo == nil ? 3.5 : FileTrash.seconds - 0.5))
                        guard !Task.isCancelled else { return }
                        withAnimation(.smooth) {
                            if manager.notice?.id == notice.id { manager.notice = nil }
                        }
                    }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: manager.notice)
        .fullScreenCover(item: Binding(get: { PlaybackCenter.shared.session.flatMap { $0.inMerula ? nil : $0 } },
                                       set: { if $0 == nil { PlaybackCenter.shared.close() } })) { session in
            PlayerScreen(session: session)
        }
        .barqPresenter()
        .merulaPresenter()
        .sheet(isPresented: Bindable(WhatsNew.shared).isShowing, onDismiss: { BarqHost.shared.openIfAsked(); MerulaHost.shared.openIfAsked() }) {
            WhatsNewSheet()
                .presentationDetents([.large])
        }
        // What's inside a ZIP, from any tab.
        .sheet(item: Bindable(ArchiveCenter.shared).showing) { model in
            ArchiveView(model: model)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        // Thank-you and rating card: first file, day 10, day 30.
        .sheet(item: $review.card) { moment in
            ReviewCard(moment: moment)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active, !BarqHost.shared.isOpen, !MerulaHost.shared.isOpen else { return }
            WhatsNew.shared.showIfDue()
            if !WhatsNew.shared.isDue { review.appBecameActive() }
        }
        .sensoryFeedback(trigger: manager.notice) { _, new in
            guard let new else { return nil }
            return new.isError ? .warning : .success
        }
    }
    private var tabs: some View {
        TabView(selection: $router.tab) {
            Tab(tr("النقل", "Transfers"), systemImage: "arrow.left.arrow.right.circle", value: AppTab.downloads) {
                ContentView()
            }
            .badge(TransferBoard.shared.activeCount)

            Tab(tr("ملفاتي", "My Files"), systemImage: "folder", value: AppTab.files) {
                MyFilesView()
            }

            Tab(tr("المتصفح", "Browser"), systemImage: "safari", value: AppTab.browser) {
                BrowserView(openDownloads: { router.tab = .downloads })
            }
        }
    }
}
