import SwiftUI

/// The first second and a half: lightning strikes from the top edge, burns the bolt into the dark, and the
/// bolt opens like a window onto the app. The app is already awake behind it, and a tap skips it.
struct SplashView: View {
    let done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityDimFlashingLights) private var noFlash
    @State private var clock = Clock()
    @State private var over = false

    /// Seconds. The strike lands, both halves of the outline meet, the bolt is full, the window opens.
    private enum At {
        static let leader = 0.12, strike = 0.27, traced = 0.70, full = 0.86, open = 1.16, end = 1.55
    }

    /// Counts only time that was really shown, so a slow start doesn't swallow the lightning.
    private final class Clock {
        private var last: Date?
        private(set) var time = 0.0

        func tick(_ now: Date) -> Double {
            if let last { time += min(1.0 / 30, max(0, now.timeIntervalSince(last))) }
            last = now
            return time
        }
    }

    var body: some View {
        TimelineView(.animation(paused: over)) { context in
            let time = frozen ?? clock.tick(context.date)
            Canvas { canvas, size in
                if calm { quiet(&canvas, size, time) } else { draw(&canvas, size, time) }
            }
            .onChange(of: time >= (calm ? 0.9 : At.end)) { _, now in if now { finish() } }
            .onChange(of: time >= At.strike) { _, now in if now, !calm { Haptics.strike() } }
        }
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
        .contentShape(Rectangle())
        .onTapGesture(perform: finish)
        .onAppear { Haptics.getReady() }
        .accessibilityHidden(true)
    }

    private var frozen: Double? {
        #if DEBUG
        return Demo.splashClock
        #else
        return nil
        #endif
    }

    private func finish() {
        guard !over, frozen == nil else { return }
        over = true
        done()
    }

    // MARK: Drawing

    private func part(_ time: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (time - from) / (to - from))) }
    private func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// Reduce Motion: the bolt appears and leaves.
    private func quiet(_ canvas: inout GraphicsContext, _ size: CGSize, _ time: Double) {
        canvas.opacity = 1 - part(time, 0.65, 0.9)
        canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
        canvas.opacity *= part(time, 0.05, 0.3)
        canvas.fill(BoltShape.path(in: logo(size)), with: .color(.white))
    }

    private func logo(_ size: CGSize) -> CGRect {
        let side = min(size.width * 0.74, 320)
        return CGRect(x: size.width / 2 - side / 2, y: size.height * 0.46 - side / 2, width: side, height: side)
    }

    private func draw(_ canvas: inout GraphicsContext, _ size: CGSize, _ time: Double) {
        let box = logo(size)
        let opening = part(time, At.open, At.end)
        let screen = Path(CGRect(origin: .zero, size: size))

        // The night. While the bolt opens, it is a hole in it, and the app shows through.
        if opening > 0 {
            // Slow at first, then very fast. It grows around its own middle until it is wider than the screen.
            let scale = 1 + pow(opening, 3) * 34
            let middle = CGPoint(x: box.minX + box.width * 0.49, y: box.minY + box.height * 0.485)
            let grow = CGAffineTransform(translationX: middle.x, y: middle.y).scaledBy(x: scale, y: scale).translatedBy(x: -middle.x, y: -middle.y)
            let window = BoltShape.path(in: box).applying(grow)
            var night = screen
            night.addPath(window)
            canvas.fill(night, with: .color(.black), style: FillStyle(eoFill: true))
            canvas.opacity = 1 - ease(part(opening, 0.05, 0.6))
            canvas.fill(window, with: .color(.white))
            return
        }
        canvas.fill(screen, with: .color(.black))

        // The lightning, from the top edge to the tip of the bolt.
        let tip = CGPoint(x: box.minX + 13.5 / 24 * box.width, y: box.minY + 2.0 / 24 * box.height)
        let reach = part(time, At.leader, At.strike)
        let glow = 1 - part(time, At.strike + 0.05, At.strike + 0.42)
        if reach > 0, glow > 0 {
            for (index, branch) in Lightning.branches(to: tip, in: size).enumerated() {
                // It flickers, like the real one.
                let flicker = time < At.strike ? 1 : 0.55 + 0.45 * abs(cos((time - At.strike) * 46))
                let strength = glow * flicker * (index == 0 ? 1 : 0.7)
                // A branch starts when the main bolt gets to where it splits off.
                let path = branch.trimmedPath(from: 0, to: index == 0 ? reach : part(reach, [0.31, 0.5, 0.69][index - 1], 1))
                let width: CGFloat = index == 0 ? 1 : 0.5
                for (thick, light) in [(26.0, 0.10), (12.0, 0.22), (5.0, 0.6), (2.2, 1.0)] {
                    canvas.stroke(path, with: .color(.white.opacity(light * strength)), style: StrokeStyle(lineWidth: thick * width, lineCap: .round, lineJoin: .round))
                }
            }
        }

        // It lands: light runs down both sides of the bolt and meets at the bottom.
        let trace = ease(part(time, At.strike, At.traced))
        if trace > 0 {
            let fill = ease(part(time, At.traced - 0.08, At.full))
            for (index, side) in Lightning.sides(in: box).enumerated() {
                let path = side.trimmedPath(from: 0, to: trace)
                for (thick, light) in [(16.0, 0.12), (8.0, 0.3), (4.0, 1.0)] {
                    canvas.stroke(path, with: .color(.white.opacity(light * (1 - fill * 0.9))), style: StrokeStyle(lineWidth: thick, lineCap: .round, lineJoin: .round))
                }
                if trace < 1, let head = path.currentPoint {
                    sparks(&canvas, at: head, time: time, seed: index)
                }
            }
            if fill > 0 {
                let pop = 1 + 0.10 * sin(part(time, At.traced - 0.08, At.full + 0.12) * .pi)
                let grow = CGAffineTransform(translationX: box.midX, y: box.midY).scaledBy(x: pop, y: pop).translatedBy(x: -box.midX, y: -box.midY)
                canvas.fill(BoltShape.path(in: box).applying(grow), with: .color(.white.opacity(fill)))
            }
        }

        burst(&canvas, box, time)

        // One flash, at the moment it lands.
        let flash = noFlash ? 0 : (time < At.strike ? 0 : pow(1 - part(time, At.strike, At.strike + 0.2), 2) * 0.85)
        if flash > 0 { canvas.fill(screen, with: .color(.white.opacity(flash))) }
    }

    private func sparks(_ canvas: inout GraphicsContext, at head: CGPoint, time: Double, seed: Int) {
        canvas.fill(Path(ellipseIn: CGRect(x: head.x - 6, y: head.y - 6, width: 12, height: 12)), with: .color(.white))
        var dots = Path()
        for n in 0..<9 {
            let life = (time * 5 + Lightning.random(n + seed * 40)).truncatingRemainder(dividingBy: 1)
            let angle = Lightning.random(n + seed * 40 + 100) * 2 * .pi
            let far = 8 + 34 * life
            let radius = 2.6 * (1 - life)
            dots.addEllipse(in: CGRect(x: head.x + cos(angle) * far - radius, y: head.y + sin(angle) * far + 14 * life * life - radius, width: radius * 2, height: radius * 2))
        }
        canvas.fill(dots, with: .color(.white))
    }

    /// Barq's dots fly out of the bolt when it is complete.
    private func burst(_ canvas: inout GraphicsContext, _ box: CGRect, _ time: Double) {
        let life = part(time, At.traced - 0.04, At.open + 0.02)
        guard life > 0, life < 1 else { return }
        var dots = Path()
        for n in 0..<84 {
            let angle = Double(n) / 84 * 2 * .pi + Lightning.random(n) * 0.3
            let speed = 0.55 + Lightning.random(n + 300) * 0.9
            let far = box.width * (0.22 + Lightning.random(n + 900) * 0.16 + (1 - pow(1 - life, 3)) * 0.5 * speed)
            let radius = (1.6 + Lightning.random(n + 600) * 3.4) * (1 - life)
            dots.addEllipse(in: CGRect(x: box.midX + cos(angle) * far - radius, y: box.midY + sin(angle) * far - radius, width: radius * 2, height: radius * 2))
        }
        canvas.fill(dots, with: .color(.white))
    }
}

/// The shapes of the strike. Always the same strike: it was picked because it looks good.
enum Lightning {
    static func random(_ seed: Int) -> Double {
        let x = sin(Double(seed) * 91.7 + 3.1) * 24634.6345
        return x - x.rounded(.down)
    }

    /// The main bolt first, then what splits off from it.
    static func branches(to tip: CGPoint, in size: CGSize) -> [Path] {
        let start = CGPoint(x: size.width * 0.70, y: -20)
        let main = jagged(from: start, to: tip, steps: 5, sway: 0.17, seed: 7)
        func split(at index: Int, to end: CGPoint, seed: Int) -> [CGPoint] { jagged(from: main[index], to: end, steps: 4, sway: 0.2, seed: seed) }
        let height = tip.y
        let all = [
            main,
            split(at: 10, to: CGPoint(x: main[10].x + size.width * 0.27, y: main[10].y + height * 0.42), seed: 23),
            split(at: 16, to: CGPoint(x: main[16].x - size.width * 0.38, y: main[16].y + height * 0.30), seed: 41),
            split(at: 22, to: CGPoint(x: main[22].x + size.width * 0.20, y: main[22].y + height * 0.34), seed: 59),
        ]
        return all.map { points in Path { $0.addLines(points) } }
    }

    /// Breaks a straight line in the middle, again and again.
    private static func jagged(from a: CGPoint, to b: CGPoint, steps: Int, sway: Double, seed: Int) -> [CGPoint] {
        var points = [a, b]
        var sway = sway * hypot(b.x - a.x, b.y - a.y)
        var seed = seed
        for _ in 0..<steps {
            var next = [points[0]]
            for (p, q) in zip(points, points.dropFirst()) {
                seed += 1
                let length = max(1, hypot(q.x - p.x, q.y - p.y))
                let off = (random(seed) - 0.5) * 2 * sway
                next.append(CGPoint(x: (p.x + q.x) / 2 - (q.y - p.y) / length * off, y: (p.y + q.y) / 2 + (q.x - p.x) / length * off))
                next.append(q)
            }
            points = next
            sway *= 0.52
        }
        return points
    }

    /// The bolt's outline in two halves, from the tip at the top to the tip at the bottom.
    static func sides(in box: CGRect) -> [Path] {
        let p = BoltShape.points.map { CGPoint(x: box.minX + $0.x / 24 * box.width, y: box.minY + $0.y / 24 * box.height) }
        return [[p[0], p[1], p[2], p[3]], [p[0], p[5], p[4], p[3]]].map { points in Path { $0.addLines(points) } }
    }
}
