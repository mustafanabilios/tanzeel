import SwiftUI

// MARK: - Page 1 · The download orb

/// A Liquid Glass orb that keeps "absorbing" files: file chips orbit it in 3D,
/// particles stream into its core and the progress ring fills continuously.
struct OrbHero: View {
    let accent: Color
    let active: Bool

    private static let files = ["film.fill", "music.note", "doc.fill", "archivebox.fill", "photo.fill"]
    private static let tilt = -0.32 // radians, plane of the orbit

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let progress = (time / 5.5).truncatingRemainder(dividingBy: 1)

            ZStack {
                // Breathing halo
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.6), accent.opacity(0.08), .clear],
                                         center: .center, startRadius: 8, endRadius: 175))
                    .frame(width: 340, height: 340)
                    .scaleEffect(1 + 0.06 * sin(time * 1.5))
                    .blur(radius: 18)
                    .zIndex(-3)

                IncomingParticles(time: time, accent: accent)
                    .frame(width: 340, height: 340)
                    .zIndex(-2)

                // Orbit guides
                Ellipse()
                    .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
                    .frame(width: 290, height: 108)
                    .rotationEffect(.radians(Self.tilt))
                    .zIndex(-1.5)

                // Orbiting file chips (z-ordered by depth)
                ForEach(Array(Self.files.enumerated()), id: \.offset) { index, symbol in
                    let angle = time * 0.6 + Double(index) * (.pi * 2 / Double(Self.files.count))
                    let depth = (sin(angle) + 1) / 2 // 0 = far, 1 = near
                    let x = cos(angle) * 145
                    let y = sin(angle) * 54
                    let rx = x * cos(Self.tilt) - y * sin(Self.tilt)
                    let ry = x * sin(Self.tilt) + y * cos(Self.tilt)

                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .glassEffect(.regular.tint(accent.opacity(0.3)), in: .circle)
                        .scaleEffect(0.62 + 0.42 * depth)
                        .opacity(0.45 + 0.55 * depth)
                        .blur(radius: (1 - depth) * 1.5)
                        .offset(x: rx, y: ry)
                        .zIndex(sin(angle))
                }

                orb(progress: progress, time: time)
                    .zIndex(0)
            }
        }
    }

    private func orb(progress: Double, time: Double) -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.001))
                .frame(width: 152, height: 152)
                .glassEffect(.regular.tint(accent.opacity(0.2)), in: .circle)

            Circle()
                .stroke(Color.white.opacity(0.1), lineWidth: 7)
                .frame(width: 126, height: 126)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    AngularGradient(colors: [accent.opacity(0.2), accent, .white],
                                    center: .center,
                                    startAngle: .degrees(0), endAngle: .degrees(360 * progress)),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: 126, height: 126)
                .shadow(color: accent.opacity(0.8), radius: 8)

            VStack(spacing: 4) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 36, weight: .heavy))
                    .foregroundStyle(.white)
                    .offset(y: -4 + 5 * sin(time * 4))
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }
}

/// Specks of light pulled from the edges into the orb's core.
private struct IncomingParticles: View {
    let time: Double
    let accent: Color

    var body: some View {
        Canvas { canvas, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let maxRadius = min(size.width, size.height) / 2
            for index in 0..<36 {
                let seed = Double(index)
                let angle = seed * 2.399963 // golden angle
                let speed = 0.25 + (seed * 0.173).truncatingRemainder(dividingBy: 1) * 0.35
                let life = (time * speed + seed * 0.37).truncatingRemainder(dividingBy: 1)
                let radius = maxRadius * (1 - life) + 60 * life
                let swirl = angle + life * 1.4
                let point = CGPoint(x: center.x + cos(swirl) * radius,
                                    y: center.y + sin(swirl) * radius * 0.82)
                let dot = 1.0 + 1.8 * life
                canvas.opacity = sin(life * .pi) * 0.9
                canvas.fill(Path(ellipseIn: CGRect(x: point.x - dot, y: point.y - dot,
                                                   width: dot * 2, height: dot * 2)),
                            with: .color(index % 3 == 0 ? .white : accent))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Page 2 · Live Activity + Dynamic Island

/// A Dynamic Island that morphs between compact and expanded, above a Lock Screen
/// Live Activity whose numbers tick live with numeric content transitions.
struct LiveActivityHero: View {
    let accent: Color
    let lang: String
    let active: Bool

    @State private var progress: Double = 0.22
    @State private var speed: Double = 9.6 // MB/s
    @State private var expanded = false
    @State private var tick = 0

    private let totalMB: Double = 1840

    private func t(_ arabic: String, _ english: String) -> String {
        L10n.text(arabic, english, lang: lang)
    }

    init(accent: Color, lang: String, active: Bool) {
        self.accent = accent
        self.lang = lang
        self.active = active
    }

    private var secondsLeft: Double { (1 - progress) * totalMB / max(speed, 0.1) }

    var body: some View {
        VStack(spacing: 18) {
            island
                .frame(height: 92, alignment: .top)

            Text("9:41")
                .font(.system(size: 54, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .environment(\.layoutDirection, .leftToRight)

            lockScreenCard
                .padding(.horizontal, 22)
        }
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { break }
                tick += 1
                withAnimation(.smooth(duration: 0.7)) {
                    progress = progress > 0.95 ? 0.06 : min(0.99, progress + Double.random(in: 0.025...0.06))
                    speed = Double.random(in: 7.2...15.8)
                }
                if tick % 3 == 0 {
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.72)) { expanded.toggle() }
                }
            }
        }
    }

    // MARK: Dynamic Island

    private var island: some View {
        ZStack {
            if expanded {
                expandedIsland
                    .transition(.blurReplace)
            } else {
                compactIsland
                    .transition(.blurReplace)
            }
        }
        .frame(width: expanded ? 330 : 210, height: expanded ? 88 : 38)
        .background(RoundedRectangle(cornerRadius: expanded ? 34 : 19, style: .continuous).fill(.black))
        .clipShape(.rect(cornerRadius: expanded ? 34 : 19, style: .continuous))
        .shadow(color: accent.opacity(expanded ? 0.45 : 0.2), radius: expanded ? 22 : 10)
    }

    private var compactIsland: some View {
        HStack {
            miniRing(size: 20, line: 3)
            Spacer()
            Text("\(Int(progress * 100))%")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .contentTransition(.numericText(value: progress))
        }
        .padding(.horizontal, 12)
    }

    private var expandedIsland: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(accent)
                    .symbolEffect(.pulse, options: .repeating)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Holiday-video.mp4")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Text(TanzeelFormat.speed(speed * 1_048_576))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                        .contentTransition(.numericText(value: speed))
                }
                Spacer()
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: progress))
            }
            bar(height: 5)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
    }

    // MARK: Lock Screen card

    private var lockScreenCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    miniRing(size: 42, line: 4.5)
                    Image(systemName: "arrow.down")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Holiday-video.mp4")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(t("الملف ٣ من ٥", "File 3 of 5"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .contentTransition(.numericText(value: progress))
            }

            bar(height: 7)

            HStack {
                Label(TanzeelFormat.speed(speed * 1_048_576), systemImage: "speedometer")
                    .contentTransition(.numericText(value: speed))
                Spacer()
                Label(TanzeelFormat.remaining(secondsLeft, lang: lang), systemImage: "clock")
                    .contentTransition(.numericText(value: secondsLeft))
            }
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .padding(16)
        .glassEffect(.regular.tint(Color.black.opacity(0.25)), in: .rect(cornerRadius: 26))
    }

    // MARK: Pieces

    private func miniRing(size: CGFloat, line: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: line)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }

    private func bar(height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: [accent.opacity(0.7), accent, .white.opacity(0.9)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * progress))
                    .shadow(color: accent.opacity(0.7), radius: 6)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Page 3 · Magnetic catch

/// Keyframe values for one loop of the catch scene.
private struct CatchFrame {
    var fingerOpacity: Double = 0
    var fingerScale: Double = 1.4
    var ripple: Double = 0
    var glow: Double = 0
    var fly: Double = 0
    var flyOpacity: Double = 0
    var toast: Double = 0
    var delivered: Double = 0
    var trayBump: Double = 1
}

/// A mini browser: a finger taps a video, a magnetic pulse grabs it, the file
/// flies along an arc into the downloads tray and starts downloading.
struct MagneticCatchHero: View {
    let accent: Color
    let lang: String
    let active: Bool

    private func t(_ arabic: String, _ english: String) -> String {
        L10n.text(arabic, english, lang: lang)
    }

    // Scene geometry (fixed canvas, always laid out left-to-right).
    private let sceneSize = CGSize(width: 300, height: 330)
    private let tileCenter = CGPoint(x: 150, y: 128)
    private let trayIcon = CGPoint(x: 48, y: 286)
    private let control = CGPoint(x: 285, y: 190)

    init(accent: Color, lang: String, active: Bool) {
        self.accent = accent
        self.lang = lang
        self.active = active
    }

    private func arcPoint(_ p: Double) -> CGPoint {
        let u = 1 - p
        return CGPoint(
            x: u * u * tileCenter.x + 2 * u * p * control.x + p * p * trayIcon.x,
            y: u * u * tileCenter.y + 2 * u * p * control.y + p * p * trayIcon.y
        )
    }

    var body: some View {
        KeyframeAnimator(initialValue: CatchFrame(), repeating: true) { frame in
            scene(frame)
        } keyframes: { _ in
            KeyframeTrack(\.fingerOpacity) {
                LinearKeyframe(0, duration: 0.2)
                CubicKeyframe(1, duration: 0.35)
                LinearKeyframe(1, duration: 0.75)
                CubicKeyframe(0, duration: 0.35)
                LinearKeyframe(0, duration: 2.15)
            }
            KeyframeTrack(\.fingerScale) {
                LinearKeyframe(1.4, duration: 0.2)
                SpringKeyframe(1.0, duration: 0.45, spring: .snappy)
                CubicKeyframe(0.78, duration: 0.15)
                SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
                LinearKeyframe(1.0, duration: 2.6)
            }
            KeyframeTrack(\.ripple) {
                LinearKeyframe(0, duration: 0.75)
                CubicKeyframe(1, duration: 0.8)
                LinearKeyframe(0, duration: 0.01)
                LinearKeyframe(0, duration: 2.24)
            }
            KeyframeTrack(\.glow) {
                LinearKeyframe(0, duration: 0.7)
                CubicKeyframe(1, duration: 0.3)
                LinearKeyframe(1, duration: 0.4)
                CubicKeyframe(0, duration: 0.6)
                LinearKeyframe(0, duration: 1.8)
            }
            KeyframeTrack(\.fly) {
                LinearKeyframe(0, duration: 1.0)
                CubicKeyframe(1, duration: 0.95)
                LinearKeyframe(1, duration: 1.85)
            }
            KeyframeTrack(\.flyOpacity) {
                LinearKeyframe(0, duration: 0.95)
                LinearKeyframe(1, duration: 0.1)
                LinearKeyframe(1, duration: 0.8)
                LinearKeyframe(0, duration: 0.15)
                LinearKeyframe(0, duration: 1.8)
            }
            KeyframeTrack(\.toast) {
                LinearKeyframe(0, duration: 0.95)
                SpringKeyframe(1, duration: 0.45, spring: .bouncy)
                LinearKeyframe(1, duration: 1.2)
                CubicKeyframe(0, duration: 0.35)
                LinearKeyframe(0, duration: 0.85)
            }
            KeyframeTrack(\.delivered) {
                LinearKeyframe(0, duration: 1.95)
                SpringKeyframe(1, duration: 0.5, spring: .smooth)
                LinearKeyframe(1, duration: 1.0)
                CubicKeyframe(0, duration: 0.35)
            }
            KeyframeTrack(\.trayBump) {
                LinearKeyframe(1, duration: 1.9)
                CubicKeyframe(1.3, duration: 0.12)
                SpringKeyframe(1, duration: 0.6, spring: .bouncy)
                LinearKeyframe(1, duration: 1.18)
            }
        }
        .frame(width: sceneSize.width, height: sceneSize.height)
        .environment(\.layoutDirection, .leftToRight)
        .opacity(active ? 1 : 0.6)
    }

    @ViewBuilder
    private func scene(_ f: CatchFrame) -> some View {
        ZStack {
            browserCard(f)
                .position(x: 150, y: 112)

            tray(f)
                .position(x: 150, y: 286)

            // Magnetic ripple rings
            ForEach(0..<2, id: \.self) { ring in
                let r = max(0, f.ripple - Double(ring) * 0.25)
                Circle()
                    .stroke(accent.opacity((1 - r) * 0.8), lineWidth: 2)
                    .frame(width: 40 + r * 150, height: 40 + r * 150)
                    .position(tileCenter)
                    .opacity(f.ripple > 0 ? 1 : 0)
            }

            // Finger
            Circle()
                .fill(Color.white.opacity(0.85))
                .frame(width: 34, height: 34)
                .overlay(Circle().stroke(Color.white, lineWidth: 2).scaleEffect(1.25).opacity(0.5))
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                .scaleEffect(f.fingerScale)
                .opacity(f.fingerOpacity)
                .position(x: tileCenter.x + 18, y: tileCenter.y + 14)

            // Flying file chip along the arc, with a fading trail
            ForEach(0..<5, id: \.self) { step in
                let p = max(0, f.fly - Double(step) * 0.05)
                Circle()
                    .fill(accent)
                    .frame(width: 10 - CGFloat(step) * 1.5, height: 10 - CGFloat(step) * 1.5)
                    .blur(radius: 1.5)
                    .opacity(f.flyOpacity * (0.6 - Double(step) * 0.11))
                    .position(arcPoint(p))
            }

            HStack(spacing: 5) {
                Image(systemName: "film.fill")
                Text("MP4")
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassEffect(.regular.tint(accent.opacity(0.6)), in: .capsule)
            .scaleEffect(1 - 0.45 * f.fly)
            .rotationEffect(.degrees(-25 * f.fly))
            .opacity(f.flyOpacity)
            .position(arcPoint(f.fly))
        }
        .frame(width: sceneSize.width, height: sceneSize.height)
    }

    private func browserCard(_ f: CatchFrame) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
                Text("files.example")
                    .font(.caption.weight(.medium))
                Spacer()
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .glassEffect(.regular, in: .capsule)

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.3, blue: 0.4),
                                                  Color(red: 0.05, green: 0.12, blue: 0.2)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(.white.opacity(0.92))
                    .scaleEffect(1 + 0.12 * f.glow)
                VStack {
                    Spacer()
                    HStack {
                        Text("Holiday-video.mp4").font(.caption2.weight(.semibold))
                        Spacer()
                        Text("HD").font(.caption2.weight(.heavy))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(Color.white.opacity(0.2)))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(10)
                }
            }
            .frame(height: 120)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(accent, lineWidth: 2.5)
                    .shadow(color: accent, radius: 12 * f.glow)
                    .opacity(f.glow)
            }
        }
        .padding(12)
        .frame(width: 270)
        .glassEffect(.regular.tint(Color.white.opacity(0.04)), in: .rect(cornerRadius: 28))
        .overlay(alignment: .top) {
            Label(t("تم الالتقاط", "Caught"), systemImage: "wand.and.sparkles")
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(accent))
                .scaleEffect(0.6 + 0.4 * f.toast)
                .opacity(f.toast)
                .offset(y: -16 + 8 * (1 - f.toast))
        }
    }

    private func tray(_ f: CatchFrame) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(accent)
                .scaleEffect(f.trayBump)
                .overlay(alignment: .topTrailing) {
                    Text("1")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.red))
                        .offset(x: 5, y: -4)
                        .scaleEffect(f.delivered)
                }

            VStack(alignment: .leading, spacing: 5) {
                Text(t("التنزيلات", "Downloads"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                ZStack(alignment: .leading) {
                    Text(t("بانتظار رابط…", "Waiting for a link…"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                        .opacity(1 - f.delivered)
                    HStack(spacing: 6) {
                        Text("Holiday-video.mp4")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.15))
                                Capsule().fill(accent)
                                    .frame(width: geo.size.width * 0.35 * f.delivered)
                            }
                        }
                        .frame(height: 4)
                    }
                    .opacity(f.delivered)
                    .offset(x: 14 * (1 - f.delivered))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(width: 270, height: 66)
        .glassEffect(.regular.tint(accent.opacity(0.12)), in: .rect(cornerRadius: 22))
    }
}
