import Merula
import SwiftUI
import UIKit

@main
struct TanzeelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    private var manager: DownloadManager { DownloadManager.shared }

    init() {
        AppSettings.registerDefaults()
        #if DEBUG
        DemoDirector.bootstrap()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AppShell()
                .environment(manager)
                .onOpenURL { url in handle(url) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                manager.appDidBecomeActive()
                FileImport.drainInbox()
            case .background:
                manager.appDidEnterBackground()
                PrivateVault.shared.lock()
            default: break
            }
        }
    }

    /// tanzeel://add?url=<link>[&name=][&referer=][&cookie=][&ua=][&kind=stream][&title=]
    /// tanzeel://inbox  — opened by the Safari extension after queueing links.
    /// tanzeel://pro    — opened from the App Store In-App Event; shows Tanzeel Pro.
    private func handle(_ url: URL) {
        // "Open in Tanzeel" / "Copy to Tanzeel" from WhatsApp, Mail, the Files app…
        if url.isFileURL {
            BarqHost.shared.makeRoom()
            MerulaHost.shared.makeRoom()
            FileImport.receive([url])
            return
        }
        guard url.scheme?.lowercased() == "tanzeel" else { return }
        switch url.host?.lowercased() {
        case "inbox":
            manager.drainInbox()
        case "pro":
            // In-App Event deep link: show what Pro adds (no-op for Pro users).
            if !ProStore.shared.isPro { ProStore.shared.presentedReason = .speed }
        case "add":
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            func value(_ name: String) -> String? {
                query.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
            }
            let links = query
                .filter { $0.name == "url" }
                .compactMap { $0.value }
                .flatMap { LinkExtractor.extract(from: $0) }
            guard !links.isEmpty else { return }

            var headers: [String: String] = [:]
            if let referer = value("referer") { headers["Referer"] = referer }
            if let cookie = value("cookie") { headers["Cookie"] = cookie }
            if let agent = value("ua") { headers["User-Agent"] = agent }

            if value("kind") == "stream", let link = links.first {
                manager.pendingStream = PendingStream(url: link, headers: headers, title: value("title"),
                                                      pageURL: value("referer").flatMap(URL.init(string:)))
            } else {
                manager.add(urls: links, customName: value("name"), headers: headers.isEmpty ? nil : headers)
            }
            AppRouter.shared.tab = .downloads
        default:
            break
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppSettings.registerDefaults()
        // Re-create the background session immediately so iOS can deliver events
        // for transfers that finished while the app was not running.
        _ = DownloadManager.shared      // also recreates the video-stream session
        _ = LiveActivityController.shared
        _ = TransferBoard.shared
        FileTrash.empty()
        ProStore.shared.start()
        // Barq only runs while it is open; iOS just wants to hear about its background task at launch.
        BackgroundActivity.registerHandlers()
        return true
    }

    /// Barq's screens are made for an upright phone.
    @MainActor static var portraitOnly = false {
        didSet {
            guard portraitOnly != oldValue else { return }
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                if portraitOnly { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
            }
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.portraitOnly ? .portrait : Device.isPad ? .all : Merula.shared.orientations // Merula's rotate button
    }

    /// iOS relaunched the app in the background because transfers finished.
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        switch identifier {
        case let lane where DownloadManager.laneIdentifiers.contains(lane):
            DownloadManager.shared.setBackgroundCompletionHandler(completionHandler, identifier: lane)
        case let lane where StreamEngine.identifiers.contains(lane):
            _ = DownloadManager.shared // wires the engine callbacks before events arrive
            StreamEngine.shared.setBackgroundCompletionHandler(completionHandler, identifier: lane)
        case HLSDownloader.sessionIdentifier:
            _ = DownloadManager.shared // wires the stream callbacks before events arrive
            HLSDownloader.shared.setBackgroundCompletionHandler(completionHandler)
        default:
            completionHandler()
        }
    }
}

/// Applies the chosen language (direction + locale) and shows onboarding on first launch.
struct AppShell: View {
    @AppStorage(L10n.storageKey, store: L10n.defaults) private var languageChoice = AppLanguage.system.rawValue
    @AppStorage(OnboardingView.completedKey) private var onboardingCompleted = false
    @State private var onboardingPaywall = false
    private var pro: ProStore { ProStore.shared }

    var body: some View {
        let lang = L10n.resolve(languageChoice)
        ZStack {
            RootView()
                .id(lang) // rebuild every screen so all strings switch instantly

            if !onboardingCompleted {
                OnboardingView(lang: lang) {
                    NotificationService.shared.requestAuthorizationIfNeeded()
                    WhatsNew.shared.markSeen()
                    withAnimation(.smooth(duration: 0.7)) { onboardingCompleted = true }
                    // Group A: a soft offer right after the tour (most trials start on day one).
                    if !pro.isPro && !pro.needsHardPaywall { onboardingPaywall = true }
                }
                .transition(.asymmetric(insertion: .opacity,
                                        removal: .opacity.combined(with: .scale(scale: 1.12))))
                .zIndex(1)
            }
        }
        .fullScreenCover(item: Binding(get: { pro.presentedReason }, set: { pro.presentedReason = $0 })) { reason in
            PaywallView(reason: reason) { pro.presentedReason = nil }
                .environment(\.layoutDirection, L10n.direction(for: lang))
        }
        .fullScreenCover(isPresented: $onboardingPaywall) {
            PaywallView(reason: .onboarding) { onboardingPaywall = false }
                .environment(\.layoutDirection, L10n.direction(for: lang))
        }
        // Group B, new installs: the app opens after the one-time purchase.
        .fullScreenCover(isPresented: Binding(get: { onboardingCompleted && pro.needsHardPaywall }, set: { _ in })) {
            PaywallView(reason: .onboarding, isHard: true) {}
                .environment(\.layoutDirection, L10n.direction(for: lang))
        }
        .environment(\.layoutDirection, L10n.direction(for: lang))
        .environment(\.locale, L10n.locale(for: lang))
        #if DEBUG
        .task { await DemoDirector.run(router: AppRouter.shared) }
        .task { await ReliabilityProbe.runIfAsked() }
        .task { await BarqProbe.runIfAsked() }
        .task { await LinkProbe.runIfAsked() }
        .task { await BrowserProbe.runIfAsked() }
        .task { await PadProbe.runIfAsked() }
        .task { await MerulaProbe.runIfAsked() }
        #endif
        // Sheets and covers take their direction from the window, not from the view that opens them.
        .onChange(of: lang, initial: true) { _, lang in
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.traitOverrides.layoutDirection = L10n.direction(for: lang) == .rightToLeft ? .rightToLeft : .leftToRight
            }
        }
        .onChange(of: languageChoice) { _, _ in
            DownloadManager.shared.appDidBecomeActive() // re-render the Live Activity in the new language
        }
    }
}
