import AVKit
import SahraCore
import SwiftUI

/// What the film screen is showing besides the film.
@Observable
final class PlayerInterface {
    enum Panel: Hashable { case subtitles, audio, speed, more, queue, information }
    enum Indicator: Equatable {
        case seek(target: Double, delta: Double)
        case brightness(Double)
        case volume(Double)
        case skip(seconds: Double, forward: Bool)
    }

    private(set) var showsControls = true
    var panel: Panel?
    var isLocked = false
    var indicator: Indicator?
    /// The time under the finger on the bar.
    var scrubTime: Double?

    /// The phone stands half open on a table, and the controls have their own half.
    var isOnTable = false { didSet { if isOnTable != oldValue { isOnTable ? keep() : reveal() } } }

    @ObservationIgnored private var hiding: Task<Void, Never>?

    func reveal(for seconds: Double = 3.5) {
        showsControls = true
        hiding?.cancel()
        // VoiceOver needs the controls to stay where they are.
        guard !isOnTable, !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning, !LaunchOptions.keepsControls else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.panel == nil, self.scrubTime == nil else { return }
            self.showsControls = false
        }
    }

    func keep() {
        hiding?.cancel()
        showsControls = true
    }

    func toggle() { showsControls ? hide() : reveal() }

    func hide() {
        hiding?.cancel()
        guard !isOnTable else { return }
        showsControls = false
    }

    func open(_ new: Panel) {
        panel = new
        keep()
    }

    func closePanel() {
        panel = nil
        reveal()
    }

    /// Shows an indicator briefly once the finger is gone.
    func release(after seconds: Double = 0.6) {
        let shown = indicator
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if indicator == shown { indicator = nil }
        }
    }
}

struct PlayerScreen: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(Preferences.self) private var preferences
    @State private var interface = PlayerInterface()
    @State private var levels = SystemLevels()
    @State private var pointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let fold = proxy.fold
            // Half open on a table: the film stands above the fold, and everything to touch lies flat below it.
            let table = fold?.isHorizontal == true ? fold : nil
            let isWide = table == nil && (proxy.size.width > proxy.size.height || proxy.size.width >= 700)
            let desk = table?.frame.maxY ?? 0
            ZStack {
                Color.black.ignoresSafeArea()
                ZStack {
                    PictureHost(surface: player.surface, volumeView: levels.volumeView) { levels.attach(to: $0) }
                        .ignoresSafeArea()
                        .opacity(player.isSoundOnly || player.phase == .failed ? 0 : 1)
                        .accessibilityHidden(true)
                    if player.isSoundOnly { SoundOnlyBackdrop() }

                    // On a table the controls are somewhere else, so the lines have no reason to move out of their way.
                    SubtitleOverlay(controlsVisible: interface.showsControls && !interface.isLocked && table == nil)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)

                    PlayerGestureLayer(player: player, interface: interface, levels: levels, preferences: preferences.playback)
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                    if player.phase != .failed { PlayerIndicators().allowsHitTesting(false) }
                }
                .padding(.bottom, table.map { max(0, proxy.size.height - $0.frame.minY) } ?? 0)

                if player.phase == .failed {
                    PlayerFailureView()
                } else if interface.isLocked {
                    LockedControls().padding(.top, desk)
                } else {
                    PlayerControls(isWide: isWide, isOnTable: table != nil, shift: Self.shift(for: fold, in: proxy.size)).padding(.top, desk)
                }
                PlayerPanelHost(isWide: isWide).padding(.top, desk)
            }
            .onChange(of: table != nil, initial: true) { _, isOnTable in interface.isOnTable = isOnTable }
            .animation(reduceMotion ? Motion.fade : Motion.standard, value: interface.panel)
            .animation(Motion.fade, value: interface.showsControls)
            .animation(Motion.fade, value: interface.isLocked)
        }
        .environment(interface)
        .environment(\.colorScheme, .dark)
        .tint(Theme.Colors.accent)
        .statusBarHidden(!interface.showsControls || interface.isLocked || interface.isOnTable)
        .persistentSystemOverlays(interface.showsControls ? .automatic : .hidden)
        .onContinuousHover { phase in
            // Moving the pointer brings the controls back. A finger or a click also counts as a pointer that is there, but it does not move.
            guard case .active(let point) = phase else { return pointer = nil }
            defer { pointer = point }
            guard let last = pointer, hypot(point.x - last.x, point.y - last.y) > 3, interface.panel == nil, !interface.isLocked else { return }
            interface.reveal()
        }
        .onAppear { interface.reveal(for: 4) }
        .onDisappear {
            levels.restoreBrightness()
            AppDelegate.hold(.allButUpsideDown, in: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        }
        .onChange(of: player.phase) { _, phase in if phase == .paused || phase == .ended { interface.keep() } else if phase == .playing, interface.showsControls { interface.reveal() } }
        .onChange(of: player.item?.id) { interface.panel = nil }
        .alert("Look for subtitles online?", isPresented: Bindable(player.subtitles).asksAboutOnline) {
            Button("Look for Subtitles") { player.subtitles.answerAboutOnline(true) }
            Button("Not Now", role: .cancel) { player.subtitles.answerAboutOnline(false) }
        } message: {
            Text("Merula sends the title and a fingerprint of the file to OpenSubtitles and SubDL. Never the video itself.")
        }
        .accessibilityAction(.escape) { player.closePlayer() }
        .accessibilityAction(.magicTap) { player.togglePlayPause() }
    }

    /// Held like a book, the middle of the screen is the fold. The play button moves to the right half, where a thumb is.
    private static func shift(for fold: Fold?, in size: CGSize) -> CGFloat {
        guard let fold, !fold.isHorizontal else { return 0 }
        return (fold.frame.maxX + size.width) / 2 - size.width / 2
    }
}

/// Puts the engine's view on screen. The view belongs to the engine, so changing engines swaps it without a flash.
private struct PictureHost: UIViewRepresentable {
    let surface: UIView?
    let volumeView: UIView
    let onScreen: (UIScreen?) -> Void

    func makeUIView(context: Context) -> Holder {
        let view = Holder()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.addSubview(volumeView)
        view.onScreen = onScreen
        return view
    }

    func updateUIView(_ view: Holder, context: Context) { view.show(surface) }

    final class Holder: UIView {
        private weak var current: UIView?
        var onScreen: ((UIScreen?) -> Void)?

        func show(_ surface: UIView?) {
            guard surface !== current || surface?.superview !== self else { return }
            if current?.superview === self { current?.removeFromSuperview() }
            current = surface
            guard let surface else { return }
            surface.frame = bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(surface)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            current?.frame = bounds
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onScreen?(window?.windowScene?.screen)
        }
    }
}

private struct SoundOnlyBackdrop: View {
    @Environment(PlaybackCenter.self) private var player

    var body: some View {
        if let item = player.item {
            VStack(spacing: Theme.Spacing.l) {
                Artwork(item: item).aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: 360)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .opacity(0.6)
                Label("Sound only", systemImage: "waveform").font(.headline).foregroundStyle(.white.opacity(0.8))
            }
            .padding(Theme.Spacing.xl)
        }
    }
}

// MARK: - Failure

private struct PlayerFailureView: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(LibraryStore.self) private var library
    @State private var isLocating = false

    var body: some View {
        CenteredScroll {
            VStack(spacing: Theme.Spacing.l) {
                Image(systemName: symbol).font(.system(size: 44, weight: .light)).foregroundStyle(Theme.Colors.accent)
                Text(title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                Text(advice).font(.body).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                if isMissing {
                    Button { isLocating = true } label: { Label("Find the File", systemImage: "folder") }.buttonStyle(PrimaryButtonStyle())
                } else if player.failure != .protected {
                    Button { player.retry() } label: { Label("Try Again", systemImage: "arrow.clockwise") }.buttonStyle(PrimaryButtonStyle())
                }
                Button("Close") { player.closePlayer() }.font(.headline).foregroundStyle(.white).frame(minWidth: 120, minHeight: 44)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 440)
            .padding(Theme.Spacing.xl)
        }
        .background(Color.black.ignoresSafeArea())
        .fileImporter(isPresented: $isLocating, allowedContentTypes: MediaTypes.importable) { result in
            guard case .success(let url) = result, let item = player.item else { return }
            Task {
                await library.relocate(item, to: url)
                player.retry()
            }
        }
    }

    private var isMissing: Bool { player.failure == .missingFile || player.failure == .accessDenied }

    private var symbol: String {
        switch player.failure {
        case .missingFile, .accessDenied: "questionmark.folder"
        case .offline: "wifi.slash"
        case .serverProblem: "network.slash"
        case .protected: "lock"
        case .storageFull: "internaldrive"
        default: "film.stack"
        }
    }

    private var title: LocalizedStringKey {
        switch player.failure {
        case .missingFile: "This file has moved"
        case .accessDenied: "Merula can’t open this file"
        case .offline: "You’re offline"
        case .serverProblem: "The video isn’t answering"
        case .protected: "This video is protected"
        case .storageFull: "Your device is full"
        default: "We couldn’t play this video"
        }
    }

    private var advice: LocalizedStringKey {
        switch player.failure {
        case .missingFile: "It was moved, renamed or deleted, or its drive isn’t connected. Show Merula where it is and you’ll continue from the same spot."
        case .accessDenied: "Pick the file again to give Merula permission."
        case .offline: "Connect to the internet and try again. Your place is saved."
        case .serverProblem: "The server is busy or the link has expired. Try again in a moment, or open a new link."
        case .protected: "It can only be played in the app or store it came from."
        case .storageFull: "Free up some space, then try again. Your place is saved."
        default: "The file may be damaged or incomplete. Try again, or add a fresh copy."
        }
    }
}

// MARK: - Indicators

/// Short answers to gestures: how far, how bright, how loud.
private struct PlayerIndicators: View {
    @Environment(PlayerInterface.self) private var interface
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch interface.indicator {
            case .seek(let target, let delta):
                SeekPreview(time: target, delta: delta).transition(.opacity)
            case .brightness(let level):
                LevelIndicator(level: level, symbol: level < 0.34 ? "sun.min.fill" : "sun.max.fill").frame(maxWidth: .infinity, alignment: .trailing).transition(.opacity)
            case .volume(let level):
                LevelIndicator(level: level, symbol: level <= 0.001 ? "speaker.slash.fill" : level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
                    .frame(maxWidth: .infinity, alignment: .leading).transition(.opacity)
            case .skip(let seconds, let forward):
                SkipIndicator(seconds: seconds, forward: forward).frame(maxWidth: .infinity, alignment: forward ? .trailing : .leading)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            case nil: EmptyView()
            }

            VStack {
                if player.isBoosting {
                    pill("2×", symbol: "forward.fill")
                } else if let message = player.message {
                    pill(message.text, symbol: message.symbol).id(message.id)
                }
                Spacer()
            }
            .padding(.top, 18)

            if player.phase.showsSpinner, interface.indicator == nil { BufferingIndicator() }
        }
        .padding(.horizontal, 28)
        .environment(\.layoutDirection, .leftToRight)
        .animation(Motion.fade, value: interface.indicator)
        .animation(Motion.fade, value: player.message)
        .animation(Motion.fade, value: player.isBoosting)
        .animation(Motion.fade, value: player.phase.showsSpinner)
    }

    private func pill(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .videoSurface(in: Capsule())
            .transition(.opacity)
    }
}

private struct LevelIndicator: View {
    let level: Double
    let symbol: String

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.28)).overlay(alignment: .bottom) {
                    Capsule().fill(.white).frame(height: max(4, proxy.size.height * level))
                }
                .clipShape(Capsule())
            }
            .frame(width: 5, height: 120)
            Image(systemName: symbol).font(.callout.weight(.semibold)).frame(width: 26, height: 22).contentTransition(.symbolEffect(.replace))
        }
        .foregroundStyle(.white)
        .padding(.vertical, 18).padding(.horizontal, 10)
        .videoSurface(in: Capsule())
    }
}

private struct SkipIndicator: View {
    let seconds: Double
    let forward: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: forward ? "forward.fill" : "backward.fill").font(.title2)
            Text("\(Int(seconds)) seconds").font(.subheadline.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .frame(minWidth: 116, minHeight: 116)
        .videoSurface(in: Circle())
    }
}

/// Appears only when waiting lasts, so quick starts stay calm.
private struct BufferingIndicator: View {
    @State private var isLate = false

    var body: some View {
        ProgressView().controlSize(.large).tint(.white)
            .padding(22)
            .videoSurface(in: Circle())
            .opacity(isLate ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(Motion.fade) { isLate = true }
            }
            .accessibilityLabel("Loading")
    }
}

/// The picture at the moment a finger points to.
struct SeekPreview: View {
    let time: Double
    let delta: Double?
    @Environment(PlaybackCenter.self) private var player
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 8) {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: 200, maxHeight: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
            }
            HStack(spacing: 8) {
                Text(TimeText.clock(time, reference: player.clock.duration)).fontWeight(.bold)
                if let delta { Text(TimeText.signed(delta)).foregroundStyle(.white.opacity(0.7)) }
            }
            .font(.title3).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .videoSurface(in: Capsule())
        }
        // One picture per second is enough, and an older request never paints over a newer one.
        .task(id: Int(time)) {
            guard let new = await player.thumbnail(at: time), !Task.isCancelled else { return }
            image = new
        }
    }
}
