import StoreKit
import SwiftUI

/// Tanzeel Pro paywall. Group A: three plans + "Continue free". Group B: one lifetime purchase;
/// shown as a hard wall (no close) for new installs.
struct PaywallView: View {
    var reason: PaywallReason
    var isHard: Bool = false
    var onClose: () -> Void

    private var store: ProStore { ProStore.shared }
    @State private var selected: String = ProProduct.annual
    @State private var busy = false
    @State private var appeared = false

    private var variant: PaywallVariant { store.variant }

    var body: some View {
        ZStack {
            backdrop
            ScrollView {
                VStack(spacing: 22) {
                    header
                    features
                    plans
                    cta
                    footer
                }
                .padding(.horizontal, 22)
                .padding(.top, isHard ? 54 : 30)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)

            if !isHard {
                VStack {
                    HStack {
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.bold))
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel(tr("إغلاق", "Close"))
                    }
                    Spacer()
                }
                .padding(16)
            }
        }
        .environment(\.colorScheme, .dark)
        .task {
            await store.loadProducts()
            selected = variant == .a ? ProProduct.annual : ProProduct.lifetimeB
            withAnimation(.smooth(duration: 0.7)) { appeared = true }
        }
        .onChange(of: store.isPro) { _, pro in if pro { onClose() } }
        .interactiveDismissDisabled(isHard)
    }

    // MARK: Parts

    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.03, green: 0.07, blue: 0.12), Color(red: 0.02, green: 0.03, blue: 0.07)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Color.teal.opacity(0.45)).frame(width: 420).blur(radius: 130).offset(x: 120, y: -300)
            Circle().fill(Color.indigo.opacity(0.4)).frame(width: 380).blur(radius: 130).offset(x: -140, y: 260)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.yellow)
                .frame(width: 92, height: 92)
                .glassEffect(.regular.tint(.teal.opacity(0.25)), in: .circle)
                .scaleEffect(appeared ? 1 : 0.6)
                .opacity(appeared ? 1 : 0)
            Text(reason.headline)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text(tr("حتى 16 اتصال لكل ملف، وكل ميزات Pro.", "Up to 16 connections per file, plus every Pro feature."))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("bolt.horizontal.fill", .yellow, tr("تسريع حتى ×16 بدل ×4", "Up to ×16 connections instead of ×4"))
            row("square.stack.3d.up.fill", .teal, tr("ملفات بلا حد بنفس الوقت", "Unlimited files at the same time"))
            row("clock.badge.checkmark.fill", .cyan, tr("جدولة النقل أو على Wi-Fi فقط", "Schedule transfers, or Wi-Fi only"))
            row("doc.zipper", .orange, tr("فك ضغط ZIP داخل التطبيق", "Unzip archives in the app"))
            row("lock.shield.fill", .green, tr("مجلد خاص يفتح بـ Face ID", "A private folder locked with Face ID"))
            row("folder.fill.badge.gearshape", .purple, tr("ترتيب تلقائي للملفات حسب النوع", "Files sorted by type automatically"))
            row("link.badge.plus", .blue, tr("تجديد الرابط المنتهي والاستكمال", "Refresh an expired link and continue"))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private func row(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 26)
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private var plans: some View {
        if variant == .a {
            VStack(spacing: 10) {
                plan(ProProduct.annual,
                     title: tr("سنوي", "Yearly"),
                     detail: monthlyEquivalent,
                     badge: tr("7 أيام مجاناً", "7 days free"))
                plan(ProProduct.lifetimeA,
                     title: tr("مدى الحياة", "Lifetime"),
                     detail: tr("دفعة واحدة، لك للأبد", "Pay once, yours forever"),
                     badge: nil)
                plan(ProProduct.monthly,
                     title: tr("شهري", "Monthly"),
                     detail: tr("ألغِ متى شئت", "Cancel anytime"),
                     badge: nil)
            }
        } else {
            plan(ProProduct.lifetimeB,
                 title: tr("Tanzeel Pro مدى الحياة", "Tanzeel Pro Lifetime"),
                 detail: tr("دفعة واحدة · بدون اشتراك · كل الميزات القادمة", "One payment · no subscription · all future features"),
                 badge: tr("الأوفر", "Best value"))
        }
    }

    private var monthlyEquivalent: String {
        guard let p = store.product(ProProduct.annual) else { return tr("أوفر خيار", "Best value") }
        let perMonth = (p.price / 12).formatted(p.priceFormatStyle)
        return tr("\(perMonth) بالشهر فقط", "Just \(perMonth) a month")
    }

    private func price(_ id: String) -> String {
        store.product(id)?.displayPrice ?? "—"
    }

    private func plan(_ id: String, title: String, detail: String, badge: String?) -> some View {
        let isOn = selected == id
        return Button {
            withAnimation(.snappy) { selected = id }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.teal : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().fill(Color.teal))
                                .foregroundStyle(.black)
                        }
                    }
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(price(id)).font(.headline.monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(16)
            .glassEffect(isOn ? .regular.tint(.teal.opacity(0.28)) : .regular, in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(isOn ? Color.teal : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private var ctaTitle: String {
        switch selected {
        case ProProduct.annual: return tr("ابدأ التجربة المجانية", "Start free trial")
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
                ZStack {
                    Text(ctaTitle).font(.headline).opacity(busy ? 0 : 1)
                    if busy { ProgressView().tint(.black) }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(.teal)
            .controlSize(.large)
            .disabled(busy || store.product(selected) == nil)

            Text(disclosure)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let error = store.purchaseError {
                Text(error).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }

            if !isHard {
                Button(tr("متابعة مجاناً", "Continue free"), action: onClose)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 4)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 18) {
            Button(tr("استعادة المشتريات", "Restore purchases")) {
                busy = true
                Task { await store.restore(); busy = false }
            }
            Link(tr("الشروط", "Terms"), destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            Link(tr("الخصوصية", "Privacy"), destination: URL(string: "https://tanzeelapp.surge.sh/privacy.html")!)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.7))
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
