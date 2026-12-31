import StoreKit
import SwiftUI

/// Tanzeel Pro paywall.
/// Group A: three plans + "Continue free". Group B: a single lifetime pass; for new installs
/// it's a hard wall (no close button).
///
/// It sells by showing, not listing: a live ×4 vs ×16 race, a moving reel of Pro abilities,
/// and plan cards that react to the touch.
struct PaywallView: View {
    var reason: PaywallReason
    var isHard: Bool = false
    var onClose: () -> Void

    private var store: ProStore { ProStore.shared }
    @State private var selected: String = ProProduct.annual
    @State private var busy = false
    @State private var redeemingCode = false
    @State private var appeared = false

    private var variant: PaywallVariant { store.variant }

    private static var isCapture: Bool {
        #if DEBUG
        return DemoDirector.isActive
        #else
        return false
        #endif
    }
    private var lang: String { L10n.current }
    private let gold = Color(red: 0.98, green: 0.70, blue: 0.20)

    var body: some View {
        ZStack(alignment: .top) {
            OnboardingBackdrop(page: variant == .a ? 3 : 4)

            ScrollView {
                VStack(spacing: 20) {
                    Group {
                        if reason == .barq {
                            BarqPhones(right: "smartphone", size: 86)
                        } else if reason == .merula {
                            MerulaBadge(size: 130)
                        } else {
                            SpeedDuelHero(accent: gold, lang: lang, active: appeared, compact: true)
                        }
                    }
                        .frame(height: 196)
                        .padding(.top, 34)
                        .paywallReveal(appeared, 0.0)

                    headline.paywallReveal(appeared, 0.08)
                    AbilityReel(accent: gold).paywallReveal(appeared, 0.16)

                    Group {
                        if variant == .a { planPicker } else { lifetimePass }
                    }
                    .paywallReveal(appeared, 0.24)

                    cta.paywallReveal(appeared, 0.32)
                    trustRow.paywallReveal(appeared, 0.38)
                    footer.paywallReveal(appeared, 0.42)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 26)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)

            if !isHard {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel(tr("إغلاق", "Close"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: selected)
        .task {
            selected = variant == .a ? ProProduct.annual : ProProduct.lifetimeB
            withAnimation(.smooth(duration: 0.8)) { appeared = true }
            await store.loadProducts()
        }
        .onChange(of: store.isPro) { _, pro in if pro { onClose() } }
        .interactiveDismissDisabled(isHard)
    }

    // MARK: Headline

    private var headline: some View {
        VStack(spacing: 10) {
            Text(reason.headline)
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(LinearGradient(colors: [.white, gold], startPoint: .top, endPoint: .bottom))
                .minimumScaleFactor(0.7)
                .lineLimit(2)
            Text(reason == .barq
                 ? tr("بين آيفون وآيفون، أو آيفون وأندرويد. مباشرة، وبدون إنترنت.", "Between iPhones, or iPhone and Android. Direct, no internet needed.")
                 : reason == .merula
                 ? tr("كل الصيغ والترجمات، وبتكمل من وين وقفت. وكل أدوات Pro معها.", "Every format and subtitles, and you go on where you stopped. Every Pro tool included.")
                 : variant == .a
                 ? tr("نفس الملف، بأربع أضعاف الطرق. وكل أدوات Pro معه.", "Same file, four times the lanes. Every Pro tool included.")
                 : tr("دفعة واحدة، وTanzeel كامل إلك للأبد.", "One payment. All of Tanzeel, yours for good."))
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Group A — plan picker

    private var planPicker: some View {
        VStack(spacing: 12) {
            HStack(alignment: .bottom, spacing: 10) {
                planCard(ProProduct.monthly, title: tr("شهري", "Monthly"), sub: tr("بالشهر", "/ month"), badge: nil)
                planCard(ProProduct.annual, title: tr("سنوي", "Yearly"), sub: monthlyEquivalent,
                         badge: tr("7 أيام مجاناً", "7 DAYS FREE"), tall: true)
                planCard(ProProduct.lifetimeA, title: tr("للأبد", "Lifetime"), sub: tr("دفعة واحدة", "one time"), badge: nil)
            }
            Text(summary)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(gold)
                .contentTransition(.opacity)
                .animation(.smooth, value: selected)
        }
    }

    private func planCard(_ id: String, title: String, sub: String, badge: String?, tall: Bool = false) -> some View {
        let isOn = selected == id
        return Button {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { selected = id }
        } label: {
            VStack(spacing: 6) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(gold))
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text(title)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                Text(price(id))
                    .font(.system(size: tall ? 24 : 19, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(sub)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
            .padding(.vertical, tall ? 18 : 14)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular.tint(isOn ? gold.opacity(0.22) : .clear), in: .rect(cornerRadius: 22))
            .overlay {
                if isOn { GlowBorder(color: gold, cornerRadius: 22) }
            }
            .scaleEffect(isOn ? 1.03 : 0.97)
        }
        .buttonStyle(.plain)
    }

    private var monthlyEquivalent: String {
        guard let p = store.product(ProProduct.annual) else {
            return tr("\(DemoPrices.perMonth) بالشهر", "\(DemoPrices.perMonth) / month")
        }
        let perMonth = (p.price / 12).formatted(p.priceFormatStyle)
        return tr("\(perMonth) بالشهر", "\(perMonth) / month")
    }

    private var summary: String {
        switch selected {
        case ProProduct.annual:
            return tr("ابدأ مجاناً — ما بتدفع شي قبل 7 أيام", "Start free — nothing to pay for 7 days")
        case ProProduct.monthly:
            return tr("مرن — ألغِ متى ما بدك", "Flexible — cancel whenever you like")
        default:
            return tr("بدون اشتراك. ادفع مرة وخلص.", "No subscription. Pay once, done.")
        }
    }

    // MARK: Group B — lifetime pass

    private var lifetimePass: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            VStack(spacing: 14) {
                HStack {
                    Label("LIFETIME PASS", systemImage: "infinity")
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .tracking(1.5)
                        .foregroundStyle(gold)
                    Spacer()
                    Text("PRO")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(gold))
                        .foregroundStyle(.black)
                }
                .environment(\.layoutDirection, .leftToRight)

                Text(price(ProProduct.lifetimeB))
                    .font(.system(size: 56, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: gold.opacity(0.6), radius: 18)
                    .scaleEffect(1 + 0.015 * sin(time * 2.2))

                Text(tr("مرة وحدة. كل ميزة. للأبد.", "Once. Every feature. Forever."))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))

                HStack(spacing: 6) {
                    ForEach(0..<22, id: \.self) { _ in
                        Circle().fill(Color.white.opacity(0.25)).frame(width: 4, height: 4)
                    }
                }

                HStack(spacing: 18) {
                    passIcon("bolt.horizontal.fill", "×16")
                    passIcon("clock.badge.checkmark.fill", tr("جدولة", "Schedule"))
                    passIcon("faceid", "Face ID")
                    passIcon("bolt.fill", tr("برق", "Barq"))
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 28)
                    .fill(AngularGradient(colors: [gold.opacity(0.35), .pink.opacity(0.25), .cyan.opacity(0.25), gold.opacity(0.35)],
                                          center: .center, angle: .degrees(time * 40)))
                    .blur(radius: 18)
                    .opacity(0.8)
            }
            .glassEffect(.regular.tint(gold.opacity(0.12)), in: .rect(cornerRadius: 28))
            .overlay { GlowBorder(color: gold, cornerRadius: 28) }
            .overlay { ShimmerSweep().clipShape(RoundedRectangle(cornerRadius: 28)).allowsHitTesting(false).opacity(0.6) }
        }
    }

    private func passIcon(_ symbol: String, _ label: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(gold)
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    // MARK: Prices

    private func price(_ id: String) -> String {
        store.product(id)?.displayPrice ?? DemoPrices.fallback(id)
    }

    // MARK: CTA

    private var ctaTitle: String {
        switch selected {
        case ProProduct.annual: return tr("جرّب 7 أيام مجاناً", "Try 7 days free")
        case ProProduct.monthly: return tr("اشترك بـ \(price(ProProduct.monthly)) شهرياً", "Subscribe for \(price(ProProduct.monthly))/month")
        default: return tr("افتح Pro بـ \(price(selected))", "Unlock Pro for \(price(selected))")
        }
    }

    private var disclosure: String {
        switch selected {
        case ProProduct.annual:
            return tr("7 أيام مجاناً، ثم \(price(ProProduct.annual)) سنوياً. يتجدد تلقائياً، وتقدر تلغي بأي وقت من إعدادات Apple ID قبل نهاية الفترة بـ 24 ساعة على الأقل. بنذكّرك قبل نهاية التجربة بيوم.",
                      "7 days free, then \(price(ProProduct.annual)) per year. Renews automatically; cancel anytime in your Apple ID settings at least 24 hours before the period ends. We'll remind you a day before the trial ends.")
        case ProProduct.monthly:
            return tr("\(price(ProProduct.monthly)) شهرياً، يتجدد تلقائياً. ألغِ بأي وقت من إعدادات Apple ID قبل نهاية الفترة بـ 24 ساعة على الأقل.",
                      "\(price(ProProduct.monthly)) per month, renews automatically. Cancel anytime in your Apple ID settings at least 24 hours before the period ends.")
        default:
            return tr("دفعة واحدة. بدون اشتراك ولا تجديد.", "A single payment. No subscription, no renewal.")
        }
    }

    private var cta: some View {
        VStack(spacing: 10) {
            Button {
                busy = true
                Task {
                    _ = await store.purchase(selected)
                    busy = false
                }
            } label: {
                HStack(spacing: 10) {
                    if busy {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "bolt.fill").symbolEffect(.bounce, options: .repeat(.periodic(delay: 2)))
                        Text(ctaTitle)
                    }
                }
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .overlay { ShimmerSweep().clipShape(Capsule()).allowsHitTesting(false) }
            }
            .buttonStyle(.glassProminent)
            .tint(gold)
            .controlSize(.large)
            .disabled(busy || (store.product(selected) == nil && !Self.isCapture))

            Text(disclosure)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)

            if let error = store.purchaseError {
                Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }

            if !isHard {
                Button(tr("متابعة مجاناً", "Continue free"), action: onClose)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 2)
            }
        }
    }

    private var trustRow: some View {
        HStack(spacing: 16) {
            Label(tr("بدون إعلانات", "No ads"), systemImage: "nosign")
            Label(tr("بدون تتبّع", "No tracking"), systemImage: "hand.raised.fill")
            Label(tr("ملفاتك عندك", "Files stay yours"), systemImage: Device.isPad ? "ipad" : "iphone")
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(.white.opacity(0.6))
    }

    private var footer: some View {
        HStack(spacing: 18) {
            Button(tr("استعادة المشتريات", "Restore purchases")) {
                busy = true
                Task { await store.restore(); busy = false }
            }
            Button(tr("رمز عرض", "Offer code")) { redeemingCode = true }
            Link(tr("الشروط", "Terms"), destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            Link(tr("الخصوصية", "Privacy"), destination: URL(string: "https://tanzeelapp.surge.sh/privacy.html")!)
        }
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .foregroundStyle(.white.opacity(0.6))
        .offerCodeRedemption(isPresented: $redeemingCode) { _ in
            Task { await store.refreshEntitlements() }
        }
    }
}

// MARK: - Ability reel

/// Two rows of Pro abilities drifting in opposite directions — read at a glance, never a list.
private struct AbilityReel: View {
    let accent: Color

    private struct Item: Hashable {
        let symbol: String
        let text: String
    }

    private var rowA: [Item] {
        [Item(symbol: "bolt.fill", text: tr("برق بين الأجهزة", "Barq phone to phone")),
         Item(symbol: "bolt.horizontal.fill", text: tr("حتى ×16 اتصال", "Up to ×16 lanes")),
         Item(symbol: "clock.badge.checkmark.fill", text: tr("جدولة بالليل", "Schedule overnight")),
         Item(symbol: "flame.fill", text: tr("نمط Turbo", "Turbo mode")),
         Item(symbol: "square.stack.3d.up.fill", text: tr("ملفات بلا حد", "Unlimited files"))]
    }

    private var rowB: [Item] {
        [Item(symbol: "faceid", text: tr("مجلد Face ID", "Face ID folder")),
         Item(symbol: "arrow.up.to.line", text: tr("انقله أولاً", "Transfer first")),
         Item(symbol: "folder.fill.badge.gearshape", text: tr("ترتيب تلقائي", "Auto-sort")),
         Item(symbol: "link.badge.plus", text: tr("تجديد الرابط", "Refresh links"))]
    }

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            VStack(spacing: 10) {
                row(rowA, offset: time * 22)
                row(rowB, offset: -time * 18)
            }
        }
        .frame(height: 92)
        .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
    }

    private func row(_ items: [Item], offset: Double) -> some View {
        let tiles = items + items + items
        let width = 170.0 * Double(items.count)
        let wrapped = offset.truncatingRemainder(dividingBy: width)
        let x = -(wrapped < 0 ? wrapped + width : wrapped)
        // The strip lives in an overlay so its (very wide) size never widens the paywall's layout.
        return Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 41)
            .overlay(alignment: .leading) {
                HStack(spacing: 10) {
                    ForEach(Array(tiles.enumerated()), id: \.offset) { _, item in
                        tile(item)
                    }
                }
                .fixedSize()
                .offset(x: x)
            }
            .clipped()
    }

    private func tile(_ item: Item) -> some View {
        HStack(spacing: 7) {
            Image(systemName: item.symbol)
                .foregroundStyle(accent)
            Text(item.text)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .font(.system(size: 13, weight: .bold, design: .rounded))
        .frame(width: 160, height: 40)
        .glassEffect(.regular.tint(accent.opacity(0.1)), in: .capsule)
    }
}

/// Rotating light around the selected card.
private struct GlowBorder: View {
    let color: Color
    let cornerRadius: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let angle = context.date.timeIntervalSinceReferenceDate * 120
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(AngularGradient(colors: [color, color.opacity(0.1), .white, color.opacity(0.1), color],
                                              center: .center, angle: .degrees(angle)),
                              lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

/// Shown only until StoreKit answers (and in simulator captures). Real prices always come from the App Store.
enum DemoPrices {
    static var perMonth: String {
        #if DEBUG
        return "$1.25"
        #else
        return "—"
        #endif
    }

    static func fallback(_ id: String) -> String {
        #if DEBUG
        switch id {
        case ProProduct.annual: return "$14.99"
        case ProProduct.monthly: return "$2.99"
        case ProProduct.lifetimeA: return "$29.99"
        case ProProduct.lifetimeB: return "$9.99"
        default: return "—"
        }
        #else
        return "—"
        #endif
    }
}

private extension View {
    func paywallReveal(_ on: Bool, _ delay: Double) -> some View {
        self
            .opacity(on ? 1 : 0)
            .blur(radius: on ? 0 : 8)
            .offset(y: on ? 0 : 18)
            .animation(.spring(response: 0.7, dampingFraction: 0.85).delay(on ? delay : 0), value: on)
    }
}

/// Small "Pro" pill used next to locked options.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.yellow))
            .foregroundStyle(.black)
    }
}
