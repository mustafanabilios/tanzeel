import SwiftUI

/// "What's new in X": shown once, the first time the app opens after an update.
/// Each update replaces `items` with what changed in it.
@MainActor
@Observable
final class WhatsNew {
    static let shared = WhatsNew()
    private static let key = "whatsNew.seenVersion"

    struct Item: Identifiable {
        let symbol: String
        let tint: Color
        let title: String
        let text: String
        var id: String { symbol }
    }

    var isShowing = false
    /// The big new feature leads the sheet, once.
    private(set) var showsBarq = false

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    static var items: [Item] {
        [
            Item(symbol: "paperplane.fill", tint: .teal,
                 title: tr("أرسل أي ملف بضغطة مطوّلة", "Send any file with a long press"),
                 text: tr("اضغط مطوّلاً على ملف أو مجلد في «ملفاتي» واختار «أرسل بواسطة برق». ضمن Pro.",
                          "Press and hold a file or folder in My Files, then choose Send with Barq. Part of Pro.")),
            Item(symbol: "folder.fill", tint: .blue,
                 title: tr("كل شي بيوصلك بمكانه", "Everything lands in My Files"),
                 text: tr("الملفات اللي بتستلمها بتلاقيها بمجلد Received داخل «ملفاتي».",
                          "What you receive is waiting in the Received folder in My Files.")),
            Item(symbol: "sparkles", tint: .purple,
                 title: tr("لمسات أخيرة", "Polish"),
                 text: tr("لمسات أخيرة لتجربة مثالية.", "Polishing up the app to the perfect experience."))
        ]
    }

    /// People who just installed the app get the welcome tour instead.
    func markSeen() {
        UserDefaults.standard.set(Self.version, forKey: Self.key)
        BarqSpotlightBanner.markSeen()
    }

    var isDue: Bool {
        #if DEBUG
        if DemoDirector.isActive { return DemoDirector.scene == "whatsnew" }
        if UserDefaults.standard.string(forKey: "ReliabilityURL") != nil || BarqProbe.isActive { return false }
        #endif
        return UserDefaults.standard.string(forKey: Self.key) != Self.version
    }

    /// Never over the welcome tour, the paywall or a sheet someone is using.
    func showIfDue() {
        guard isDue, UserDefaults.standard.bool(forKey: OnboardingView.completedKey) else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            let pro = ProStore.shared
            guard isDue, !pro.needsHardPaywall, pro.presentedReason == nil, ReviewPrompter.shared.card == nil,
                  DownloadManager.shared.pendingStream == nil, PlaybackCenter.shared.playing == nil,
                  !BarqHost.shared.isOpen else { return }
            showsBarq = BarqSpotlightBanner.isDue
            markSeen()
            isShowing = true
        }
    }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                VStack(spacing: 6) {
                    Text(tr("ما الجديد", "What's New"))
                        .font(.largeTitle.bold())
                    Text(tr("الإصدار \(WhatsNew.version)", "Version \(WhatsNew.version)"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 34)

                if WhatsNew.shared.showsBarq { BarqSpotlightBanner() }

                VStack(alignment: .leading, spacing: 20) {
                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(item.tint)
                                .frame(width: 46, height: 46)
                                .glassEffect(.regular.tint(item.tint.opacity(0.18)), in: .rect(cornerRadius: 14))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.headline)
                                Text(item.text)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                Button {
                    if WhatsNew.shared.showsBarq { BarqHost.shared.openOnceDismissed() }
                    dismiss()
                } label: {
                    Text(WhatsNew.shared.showsBarq ? tr("اكتشف برق", "Discover Barq") : tr("يلا نبلّش", "Continue"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(.teal)
                if WhatsNew.shared.showsBarq {
                    Button(tr("لاحقاً", "Later")) { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, WhatsNew.shared.showsBarq ? 4 : 14)
        }
    }
}
