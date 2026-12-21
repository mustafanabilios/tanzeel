import StoreKit
import SwiftUI

/// Three tabs: transfers, My Files and the in-app browser, plus app-wide sheets and banners.
struct RootView: View {
    @Environment(DownloadManager.self) private var manager
    @Bindable private var router = AppRouter.shared
    @Environment(\.requestReview) private var requestReview

    enum AppTab: Hashable {
        case downloads
        case files
        case browser
    }

    var body: some View {
        @Bindable var bindable = manager

        TabView(selection: $router.tab) {
            Tab(tr("النقل", "Transfers"), systemImage: "arrow.left.arrow.right.circle", value: AppTab.downloads) {
                ContentView()
            }
            .badge(manager.snapshot.activeCount)

            Tab(tr("ملفاتي", "My Files"), systemImage: "folder", value: AppTab.files) {
                MyFilesView()
            }

            Tab(tr("المتصفح", "Browser"), systemImage: "safari", value: AppTab.browser) {
                BrowserView(openDownloads: { router.tab = .downloads })
            }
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
                        try? await Task.sleep(for: .seconds(3.5))
                        withAnimation(.smooth) {
                            if manager.notice?.id == notice.id { manager.notice = nil }
                        }
                    }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: manager.notice)
        .onChange(of: manager.wantsReview) { _, wants in
            guard wants else { return }
            manager.wantsReview = false
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                requestReview()
            }
        }
        .sensoryFeedback(trigger: manager.notice) { _, new in
            guard let new else { return nil }
            return new.isError ? .warning : .success
        }
    }
}
