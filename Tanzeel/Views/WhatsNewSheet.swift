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

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    static var items: [Item] {
        [
            Item(symbol: "play.circle.fill", tint: .teal,
                 title: tr("احضر والملف لسا بيوصل", "Watch while it arrives"),
                 text: tr("اضغط زر التشغيل على أي فيديو قيد النقل، والباقي بيوصل وانت بتحضر.",
                          "Tap play on a video that's still transferring; the rest arrives while you watch.")),
            Item(symbol: "flame.fill", tint: .orange,
                 title: tr("نمط Turbo", "Turbo"),
                 text: tr("اتصالات إضافية بتاخد أكبر حصة ممكنة من خطك طول ما التطبيق مفتوح. من الإعدادات، ضمن Pro.",
                          "Extra connections take the biggest share of your line while the app is open. In Settings, with Pro.")),
            Item(symbol: "arrow.triangle.2.circlepath", tint: .green,
                 title: tr("نقل ما بيوقف", "Transfers that keep going"),
                 text: tr("إذا علّق الاتصال أو انقطع النت، بيكمّل لحاله من نفس المكان.",
                          "When a connection hangs or the internet drops, it carries on from the same place.")),
            Item(symbol: "folder.fill", tint: .blue,
                 title: tr("ملفاتي وفك ZIP", "My Files and ZIP"),
                 text: tr("تصفّح ملفاتك، وافتح أي ملف ZIP من واتساب أو البريد بـ Tanzeel.",
                          "Browse your files, and open any ZIP from WhatsApp or Mail with Tanzeel.")),
            Item(symbol: "sparkles", tint: .purple,
                 title: tr("لمسات أخيرة", "Polish"),
                 text: tr("لمسات أخيرة لتجربة مثالية.", "Polishing up the app to the perfect experience."))
        ]
    }

    /// People who just installed the app get the welcome tour instead.
    func markSeen() { UserDefaults.standard.set(Self.version, forKey: Self.key) }

    var isDue: Bool {
        #if DEBUG
        if DemoDirector.isActive { return DemoDirector.scene == "whatsnew" }
        if UserDefaults.standard.string(forKey: "ReliabilityURL") != nil { return false }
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
                  DownloadManager.shared.pendingStream == nil, PlaybackCenter.shared.playing == nil else { return }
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
            Button { dismiss() } label: {
                Text(tr("يلا نبلّش", "Continue"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(.teal)
            .padding(.horizontal, 26)
            .padding(.bottom, 14)
        }
    }
}
