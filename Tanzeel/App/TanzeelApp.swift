import SwiftUI
import UIKit

@main
struct TanzeelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var manager: DownloadManager { DownloadManager.shared }

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(manager)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .onOpenURL { url in handle(url) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: manager.appDidBecomeActive()
            case .background: manager.appDidEnterBackground()
            default: break
            }
        }
    }

    /// tanzeel://add?url=<encoded link>   (works from Shortcuts, Safari bookmarks, etc.)
    private func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "tanzeel" else { return }
        guard url.host == "add" else { return }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let links = (components?.queryItems ?? [])
            .filter { $0.name == "url" }
            .compactMap { $0.value }
            .flatMap { LinkExtractor.extract(from: $0) }
        let name = components?.queryItems?.first { $0.name == "name" }?.value
        if !links.isEmpty { manager.add(urls: links, customName: name) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppSettings.registerDefaults()
        // Re-create the background session immediately so iOS can deliver events
        // for transfers that finished while the app was not running.
        _ = DownloadManager.shared
        _ = LiveActivityController.shared
        return true
    }

    /// iOS relaunched the app in the background because transfers finished.
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else {
            completionHandler()
            return
        }
        DownloadManager.shared.setBackgroundCompletionHandler(completionHandler)
    }
}
