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
            AppShell()
                .environment(manager)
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

/// Applies the chosen language (direction + locale) and shows onboarding on first launch.
struct AppShell: View {
    @AppStorage(L10n.storageKey, store: L10n.defaults) private var languageChoice = AppLanguage.system.rawValue
    @AppStorage(OnboardingView.completedKey) private var onboardingCompleted = false

    var body: some View {
        let lang = L10n.resolve(languageChoice)
        ZStack {
            RootView()
                .id(lang) // rebuild every screen so all strings switch instantly

            if !onboardingCompleted {
                OnboardingView(lang: lang) {
                    NotificationService.shared.requestAuthorizationIfNeeded()
                    withAnimation(.smooth(duration: 0.7)) { onboardingCompleted = true }
                }
                .transition(.asymmetric(insertion: .opacity,
                                        removal: .opacity.combined(with: .scale(scale: 1.12))))
                .zIndex(1)
            }
        }
        .environment(\.layoutDirection, L10n.direction(for: lang))
        .environment(\.locale, L10n.locale(for: lang))
        .onChange(of: languageChoice) { _, _ in
            DownloadManager.shared.appDidBecomeActive() // re-render the Live Activity in the new language
        }
    }
}
