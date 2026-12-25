import SwiftUI

/// A transfer you can see: the picture falls apart into dots, the dots run to the other phone in the
/// shape of a bolt, and they become the picture again over there. Dots move exactly as fast as the files do.
struct TransferMotion<Buttons: View>: View {
    let transfer: ActiveTransfer
    let poster: Poster?
    @ViewBuilder let buttons: Buttons

    @StateObject private var stage = StageModel()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityDimFlashingLights) private var noFlash
    @State private var spot = PictureSpot()
    @State private var flash = false
    @State private var struckAt: Date?
    @State private var late = false

    private var sending: Bool { transfer.direction == .sent }
    private var running: Bool { transfer.phase != .waiting }
    private var shownScheme: ColorScheme { flash ? (scheme == .dark ? .light : .dark) : scheme }

    var body: some View {
        GeometryReader { screen in
            let top = screen.safeAreaInsets.top
            let height = screen.size.height + top + screen.safeAreaInsets.bottom
            let gap = max(52, height * 0.178 - top)
            let largest = min(height * 0.42, 372)
            ZStack(alignment: .top) {
                DotStage(scene: scene(top: top), spot: spot, model: stage) { TransferCenter.shared.liveFraction }
                    // Always the same size, also when the picture makes room for a hint.
                    .frame(height: top + gap + largest + 40)
                    .offset(y: -top)
                    .accessibilityHidden(true)
                // Always there, so nothing has to be set up at the moment it strikes.
                Strike(sending: sending, start: struckAt)
                    .frame(height: top + gap)
                    .offset(y: -top)
                MotionLayout(gap: gap, largest: largest, spot: spot) {
                    result
                    words.frame(maxWidth: .infinity, minHeight: Theme.size(118))
                    VStack(spacing: Theme.isSmall ? 12 : 16) {
                        if transfer.suggestLeavingWiFi, transfer.phase == .transferring {
                            Hint(symbol: "wifi", text: Text("Want it faster? Swipe down from the top corner and tap the blue Wi‑Fi button."))
                                .transition(.opacity)
                        }
                        buttons
                    }
                }
                .animation(.snappy(duration: 0.3), value: transfer.suggestLeavingWiFi)
                .animation(.snappy(duration: 0.3), value: transfer.phase)
            }
        }
        .background(Theme.page.ignoresSafeArea())
        .environment(\.colorScheme, shownScheme)
        .onAppear { Haptics.getReady() }
        .onChange(of: running, initial: true) { _, now in if now { begin() } }
        .onChange(of: stage.percent >= 95) { _, near in if near { Haptics.getReady() } }
        .onChange(of: stage.revealed) { _, now in if now, !late { MotionLog.time("success tap") { Haptics.success() } } }
    }

    private func scene(top: CGFloat) -> DotStage.Scene {
        DotStage.Scene(poster: poster, top: top, dark: shownScheme == .dark, sending: sending,
                       running: running, late: late, done: transfer.phase == .done, held: transfer.reconnecting, calm: calm)
    }

    /// The other phone said yes: one strike, one flash.
    private func begin() {
        late = Date().timeIntervalSince(transfer.startedAt ?? .distantPast) > 0.7
        #if DEBUG
        if let clock = Demo.clock {
            late = false
            if clock < 0.4 { struckAt = Date().addingTimeInterval(-clock); flash = clock > 0.03 && clock < 0.19 }
            return
        }
        #endif
        guard !late, !calm else { return }
        struckAt = Date()
        MotionLog.time("strike tap") { Haptics.strike() }
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000)
            flash = !noFlash
            try? await Task.sleep(nanoseconds: 160_000_000)
            flash = false
            try? await Task.sleep(nanoseconds: 260_000_000)
            struckAt = nil
        }
    }

    // MARK: Around the dots

    private var pictureShown: Bool {
        #if DEBUG
        if Demo.clock != nil { return false }
        #endif
        return stage.revealed
    }

    /// What the dots leave behind: the picture itself on the receiver, a check mark on the sender.
    private var result: some View {
        ZStack {
            Color.clear
            if stage.revealed {
                Burst(quiet: calm)
                if sending { CheckMark(quiet: calm) }
            }
            if !sending, let poster {
                Image(uiImage: poster.image)
                    .resizable()
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .opacity(pictureShown ? 1 : 0)
                    .animation(.easeInOut(duration: 0.5).delay(0.5), value: stage.revealed)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var words: some View {
        if transfer.phase == .waiting {
            Group {
                if transfer.delivered {
                    Text("Waiting for \(transfer.peerName) to say yes")
                } else {
                    Text("Connecting…")
                }
            }
            .font(.system(size: 26, weight: .heavy))
            .multilineTextAlignment(.center)
        } else if stage.revealed {
            VStack(spacing: 8) {
                Pop(quiet: calm) {
                    Group { if sending { Text("Done!") } else { Text("It’s here!") } }
                        .font(.system(size: Theme.size(44), weight: .heavy))
                }
                Group { if sending { Text("To \(transfer.peerName)") } else { Text("From \(transfer.peerName)") } }
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                Pill(text: Format.summary(count: transfer.fileCount, bytes: transfer.totalBytes, allMedia: false)
                     + " · " + Format.speed(transfer.averageSpeed))
            }
        } else {
            VStack(spacing: 2) {
                Text("\(stage.percent)%")
                    .font(.system(size: Theme.size(68), weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                status
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if transfer.reconnecting {
            Text("Hold on, reconnecting…").fontWeight(.bold)
        } else if transfer.isSaving {
            Text("Saving…").fontWeight(.bold)
        } else if transfer.phase == .done {
            Text("Almost done").foregroundStyle(Theme.muted)
        } else if let eta = transfer.eta {
            HStack(spacing: 8) {
                Text(Format.speed(transfer.speed)).monospacedDigit()
                Text(verbatim: "·")
                Text(Format.timeLeft(eta))
            }
            .foregroundStyle(Theme.muted)
        } else {
            Text("Starting…").foregroundStyle(Theme.muted)
        }
    }
}

/// Picture at the top, buttons at the bottom, words half way between them. The picture gives way when it gets tight.
private struct MotionLayout: Layout {
    let gap: CGFloat
    let largest: CGFloat
    let spot: PictureSpot

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inside = ProposedViewSize(width: bounds.width - 48, height: nil)
        let (words, buttons) = (subviews[1].sizeThatFits(inside), subviews[2].sizeThatFits(inside))
        let end = bounds.height - 24 - buttons.height
        let high = max(1, min(largest, end - gap - words.height - 20, (bounds.width - 48) / Poster.aspect))
        let picture = CGRect(x: (bounds.width - high * Poster.aspect) / 2, y: gap, width: high * Poster.aspect, height: high)
        spot.rect = picture
        subviews[0].place(at: CGPoint(x: bounds.minX + picture.minX, y: bounds.minY + picture.minY), proposal: ProposedViewSize(picture.size))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.minY + (picture.maxY + end) / 2), anchor: .center, proposal: ProposedViewSize(width: bounds.width - 48, height: words.height))
        subviews[2].place(at: CGPoint(x: bounds.midX, y: bounds.minY + end), anchor: .top, proposal: ProposedViewSize(width: bounds.width - 48, height: buttons.height))
    }
}

/// The bolt between the picture and the top edge. It leaves the sender's picture and enters the receiver from above.
struct Strike: View {
    let sending: Bool
    let start: Date?

    private static let shape: [(y: CGFloat, x: CGFloat)] = [(0, 0), (0.44, -20), (0.5, 24), (1, -32)]
    private static let halfWidth: [CGFloat] = [17, 15, 15, 1]

    var body: some View {
        TimelineView(.animation(paused: isFrozen || start == nil)) { context in
            let time = isFrozen ? frozenTime : context.date.timeIntervalSince(start ?? .distantFuture)
            Canvas { canvas, size in
                guard start != nil, time < 0.42 else { return }
                let grow = sending ? part(time, 0, 0.09) : part(time, 0.05, 0.16)
                let scale = size.width / 390
                canvas.opacity = 1 - part(time, 0.2, 0.42)
                canvas.clip(to: Path(CGRect(x: 0, y: sending ? size.height * (1 - grow) : 0, width: size.width, height: size.height * grow)))
                var path = Path()
                let points = Self.shape.enumerated().map { ($1, Self.halfWidth[$0]) }
                path.addLines(points.map { CGPoint(x: size.width / 2 + ($0.0.x + $0.1) * scale, y: $0.0.y * size.height) }
                              + points.reversed().map { CGPoint(x: size.width / 2 + ($0.0.x - $0.1) * scale, y: $0.0.y * size.height) })
                path.closeSubpath()
                canvas.fill(path, with: .color(Theme.ink))
            }
        }
        // A bolt looks the same in every language.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func part(_ time: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (time - from) / (to - from))) }

    #if DEBUG
    private var isFrozen: Bool { Demo.clock != nil }
    private var frozenTime: Double { Demo.clock ?? 0 }
    #else
    private var isFrozen: Bool { false }
    private var frozenTime: Double { 0 }
    #endif
}

/// One ring that spreads out from the middle.
struct Burst: View {
    let quiet: Bool
    @State private var out = false

    var body: some View {
        Circle()
            .stroke(Theme.ink, lineWidth: 1.6)
            .frame(width: 120, height: 120)
            .scaleEffect(out ? 5.2 : 1)
            .opacity(out || quiet ? 0 : 1)
            .onAppear { withAnimation(.easeOut(duration: 0.8)) { out = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct Pop<Content: View>: View {
    let quiet: Bool
    @ViewBuilder let content: Content
    @State private var up = false

    var body: some View {
        content
            .scaleEffect(up || quiet ? 1 : 0.2)
            .opacity(up || quiet ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 0.5, bounce: 0.45)) { up = true } }
    }
}

private struct CheckMark: View {
    let quiet: Bool
    @State private var drawn = false

    private struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX + rect.width * 0.30, y: rect.minY + rect.height * 0.52))
                path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.66))
                path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.71, y: rect.minY + rect.height * 0.36))
            }
        }
    }

    var body: some View {
        let size = Theme.size(150)
        Pop(quiet: quiet) {
            Circle()
                .fill(Theme.ink)
                .overlay {
                    Tick()
                        .trim(from: 0, to: drawn || quiet ? 1 : 0)
                        .stroke(Theme.inverse, style: StrokeStyle(lineWidth: size * 0.095, lineCap: .round, lineJoin: .round))
                }
                .frame(width: size, height: size)
        }
        // A check mark is not mirrored in Arabic.
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { withAnimation(.easeOut(duration: 0.3).delay(0.25)) { drawn = true } }
        .accessibilityHidden(true)
    }
}
