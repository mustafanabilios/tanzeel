import SwiftUI

/// Opening scene: a play button is pressed, turns into a beak, the bird wakes up and sings its name,
/// and the camera goes through its eye into the app. The library loads behind it, so it never costs time.
/// It runs at full length once, faster on later launches, and stands still for Reduce Motion. A tap skips it.
struct SplashView: View {
    let isFirst: Bool
    let onFinished: () -> Void

    @State private var clock = SplashClock()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLeaving = false

    var body: some View {
        Group {
            if reduceMotion { still } else { moving }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { onFinished() }
        .accessibilityElement()
        .accessibilityLabel("Merula")
        .accessibilityIdentifier("splash")
    }

    private var moving: some View {
        let palette = Bird.Palette.of(scheme), word = Wordmark.localized(locale)
        return TimelineView(.animation) { timeline in
            let time = clock.advance(to: timeline.date, speed: isFirst ? 1 : 1.6)
            Canvas { context, size in Self.draw(in: &context, size: size, time: time, palette: palette, word: word) }
                .overlay { if time >= Self.length { Color.clear.onAppear(perform: onFinished) } }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var still: some View {
        ZStack {
            Bird.Palette.of(scheme).background
            VStack(spacing: 26) {
                MerulaMark().frame(width: 190)
                WordmarkView().frame(width: 200)
            }
        }
        .opacity(isLeaving ? 0 : 1)
        .task {
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(.easeOut(duration: 0.25)) { isLeaving = true } completion: { onFinished() }
        }
    }

    // MARK: The scene

    nonisolated static let length = 2.35

    nonisolated static func draw(in context: inout GraphicsContext, size: CGSize, time t: Double, palette: Bird.Palette, word: Wordmark) {
        let radius = min(min(size.width, size.height) * 0.205, 150)
        let center = CGPoint(x: size.width / 2, y: size.height / 2 - radius * 0.42)
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.background))

        // From a play button in the middle to a beak at its place.
        let turned = Curve.inOut(Curve.part(t, 0.50, 0.92))
        let shift = Curve.mix(-Bird.playCenter.x, -Bird.middle.x, turned) * radius
        let eye = CGPoint(x: center.x + shift + Bird.eye.x * radius, y: center.y + Bird.eye.y * radius)

        // At the end the camera moves into the eye.
        let travel = Curve.part(t, 1.92, length)
        let zoom = 1 + Curve.into(travel) * 5.2
        let target = CGPoint(x: Curve.mix(eye.x, size.width / 2, Curve.inOut(travel)), y: Curve.mix(eye.y, size.height / 2, Curve.inOut(travel)))
        var scene = context
        scene.translateBy(x: target.x, y: target.y)
        scene.scaleBy(x: zoom, y: zoom)
        scene.translateBy(x: -eye.x, y: -eye.y)

        // The press sends out a ring.
        let ring = Curve.part(t, 0.40, 0.98)
        if ring > 0, ring < 1 {
            scene.stroke(Bird.circle(center, radius * Curve.mix(0.5, 2.3, Curve.out(ring))), with: .color(Bird.amber.opacity(0.75 * (1 - ring))), lineWidth: radius * 0.09 * (1 - ring))
        }

        var bird = scene
        bird.translateBy(x: center.x + shift, y: center.y)
        bird.scaleBy(x: radius, y: radius)
        if t > 0.52 { Bird.drawHead(in: bird, palette, scale: Curve.back(Curve.part(t, 0.52, 0.98), 1.35)) }
        let appear = t < 0.02 ? 0 : Curve.back(Curve.part(t, 0.02, 0.34), 2)
        let press = 1 - 0.16 * Curve.pulse(t, at: 0.34, for: 0.18)
        Bird.drawBeak(in: bird, open: 0.24 * Curve.pulse(t, at: 1.18, for: 0.26) + 0.30 * Curve.pulse(t, at: 1.46, for: 0.34), scale: appear * press)
        if t > 0.80 { Bird.drawEye(in: bird, palette, scale: Curve.back(Curve.part(t, 0.80, 1.04), 2.2), lid: 1 - Curve.pulse(t, at: 1.06, for: 0.12)) }
        for (start, lines) in [(1.22, 2), (1.50, 3)] {
            for line in 0..<lines { Bird.drawSong(in: bird, progress: Curve.part(t, start + Double(line) * 0.07, start + Double(line) * 0.07 + 0.52)) }
        }

        // The name, letter by letter.
        let scale = radius * 1.02 / 1000
        var name = scene
        name.translateBy(x: center.x - word.width * scale / 2, y: center.y + radius * 2.02)
        name.scaleBy(x: scale, y: scale)
        for (index, letter) in word.letters.enumerated() {
            let place = Double(word.startsRight ? word.letters.count - 1 - index : index)
            let shown = Curve.out(Curve.part(t, 1.10 + place * 0.035, 1.52 + place * 0.035))
            guard shown > 0 else { continue }
            var part = name
            part.opacity = shown
            part.translateBy(x: 0, y: (1 - shown) * 380)
            part.fill(letter, with: .color(palette.word))
        }

        // The pupil opens onto the app.
        let opening = Curve.part(t, 2.06, length)
        if opening > 0 {
            var hole = context
            hole.blendMode = .destinationOut
            hole.fill(Bird.circle(target, Curve.mix(0.10 * radius * zoom, hypot(size.width, size.height) * 0.56, Curve.into(opening))), with: .color(.black))
        }
    }
}

/// Counts only time that was really shown. If the first frames come late, the scene waits for them instead of jumping.
private final class SplashClock {
    private var time = 0.0
    private var last: Date?

    func advance(to now: Date, speed: Double) -> Double {
        if let last { time += min(max(now.timeIntervalSince(last), 0), 0.05) * speed }
        last = now
        return time
    }
}
