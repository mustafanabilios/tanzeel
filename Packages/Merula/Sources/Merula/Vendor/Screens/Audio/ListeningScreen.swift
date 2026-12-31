import SahraCore
import SwiftUI

/// Stays above the tab bar while something plays.
struct MiniPlayer: ViewModifier {
    @Environment(PlaybackCenter.self) private var player
    @Environment(LibraryStore.self) private var library

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let progress = library.progress { ImportPill(progress: progress).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if let item = player.item, item.isAudio || player.isPictureInPictureActive, !player.isPlayerPresented { bar(item) }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(Motion.standard, value: player.item?.id)
            .animation(Motion.standard, value: library.progress == nil)
        }
    }

    private func bar(_ item: MediaItem) -> some View {
        HStack(spacing: 12) {
            Button { if item.isAudio { player.isListeningPresented = true } else { player.isPlayerPresented = true } } label: {
                HStack(spacing: 12) {
                    Artwork(item: item, pixels: 120).frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.Colors.primaryText).lineLimit(1)
                        if let caption = item.caption { Text(caption).font(.caption).foregroundStyle(Theme.Colors.secondaryText).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Now playing: \(item.title)"))
            .accessibilityIdentifier("mini.open")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlayingOrAboutTo ? "pause.fill" : "play.fill").font(.title3).contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(player.isPlayingOrAboutTo ? "Pause" : "Play")
            Button { player.stop() } label: { Image(systemName: "xmark").font(.subheadline.weight(.semibold)).frame(width: 40, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Stop")
        }
        .foregroundStyle(Theme.Colors.primaryText)
        .padding(.leading, 9).padding(.trailing, 6).padding(.vertical, 7)
        .floatingSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: 560)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    func miniPlayer() -> some View { modifier(MiniPlayer()) }
}

/// The music screen.
struct ListeningScreen: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var backdrop: UIImage?
    @State private var showsQueue = false

    var body: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width > proxy.size.height, isOnTable = proxy.fold?.isHorizontal == true
            VStack(spacing: 0) {
                header
                if let item = player.item {
                    if isWide {
                        // Two equal halves, so the fold of an iPhone Duo falls between them.
                        HStack(spacing: 0) {
                            cover(item).frame(maxWidth: proxy.size.height * 0.72).padding(.horizontal, Theme.Spacing.l).frame(maxWidth: .infinity)
                            controls(item).frame(maxWidth: 520).padding(.horizontal, Theme.Spacing.l).frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isOnTable {
                        VStack(spacing: 0) {
                            cover(item).padding(.bottom, Theme.Spacing.xl).frame(maxHeight: .infinity)
                            controls(item).frame(maxWidth: 560).padding(.top, Theme.Spacing.xl).frame(maxHeight: .infinity)
                        }
                    } else {
                        VStack(spacing: Theme.Spacing.l) {
                            Spacer(minLength: 0)
                            cover(item).frame(maxWidth: min(proxy.size.width - 64, proxy.size.height * 0.45))
                            Spacer(minLength: 0)
                            controls(item).frame(maxWidth: 560)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.s)
        }
        .background { background }
        .sheet(isPresented: $showsQueue) {
            NavigationStack {
                QueuePanel().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(red: 0.07, green: 0.08, blue: 0.10))
                    .navigationTitle("Up Next").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { showsQueue = false } } }
            }
            .environment(\.colorScheme, .dark)
            .presentationDetents([.medium, .large])
        }
        .onChange(of: player.item == nil) { _, gone in if gone { dismiss() } }
        .task(id: player.item?.id) {
            guard let id = player.item?.id else { return }
            let image = await ArtworkStore.shared.image(for: id, pixels: 120)
            withAnimation(.easeInOut(duration: 0.5)) { backdrop = image }
        }
        .accessibilityAction(.magicTap) { player.togglePlayPause() }
        .accessibilityAction(.escape) { dismiss() }
    }

    private var background: some View {
        ZStack {
            Theme.Colors.background
            if let backdrop {
                Image(uiImage: backdrop).resizable().scaledToFill().blur(radius: 80, opaque: true).opacity(scheme == .dark ? 0.45 : 0.35).transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("Close")
                .accessibilityIdentifier("listening.close")
            Spacer()
            AirPlayButton(tint: UIColor(Theme.Colors.primaryText)).frame(width: 44, height: 44)
        }
        .foregroundStyle(Theme.Colors.primaryText)
    }

    private func cover(_ item: MediaItem) -> some View {
        Artwork(item: item, pixels: 1280)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 30, y: 16)
            .scaleEffect(player.isPlayingOrAboutTo ? 1 : 0.92)
            .animation(Motion.standard, value: player.isPlayingOrAboutTo)
    }

    private func controls(_ item: MediaItem) -> some View {
        VStack(spacing: Theme.Spacing.l) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.title2.weight(.bold)).lineLimit(2)
                    if let artist = item.artist ?? item.album { Text(artist).font(.body).foregroundStyle(Theme.Colors.secondaryText).lineLimit(1) }
                }
                Spacer(minLength: 12)
                Button { item.isFavorite.toggle() } label: {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart").font(.title3).foregroundStyle(item.isFavorite ? Theme.Colors.accent : Theme.Colors.primaryText)
                        .contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44)
                }
                .accessibilityLabel(item.isFavorite ? "Remove from Favorites" : "Add to Favorites")
            }
            if player.phase == .failed {
                VStack(spacing: 12) {
                    Text("This file can’t be played").foregroundStyle(Theme.Colors.secondaryText)
                    Button("Try Again") { player.retry() }.buttonStyle(PrimaryButtonStyle())
                }
            } else {
                AudioTimeline()
                transport
            }
            extras
        }
        .foregroundStyle(Theme.Colors.primaryText)
    }

    private var transport: some View {
        HStack {
            toggle("shuffle", "Shuffle", isOn: player.queue.isShuffled) { player.toggleShuffle() }
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title).frame(width: 60, height: 60).contentShape(Rectangle()) }.accessibilityLabel("Previous")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlayingOrAboutTo ? "pause.fill" : "play.fill").font(.system(size: 34)).contentTransition(.symbolEffect(.replace.downUp))
                    .foregroundStyle(Theme.Colors.onAccent).frame(width: 78, height: 78).background(Theme.Colors.beak, in: Circle())
            }
            .accessibilityLabel(player.isPlayingOrAboutTo ? "Pause" : "Play")
            .accessibilityIdentifier("listening.playPause")
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title).frame(width: 60, height: 60).contentShape(Rectangle()) }
                .disabled(!player.hasNext).opacity(player.hasNext ? 1 : 0.35).accessibilityLabel("Next")
            Spacer()
            toggle(player.queue.repeatMode == .one ? "repeat.1" : "repeat", "Repeat", isOn: player.queue.repeatMode != .off) { player.cycleRepeat() }
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .environment(\.layoutDirection, .leftToRight)
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
    }

    private func toggle(_ symbol: String, _ label: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(isOn ? Theme.Colors.accent : Theme.Colors.secondaryText).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var extras: some View {
        HStack {
            Menu {
                Picker("Speed", selection: Binding(get: { player.speed }, set: { player.setSpeed($0) })) {
                    ForEach(PlaybackSpeed.all, id: \.self) { Text($0 == 1 ? String(here: "Normal") : "\($0.formatted())×").tag($0) }
                }
            } label: { extra("gauge.with.dots.needle.50percent", player.speed == 1 ? nil : "\(player.speed.formatted())×") }
            .accessibilityLabel("Speed")
            Spacer()
            SleepTimerMenu { extra("moon.zzz", SleepTimerMenu<EmptyView>.summary(player)) }.accessibilityLabel("Sleep Timer")
            Spacer()
            Button { showsQueue = true } label: { extra("list.bullet", nil) }.accessibilityLabel("Up Next")
        }
    }

    private func extra(_ symbol: String, _ value: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.body.weight(.medium))
            if let value { Text(value).font(.footnote.weight(.semibold)).monospacedDigit() }
        }
        .foregroundStyle(value == nil ? Theme.Colors.secondaryText : Theme.Colors.accent)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

private struct AudioTimeline: View {
    @Environment(PlaybackCenter.self) private var player
    @State private var dragged: Double?

    var body: some View {
        let clock = player.clock
        let time = dragged ?? clock.time
        VStack(spacing: 6) {
            Slider(value: Binding(get: { time }, set: { dragged = $0 }), in: 0...max(clock.duration, 0.1)) { Text("Position") } onEditingChanged: { editing in
                if !editing, let target = dragged {
                    player.seek(to: target)
                    dragged = nil
                }
            }
            .accessibilityValue("\(TimeText.clock(time)) of \(TimeText.clock(clock.duration))")
            HStack {
                Text(TimeText.clock(time, reference: clock.duration))
                Spacer()
                Text(TimeText.remaining(clock.duration - time, reference: clock.duration))
            }
            .font(Theme.Fonts.time).foregroundStyle(Theme.Colors.secondaryText).accessibilityHidden(true)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
