import SwiftUI
import UIKit

/// Black and white. Light mode is black ink on a white page; dark mode is the inverse.
enum Theme {
    static let page = Color(uiColor: .systemBackground)
    /// A plain gray. The system one has a blue tint.
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.12, alpha: 1) : UIColor(white: 0.95, alpha: 1) })
    static let line = Color(uiColor: .separator)
    static let ink = Color.primary
    static let muted = Color.secondary
    /// Text on top of ink.
    static let inverse = Color(uiColor: .systemBackground)

    /// iPhone SE and mini sizes: everything gets a bit smaller so each screen fits without scrolling.
    @MainActor static let isSmall = ((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 800) < 700
    @MainActor static func size(_ normal: CGFloat) -> CGFloat { isSmall ? (normal * 0.76).rounded() : normal }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// The main button of a screen. There is never more than one filled button on a screen.
struct BigButton: View {
    let title: LocalizedStringKey
    var symbol: String?
    var filled = true
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                if let symbol { Image(systemName: symbol).font(.system(size: 22, weight: .bold)) }
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(filled ? Theme.inverse : Theme.ink)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: Theme.isSmall ? 56 : 68)
            .background {
                let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
                if filled { shape.fill(Theme.ink) } else { shape.strokeBorder(Theme.ink, lineWidth: 2.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// A giant picture button that fills the space it is given.
struct BigTile: View {
    let title: LocalizedStringKey
    let symbol: String
    var filled = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 76, weight: .bold))
                    .minimumScaleFactor(0.4)
                    .frame(maxHeight: 100)
                Text(title)
                    .font(.system(size: 36, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .foregroundStyle(filled ? Theme.inverse : Theme.ink)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: 36, style: .continuous)
                if filled { shape.fill(Theme.ink) } else { shape.strokeBorder(Theme.ink, lineWidth: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Back button and title at the top of every screen except home.
struct ScreenHeader: View {
    let title: Text
    var backSymbol = "chevron.backward"
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.isSmall ? 8 : 16) {
            RoundButton(symbol: backSymbol, label: "Back", action: back)
            title
                .font(.system(size: Theme.size(34), weight: .heavy))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RoundButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 50, height: 50)
                .background(Theme.card, in: Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text(label))
    }
}

/// A phone, drawn as its owner's first letter.
struct Avatar: View {
    let name: String
    var size: CGFloat = 96

    var body: some View {
        Circle()
            .fill(Theme.ink)
            .frame(width: size, height: size)
            .overlay {
                Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                    .font(.system(size: size * 0.46, weight: .heavy, design: .rounded))
                    .foregroundStyle(Theme.inverse)
            }
    }
}

/// Rings that spread out: "looking" or "waiting".
struct Pulse<Center: View>: View {
    var size: CGFloat = 260
    @ViewBuilder var center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate / 2.8
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    let phase = (time + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .strokeBorder(Theme.ink.opacity(0.35 * (1 - phase)), lineWidth: 2.5)
                        .frame(width: size * (0.38 + 0.62 * phase))
                }
                center
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .combine)
    }
}

struct BarqProgressRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 20

    var body: some View {
        ZStack {
            Circle().stroke(Theme.card, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.004, fraction))
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: fraction)
        }
        .padding(lineWidth / 2)
        // Always fills clockwise from the top, in Arabic too.
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct Pill: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.system(size: 17, weight: .semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.card, in: Capsule())
    }
}

/// One line of help, big enough to read, with a picture.
struct Hint: View {
    let symbol: String
    let text: Text

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.inverse)
                .frame(width: 48, height: 48)
                .background(Theme.ink, in: Circle())
            text
                .font(.system(size: 17, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct LocalNetworkWarning: View {
    var body: some View {
        VStack(spacing: 14) {
            Hint(symbol: "exclamationmark", text: Text("Barq can’t see other phones. Open Settings and turn on Local Network."))
            BigButton(title: "Open Settings", symbol: "gear") { openAppSettings() }
        }
    }
}

@MainActor func openAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

@MainActor func openReceivedFolder() {
    BarqHost.shared.showReceivedFiles()
}

@MainActor func openPhotos() {
    if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
}

@MainActor
enum Haptics {
    // Making one of these can take long enough to skip a few pictures, so they are made once and kept.
    private static let button = UIImpactFeedbackGenerator(style: .medium)
    private static let bolt = UIImpactFeedbackGenerator(style: .rigid)
    private static let result = UINotificationFeedbackGenerator()

    static func tap() { button.impactOccurred() }
    static func strike() { bolt.impactOccurred() }
    static func success() { result.notificationOccurred(.success) }
    /// Wakes the part of the phone that taps, a moment before it is needed.
    static func getReady() {
        bolt.prepare()
        result.prepare()
    }
}
