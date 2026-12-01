import ActivityKit
import SwiftUI
import WidgetKit

struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenDownloadView(state: context.state, isStale: context.isStale)
                .environment(\.layoutDirection, context.state.direction)
                .activitySystemActionForegroundColor(.teal)
                .widgetURL(URL(string: "tanzeel://open"))
        } dynamicIsland: { context in
            let state = context.state
            let tint = state.tint

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack {
                        ProgressRing(fraction: state.displayFraction, lineWidth: 5, tint: tint)
                        Image(systemName: state.symbol)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(tint)
                    }
                    .frame(width: 44, height: 44)
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(TanzeelFormat.percent(state.displayFraction))
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                        Text("\(state.completedCount)/\(state.totalCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.center) {
                    Text(state.currentFileName.isEmpty ? state.t("تنزيل", "Download") : state.currentFileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        CapsuleBar(fraction: state.displayFraction, tint: tint, height: 7)
                        HStack {
                            Label(state.speedText(isStale: context.isStale), systemImage: "speedometer")
                            Spacer()
                            Label(state.etaText(isStale: context.isStale), systemImage: "clock")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .environment(\.layoutDirection, state.direction)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: state.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                Text(TanzeelFormat.percent(state.displayFraction))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            } minimal: {
                ProgressRing(fraction: state.displayFraction, lineWidth: 3, tint: tint)
                    .padding(2)
            }
            .widgetURL(URL(string: "tanzeel://open"))
            .keylineTint(tint)
        }
    }
}

// MARK: - Lock Screen / banner

struct LockScreenDownloadView: View {
    let state: DownloadActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    ProgressRing(fraction: state.displayFraction, lineWidth: 5, tint: state.tint)
                    Image(systemName: state.symbol)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(state.tint)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 3) {
                    Text(state.headline)
                        .font(.headline)
                    Text(state.currentFileName.isEmpty ? "—" : state.currentFileName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Text(TanzeelFormat.percent(state.displayFraction))
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(state.tint)
            }

            CapsuleBar(fraction: state.displayFraction, tint: state.tint, height: 8)

            HStack(spacing: 0) {
                metric(symbol: "speedometer", value: state.speedText(isStale: isStale))
                Spacer()
                metric(symbol: "clock", value: state.etaText(isStale: isStale))
                Spacer()
                metric(symbol: "internaldrive", value: state.sizeText)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if isStale && state.isRunning {
                Label(state.t("يستمر التنزيل في الخلفية — افتح التطبيق لتحديث العداد", "Still downloading in the background — open the app to refresh"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }

    private func metric(symbol: String, value: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(value).lineLimit(1)
        }
    }
}

// MARK: - Presentation helpers

extension DownloadActivityAttributes.ContentState {
    var isRunning: Bool { phase == .downloading || phase == .waiting }

    func t(_ arabic: String, _ english: String) -> String {
        L10n.text(arabic, english, lang: language)
    }

    var direction: LayoutDirection { L10n.direction(for: language) }

    var displayFraction: Double {
        phase == .finished ? 1 : fractionCompleted
    }

    var tint: Color {
        switch phase {
        case .downloading: return .teal
        case .waiting: return .cyan
        case .paused: return .orange
        case .finished: return .green
        case .failed: return .red
        }
    }

    var symbol: String {
        switch phase {
        case .downloading: return "arrow.down"
        case .waiting: return "hourglass"
        case .paused: return "pause.fill"
        case .finished: return "checkmark"
        case .failed: return "exclamationmark"
        }
    }

    var headline: String {
        switch phase {
        case .downloading, .waiting:
            return activeCount > 1
                ? t("تنزيل \(activeCount) ملفات", "Downloading \(activeCount) files")
                : t("جارٍ التنزيل", "Downloading")
        case .paused: return t("التنزيل متوقف مؤقتاً", "Download paused")
        case .finished:
            return totalCount > 1
                ? t("اكتمل تنزيل \(completedCount) ملفات", "\(completedCount) files downloaded")
                : t("اكتمل التنزيل", "Download complete")
        case .failed: return t("تعذّر إكمال التنزيل", "Download couldn't finish")
        }
    }

    func speedText(isStale: Bool) -> String {
        switch phase {
        case .downloading: return isStale ? t("في الخلفية", "In background") : TanzeelFormat.speed(bytesPerSecond)
        case .waiting: return t("بانتظار الشبكة", "Waiting for network")
        case .paused: return t("متوقف", "Paused")
        case .finished: return t("مكتمل", "Complete")
        case .failed: return t("فشل", "Failed")
        }
    }

    func etaText(isStale: Bool) -> String {
        guard phase == .downloading, !isStale else { return "—" }
        return TanzeelFormat.remaining(secondsRemaining, lang: language)
    }

    var sizeText: String {
        totalBytes > 0
            ? "\(TanzeelFormat.bytes(bytesWritten)) / \(TanzeelFormat.bytes(totalBytes))"
            : TanzeelFormat.bytes(bytesWritten)
    }
}
