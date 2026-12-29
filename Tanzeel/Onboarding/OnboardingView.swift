import SwiftUI

/// Five-page welcome tour. Each page has a live, looping scene that shows the feature
/// instead of describing it: the download orb, the Live Activity, and the magnetic catch.
struct OnboardingView: View {
    static let completedKey = "onboarding.completed"

    let lang: String
    var onFinish: () -> Void

    @AppStorage(L10n.storageKey, store: L10n.defaults) private var languageChoice = AppLanguage.system.rawValue
    @State private var page: Int? = 0
    @State private var appeared = false

    init(lang: String, onFinish: @escaping () -> Void) {
        self.lang = lang
        self.onFinish = onFinish
    }

    private var current: Int { page ?? 0 }
    private var isLast: Bool { current == OnboardingPageModel.all.count - 1 }
    private var accent: Color { OnboardingPageModel.all[current].accent }

    private func t(_ arabic: String, _ english: String) -> String {
        L10n.text(arabic, english, lang: lang)
    }

    var body: some View {
        ZStack {
            OnboardingBackdrop(page: current)

            VStack(spacing: 0) {
                topBar

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(OnboardingPageModel.all) { model in
                            OnboardingPageView(model: model,
                                               lang: lang,
                                               isActive: appeared && current == model.id)
                                .containerRelativeFrame(.horizontal)
                                .id(model.id)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .opacity(1 - abs(phase.value) * 0.55)
                                        .scaleEffect(1 - abs(phase.value) * 0.1)
                                        .blur(radius: abs(phase.value) * 8)
                                        .rotation3DEffect(.degrees(phase.value * -16),
                                                          axis: (x: 0, y: 1, z: 0),
                                                          perspective: 0.55)
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $page)

                bottomBar
            }
        }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: current)
        .onAppear {
            #if DEBUG
            if DemoDirector.isActive, DemoDirector.onboardingStartPage > 0 {
                page = min(DemoDirector.onboardingStartPage, OnboardingPageModel.all.count - 1)
            }
            #endif
            withAnimation(.smooth(duration: 0.8)) { appeared = true }
        }
        #if DEBUG
        .task {
            guard DemoDirector.autoplayOnboarding else { return }
            for _ in OnboardingPageModel.all {
                try? await Task.sleep(for: .seconds(3.2))
                advance()
            }
        }
        #endif
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            LanguagePill(lang: lang) { code in
                withAnimation(.smooth(duration: 0.4)) { languageChoice = code }
            }
            Spacer()
            if !isLast {
                Button(t("تخطي", "Skip")) { onFinish() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glass)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .animation(.spring(duration: 0.4), value: isLast)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 20) {
            PageDots(count: OnboardingPageModel.all.count, current: current, tint: accent)

            Button {
                advance()
            } label: {
                HStack(spacing: 10) {
                    Text(isLast ? t("ابدأ الآن", "Get started") : t("التالي", "Continue"))
                        .contentTransition(.opacity)
                    Image(systemName: isLast ? "arrow.down.circle.fill" : "arrow.forward")
                        .contentTransition(.symbolEffect(.replace))
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .overlay {
                    if isLast { ShimmerSweep().clipShape(Capsule()).allowsHitTesting(false) }
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(accent)
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .animation(.smooth(duration: 0.5), value: current)
        }
        .padding(.bottom, 14)
    }

    private func advance() {
        if isLast {
            onFinish()
        } else {
            withAnimation(.smooth(duration: 0.55)) { page = current + 1 }
        }
    }
}

// MARK: - Page content model

struct OnboardingPageModel: Identifiable {
    struct Chip: Hashable {
        let symbol: String
        let arabic: String
        let english: String
    }

    let id: Int
    let accent: Color
    let eyebrowAr: String
    let eyebrowEn: String
    let titleAr: String
    let titleEn: String
    let subtitleAr: String
    let subtitleEn: String
    let chips: [Chip]

    static let all: [OnboardingPageModel] = [
        OnboardingPageModel(
            id: 0,
            accent: Color(red: 0.16, green: 0.84, blue: 0.80),
            eyebrowAr: "Tanzeel", eyebrowEn: "TANZEEL",
            titleAr: "ملفاتك.\nقريبة منك.",
            titleEn: "Your files.\nKept close.",
            subtitleAr: "الصق رابطاً لملف تملك حق حفظه. يُحفظ في مجلد Tanzeel داخل تطبيق الملفات.",
            subtitleEn: "Paste a link to a file you have the right to keep. It lands in the Tanzeel folder in the Files app.",
            chips: [
                Chip(symbol: "folder.fill", arabic: "مجلد في الملفات", english: "Saved to Files"),
                Chip(symbol: "arrow.clockwise", arabic: "يكمل من آخر بايت", english: "Resumes from the last byte"),
                Chip(symbol: "bolt.fill", arabic: "تسريع حتى ×16", english: "Up to 16× connections")
            ]
        ),
        OnboardingPageModel(
            id: 1,
            accent: Color(red: 0.55, green: 0.47, blue: 1.0),
            eyebrowAr: "خلفية بلا حدود", eyebrowEn: "UNSTOPPABLE",
            titleAr: "النقل يكمل\nحتى لو طلعت.",
            titleEn: "Transfers keep going.\nEven when you leave.",
            subtitleAr: "نقل الملف بيضل شغّال في الخلفية لحد آخر بايت، وبتتابع النسبة والسرعة والوقت المتبقي من شاشة القفل والـ Dynamic Island.",
            subtitleEn: "Transfers run in the background until the very last byte — watch progress, speed and time left on the Lock Screen and Dynamic Island.",
            chips: [
                Chip(symbol: "infinity", arabic: "بدون حد زمني", english: "No time limit"),
                Chip(symbol: "platter.filled.top.iphone", arabic: "Live Activity", english: "Live Activity"),
                Chip(symbol: "bell.badge.fill", arabic: "إشعار عند الانتهاء", english: "Done alerts")
            ]
        ),
        OnboardingPageModel(
            id: 2,
            accent: Color(red: 0.25, green: 0.86, blue: 0.55),
            eyebrowAr: "الالتقاط السحري", eyebrowEn: "MAGNETIC CATCH",
            titleAr: "تصفّح، ثم احفظ\nرابط الملف.",
            titleEn: "Browse, then save\na file link.",
            subtitleAr: "تصفّح من المتصفح المدمج واضغط رابط ملف — مثل مستند أو أرشيف. Tanzeel يلتقطه ويحفظه في تطبيق الملفات.",
            subtitleEn: "Browse in the built-in browser and tap a file link — a document or archive, for example. Tanzeel can catch it and save it to Files.",
            chips: [
                Chip(symbol: "wand.and.sparkles", arabic: "التقاط تلقائي", english: "Auto-catch"),
                Chip(symbol: "slider.horizontal.3", arabic: "اختيار الجودة", english: "Pick the quality"),
                Chip(symbol: "safari.fill", arabic: "إضافة Safari", english: "Safari extension")
            ]
        )
,
        OnboardingPageModel(
            id: 3,
            accent: Color(red: 0.98, green: 0.70, blue: 0.20),
            eyebrowAr: "TANZEEL PRO", eyebrowEn: "TANZEEL PRO",
            titleAr: "16 طريق\nلنفس الملف.",
            titleEn: "Sixteen lanes.\nOne file.",
            subtitleAr: "Pro بيفتح حتى 16 اتصال للملف بدل 4، وبيخليك تجدول النقل يشتغل بالليل أو على الـ Wi-Fi بس — حتى والتطبيق مسكّر.",
            subtitleEn: "Pro opens up to 16 connections per file instead of 4, and lets you schedule transfers for tonight or Wi-Fi only — even with the app closed.",
            chips: [
                Chip(symbol: "bolt.horizontal.fill", arabic: "حتى ×16", english: "Up to ×16"),
                Chip(symbol: "clock.badge.checkmark.fill", arabic: "جدولة", english: "Scheduling"),
                Chip(symbol: "square.stack.3d.up.fill", arabic: "ملفات بلا حد", english: "Unlimited files")
            ]
        ),
        OnboardingPageModel(
            id: 4,
            accent: Color(red: 0.93, green: 0.36, blue: 0.66),
            eyebrowAr: "رتّب واحمِ", eyebrowEn: "SORTED & SEALED",
            titleAr: "ملفاتك بترتّب حالها.\nوالخاص بيضل خاص.",
            titleEn: "Files sort themselves.\nPrivate stays private.",
            subtitleAr: "كل ملف بيروح لمجلده لحاله، وأرشيفات ZIP بتنفتح بلمسة، والملفات الحساسة بتنقفل بمجلد ما بيفتح إلا بـ Face ID.",
            subtitleEn: "Every file finds its folder, ZIP archives open with a tap, and sensitive files lock away in a folder only Face ID opens.",
            chips: [
                Chip(symbol: "folder.fill.badge.gearshape", arabic: "ترتيب تلقائي", english: "Auto-sort"),
                Chip(symbol: "doc.zipper", arabic: "فك ZIP", english: "Unzip"),
                Chip(symbol: "faceid", arabic: "مجلد Face ID", english: "Face ID folder")
            ]
        )
    ]
}

// MARK: - Page view

private struct OnboardingPageView: View {
    let model: OnboardingPageModel
    let lang: String
    let isActive: Bool

    private var isArabic: Bool { lang == "ar" }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            hero
                .frame(height: 330)
                .scaleEffect((isActive ? 1 : 0.86) * (Device.isPad ? 1.15 : 1))
                .padding(.vertical, Device.isPad ? 26 : 0)
                .opacity(isActive ? 1 : 0)
                .animation(.spring(response: 0.9, dampingFraction: 0.78), value: isActive)

            Spacer(minLength: 10)

            VStack(spacing: 14) {
                Text(L10n.text(model.eyebrowAr, model.eyebrowEn, lang: lang))
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .tracking(isArabic ? 0 : 2.5)
                    .foregroundStyle(model.accent)
                    .reveal(isActive, delay: 0.08)

                Text(L10n.text(model.titleAr, model.titleEn, lang: lang))
                    .font(.system(size: 33, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(
                        LinearGradient(colors: [.white, model.accent.opacity(0.85)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .reveal(isActive, delay: 0.16)

                Text(L10n.text(model.subtitleAr, model.subtitleEn, lang: lang))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .reveal(isActive, delay: 0.24)

                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(Array(model.chips.enumerated()), id: \.element) { index, chip in
                        Label(L10n.text(chip.arabic, chip.english, lang: lang), systemImage: chip.symbol)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .glassEffect(.regular.tint(model.accent.opacity(0.22)), in: .capsule)
                            .reveal(isActive, delay: 0.34 + Double(index) * 0.08)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 26)

            Spacer(minLength: 6)
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var hero: some View {
        switch model.id {
        case 0: OrbHero(accent: model.accent, active: isActive)
        case 1: LiveActivityHero(accent: model.accent, lang: lang, active: isActive)
        case 2: MagneticCatchHero(accent: model.accent, lang: lang, active: isActive)
        case 3: SpeedDuelHero(accent: model.accent, lang: lang, active: isActive)
        default: VaultHero(accent: model.accent, lang: lang, active: isActive)
        }
    }
}

// MARK: - Reveal (blur → sharp, staggered)

private struct RevealModifier: ViewModifier {
    let active: Bool
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(active ? 1 : 0)
            .blur(radius: active ? 0 : 10)
            .offset(y: active ? 0 : 22)
            .animation(.spring(response: 0.75, dampingFraction: 0.82).delay(active ? delay : 0), value: active)
    }
}

extension View {
    fileprivate func reveal(_ active: Bool, delay: Double) -> some View {
        modifier(RevealModifier(active: active, delay: delay))
    }
}

// MARK: - Chrome pieces

private struct LanguagePill: View {
    let lang: String
    var onSelect: (String) -> Void
    @Namespace private var namespace

    init(lang: String, onSelect: @escaping (String) -> Void) {
        self.lang = lang
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 0) {
            segment("ع", code: "ar")
            segment("EN", code: "en")
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func segment(_ title: String, code: String) -> some View {
        Button {
            onSelect(code)
        } label: {
            Text(title)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .frame(width: 44, height: 30)
                .foregroundStyle(lang == code ? Color.black : Color.white.opacity(0.8))
                .background {
                    if lang == code {
                        Capsule()
                            .fill(Color.white)
                            .matchedGeometryEffect(id: "language", in: namespace)
                    }
                }
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: lang)
    }
}

private struct PageDots: View {
    let count: Int
    let current: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? tint : Color.white.opacity(0.28))
                    .frame(width: index == current ? 30 : 8, height: 8)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.7), value: current)
    }
}

/// A soft light sweep across the final call-to-action.
struct ShimmerSweep: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let phase = CGFloat((t * 0.45).truncatingRemainder(dividingBy: 1))
            GeometryReader { geo in
                LinearGradient(colors: [.clear, .white.opacity(0.45), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.35)
                    .offset(x: -geo.size.width * 0.4 + phase * geo.size.width * 1.8)
                    .blendMode(.plusLighter)
            }
        }
    }
}

// MARK: - Animated backdrop

struct OnboardingBackdrop: View {
    let page: Int

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    private static let palettes: [[Color]] = [
        [hex(0x03101C), hex(0x06303A), hex(0x081A33),
         hex(0x0A4D5A), hex(0x12A8A4), hex(0x103A6B),
         hex(0x040A16), hex(0x0B2E48), hex(0x030D16)],
        [hex(0x0B0820), hex(0x2A1A5E), hex(0x0D1238),
         hex(0x3B2A8C), hex(0x6C5CE7), hex(0x152C6E),
         hex(0x07051A), hex(0x221654), hex(0x060418)],
        [hex(0x031712), hex(0x0A3B2C), hex(0x062030),
         hex(0x0E5A43), hex(0x22C17E), hex(0x0D4A5C),
         hex(0x03100D), hex(0x0A3226), hex(0x020C0A)],
        // Pro speed — amber
        [hex(0x140B02), hex(0x3D2405), hex(0x1C1206),
         hex(0x6B3D06), hex(0xF5A524), hex(0x4A2A08),
         hex(0x0E0702), hex(0x2E1A04), hex(0x0A0502)],
        // Vault — magenta
        [hex(0x14051A), hex(0x3A0E40), hex(0x1A0828),
         hex(0x5E1466), hex(0xE0459B), hex(0x3A1260),
         hex(0x0D0412), hex(0x2A0A30), hex(0x08020C)]
    ]

    private func points(at time: Double) -> [SIMD2<Float>] {
        let t = Float(time)
        let topX: Float = 0.5 + 0.10 * sin(t * 0.55)
        let midLeftY: Float = 0.5 + 0.10 * cos(t * 0.47)
        let centerX: Float = 0.5 + 0.14 * sin(t * 0.63)
        let centerY: Float = 0.5 + 0.12 * cos(t * 0.81)
        let midRightY: Float = 0.5 + 0.10 * sin(t * 0.39)
        let bottomX: Float = 0.5 + 0.10 * cos(t * 0.52)
        return [
            SIMD2<Float>(0, 0), SIMD2<Float>(topX, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, midLeftY), SIMD2<Float>(centerX, centerY), SIMD2<Float>(1, midRightY),
            SIMD2<Float>(0, 1), SIMD2<Float>(bottomX, 1), SIMD2<Float>(1, 1)
        ]
    }

    var body: some View {
        ZStack {
            TimelineView(.animation) { context in
                MeshGradient(width: 3, height: 3,
                             points: points(at: context.date.timeIntervalSinceReferenceDate),
                             colors: Self.palettes[min(page, Self.palettes.count - 1)])
            }
            .animation(.easeInOut(duration: 0.9), value: page)

            StarfieldLayer()

            LinearGradient(colors: [.clear, .black.opacity(0.55)],
                           startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

/// Tiny drifting, twinkling particles for depth.
private struct StarfieldLayer: View {
    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for index in 0..<70 {
                    let seed = Double(index)
                    let x = (seed * 0.6180339887).truncatingRemainder(dividingBy: 1)
                    let speed = 0.008 + (seed * 0.137).truncatingRemainder(dividingBy: 1) * 0.02
                    let y = 1 - ((seed * 0.4142 + time * speed).truncatingRemainder(dividingBy: 1))
                    let twinkle = 0.25 + 0.75 * abs(sin(time * (0.6 + x) + seed))
                    let radius = 0.6 + (seed * 0.31).truncatingRemainder(dividingBy: 1) * 1.6
                    let rect = CGRect(x: x * size.width - radius,
                                      y: y * size.height - radius,
                                      width: radius * 2, height: radius * 2)
                    canvas.opacity = twinkle * 0.7
                    canvas.fill(Path(ellipseIn: rect), with: .color(.white))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Flow layout for chips

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let proposed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if proposed > maxWidth && !current.indices.isEmpty {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = proposed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
