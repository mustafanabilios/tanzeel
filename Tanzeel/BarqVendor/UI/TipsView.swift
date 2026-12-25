import SwiftUI

/// What to switch on and off for the best speed. Whatever Barq can see for itself gets a check mark.
struct TipsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var wifi = WiFiMonitor.shared
    @State private var android = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Text("For top speed").font(.system(size: Theme.size(34), weight: .heavy))
                Spacer()
                RoundButton(symbol: "xmark", label: "Close") { dismiss() }
            }
            .padding(.bottom, 14)
            HStack(spacing: 10) {
                choice("iPhone to iPhone", selected: !android) { android = false }
                choice("With an Android", selected: android) { android = true }
            }
            .padding(.bottom, 18)
            ScrollView {
                VStack(spacing: 12) {
                    if android { androidTips } else { iPhoneTips }
                }
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .background(Theme.page.ignoresSafeArea())
        .animation(.snappy(duration: 0.25), value: android)
        #if DEBUG
        .onAppear { if Demo.name == "tipsandroid" { android = true } }
        #endif
    }

    @ViewBuilder
    private var iPhoneTips: some View {
        Tip("wifi", "Turn on Wi‑Fi", "On both phones, even without internet.")
        Tip("wifi.exclamationmark", "Leave your Wi‑Fi network", "Swipe down from the top corner and tap the blue Wi‑Fi button. Wi‑Fi stays on, and all of its speed goes to your files.", done: !wifi.isOnWiFi)
        Tip("iphone.gen3.radiowaves.left.and.right", "Put the phones side by side", "Keep Barq open on both until it’s done.")
        Tip("personalhotspot", "Turn off Personal Hotspot and VPN", "They get in the way of the direct link.")
    }

    @ViewBuilder
    private var androidTips: some View {
        Tip("wifi", "Turn on Wi‑Fi", "On both phones, even without internet.")
        Tip("wifi.exclamationmark", "The Android leaves its Wi‑Fi network", "This makes the biggest difference. Its Wi‑Fi stays on.")
        Tip("personalhotspot", "Turn off the Android’s hotspot", "Barq makes its own link between the phones.")
        Tip("link", "Tap Join when the iPhone asks", "It joins the Android directly, not the internet.")
        Tip("iphone.gen3.radiowaves.left.and.right", "Put the phones side by side", "Keep Barq open on both until it’s done.")
        Tip("location", "Android 12 or older: turn on Location", "Android asks for it. Barq never looks where you are.")
    }

    private func choice(_ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(selected ? Theme.inverse : Theme.ink)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(selected ? Theme.ink : Theme.card, in: Capsule())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Tip: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    /// nil when Barq can't tell.
    var done: Bool?

    init(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, done: Bool? = nil) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.done = done
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: done == true ? "checkmark" : symbol)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Theme.inverse)
                .frame(width: 48, height: 48)
                .background(Theme.ink, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 19, weight: .bold))
                Text(detail).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
