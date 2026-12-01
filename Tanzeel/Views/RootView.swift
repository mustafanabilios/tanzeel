import SwiftUI

/// Two tabs: downloads list and the in-app browser.
struct RootView: View {
    @Environment(DownloadManager.self) private var manager
    @State private var selection: AppTab = .downloads

    enum AppTab: Hashable {
        case downloads
        case browser
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab(tr("التنزيلات", "Downloads"), systemImage: "arrow.down.circle", value: AppTab.downloads) {
                ContentView()
            }
            .badge(manager.snapshot.activeCount)

            Tab(tr("المتصفح", "Browser"), systemImage: "safari", value: AppTab.browser) {
                BrowserView(openDownloads: { selection = .downloads })
            }
        }
        .tint(.teal)
    }
}
