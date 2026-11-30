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
            Tab("التنزيلات", systemImage: "arrow.down.circle", value: AppTab.downloads) {
                ContentView()
            }
            .badge(manager.snapshot.activeCount)

            Tab("المتصفح", systemImage: "safari", value: AppTab.browser) {
                BrowserView(openDownloads: { selection = .downloads })
            }
        }
        .tint(.teal)
    }
}
