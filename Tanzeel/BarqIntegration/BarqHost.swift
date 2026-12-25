import PhotosUI
import SwiftUI

/// The bridge between Tanzeel and Barq. Every way into Barq goes through `open`, which checks Pro first,
/// and closing it stops everything Barq was doing.
///
/// Barq's own code is in `Tanzeel/BarqVendor` and is replaced by `scripts/sync_barq.sh`;
/// this folder is Tanzeel's and a sync never touches it.
@MainActor
@Observable
final class BarqHost {
    static let shared = BarqHost()

    enum Stage: String { case tour, paywall, preparing, transfer }

    private enum Keys {
        /// Set once someone with Pro has entered Barq.
        static let onboardingSeen = "barq.onboardingSeen"
        /// The three pages were shown, whatever came after them.
        static let tourShown = "barq.tourShown"
    }

    /// The full-screen cover: tour, paywall or Barq itself.
    var isOpen = false
    var isReplayingTour = false
    private(set) var stage = Stage.tour
    private(set) var flow: Flow?
    /// Goes up when Barq closes, so My Files reads its folder again.
    private(set) var filesVersion = 0

    /// Barq's lightning: the first time Barq is opened after Tanzeel starts, as in Barq itself. Not after
    /// the tour, and never between a picked file and "Who gets it?".
    private(set) var playsSplash = false
    private var splashPlayed = false

    private var item: URL?
    private var preparing: Task<Void, Never>?
    private var openWhenGone = false
    /// The cover is still sliding away. A tap in that moment waits for it.
    private var closingSince: Date?
    private var tapWhileClosing: (url: URL?, at: Date)?
    private let defaults = UserDefaults.standard

    private init() {}

    /// The NEW label belongs to 2.0 and goes away by itself with the next version.
    static let isNew = WhatsNew.version == "2.0" || WhatsNew.version.hasPrefix("2.0.")

    private var knowsBarq: Bool { defaults.bool(forKey: Keys.onboardingSeen) || defaults.bool(forKey: Keys.tourShown) }

    // MARK: Opening

    /// Opens Barq, with a file or folder from My Files ready to send if one is given.
    /// First time: the three pages. After that: straight in with Pro, the paywall without it.
    func open(sending url: URL? = nil) {
        guard !isOpen else { return }
        if let closingSince, Date().timeIntervalSince(closingSince) < 3 {
            tapWhileClosing = (url, Date())
            return
        }
        closingSince = nil
        item = url
        if knowsBarq { startFlow() } else { stage = .tour }
        isOpen = true
    }

    /// For a button inside a sheet: the sheet closes first, and its `onDismiss` calls `openIfAsked`.
    func openOnceDismissed() { openWhenGone = true }

    func openIfAsked() {
        guard openWhenGone else { return }
        openWhenGone = false
        open()
    }

    /// Last button of the tour, and Skip.
    func tourFinished() {
        defaults.set(true, forKey: Keys.tourShown)
        startFlow()
    }

    /// "Not now" on the last page.
    func tourDeclined() {
        defaults.set(true, forKey: Keys.tourShown)
        close()
    }

    /// The paywall closed: either Pro is active now, or the person said no.
    func paywallClosed() {
        if ProStore.shared.isPro { startFlow() } else { close() }
    }

    func replayTour() { isReplayingTour = true }

    private func startFlow() {
        // The one door to Barq's screens. Without Pro it leads to the paywall.
        guard ProStore.shared.isPro else { stage = .paywall; return }
        defaults.set(true, forKey: Keys.onboardingSeen)
        if !TransferCenter.shared.isBusy { FileStore.cleanCaches() }
        AndroidLink.forgetOldNetworks()
        if DotPipeline.shared == nil { DotPipeline.prepare() } // the moving picture; nothing waits for it
        playsSplash = !splashPlayed && item == nil && BarqSettings.shared.onboarded
        splashPlayed = true
        WiFiMonitor.shared.start()
        let flow = Flow()
        self.flow = flow
        if let item { prepare(item, for: flow) } else { stage = .transfer }
        item = nil
    }

    /// Copies the picked file (a folder becomes a ZIP) and goes straight to "Who gets it?".
    /// The original stays in My Files.
    private func prepare(_ url: URL, for flow: Flow) {
        stage = .preparing
        preparing = Task {
            let file = await Task.detached(priority: .userInitiated) { () -> OutgoingFile? in
                try? FileStore.importForSending(url, move: false, into: FileStore.newFolder(in: FileStore.outgoingRoot))
            }.value
            guard !Task.isCancelled, self.flow === flow else {
                if let file { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                return
            }
            guard let file else {
                close()
                DownloadManager.shared.post(tr("تعذّر تجهيز الملف", "Couldn't prepare the file"), url.lastPathComponent, isError: true)
                return
            }
            flow.selection.restore([file])
            flow.go(.sendWho)
            stage = .transfer
        }
    }

    // MARK: Closing

    /// Barq's close button. Not reachable while a transfer is running: its screen covers it.
    func close() {
        guard isOpen else { return }
        shutDown()
        isReplayingTour = false
        closingSince = Date()
        isOpen = false
    }

    /// A file opened from another app belongs to My Files; make room unless a transfer is running.
    func makeRoom() {
        if isOpen, !TransferCenter.shared.isBusy { close() }
    }

    /// After the cover has gone.
    func closed() {
        shutDown()
        flow = nil
        item = nil
        closingSince = nil
        filesVersion += 1
        if let tap = tapWhileClosing {
            tapWhileClosing = nil
            if Date().timeIntervalSince(tap.at) < 5 { open(sending: tap.url) }
        }
    }

    /// "See the files": My Files, at the Received folder.
    func showReceivedFiles() {
        try? FileManager.default.createDirectory(at: FileStore.receivedFolder, withIntermediateDirectories: true)
        close()
        AppRouter.shared.reveal(FileStore.receivedFolder)
    }

    /// Apple's photo or file picker is on the screen, or still sliding away.
    static var isPickerOpen: Bool {
        for window in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) {
            var top = window.rootViewController
            while let next = top?.presentedViewController {
                if next is PHPickerViewController || next is UIDocumentPickerViewController { return true }
                top = next
            }
        }
        return false
    }

    /// Nothing of Barq keeps listening, looking around or running once it is closed.
    private func shutDown() {
        preparing?.cancel()
        preparing = nil
        guard let flow else { return }
        let center = TransferCenter.shared
        if center.incoming != nil { center.answer(accept: false) }
        if center.active?.isFinal == true { center.dismissActive() } else if center.active != nil { center.cancelActive() }
        flow.goHome()   // stops the Android link and the browser page, and drops the picked files
        PeerService.shared.set(.off)
        WiFiMonitor.shared.stop()
        // Turbo turns this back on by itself within a second if it needs to.
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

/// Barq's strings follow the language chosen inside Tanzeel, not only the phone's.
enum BarqL10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bundles: [String: Bundle] = [:]

    static func text(_ key: String) -> String {
        bundle(for: L10n.current).localizedString(forKey: key, value: key, table: nil)
    }

    private static func bundle(for language: String) -> Bundle {
        lock.lock(); defer { lock.unlock() }
        if let known = bundles[language] { return known }
        let folder = language == "pt" ? "pt-BR" : language
        let bundle = Bundle.main.path(forResource: folder, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        bundles[language] = bundle
        return bundle
    }
}

// MARK: - The cover

/// Tour, paywall and Barq share one cover, so moving between them never flashes back to Tanzeel.
struct BarqHostView: View {
    @Bindable private var host = BarqHost.shared
    @ObservedObject private var settings = BarqSettings.shared

    var body: some View {
        ZStack {
            switch host.stage {
            case .tour:
                BarqOnboardingView(onFinish: { host.tourFinished() }, onLater: { host.tourDeclined() })
                    .transition(.opacity)
            case .paywall:
                PaywallView(reason: .barq) { host.paywallClosed() }
                    .transition(.opacity)
            case .preparing:
                preparing
                    .transition(.opacity)
            case .transfer:
                if let flow = host.flow {
                    BarqRootView(flow: flow)
                        .tint(Theme.ink)
                        .overlay(alignment: .topLeading) {
                            // Barq's first question has no way back of its own.
                            if !settings.onboarded {
                                RoundButton(symbol: "xmark", label: "Close") { host.close() }.padding(20)
                            }
                        }
                        .transition(.opacity)
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: host.stage)
        .sheet(isPresented: $host.isReplayingTour) {
            BarqOnboardingView(isReplay: true, onFinish: { host.isReplayingTour = false }, onLater: {})
        }
        .onAppear { AppDelegate.portraitOnly = true }
        .onDisappear { AppDelegate.portraitOnly = false }
    }

    private var preparing: some View {
        VStack(spacing: 24) {
            HStack {
                RoundButton(symbol: "xmark", label: "Close") { host.close() }
                Spacer()
            }
            Spacer()
            ProgressView().controlSize(.extraLarge)
            Text("Getting them ready…").font(.system(size: 24, weight: .bold))
            Spacer()
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page.ignoresSafeArea())
    }
}

extension View {
    /// Everything Barq shows over Tanzeel hangs here.
    func barqPresenter() -> some View { modifier(BarqPresenter()) }
}

private struct BarqPresenter: ViewModifier {
    @Bindable private var host = BarqHost.shared

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $host.isOpen, onDismiss: { host.closed() }) {
                BarqHostView()
            }
    }
}
