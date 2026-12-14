import SwiftUI

// MARK: - Speed duel (onboarding page 4, paywall hero)

/// The same file over 4 lanes and over 16 lanes, racing live. The ×16 bar lights its
/// segments in parallel and finishes first; the counters tick like a real transfer.
struct SpeedDuelHero: View {
    let accent: Color
    let lang: String
    let active: Bool
    var compact = false

    private func t(_ ar: String, _ en: String) -> String { L10n.text(ar, en, lang: lang) }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let cycle = 6.0
            let phase = (time / cycle).truncatingRemainder(dividingBy: 1)
            let pro = min(1, phase / 0.42)
            let free = min(1, phase / 1.6) // never finishes inside one cycle — that's the point

            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.45), .clear], center: .center,
                                         startRadius: 10, endRadius: 190))
                    .frame(width: 360, height: 360)
                    .blur(radius: 24)
                    .scaleEffect(1 + 0.05 * sin(time * 1.3))

                VStack(spacing: compact ? 12 : 16) {
                    fileHeader(time: time)
                    lane(title: t("عادي", "Standard"), multiplier: "×4", segments: 4, progress: free,
                         speed: 7.8, time: time, tint: .white.opacity(0.55), highlight: false)
                    lane(title: "Pro", multiplier: "×16", segments: 16, progress: pro,
                         speed: 31.4, time: time, tint: accent, highlight: true)
                }
                .padding(compact ? 16 : 20)
                .frame(width: compact ? 320 : 330)
                .glassEffect(.regular.tint(accent.opacity(0.10)), in: .rect(cornerRadius: 28))

                if !compact {
                    scheduleChip(time: time)
                        .offset(x: 118, y: -142)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 22, weight: .black))
                        .foregroundStyle(accent)
                        .frame(width: 50, height: 50)
                        .glassEffect(.regular.tint(accent.opacity(0.3)), in: .circle)
                        .scaleEffect(pro >= 1 ? 1.15 : 0.95 + 0.05 * sin(time * 8))
                        .offset(x: -132, y: 128)
                        .animation(.spring(response: 0.35, dampingFraction: 0.5), value: pro >= 1)
                }
            }
        }
    }

    private func fileHeader(time: Double) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "opticaldisc.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 11).fill(accent.opacity(0.35)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Atlas-OS-4.2.iso")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Text("6.0 GB")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func lane(title: String, multiplier: String, segments: Int, progress: Double,
                      speed: Double, time: Double, tint: Color, highlight: Bool) -> some View {
        let done = progress >= 1
        let jitter = 1 + 0.06 * sin(time * 7 + (highlight ? 1 : 0))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(highlight ? tint : .white.opacity(0.7))
                Text(multiplier)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(highlight ? tint.opacity(0.3) : .white.opacity(0.12)))
                    .foregroundStyle(.white)
                Spacer()
                if done {
                    Label(t("اكتمل", "Done"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Text(String(format: "%.1f MB/s", speed * jitter))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.7), value: done)

            // Every segment fills in parallel — exactly how the engine works.
            HStack(spacing: segments > 8 ? 2 : 4) {
                ForEach(0..<segments, id: \.self) { i in
                    let wobble = 0.85 + 0.3 * abs(sin(Double(i) * 1.7))
                    let fill = min(1, progress * wobble * 1.05)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.16))
                            Capsule()
                                .fill(tint)
                                .frame(width: geo.size.width * (done ? 1 : fill))
                                .shadow(color: highlight ? tint.opacity(0.9) : .clear, radius: 4)
                        }
                    }
                    .frame(height: 9)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func scheduleChip(time: Double) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.stars.fill")
                .symbolEffect(.pulse, options: .repeating)
            Text("02:00")
                .monospacedDigit()
        }
        .font(.system(size: 13, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(accent.opacity(0.25)), in: .capsule)
        .offset(y: 4 * sin(time * 1.6))
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Vault (onboarding page 5)

/// Files drop into their folders on their own, a ZIP bursts open, and a Face ID frame
/// scans and seals the private folder — on a loop.
struct VaultHero: View {
    let accent: Color
    let lang: String
    let active: Bool

    private func t(_ ar: String, _ en: String) -> String { L10n.text(ar, en, lang: lang) }

    private struct Flyer {
        let symbol: String
        let folder: Int
        let delay: Double
    }

    private static let flyers: [Flyer] = [
        Flyer(symbol: "film.fill", folder: 0, delay: 0.0),
        Flyer(symbol: "music.note", folder: 1, delay: 0.18),
        Flyer(symbol: "doc.text.fill", folder: 2, delay: 0.36),
        Flyer(symbol: "play.rectangle.fill", folder: 0, delay: 0.54),
        Flyer(symbol: "waveform", folder: 1, delay: 0.72)
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let cycle = 5.0
            let phase = (time / cycle).truncatingRemainder(dividingBy: 1)
            let folderX: [CGFloat] = [-104, 0, 104]

            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.5), .clear], center: .center,
                                         startRadius: 10, endRadius: 180))
                    .frame(width: 350, height: 350)
                    .blur(radius: 22)

                faceIDFrame(time: time, phase: phase)
                    .offset(y: -62)

                // Files flying into their folders
                ForEach(Array(Self.flyers.enumerated()), id: \.offset) { _, f in
                    let local = max(0, min(1, (phase - f.delay * 0.6) / 0.38))
                    let eased = local * local * (3 - 2 * local)
                    let startX: CGFloat = 0
                    let startY: CGFloat = -62
                    let endX = folderX[f.folder]
                    let endY: CGFloat = 96
                    let arc = -60 * sin(.pi * eased)
                    Image(systemName: f.symbol)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular.tint(accent.opacity(0.3)), in: .rect(cornerRadius: 10))
                        .scaleEffect(1 - 0.45 * eased)
                        .opacity(local <= 0 || local >= 1 ? 0 : 1)
                        .offset(x: startX + (endX - startX) * eased, y: startY + (endY - startY) * eased + arc)
                }

                HStack(spacing: 22) {
                    folder("film.stack.fill", t("فيديو", "Videos"), pulse: pulse(phase, 0))
                    folder("music.note.list", t("صوت", "Audio"), pulse: pulse(phase, 1))
                    folder("doc.on.doc.fill", t("مستندات", "Docs"), pulse: pulse(phase, 2))
                }
                .offset(y: 112)

                zipBurst(time: time)
                    .offset(x: 122, y: -128)
            }
        }
    }

    private func pulse(_ phase: Double, _ folder: Int) -> Bool {
        Self.flyers.contains { f in
            f.folder == folder && abs(phase - (f.delay * 0.6 + 0.38)) < 0.05
        }
    }

    private func faceIDFrame(time: Double, phase: Double) -> some View {
        let sealed = phase > 0.55
        let scan = (time * 0.9).truncatingRemainder(dividingBy: 1)
        return ZStack {
            RoundedRectangle(cornerRadius: 30)
                .fill(Color.white.opacity(0.001))
                .frame(width: 132, height: 132)
                .glassEffect(.regular.tint(accent.opacity(sealed ? 0.35 : 0.15)), in: .rect(cornerRadius: 30))

            // Face ID corner brackets
            ForEach(0..<4, id: \.self) { i in
                CornerBracket()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .frame(width: 22, height: 22)
                    .rotationEffect(.degrees(Double(i) * 90))
                    .offset(x: (i == 0 || i == 3) ? -40 : 40, y: (i < 2) ? -40 : 40)
            }

            if !sealed {
                Capsule()
                    .fill(LinearGradient(colors: [.clear, accent, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 92, height: 3)
                    .offset(y: -40 + 80 * scan)
                    .shadow(color: accent, radius: 6)
            }

            Image(systemName: sealed ? "lock.fill" : "faceid")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .scaleEffect(sealed ? 1.05 : 1)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.65), value: sealed)
    }

    private func folder(_ symbol: String, _ title: String, pulse: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 70, height: 56)
                .glassEffect(.regular.tint(accent.opacity(pulse ? 0.5 : 0.18)), in: .rect(cornerRadius: 16))
                .scaleEffect(pulse ? 1.12 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.45), value: pulse)
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func zipBurst(time: Double) -> some View {
        let p = (time / 3.2).truncatingRemainder(dividingBy: 1)
        let open = p > 0.45
        return ZStack {
            ForEach(0..<3, id: \.self) { i in
                Image(systemName: ["doc.fill", "photo.fill", "doc.richtext.fill"][i])
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(accent.opacity(0.55)))
                    .offset(x: open ? CGFloat(i - 1) * 26 : 0, y: open ? -30 : 0)
                    .opacity(open ? 1 : 0)
            }
            Image(systemName: "doc.zipper")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(accent.opacity(0.3)), in: .circle)
                .rotationEffect(.degrees(open ? -8 : 0))
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.6), value: open)
    }
}

/// One corner of the Face ID viewfinder (top-left orientation; rotate for the others).
private struct CornerBracket: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6))
        p.addQuadCurve(to: CGPoint(x: rect.minX + 6, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return p
    }
}
