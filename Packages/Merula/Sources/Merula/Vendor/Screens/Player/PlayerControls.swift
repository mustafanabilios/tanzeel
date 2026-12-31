import AVKit
import SahraCore
import SwiftUI

struct PlayerControls: View {
    let isWide: Bool
    /// Below the fold instead of over the film.
    var isOnTable = false
    /// How far the middle controls move aside to keep clear of the fold.
    var shift: CGFloat = 0
    @Environment(PlayerInterface.self) private var interface
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass

    private var isVisible: Bool { (interface.showsControls || isOnTable) && interface.panel == nil }

    // Taken away and not only made invisible: VoiceOver and Voice Control would still find buttons that cannot be seen.
    var body: some View {
        ZStack {
            if isVisible { Group { if isOnTable { table } else { controls } }.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// With a half of its own, nothing has to lie on top of anything else.
    private var table: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            transport
            Spacer(minLength: 8)
            bottomBar
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .foregroundStyle(.white)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.controls")
    }

    private var controls: some View {
        ZStack {
            // Just enough shade for white text on a bright picture.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 210)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(.horizontal, isWide ? 24 : 16)
            .padding(.vertical, 10)

            if interface.indicator == nil { transport.offset(x: shift) }
        }
        .foregroundStyle(.white)
        // Going back is left and forward is right in every language, as on any player.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.controls")
    }

    // MARK: Top

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            ControlButton(symbol: "xmark", label: "Close") { player.closePlayer() }.accessibilityIdentifier("player.close")
            VStack(alignment: .leading, spacing: 1) {
                Text(player.item?.headline ?? "").font(.headline).lineLimit(1)
                if let caption = player.item?.caption { Text(caption).font(.footnote).foregroundStyle(.white.opacity(0.72)).lineLimit(1) }
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if player.canUsePictureInPicture {
                ControlButton(symbol: player.isPictureInPictureActive ? "pip.exit" : "pip.enter", label: "Picture in Picture") {
                    player.isPictureInPictureActive ? player.stopPictureInPicture() : player.startPictureInPicture()
                }
            }
            AirPlayButton().frame(width: 44, height: 44).videoSurface(in: Circle())
            ControlButton(symbol: "lock.open", label: "Lock Screen") {
                interface.isLocked = true
                interface.hide()
                player.show(String(here: "Screen locked"), symbol: "lock.fill")
            }
            .accessibilityHint("Ignores touches until you unlock")
        }
    }

    // MARK: Middle

    private var transport: some View {
        HStack(spacing: isWide ? 44 : 26) {
            if player.hasPrevious { TransportButton(symbol: "backward.end.fill", size: 24, label: "Previous") { player.previous() } }
            TransportButton(symbol: skipSymbol("gobackward"), size: 32, label: "Back \(Int(player.skipSeconds)) seconds") { act { player.skip(-player.skipSeconds) } }
                .disabled(!player.isSeekable)
            Button { act { player.togglePlayPause() } } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : player.phase == .ended ? "arrow.counterclockwise" : "play.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .frame(width: 84, height: 84)
                    .videoSurface(in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle(scale: 0.92))
            .opacity(player.phase.showsSpinner ? 0 : 1)
            .accessibilityLabel(player.isPlaying ? "Pause" : player.phase == .ended ? "Watch Again" : "Play")
            .accessibilityIdentifier("player.playPause")
            TransportButton(symbol: skipSymbol("goforward"), size: 32, label: "Forward \(Int(player.skipSeconds)) seconds") { act { player.skip(player.skipSeconds) } }
                .disabled(!player.isSeekable)
            if player.hasNext { TransportButton(symbol: "forward.end.fill", size: 24, label: "Next") { player.next() } }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
    }

    private func skipSymbol(_ base: String) -> String {
        let seconds = Int(player.skipSeconds)
        return [5, 10, 15, 30, 45, 60].contains(seconds) ? "\(base).\(seconds)" : base
    }

    private func act(_ action: () -> Void) {
        action()
        interface.reveal()
    }

    // MARK: Bottom

    private var bottomBar: some View {
        VStack(spacing: isWide ? 6 : 12) {
            if player.clock.duration > 0 { Scrubber() } else { LiveLabel() }
            HStack(spacing: 8) {
                LabeledControl(symbol: player.subtitles.isOn ? "captions.bubble.fill" : "captions.bubble", title: "Subtitles", isOn: player.subtitles.isOn, showsTitle: isWide) { interface.open(.subtitles) }
                    .accessibilityIdentifier("player.subtitles")
                LabeledControl(symbol: "waveform", title: "Audio", showsTitle: isWide) { interface.open(.audio) }.accessibilityIdentifier("player.audio")
                LabeledControl(symbol: "gauge.with.dots.needle.50percent", title: player.speed == 1 ? "Speed" : "\(player.speed.formatted())×", isOn: player.speed != 1, showsTitle: isWide || player.speed != 1) { interface.open(.speed) }
                    .accessibilityIdentifier("player.speed")
                Spacer(minLength: 0)
                LabeledControl(symbol: player.fit.symbol, title: "Picture Size", showsTitle: false) {
                    player.setFit(player.fit.next)
                    player.show(player.fit.name, symbol: player.fit.symbol)
                    interface.reveal()
                }
                .accessibilityValue(player.fit.name)
                // The large inner display of iPhone Duo turns by itself and ignores requests, like an iPad.
                if UIDevice.current.userInterfaceIdiom == .phone, widthClass == .compact || heightClass == .compact { RotateButton() }
                LabeledControl(symbol: "ellipsis", title: "More", showsTitle: false) { interface.open(.more) }.accessibilityIdentifier("player.more")
            }
        }
    }
}

private struct RotateButton: View {
    @State private var isHeld = AppDelegate.orientations == .landscape

    var body: some View {
        LabeledControl(symbol: isHeld ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate", title: isHeld ? "Rotate Freely" : "Rotate", showsTitle: false) {
            isHeld.toggle()
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            AppDelegate.hold(isHeld ? .landscape : .allButUpsideDown, in: scene)
        }
        .accessibilityIdentifier("player.rotate")
    }
}

/// Round button over the picture.
struct ControlButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44).videoSurface(in: Circle()).contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }
}

private struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).shadow(color: .black.opacity(0.45), radius: 6)
                .frame(width: 58, height: 58).contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .opacity(isEnabled ? 1 : 0.35)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }
}

private struct LabeledControl: View {
    let symbol: String
    let title: LocalizedStringKey
    var isOn = false
    let showsTitle: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                if showsTitle { Text(title).font(.subheadline.weight(.medium)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(isOn ? Theme.Colors.accent : .white)
            .padding(.horizontal, showsTitle ? 15 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .videoSurface(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct LiveLabel: View {
    @Environment(PlaybackCenter.self) private var player
    var body: some View {
        HStack {
            if player.phase != .loading { Label("Live", systemImage: "dot.radiowaves.left.and.right").font(.subheadline.weight(.semibold)) }
            Spacer()
        }
        .frame(minHeight: 36)
    }
}

struct AirPlayButton: UIViewRepresentable {
    var tint: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = tint
        view.activeTintColor = UIColor(Theme.Colors.accent)
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// Position, buffer and the finger, on one line that grows when touched.
struct Scrubber: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(PlayerInterface.self) private var interface

    var body: some View {
        let clock = player.clock
        let time = interface.scrubTime ?? clock.time
        let isActive = interface.scrubTime != nil
        VStack(spacing: 2) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let position = width * ResumePolicy.progress(position: time, duration: clock.duration)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.26))
                    Capsule().fill(.white.opacity(0.32)).frame(width: width * ResumePolicy.progress(position: clock.buffered, duration: clock.duration))
                    if let start = player.loop.start {
                        let from = width * start / clock.duration
                        let to = width * (player.loop.end ?? time) / clock.duration
                        Capsule().fill(Theme.Colors.accent.opacity(0.45)).frame(width: max(3, to - from)).offset(x: from)
                    }
                    Capsule().fill(Theme.Colors.accent).frame(width: max(0, position))
                }
                .frame(height: isActive ? 10 : 5)
                .clipShape(Capsule())
                .overlay(alignment: .leading) {
                    Circle().fill(.white).frame(width: isActive ? 22 : 13, height: isActive ? 22 : 13).shadow(color: .black.opacity(0.4), radius: 3)
                        .offset(x: position - (isActive ? 11 : 6.5))
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        interface.keep()
                        interface.scrubTime = min(max(value.location.x / max(width, 1), 0), 1) * clock.duration
                    }
                    .onEnded { _ in
                        if let target = interface.scrubTime { player.seek(to: target) }
                        interface.scrubTime = nil
                        interface.reveal()
                    })
                .overlay(alignment: .topLeading) {
                    if isActive {
                        SeekPreview(time: time, delta: nil).fixedSize()
                            .frame(width: 200, alignment: .bottom)
                            .frame(height: 0, alignment: .bottom)
                            .offset(x: min(max(position - 100, 0), max(width - 200, 0)), y: -10)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 34)
            HStack {
                Text(TimeText.clock(time, reference: clock.duration))
                Spacer()
                Text(TimeText.remaining(clock.duration - time, reference: clock.duration))
            }
            .font(Theme.Fonts.time)
            .foregroundStyle(.white.opacity(0.85))
        }
        .animation(Motion.quick, value: isActive)
        .sensoryFeedback(.selection, trigger: isActive)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(TimeText.clock(clock.time)) of \(TimeText.clock(clock.duration))")
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? player.skipSeconds : -player.skipSeconds) }
        .accessibilityIdentifier("player.scrubber")
    }
}

/// Children and pockets cannot stop the film. Unlocking takes a deliberate press.
struct LockedControls: View {
    @Environment(PlayerInterface.self) private var interface

    var body: some View {
        VStack {
            Spacer()
            if interface.showsControls {
                Button {
                    interface.isLocked = false
                    interface.reveal()
                } label: {
                    Label("Unlock", systemImage: "lock.fill").font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 24).frame(minHeight: 52)
                        .videoSurface(in: Capsule())
                }
                .buttonStyle(PressableStyle())
                .padding(.bottom, 26)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
