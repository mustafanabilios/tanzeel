import SwiftUI

/// Barq's look inside Tanzeel: deep teal, white type, a white disc with the bolt.
enum BarqStyle {
    static let top = Color(red: 0.04, green: 0.48, blue: 0.47)
    static let bottom = Color(red: 0.04, green: 0.24, blue: 0.36)
    static let ink = Color(red: 0.03, green: 0.20, blue: 0.28)
    static let gradient = LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)

    static var title: String { tr("انقل الملفات بواسطة برق", "Move files with Barq") }
    static var subtitle: String {
        tr("أسرع نقل مباشر بين آيفون وآيفون أو آيفون وأندرويد، بدون إنترنت",
           "The fastest direct way between iPhones, or iPhone and Android. No internet needed")
    }
}

/// The bolt on its disc.
struct BarqMark: View {
    var size: CGFloat = 52

    var body: some View {
        Image(systemName: "bolt.fill")
            .font(.system(size: size * 0.46, weight: .black))
            .foregroundStyle(BarqStyle.ink)
            .frame(width: size, height: size)
            .background(.white, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Small "New" label, next to `ProBadge`.
struct NewBadge: View {
    var onColor = false

    var body: some View {
        Text(tr("جديد", "NEW"))
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(onColor ? Color.white : BarqStyle.top))
            .foregroundStyle(onColor ? BarqStyle.ink : .white)
    }
}

/// The card at the top of My Files.
struct BarqHeroCard: View {
    private var pro: ProStore { ProStore.shared }

    var body: some View {
        Button { BarqHost.shared.open() } label: {
            HStack(spacing: 14) {
                BarqMark(size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    if BarqHost.isNew || !pro.isPro {
                        HStack(spacing: 6) {
                            if BarqHost.isNew { NewBadge(onColor: true) }
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    Text(BarqStyle.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(BarqStyle.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(14)
            .background(BarqStyle.gradient, in: .rect(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1)
            }
            .contentShape(.rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The row in Settings, right under Tanzeel Pro.
struct BarqSettingsRow: View {
    let action: () -> Void
    private var pro: ProStore { ProStore.shared }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 17, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(BarqStyle.gradient, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if BarqHost.isNew || !pro.isPro {
                        HStack(spacing: 6) {
                            if BarqHost.isNew { NewBadge() }
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    Text(BarqStyle.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(tr("أسرع طريقة بين الآيفون والأندرويد", "The fastest way between iPhone and Android"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(BarqStyle.top.opacity(0.14))
    }
}

/// Barq at the top of the one-time sheet people see after updating.
/// Shown once (`tanzeel.barqSpotlightSeen`), only to people who already used Tanzeel.
struct BarqSpotlightBanner: View {
    static let seenKey = "tanzeel.barqSpotlightSeen"

    static var isDue: Bool {
        #if DEBUG
        if DemoDirector.isActive { return true }
        #endif
        return !UserDefaults.standard.bool(forKey: seenKey)
    }

    static func markSeen() { UserDefaults.standard.set(true, forKey: seenKey) }

    var body: some View {
        VStack(spacing: 14) {
            BarqPhones(right: "iphone.gen3")
                .padding(.top, 6)
            VStack(spacing: 6) {
                Text(tr("ميزة جديدة: انقل ملفاتك بسرعة البرق", "New: move your files at lightning speed"))
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Text(BarqStyle.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.86))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(BarqStyle.gradient, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }
}

/// Two phones with the bolt between them. Drawn once; the bolt bounces only when `beat` changes.
struct BarqPhones: View {
    var right = "iphone.gen3"
    var size: CGFloat = 74
    var beat = 0

    var body: some View {
        HStack(spacing: size * 0.16) {
            phone(Device.isPad ? "ipad.gen2" : "iphone.gen3")
            dots
            Image(systemName: "bolt.fill")
                .font(.system(size: size * 0.30, weight: .black))
                .foregroundStyle(BarqStyle.ink)
                .symbolEffect(.bounce, value: beat)
                .frame(width: size * 0.62, height: size * 0.62)
                .background(.white, in: Circle())
            dots
            phone(right)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private func phone(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .light))
            .foregroundStyle(.white)
    }

    private var dots: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(.white.opacity(0.55)).frame(width: 4, height: 4)
            }
        }
    }
}
