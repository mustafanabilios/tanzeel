import Merula
import QuickLook
import SwiftUI

/// The bridge between Tanzeel and Merula, the player. Every way in goes through here, and so does the question of Pro.
///
/// Merula's own code is the module in `Packages/Merula`, replaced by `scripts/sync_merula.sh`;
/// this folder is Tanzeel's and a sync never touches it.
@MainActor
@Observable
final class MerulaHost {
    static let shared = MerulaHost()

    enum Stage: Equatable { case tour, preparing, player, paywall }

    static let opensMediaKey = "merula.opensMedia"
    private static let tourKey = "merula.tourSeen"
    private static let placesKey = "merula.places"

    /// The full-screen cover.
    var isOpen = false { didSet { if oldValue, !isOpen { closingSince = Date() } } }
    private(set) var stage = Stage.player
    /// Goes up when Merula closes, so the card in My Files reads the last position again.
    private(set) var version = 0

    /// What to open again once Pro is there.
    private var pending: (url: URL, among: [URL])?
    private var isStarting = false
    private var openWhenGone = false
    /// The cover is still sliding away, and what it showed stops when it has gone. A tap in that moment waits for it.
    private var closingSince: Date?
    private var tapWhileClosing: (open: () -> Void, at: Date)?

    private func waits(_ open: @escaping () -> Void) -> Bool {
        guard let closingSince, Date().timeIntervalSince(closingSince) < 10 else { return false }
        tapWhileClosing = (open, Date())
        return true
    }
    /// A transfer that is being watched while it arrives, and the address Merula reads it from.
    private(set) var stream: (id: UUID, url: URL?)?
    private var waiting: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private var merula: Merula { Merula.shared }

    private init() {
        defaults.register(defaults: [Self.opensMediaKey: true])
        merula.isPro = { ProStore.shared.isPro }
        merula.onTrialEnd = { MerulaHost.shared.trialEnded() }
        merula.onClose = { MerulaHost.shared.close() }
    }

    /// The NEW label belongs to 3.0 and goes away by itself with the next version.
    static let isNew = WhatsNew.version == "3.0" || WhatsNew.version.hasPrefix("3.0.")

    var isPro: Bool { ProStore.shared.isPro }

    // MARK: Which files

    /// What Apple's preview plays by itself. For everything else Merula is the only way to see it.
    private static let previewed: Set<String> = ["mp4", "m4v", "mov", "3gp", "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf"]

    static func plays(_ url: URL) -> Bool { Merula.plays(url) }

    /// The private folder stays private: nothing in it reaches Merula's library, its history or the lock screen.
    private static func isPrivate(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(DownloadPaths.privateFolder.standardizedFileURL.path) }

    /// Can it be opened in Merula, whoever asks?
    static func offers(_ url: URL) -> Bool { plays(url) && !isPrivate(url) }

    /// A file was tapped. True when Merula takes it; otherwise the caller shows Apple's preview.
    /// With Pro that is every video and song, unless the switch in Settings is off. Without Pro, the ones the preview can't play.
    func take(_ url: URL, among: [URL] = []) -> Bool {
        guard Self.offers(url) else { return false }
        if isPro { guard defaults.bool(forKey: Self.opensMediaKey) else { return false } } else {
            guard !Self.previewed.contains(url.pathExtension.lowercased()) else { return false }
        }
        open(url, among: among)
        return true
    }

    // MARK: Opening

    private func prepareLanguage() {
        let lang = L10n.current
        merula.setLanguage(folder: lang == "pt" ? "pt-BR" : lang, locale: L10n.locale(for: lang))
    }

    func open(_ url: URL, among: [URL] = [], fromStart: Bool = false) {
        guard !isOpen, !isStarting, !waits({ self.open(url, among: among, fromStart: fromStart) }) else { return }
        isStarting = true
        prepareLanguage()
        pending = (url, among)
        stage = .player
        Task {
            defer { isStarting = false }
            if let place = takePlace(of: url) { await merula.setPosition(place, of: url) }
            guard await merula.open(url, among: among, fromStart: fromStart) else {
                pending = nil
                DownloadManager.shared.post(tr("ما قدرنا نشغّل الملف", "Couldn't play this file"), url.lastPathComponent, isError: true)
                return
            }
            isOpen = true
        }
    }

    /// Merula with its own library. First time: one page about what it is.
    func openLibrary() {
        guard !isOpen, !isStarting, !waits({ self.openLibrary() }) else { return }
        prepareLanguage()
        pending = nil
        if defaults.bool(forKey: Self.tourKey) { showLibrary() } else { stage = .tour }
        isOpen = true
    }

    /// For a button inside a sheet: the sheet closes first, and its `onDismiss` calls `openIfAsked`.
    func openOnceDismissed() { openWhenGone = true }

    func openIfAsked() {
        guard openWhenGone else { return }
        openWhenGone = false
        openLibrary()
    }

    func tourFinished() {
        defaults.set(true, forKey: Self.tourKey)
        showLibrary()
    }

    private func showLibrary() {
        merula.openLibrary()
        stage = .player
    }

    /// The bar above the tabs was tapped, or a film comes back from its own window.
    func showNowPlaying() {
        guard !isOpen, merula.nowPlaying != nil, !waits({ self.showNowPlaying() }) else { return }
        prepareLanguage()
        merula.showNowPlaying()
        stage = .player
        isOpen = true
    }

    // MARK: While it is still arriving

    /// Formats Apple's player doesn't know, watched while the rest arrives.
    func watch(_ item: DownloadItem) {
        guard !isOpen, !isStarting, !waits({ self.watch(item) }) else { return }
        prepareLanguage()
        pending = nil
        stage = .preparing
        stream = (item.id, nil)
        PlaybackCenter.shared.openForMerula(item)
        isOpen = true
        let id = item.id, title = item.fileName
        waiting = Task {
            while !Task.isCancelled {
                if case .ready = PlaybackCenter.shared.start(id), let url = PlaybackCenter.shared.playerURL(id) {
                    stream = (id, url)
                    merula.open(stream: url, title: title, at: place(of: title))
                    if stage == .preparing { stage = .player }
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func endStream() {
        waiting?.cancel()
        waiting = nil
        guard let stream else { return }
        self.stream = nil
        if let url = stream.url, let item = DownloadManager.shared.items.first(where: { $0.id == stream.id }) {
            remember(merula.leaveStream(url), of: item.fileName)
        }
        PlaybackCenter.shared.close()
    }

    /// Where someone stopped in a film that was still arriving, by its name, until the complete file is opened.
    private func remember(_ seconds: Double, of name: String) {
        var places = defaults.dictionary(forKey: Self.placesKey) as? [String: Double] ?? [:]
        places[name] = seconds > 5 ? seconds : nil
        if places.count > 40 { places = [name: seconds] }
        defaults.set(places, forKey: Self.placesKey)
    }

    private func place(of name: String) -> Double { (defaults.dictionary(forKey: Self.placesKey) as? [String: Double])?[name] ?? 0 }

    private func takePlace(of url: URL) -> Double? {
        let seconds = place(of: url.lastPathComponent)
        guard seconds > 0 else { return nil }
        remember(0, of: url.lastPathComponent)
        return seconds
    }

    // MARK: The free minutes and Pro

    private func trialEnded() {
        if isOpen || isStarting { stage = .paywall } else { ProStore.shared.presentedReason = .merula }
    }

    /// The paywall closed: either Pro is active now, or the person said no.
    func paywallClosed() {
        guard isPro else {
            merula.stop()
            if merula.isLibraryShown { stage = .player } else { close() }
            return
        }
        stage = .player
        if merula.nowPlaying != nil { merula.proArrived() } else if let pending {
            Task { _ = await merula.open(pending.url, among: pending.among) }
        } else if !merula.isLibraryShown { showLibrary() }
    }

    // MARK: Closing

    func close() {
        guard isOpen else { return }
        isOpen = false
    }

    /// A file opened from another app belongs to My Files.
    func makeRoom() { close() }

    /// After the cover has gone.
    func closed() {
        endStream()
        merula.closed()
        pending = nil
        version += 1
        closingSince = nil
        if let tap = tapWhileClosing {
            tapWhileClosing = nil
            if Date().timeIntervalSince(tap.at) < 12 { tap.open() }
        }
    }
}

// MARK: - The cover

struct MerulaHostView: View {
    private var host: MerulaHost { MerulaHost.shared }
    private var merula: Merula { Merula.shared }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch host.stage {
            case .tour:
                MerulaTourView(onFinish: { host.tourFinished() }, onLater: { host.close() }).transition(.opacity)
            case .preparing:
                preparing.transition(.opacity)
            case .player:
                MerulaView()
                    .overlay(alignment: .top) {
                        if let left = merula.trialLeft, merula.nowPlaying != nil { TrialPill(left: left).padding(.top, 60) }
                    }
                    .transition(.opacity)
            case .paywall:
                PaywallView(reason: .merula) { host.paywallClosed() }.transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: host.stage)
    }

    private var preparing: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large).tint(MerulaStyle.beak)
            Text(tr("بنجهّز البداية…", "Getting the beginning ready…")).font(.headline)
            Text(tr("الباقي بيوصل وانت بتحضر", "The rest arrives while you watch")).font(.subheadline).foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button { host.close() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 26, height: 26) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(tr("إغلاق", "Close"))
                .padding(16)
        }
    }
}

/// The free minutes, counted down over the film. Says plainly what happens when they are over.
private struct TrialPill: View {
    let left: Double

    var body: some View {
        Label(tr("تجربة Merula: باقي \(clock)", "Trying Merula: \(clock) left"), systemImage: "hourglass")
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
            .allowsHitTesting(false)
    }

    private var clock: String { Duration.seconds(left.rounded(.up)).formatted(.time(pattern: .minuteSecond)) }
}

extension View {
    /// Everything Merula shows over Tanzeel hangs here, with the bar for what plays on after it closed.
    func merulaPresenter() -> some View { modifier(MerulaPresenter()) }
}

private struct MerulaPresenter: ViewModifier {
    @Bindable private var host = MerulaHost.shared

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $host.isOpen, onDismiss: { host.closed() }) { MerulaHostView() }
            .onChange(of: Merula.shared.wantsScreen) { _, wanted in
                // Back from Picture in Picture.
                if wanted, !host.isOpen { host.showNowPlaying() }
            }
    }
}
