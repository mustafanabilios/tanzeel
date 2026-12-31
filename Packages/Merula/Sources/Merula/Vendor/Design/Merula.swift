import SwiftUI

/// The blackbird, in units of its own head: the head is a circle of radius 1 around the origin, and the beak is a play button.
/// The splash, the welcome pages and the mark all draw the same bird. `docs/BRAND.md` has the numbers and the reasons.
nonisolated enum Bird {
    /// Middle of the whole figure, beak included.
    static let middle = CGPoint(x: 0.324, y: 0)
    static let width = 2.648
    static let eye = CGPoint(x: 0.094, y: -0.277)
    static let eyeRadius = 0.22
    static let pupilRadius = 0.138
    /// The beak turns around this point when the bird sings.
    static let hinge = CGPoint(x: 0.648, y: 0)
    /// Middle of the beak's outline, so a play button can stand alone in the middle of the screen.
    static let playCenter = CGPoint(x: 0.981, y: 0)

    nonisolated struct Palette: Sendable {
        let background: Color, word: Color
        let headLight: Color, headShade: Color, rim: Color, pupil: Color

        static let day = Palette(background: Color(hex: 0xF7F1E5), word: Color(hex: 0x121317), headLight: Color(hex: 0x2A2C34), headShade: Color(hex: 0x0E0F13),
                                 rim: Color(hex: 0x5A5E6C).opacity(0.55), pupil: Color(hex: 0x0E0F13))
        static let night = Palette(background: Color(hex: 0x0B0C10), word: Color(hex: 0xF7F1E5), headLight: Color(hex: 0x343844), headShade: Color(hex: 0x171920),
                                   rim: Color(hex: 0x9AA0B4).opacity(0.75), pupil: Color(hex: 0x08090C))
        static func of(_ scheme: ColorScheme) -> Palette { scheme == .dark ? night : day }
    }

    static let amber = Color(hex: 0xFFB200)
    static let amberLight = Color(hex: 0xFFC02A)
    static let amberShade = Color(hex: 0xF09A00)

    private static let beakUpper = half(isUpper: true)
    private static let beakLower = half(isUpper: false)

    private static func half(isUpper: Bool) -> Path {
        var triangle = Path()
        let corners = [CGPoint(x: 0.648, y: -0.5), CGPoint(x: 1.648, y: 0), CGPoint(x: 0.648, y: 0.5)]
        triangle.move(to: CGPoint(x: 0.648, y: 0))
        for (index, corner) in corners.enumerated() { triangle.addArc(tangent1End: corner, tangent2End: corners[(index + 1) % 3], radius: 0.12) }
        triangle.closeSubpath()
        return triangle.intersection(Path(CGRect(x: 0.4, y: isUpper ? -1 : 0, width: 2, height: 1)))
    }

    /// `context` has its origin in the middle of the head and is scaled so that the head's radius is 1.
    static func draw(in context: GraphicsContext, _ palette: Palette, beak open: Double = 0, lid: Double = 1) {
        drawHead(in: context, palette)
        drawBeak(in: context, open: open)
        drawEye(in: context, palette, lid: lid)
    }

    static func drawHead(in context: GraphicsContext, _ palette: Palette, scale: Double = 1) {
        guard scale > 0 else { return }
        var context = context
        context.scaleBy(x: scale, y: scale)
        context.fill(circle(.zero, 1), with: .radialGradient(Gradient(colors: [palette.headLight, palette.headShade]), center: CGPoint(x: -0.3, y: -0.62), startRadius: 0, endRadius: 1.75))
        context.stroke(circle(.zero, 0.992), with: .linearGradient(Gradient(colors: [palette.rim, palette.rim.opacity(0)]), startPoint: CGPoint(x: 0, y: -1), endPoint: CGPoint(x: 0, y: 0.35)), lineWidth: 0.016)
    }

    /// `open`: how far each half turns, in radians. `scale` grows the closed beak around its own middle.
    static func drawBeak(in context: GraphicsContext, open: Double = 0, scale: Double = 1) {
        guard scale > 0 else { return }
        var context = context
        context.translateBy(x: playCenter.x, y: 0)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -playCenter.x, y: 0)
        for (path, color, side) in [(beakUpper, amberLight, -1.0), (beakLower, amberShade, 1.0)] {
            var part = context
            part.translateBy(x: hinge.x, y: 0)
            part.rotate(by: .radians(side * open))
            part.translateBy(x: -hinge.x, y: 0)
            part.fill(path, with: .color(color))
        }
    }

    /// `lid`: 1 is awake, 0 is asleep.
    static func drawEye(in context: GraphicsContext, _ palette: Palette, scale: Double = 1, lid: Double = 1) {
        guard scale > 0 else { return }
        var context = context
        context.translateBy(x: eye.x, y: eye.y)
        context.scaleBy(x: scale, y: scale * max(0.06, lid))
        context.fill(circle(.zero, eyeRadius), with: .color(amber))
        context.fill(circle(.zero, pupilRadius), with: .color(palette.pupil))
        if lid > 0.5 { context.fill(circle(CGPoint(x: 0.052, y: -0.052), 0.038), with: .color(Color(hex: 0xFFF6DF))) }
    }

    /// Lines of sound in front of the beak. `progress` runs from 0 to 1 once.
    static func drawSong(in context: GraphicsContext, progress: Double) {
        guard progress > 0, progress < 1 else { return }
        var arc = Path()
        arc.addArc(center: CGPoint(x: 1.62, y: 0), radius: 0.22 + 0.73 * Curve.out(progress), startAngle: .radians(-0.62), endAngle: .radians(0.62), clockwise: false)
        context.stroke(arc, with: .color(amber.opacity(sin(.pi * progress) * 0.95)), style: StrokeStyle(lineWidth: 0.075 * (1 - progress * 0.5), lineCap: .round))
    }

    static func circle(_ center: CGPoint, _ radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

/// Shapes of movement for drawings that follow a clock.
nonisolated enum Curve {
    static func part(_ time: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (time - from) / (to - from))) }
    static func mix(_ a: Double, _ b: Double, _ amount: Double) -> Double { a + (b - a) * amount }
    static func out(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    static func into(_ x: Double) -> Double { x * x * x }
    static func inOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
    /// Goes a little too far and comes back.
    static func back(_ x: Double, _ strength: Double = 1.7) -> Double { 1 + (strength + 1) * pow(x - 1, 3) + strength * pow(x - 1, 2) }
    /// Up and down once.
    static func pulse(_ time: Double, at start: Double, for length: Double) -> Double { sin(.pi * part(time, start, start + length)) }
}

extension Color {
    nonisolated init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// When the logo has to be drawn again: only while an eye or the beak moves, and once more at rest. In between it costs nothing.
private nonisolated struct SignsOfLife: TimelineSchedule {
    static let loop = 5.2
    /// A blink and two notes, thirty pictures a second.
    private static let moments = [1.2...1.4, 2.9...3.54].flatMap { Array(stride(from: $0.lowerBound, through: $0.upperBound, by: 1 / 30)) }

    func entries(from start: Date, mode: TimelineScheduleMode) -> UnfoldSequence<Date, Int> {
        let now = start.timeIntervalSinceReferenceDate
        let origin = (now / Self.loop).rounded(.down) * Self.loop
        // The present comes first, so that there is always something to show.
        return sequence(state: -1) { index in
            guard index >= 0 else {
                index = Self.moments.firstIndex { origin + $0 > now } ?? Self.moments.count
                return start
            }
            let (round, moment) = index.quotientAndRemainder(dividingBy: Self.moments.count)
            index += 1
            return Date(timeIntervalSinceReferenceDate: origin + Double(round) * Self.loop + Self.moments[moment])
        }
    }
}

/// The logo. It blinks now and then when `isAlive`.
struct MerulaMark: View {
    var isAlive = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isAlive, !reduceMotion {
                TimelineView(SignsOfLife()) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: SignsOfLife.loop)
                    drawing(beak: 0.20 * (Curve.pulse(time, at: 2.9, for: 0.24) + Curve.pulse(time, at: 3.2, for: 0.3)),
                            lid: 1 - Curve.pulse(time, at: 1.2, for: 0.16), song: time)
                }
            } else {
                drawing(beak: 0, lid: 1, song: 0)
            }
        }
        .aspectRatio(Bird.width / 2, contentMode: .fit)
        .accessibilityHidden(true)
        // The bird looks to the right in every language, like any play button.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func drawing(beak: Double, lid: Double, song: Double) -> some View {
        Canvas { context, size in
            let radius = min(size.height / 2, size.width / Bird.width)
            context.translateBy(x: size.width / 2 - Bird.middle.x * radius, y: size.height / 2)
            context.scaleBy(x: radius, y: radius)
            Bird.draw(in: context, .of(scheme), beak: beak, lid: lid)
        }
    }
}

/// The name in the logo's own letters.
struct WordmarkView: View {
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let word = Wordmark.localized(locale)
        Canvas { context, size in
            let scale = min(size.width / word.width, size.height / 1000)
            context.translateBy(x: (size.width - word.width * scale) / 2, y: size.height * 0.74)
            context.scaleBy(x: scale, y: scale)
            for letter in word.letters { context.fill(letter, with: .color(Bird.Palette.of(scheme).word)) }
        }
        .aspectRatio(word.width / 1000, contentMode: .fit)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel("Merula")
        .accessibilityAddTraits(.isHeader)
    }
}
