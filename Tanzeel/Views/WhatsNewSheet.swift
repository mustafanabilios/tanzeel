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
            Item(symbol: "play.rectangle.fill", tint: .orange,
                 title: tr("Merula: مشغّل لكل ملفاتك", "Merula: a player for all your files"),
                 text: tr("MKV وباقي الصيغ مع الترجمة، وبتكمل من وين وقفت. ضمن Pro، والكل بيقدر يجربها 3 دقايق مع أي ملف.",
                          "MKV and more, with subtitles, and you go on where you stopped. Part of Pro; everyone can try it for 3 minutes with any file.")),
            Item(symbol: "gauge.with.dots.needle.33percent", tint: .green,
                 title: tr("حد السرعة", "Speed limit"),
                 text: tr("اضغط على السرعة واختار كم بياخد Tanzeel من النت، والباقي بيضل إلك.",
                          "Tap the speed and choose how much of your internet Tanzeel may use. The rest stays yours.")),
            Item(symbol: "doc.on.clipboard", tint: .indigo,
                 title: tr("لصق بلمسة، وتراجع عن الحذف", "One-tap paste, and undo"),
                 text: tr("انسخ رابط، افتح Tanzeel واضغط لصق: ببلّش. حذفت إشي بالغلط؟ «تراجع» بيرجّعه.",
                          "Copy a link, open Tanzeel and tap Paste: it starts. Deleted something by mistake? Undo brings it back.")),
            Item(symbol: "safari", tint: .blue,
                 title: tr("متصفح أسهل", "An easier browser"),
                 text: tr("اقتراحات وانت بتكتب، ومواقعك على الصفحة الرئيسية، وبحث داخل الصفحة. والنوافذ المزعجة صارت تستأذنك.",
                          "Suggestions while you type, your own sites on the start page, and finding words on a page. Windows that pop up now ask first.")),
            Item(symbol: "ipad.landscape", tint: .teal,
                 title: tr("Tanzeel صار للآيباد", "Tanzeel is on the iPad"),
                 text: tr("المتصفح والنقل وملفاتك جنب بعض بنفس الشاشة، وتفاصيل كل ملف قدامك.",
                          "The browser, your transfers and your files side by side, with every detail in view.")),
            Item(symbol: "doc.zipper", tint: .orange,
                 title: tr("شوف جوّا الملف المضغوط ZIP وRAR", "Look inside a ZIP or RAR"),
                 text: tr("افتحه، وفك بس الملف اللي بدك إياه. الباقي بيضل مضغوط وبتوفر مساحة.",
                          "Open it and unzip just the file you need. The rest stays packed and saves space.")),
            Item(symbol: "speedometer", tint: .mint,
                 title: tr("سرعة أثبت مع الروابط الصعبة", "Steadier on difficult links"),
                 text: tr("الاتصال البطيء بيتبدّل لحاله، والوقت المتبقي ما عاد ينط.",
                          "Slow connections are replaced by themselves, and the time left no longer jumps around.")),
            Item(symbol: "checkmark.circle.fill", tint: .blue,
                 title: tr("حدد أكثر من ملف", "Select several files"),
                 text: tr("في «ملفاتي»: انقلهم لمجلد، شاركهم، أو أرسلهم بواسطة برق مرة وحدة.",
                          "In My Files: move them to a folder, share them, or send them all with Barq at once.")),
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
        if UserDefaults.standard.string(forKey: "ReliabilityURL") != nil || BarqProbe.isActive || PadProbe.isRunning || MerulaProbe.isRunning || BrowserProbe.isRunning { return false }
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
                  !BarqHost.shared.isOpen, !MerulaHost.shared.isOpen else { return }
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
