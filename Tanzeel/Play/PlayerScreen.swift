import AVKit
import SwiftUI

/// Runs Apple's player over a file that is still arriving: starts it when there is enough,
/// waits when the player catches up with the transfer, and carries on by itself.
@MainActor
@Observable
final class LivePlayer {
    let id: UUID
    let player = AVPlayer()
    private(set) var phase: Phase = .preparing
    /// Playhead, 0…1.
    private(set) var position = 0.0

    enum Phase: Equatable { case preparing, playing, catchingUp, unplayable }

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var resumeAt = 0.0
    @ObservationIgnored private var failures = 0

    #if DEBUG
    /// The open player, for `ReliabilityProbe`.
    @ObservationIgnored static weak var current: LivePlayer?
    #endif

    init(id: UUID) {
        self.id = id
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func start() {
        #if DEBUG
        Self.current = self
        if DemoDirector.isActive { resumeAt = 1_260 }
        #endif
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.step()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stop() {
        loop?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The local server got a new address (iOS suspended the app): open the film there again.
    func reopen() {
        guard phase != .preparing, phase != .unplayable else { return }
        remember()
        phase = .catchingUp
        player.replaceCurrentItem(with: nil)
    }

    private var duration: Double {
        let known = player.currentItem?.duration.seconds ?? .nan
        return known.isFinite && known > 0 ? known : (PlaybackCenter.shared.knownDuration(id) ?? 0)
    }

    private func remember() {
        let now = player.currentTime().seconds
        if player.currentItem != nil, now.isFinite, now > 0 { resumeAt = now }
    }

    private func load() {
        guard let url = PlaybackCenter.shared.playerURL(id) else { return }
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        if resumeAt > 0.5 { player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600)) }
        player.play()
        phase = .playing
    }

    private func step() {
        let center = PlaybackCenter.shared
        switch phase {
        case .unplayable: return
        case .preparing:
            switch center.start(id) {
            case .ready: load()
            case .waiting: break
            case .impossible: phase = .unplayable
            }
        case .playing, .catchingUp:
            guard let item = player.currentItem, item.status != .failed else {
                // The player gives up on a part that takes too long. Open it again at the same
                // second once there is something to show.
                if player.currentItem != nil {
                    DiagnosticsLog.add("play: item failed \(player.currentItem?.error?.localizedDescription ?? "-") at \(Int(resumeAt))s")
                    failures += 1
                    player.replaceCurrentItem(with: nil)
                }
                if failures > 6 { phase = .unplayable; return }
                phase = .catchingUp
                if center.secondsReady(id, from: resumeAt, duration: lastDuration) >= 6 { load() }
                return
            }
            remember()
            let length = duration
            if length > 0 { lastDuration = length; position = min(1, max(0, resumeAt / length)) }
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            phase = waiting && center.secondsReady(id, from: resumeAt, duration: length) < 3 ? .catchingUp : .playing
            if phase == .playing, player.timeControlStatus == .playing { failures = 0 }
        }
    }
    @ObservationIgnored private var lastDuration = 0.0
}

struct PlayerScreen: View {
    let session: PlaybackCenter.Session
    @Environment(DownloadManager.self) private var manager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var vertical
    @State private var live: LivePlayer

    init(session: PlaybackCenter.Session) {
        self.session = session
        _live = State(initialValue: LivePlayer(id: session.id))
    }

    private var item: DownloadItem? { manager.items.first { $0.id == session.id } }

    var body: some View {
        GeometryReader { geo in
            let roomy = Device.isPad && geo.size.width >= 1_000
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header(roomy: roomy)
                    ZStack {
                        SystemPlayer(player: live.player).measured("player")
                        if live.phase != .playing { waiting }
                    }
                }
                if roomy, showsTransfers {
                    PlayerTransfers(watching: session.id)
                        .frame(width: 370)
                        .measured("player-list")
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear { live.start() }
        .onDisappear { live.stop() }
        .onChange(of: scenePhase) { old, phase in
            if phase == .active, old != .active, PlayServer.shared.baseURL == nil || wasInBackground {
                wasInBackground = false
                PlayServer.shared.restart()
                live.reopen()
            }
            if phase == .background { wasInBackground = true }
        }
    }
    @State private var wasInBackground = false
    @AppStorage("pad.player.transfers") private var showsTransfers = true

    private func header(roomy: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                live.stop()
                PlaybackCenter.shared.close()
            } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(tr("إغلاق", "Close"))

            VStack(alignment: .leading, spacing: 5) {
                Text(session.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let item, item.state != .completed {
                    ArrivalBar(arrived: arrived(item), playhead: live.position)
                    Text(status(item))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if roomy {
                Button { withAnimation(.smooth(duration: 0.3)) { showsTransfers.toggle() } } label: {
                    Image(systemName: "sidebar.trailing").font(.system(size: 15, weight: .bold)).frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(showsTransfers ? tr("إخفاء النقل", "Hide transfers") : tr("إظهار النقل", "Show transfers"))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, vertical == .compact ? 6 : 10)
    }

    private func status(_ item: DownloadItem) -> String {
        if let note = item.note { return note }
        if item.state == .paused { return tr("النقل متوقف مؤقتاً", "The transfer is paused") }
        if item.state == .failed { return item.errorMessage ?? tr("توقف النقل", "The transfer stopped") }
        let speed = manager.speeds[item.id] ?? 0
        return tr("الباقي بيوصل وانت بتحضر", "The rest arrives while you watch") + " • " + TanzeelFormat.percent(item.fraction)
            + (speed > 0 ? " • " + TanzeelFormat.speed(speed) : "")
    }

    private func arrived(_ item: DownloadItem) -> [Double] {
        item.isStream ? StreamEngine.shared.arrivalMap(item.id) : manager.pieceFractions(for: item)
    }

    @ViewBuilder
    private var waiting: some View {
        VStack(spacing: 14) {
            if live.phase == .unplayable {
                Image(systemName: "film.stack").font(.system(size: 34)).foregroundStyle(.teal)
                Text(tr("هذا الملف ما بينفتح قبل ما يكمل", "This file can't be opened before it's complete"))
                    .font(.headline)
                Text(tr("النقل مكمّل، وبتقدر تفتحه أول ما يخلص.", "The transfer goes on; you can open it as soon as it's done."))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.large).tint(.teal)
                Text(live.phase == .preparing ? tr("بنجهّز البداية…", "Getting the beginning ready…")
                                              : tr("لحقت النقل — ثواني وبيكمل", "You caught up — it continues in a moment"))
                    .font(.headline)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(24)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(24)
        .allowsHitTesting(false)
    }
}

/// The other transfers beside the film (wide iPad).
private struct PlayerTransfers: View {
    let watching: UUID
    @Environment(DownloadManager.self) private var manager

    private var items: [DownloadItem] {
        let open = manager.items.filter { $0.isPrivate != true && $0.state != .completed }
        return open.filter { $0.id == watching } + open.filter { $0.id != watching }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("النقل", "Transfers"))
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.top, 12)
                ForEach(items) { item in
                    DownloadRow(
                        item: item,
                        speed: manager.speeds[item.id] ?? 0,
                        pace: manager.steadySpeeds[item.id],
                        pieceFractions: manager.pieceFractions(for: item),
                        connections: manager.activeConnections(for: item.id),
                        queuePosition: item.isQueued ? manager.queuePosition(of: item.id) : nil,
                        isFirst: manager.transferFirstID == item.id,
                        onPrimaryAction: {
                            if item.state.isActive { manager.pause(item.id) } else if !item.needsNewLink { manager.resume(item.id) }
                        }
                    )
                    .overlay {
                        if item.id == watching {
                            RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.teal.opacity(0.8), lineWidth: 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
        }
    }
}

/// What has arrived, along the whole film, with the playhead on top.
private struct ArrivalBar: View {
    let arrived: [Double]
    let playhead: Double

    var body: some View {
        GeometryReader { geo in
            PieceBar(fractions: arrived.isEmpty ? [0] : arrived, tint: .teal, isLive: true)
                .frame(maxHeight: .infinity)
            Capsule().fill(.white).frame(width: 3, height: 11)
                .offset(x: max(0, geo.size.width * playhead - 1.5))
                .frame(maxHeight: .infinity)
        }
        .frame(height: 11)
        .environment(\.layoutDirection, .leftToRight) // film time runs left to right, like the player's own bar
        .accessibilityHidden(true)
    }
}

private struct SystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        controller.view.backgroundColor = .black
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
