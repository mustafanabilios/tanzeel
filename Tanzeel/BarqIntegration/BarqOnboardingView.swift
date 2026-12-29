import SwiftUI

/// What Barq is, in three quick pages, the first time someone opens it. The `?` in Barq's header shows
/// them again. There is no other explainer.
/// Still pictures only: nothing here keeps drawing.
struct BarqOnboardingView: View {
    var isReplay = false
    /// The last button, and Skip.
    let onFinish: () -> Void
    /// "Not now", on the last page.
    let onLater: () -> Void

    @State private var page: Int
    private var pro: ProStore { ProStore.shared }

    init(isReplay: Bool = false, onFinish: @escaping () -> Void, onLater: @escaping () -> Void) {
        self.isReplay = isReplay
        self.onFinish = onFinish
        self.onLater = onLater
        #if DEBUG
        _page = State(initialValue: DemoDirector.isActive ? min(2, DemoDirector.onboardingStartPage) : 0)
        #else
        _page = State(initialValue: 0)
        #endif
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [BarqStyle.top, BarqStyle.bottom, Color(red: 0.02, green: 0.09, blue: 0.14)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    BarqMark(size: 32)
                    Text(tr("برق داخل Tanzeel", "Barq inside Tanzeel"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button(isReplay ? tr("إغلاق", "Close") : tr("تخطي", "Skip"), action: onFinish)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.top, isReplay ? 18 : 8)

                TabView(selection: $page) {
                    why.tag(0)
                    iPhones.tag(1)
                    android.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(.white.opacity(index == page ? 1 : 0.32))
                            .frame(width: index == page ? 28 : 8, height: 8)
                    }
                }
                .animation(.smooth(duration: 0.3), value: page)
                .accessibilityHidden(true)
                .padding(.bottom, 20)

                Button {
                    if page < 2 { withAnimation(.smooth(duration: 0.4)) { page += 1 } } else { onFinish() }
                } label: {
                    HStack(spacing: 8) {
                        if page == 2, !isReplay { Image(systemName: pro.isPro ? "bolt.fill" : "lock.open.fill") }
                        Text(buttonTitle)
                    }
                    .font(.headline)
                    .foregroundStyle(BarqStyle.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 17)
                    .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)

                Button(tr("ليس الآن", "Not now"), action: onLater)
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(10)
                    // Keeps its place on the other pages, so the main button never moves.
                    .opacity(page == 2 && !isReplay ? 1 : 0)
                    .disabled(page != 2 || isReplay)
                    .accessibilityHidden(page != 2 || isReplay)
                    .padding(.bottom, 4)
            }
            .frame(maxWidth: 640)
        }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: page)
    }

    private var buttonTitle: String {
        if page < 2 { return tr("التالي", "Continue") }
        if isReplay { return tr("تم", "Done") }
        return pro.isPro ? tr("ابدأ", "Start") : tr("افتح مع Tanzeel Pro", "Unlock with Tanzeel Pro")
    }

    // MARK: Pages

    private var why: some View {
        slide(title: tr("ليش برق هو الأسرع؟", "Why Barq is the fastest"),
              text: tr("أسرع طريقة لنقل الملفات بين آيفون وآيفون، أو بين آيفون وأندرويد.",
                       "The fastest way to move files between iPhone and iPhone, or iPhone and Android.")) {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.10), lineWidth: 1.5).frame(width: 230, height: 230)
                Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1.5).frame(width: 178, height: 178)
                Image(systemName: "bolt.fill")
                    .font(.system(size: 58, weight: .black))
                    .foregroundStyle(BarqStyle.ink)
                    .symbolEffect(.bounce, value: page)
                    .frame(width: 126, height: 126)
                    .background(.white, in: Circle())
            }
        } rows: {
            row("wifi", tr("اتصال مباشر بين الجهازين، بدون إنترنت", "Direct connection between the two phones, no internet needed"))
            row("icloud.slash.fill", tr("بدون انتظار السحابة، وبدون ما يصرف من بيانات الجوال", "No waiting for the cloud, no mobile data used"))
            row("photo.badge.checkmark.fill", tr("الجودة الأصلية كاملة، حتى للفيديوهات والمجلدات الكبيرة",
                                                "Full original quality, even for large videos and folders"))
        }
    }

    private var iPhones: some View {
        slide(title: tr("آيفون ↔ آيفون بلمستين", "iPhone ↔ iPhone in two taps"),
              text: tr("يعمل مع تطبيق برق على الآيفون وعلى الأندرويد، ومع أي آيفون عليه Tanzeel.",
                       "Works with the Barq app on iPhone and on Android, and with any iPhone that has Tanzeel.")) {
            BarqPhones(size: 86, beat: page)
        } rows: {
            step(1, tr("افتحوا برق على الجهازين", "Open Barq on both phones"))
            step(2, tr("اختار ملفاتك", "Pick your files"))
            step(3, tr("اضغط اسم الجهاز الثاني، وهو بيوافق", "Tap the other phone's name, and they accept"))
        }
    }

    private var android: some View {
        slide(title: tr("آيفون ↔ أندرويد مباشرة", "iPhone ↔ Android, directly"),
              text: tr("الجهاز الثاني بيستخدم تطبيق برق للأندرويد.", "The other phone uses the Barq app for Android.")) {
            BarqPhones(right: "smartphone", size: 86, beat: page)
        } rows: {
            row("qrcode.viewfinder", tr("امسح الرمز الظاهر على شاشة الأندرويد", "Scan the code on the Android's screen"))
            row("wifi", tr("بيتصلوا عبر واي فاي مباشر وبينقلوا بأقصى سرعة", "They connect over direct Wi‑Fi and move files at full speed"))
            row("folder.fill", tr("الملفات اللي بتستلمها بتظهر في «ملفاتي»", "Files you receive appear in My Files"))
        }
    }

    private func slide(title: String, text: String, @ViewBuilder picture: () -> some View, @ViewBuilder rows: () -> some View) -> some View {
        ScrollView {
            VStack(spacing: 22) {
                picture()
                    .frame(height: 236)
                VStack(spacing: 10) {
                    Text(title)
                        .font(.system(size: 30, weight: .heavy))
                        .minimumScaleFactor(0.7)
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.82))
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 14) { rows() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(.white.opacity(0.10), in: .rect(cornerRadius: 24))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 30)
                .accessibilityHidden(true)
            Text(text).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 14) {
            Text(number.formatted())
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(BarqStyle.ink)
                .frame(width: 30, height: 30)
                .background(.white, in: Circle())
            Text(text).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
