import SwiftUI

/// The speed limit for the whole app: what Tanzeel leaves of the line is for everything else.
///
/// While the app runs — on the screen, or kept alive by iOS behind it — the running requests are
/// paused and continued a few times a second so the average stays at the limit. iOS has no such
/// setting for transfers that go on after it has stopped the app: those are always let go before
/// that, on the few connections the limit needs and with the lowest network priority, so they
/// make way for other apps. Leaving the app must never stop a transfer.
@MainActor
@Observable
final class SpeedLimiter {
    static let shared = SpeedLimiter()
    nonisolated static let key = "settings.speedLimit"
    nonisolated static let remembered = "settings.speedLimitLast"
    /// Bytes per second.
    static let steps = [100, 250, 500, 1024, 2048, 3072, 5120, 10240, 20480].map { $0 * 1024 }

    /// 0 = no limit.
    private(set) var limit = UserDefaults.standard.integer(forKey: key)
    var isOn: Bool { limit > 0 }

    @ObservationIgnored private var gate: SpeedGate?
    @ObservationIgnored private var width: LimitWidth?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var closedAt: TimeInterval = -100
    /// This phone is too busy to look in time: the speed says nothing about the connections then.
    @ObservationIgnored private var lateAt: TimeInterval = -100
    @ObservationIgnored private var lastTick: TimeInterval?
    /// iOS is about to stop the app: hands off until it's back.
    @ObservationIgnored private var isAway = false

    private init() { prepare() }

    /// The connections the limit leaves (0 = the usual number).
    var lane: Int { width?.lane ?? 0 }
    /// The limit is what decides the speed right now, not the site or the line.
    var isHoldingBack: Bool { isOn && ProcessInfo.processInfo.systemUptime - closedAt < 12 }

    func set(_ new: Int) {
        guard new != limit else { return }
        limit = new
        UserDefaults.standard.set(new, forKey: Self.key)
        if new > 0 {
            UserDefaults.standard.set(new, forKey: Self.remembered)
            // The two ask for opposite things: the last one chosen counts.
            UserDefaults.standard.set(false, forKey: AppSettings.turboKey)
        }
        let before = lane
        prepare()
        DiagnosticsLog.add("limit: \(new / 1024) KB/s, connections \(lane == 0 ? "as usual" : "\(lane)")")
        if !isOn { release() }
        DownloadManager.shared.limitChanged(from: before)
        wake()
    }

    private func prepare() {
        gate = limit > 0 ? SpeedGate(limit: Double(limit)) : nil
        width = limit > 0 ? LimitWidth(limit: Double(limit), usual: AppSettings.connectionsPerServer) : nil
    }

    /// Something is moving: start looking at it.
    func wake() {
        guard isOn, !isAway, timer == nil, DownloadManager.shared.hasActive else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { SpeedLimiter.shared.tick() }
        }
        // What came while nobody was looking doesn't count.
        _ = DownloadManager.shared.arrivedSinceLastLook()
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let manager = DownloadManager.shared
        guard isOn, manager.hasActive else { release(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastTick, now - lastTick > 1 { lateAt = now }
        lastTick = now
        let open = gate?.tick(now: now, arrived: manager.arrivedSinceLastLook()) ?? true
        width?.saw(isOpen: open)
        if open { manager.letGo() } else { closedAt = now; manager.holdBack() }
        ticks += 1
        if ticks % 5 == 0 {
            let before = lane
            if width?.tick(now: now, speed: manager.snapshot.speed, limit: Double(limit), wasClosed: now - closedAt < 5 || now - lateAt < 5, flooded: gate?.isFlooded ?? false) == true {
                DiagnosticsLog.add("limit: at \(Int(manager.snapshot.speed / 1024)) KB/s, connections \(before) → \(lane == 0 ? "as usual" : "\(lane)")")
                manager.limitChanged(from: before)
            }
        }
    }

    private func release() {
        timer?.invalidate()
        lastTick = nil
        timer = nil
        DownloadManager.shared.letGo()
    }

    /// Behind other apps with nothing that keeps this one running: iOS stops it in a moment.
    func appIsLeaving() {
        guard isOn else { return }
        isAway = true
        release()
    }

    func appIsBack() {
        isAway = false
        wake()
    }
}

// MARK: - The sheet

struct SpeedLimitSheet: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    private var limiter: SpeedLimiter { SpeedLimiter.shared }

    /// The last step of the slider is "no limit".
    private var step: Double {
        guard limiter.isOn else { return Double(SpeedLimiter.steps.count) }
        return Double(SpeedLimiter.steps.firstIndex { $0 >= limiter.limit } ?? SpeedLimiter.steps.count - 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 4) {
                        Text(limiter.isOn ? TanzeelFormat.speed(Double(limiter.limit)) : tr("بدون حد", "No limit"))
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(limiter.limit)))
                            .foregroundStyle(limiter.isOn ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
                        Text(manager.snapshot.speed > 0
                             ? tr("السرعة هلأ: \(TanzeelFormat.speed(manager.snapshot.speed))", "Right now: \(TanzeelFormat.speed(manager.snapshot.speed))")
                             : tr("لكل الملفات مع بعض", "For all files together"))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                    .accessibilityElement(children: .combine)

                    VStack(spacing: 8) {
                        Slider(value: Binding(get: { step }, set: { choose(Int($0.rounded())) }),
                               in: 0...Double(SpeedLimiter.steps.count), step: 1) {
                            Text(tr("حد السرعة", "Speed limit"))
                        } minimumValueLabel: {
                            Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Image(systemName: "hare.fill").foregroundStyle(.secondary)
                        }
                        .tint(.green)
                        .accessibilityValue(limiter.isOn ? TanzeelFormat.speed(Double(limiter.limit)) : tr("بدون حد", "No limit"))
                        .sensoryFeedback(.selection, trigger: limiter.limit)
                    }
                    .padding(18)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .measured("limit-slider")

                    VStack(alignment: .leading, spacing: 14) {
                        point("play.rectangle.on.rectangle", tr("باقي سرعة النت بتضل للتصفح والفيديوهات وباقي التطبيقات.",
                                                                 "The rest of your internet stays free for browsing, videos and other apps."))
                        point("arrow.down.app", tr("إذا iOS وقّف التطبيق بالخلفية، ملفاتك بتكمّل على اتصالات أقل وبأولوية واطية، والسرعة ممكن تطلع فوق الحد.",
                                                    "If iOS stops the app in the background, your files continue on fewer connections with low priority, and the speed can go above the limit."))
                        point("flame", tr("الحد بيطفي Turbo، وتشغيل Turbo بيلغي الحد.", "A limit switches Turbo off, and turning Turbo on removes the limit."))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 24)
                .animation(.snappy, value: limiter.limit)
            }
            .navigationTitle(tr("حد السرعة", "Speed limit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("تم", "Done")) { dismiss() } }
            }
        }
        .tint(.teal)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func choose(_ index: Int) {
        limiter.set(index >= SpeedLimiter.steps.count ? 0 : SpeedLimiter.steps[max(0, index)])
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.green).frame(width: 26).accessibilityHidden(true)
            Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
