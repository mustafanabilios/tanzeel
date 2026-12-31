import SwiftUI

/// Header card: overall progress of the current batch, speed, time left and counts.
struct SummaryCard: View {
    let snapshot: DownloadSnapshot
    var onSpeed: () -> Void = {}
    private var limiter: SpeedLimiter { SpeedLimiter.shared }

    private var headline: String {
        if snapshot.activeCount > 0 {
            return snapshot.activeCount == 1 ? tr("يجري نقل ملف واحد", "Transferring 1 file") : tr("يجري نقل \(ArabicCount.files(snapshot.activeCount))", "Transferring \(snapshot.activeCount) files")
        }
        if snapshot.pausedCount > 0 { return tr("النقل متوقف مؤقتاً", "Transfers paused") }
        if snapshot.failedCount > 0 && snapshot.completedInBatch == 0 { return tr("تعذّر إكمال النقل", "Transfers couldn't finish") }
        return tr("اكتملت كل الملفات", "All files complete")
    }

    private var tint: Color {
        if snapshot.activeCount > 0 { return .teal }
        if snapshot.pausedCount > 0 { return .orange }
        if snapshot.failedCount > 0 && snapshot.completedInBatch == 0 { return .red }
        return .green
    }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    ZStack {
                        ProgressRing(fraction: snapshot.isBusy ? snapshot.fraction : 1, lineWidth: 8, tint: tint)
                            .animation(.smooth, value: snapshot.fraction)
                        Text(snapshot.isBusy ? TanzeelFormat.percent(snapshot.fraction) : "✓")
                            .font(.system(.headline, design: .rounded).weight(.bold))
                            .monospacedDigit()
                    }
                    .frame(width: 70, height: 70)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(headline)
                            .font(.headline)
                        if !snapshot.currentName.isEmpty {
                            Text(snapshot.currentName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if snapshot.expectedBytes > 0 {
                            Text(tr("\(TanzeelFormat.bytes(snapshot.writtenBytes)) من \(TanzeelFormat.bytes(snapshot.expectedBytes))", "\(TanzeelFormat.bytes(snapshot.writtenBytes)) of \(TanzeelFormat.bytes(snapshot.expectedBytes))"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .glassEffect(.regular.tint(tint.opacity(0.10)), in: .rect(cornerRadius: 28))

                HStack(spacing: 12) {
                    Button(action: onSpeed) {
                        StatPill(symbol: limiter.isOn ? "gauge.with.dots.needle.33percent" : "speedometer",
                                 title: limiter.isOn ? tr("حد \(TanzeelFormat.speed(Double(limiter.limit)))", "Max \(TanzeelFormat.speed(Double(limiter.limit)))") : tr("السرعة", "Speed"),
                                 value: TanzeelFormat.speed(snapshot.speed), tint: limiter.isOn ? .green : nil, opens: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tr("حد السرعة", "Speed limit"))
                    .measured("speed-pill")
                    StatPill(symbol: "clock", title: tr("المتبقي", "Time left"), value: TanzeelFormat.duration(snapshot.eta))
                    StatPill(symbol: "checkmark.circle",
                             title: tr("المكتمل", "Done"),
                             value: "\(snapshot.completedInBatch)/\(max(snapshot.batchTotal, snapshot.completedInBatch))")
                }
            }
        }
    }
}

private struct StatPill: View {
    let symbol: String
    let title: String
    let value: String
    var tint: Color?
    /// Has something behind it.
    var opens = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 3) {
                Label(title, systemImage: symbol)
                if opens { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).accessibilityHidden(true) }
            }
            .font(.caption2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .glassEffect(tint.map { .regular.tint($0.opacity(0.14)) } ?? .regular, in: .rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
    }
}
