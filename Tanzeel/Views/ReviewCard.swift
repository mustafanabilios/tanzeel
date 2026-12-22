import StoreKit
import SwiftUI

/// Asks for an App Store rating at three friendly moments, each at most once:
/// the first file that arrives safely, day 10 and day 30 after install.
/// The card thanks the person and explains why a rating matters; the rating itself
/// goes through Apple's own review prompt (iOS also caps how often that appears).
@MainActor
@Observable
final class ReviewPrompter {
    static let shared = ReviewPrompter()
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6840929992?action=write-review")!

    enum Moment: String, Identifiable {
        case firstSuccess, day10, day30
        var id: String { rawValue }
    }

    private enum Keys {
        static let installDate = "review.installDate"
        static let rated = "review.rated"
        static func shown(_ m: Moment) -> String { "review.shown.\(m.rawValue)" }
    }

    var card: Moment?

    private let defaults = UserDefaults.standard

    private init() {
        // Existing users start their 10/30-day clock with this update.
        if defaults.object(forKey: Keys.installDate) == nil { defaults.set(Date(), forKey: Keys.installDate) }
    }

    /// Called when a file finishes. Returns true when the card will show (so other cards wait).
    @discardableResult
    func fileArrived(successCount: Int) -> Bool {
        guard successCount == 1 else { return false }
        return offer(.firstSuccess, after: 1.6)
    }

    /// Called whenever the app comes to the front.
    func appBecameActive() {
        guard let installed = defaults.object(forKey: Keys.installDate) as? Date else { return }
        let days = Date().timeIntervalSince(installed) / 86_400
        if days >= 30, !wasShown(.day30) {
            defaults.set(true, forKey: Keys.shown(.day10)) // one card is enough if both are due
            offer(.day30, after: 1.2)
        } else if days >= 10, !wasShown(.day10) {
            offer(.day10, after: 1.2)
        }
    }

    func rate(using requestReview: RequestReviewAction) {
        defaults.set(true, forKey: Keys.rated)
        card = nil
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            requestReview()
        }
    }

    func notNow() { card = nil }

    private func wasShown(_ moment: Moment) -> Bool { defaults.bool(forKey: Keys.shown(moment)) }

    @discardableResult
    private func offer(_ moment: Moment, after delay: Double) -> Bool {
        guard !wasShown(moment), !defaults.bool(forKey: Keys.rated), card == nil, canShowNow else { return false }
        defaults.set(true, forKey: Keys.shown(moment))
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard canShowNow else { return }
            withAnimation(.smooth) { card = moment }
        }
        return true
    }

    /// Never over the welcome tour, a paywall or another sheet the person is using.
    private var canShowNow: Bool {
        #if DEBUG
        if DemoDirector.isActive { return false }
        #endif
        let pro = ProStore.shared
        return defaults.bool(forKey: OnboardingView.completedKey)
            && !pro.needsHardPaywall
            && pro.presentedReason == nil
            && DownloadManager.shared.firstSuccess == nil
            && DownloadManager.shared.pendingStream == nil
            && PlaybackCenter.shared.playing == nil
            && !WhatsNew.shared.isShowing
    }
}

struct ReviewCard: View {
    let moment: ReviewPrompter.Moment
    @Environment(\.requestReview) private var requestReview
    @Environment(\.openURL) private var openURL
    @State private var glow = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(.teal.opacity(0.18))
                    .frame(width: 112, height: 112)
                    .scaleEffect(glow ? 1.08 : 0.94)
                Image(systemName: symbol)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.teal, .yellow)
                    .symbolEffect(.bounce, value: glow)
            }
            .frame(width: 120, height: 120)
            .glassEffect(.regular.tint(.teal.opacity(0.12)), in: .circle)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)

            HStack(spacing: 6) {
                ForEach(0..<5) { i in
                    Image(systemName: "star.fill")
                        .foregroundStyle(.yellow)
                        .scaleEffect(glow ? 1 : 0.6)
                        .animation(.spring(response: 0.4, dampingFraction: 0.55).delay(Double(i) * 0.07), value: glow)
                }
            }
            .font(.title3)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Button {
                    ReviewPrompter.shared.rate(using: requestReview)
                } label: {
                    Text(tr("قيّم Tanzeel", "Rate Tanzeel"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(.teal)

                HStack(spacing: 22) {
                    Button(tr("اكتب مراجعة", "Write a review")) {
                        ReviewPrompter.shared.notNow()
                        openURL(ReviewPrompter.writeReviewURL)
                    }
                    Button(tr("مش هلّق", "Not now")) { ReviewPrompter.shared.notNow() }
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.medium))
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
        }
        .sensoryFeedback(.success, trigger: glow)
    }

    private var symbol: String {
        switch moment {
        case .firstSuccess: return "checkmark.seal.fill"
        case .day10: return "heart.circle.fill"
        case .day30: return "sparkles"
        }
    }

    private var title: String {
        switch moment {
        case .firstSuccess: return tr("أول ملف وصل بأمان 🎉", "Your first file made it 🎉")
        case .day10: return tr("صار لنا ١٠ أيام سوا 💙", "10 days together 💙")
        case .day30: return tr("شهر كامل مع Tanzeel ✨", "A whole month with Tanzeel ✨")
        }
    }

    private var message: String {
        switch moment {
        case .firstSuccess:
            return tr("شكراً إنك جرّبت Tanzeel. تقييمك بياخد ثواني، وبيساعد التطبيق يظهر لناس عندهم نفس المشكلة اللي حلّها إلك.",
                      "Thanks for trying Tanzeel. A rating takes a few seconds and helps the app reach people who have the same problem it just solved for you.")
        case .day10:
            return tr("شكراً إنك مكمّل معنا. كل تقييم بيخلّي Tanzeel يظهر أكثر بالمتجر لناس بيدوروا على حل زي اللي لقيته.",
                      "Thanks for sticking with us. Every rating helps Tanzeel show up for people looking for the same fix you found.")
        case .day30:
            return tr("شهر وانت معنا، وهاد بيعنيلنا كثير. إذا Tanzeel سهّل عليك، كلمتين منك بيوصّلوه لغيرك.",
                      "A month with us means a lot. If Tanzeel made things easier, a few words from you help it reach someone else.")
        }
    }
}
