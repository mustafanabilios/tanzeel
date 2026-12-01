import SwiftUI

/// Header card: overall progress of the current batch, speed, time left and counts.
struct SummaryCard: View {
    let snapshot: DownloadSnapshot

    private var headline: String {
        if snapshot.activeCount > 0 {
            return snapshot.activeCount == 1 ? tr("يتم تنزيل ملف واحد", "Downloading 1 file") : tr("يتم تنزيل \(snapshot.activeCount) ملفات", "Downloading \(snapshot.activeCount) files")
        }
        if snapshot.pausedCount > 0 { return tr("التنزيلات متوقفة مؤقتاً", "Downloads paused") }
        if snapshot.failedCount > 0 && snapshot.completedInBatch == 0 { return tr("تعذّر إكمال التنزيلات", "Downloads couldn't finish") }
        return tr("كل التنزيلات مكتملة", "All downloads complete")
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
                    StatPill(symbol: "speedometer", title: tr("السرعة", "Speed"), value: TanzeelFormat.speed(snapshot.speed))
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

    var body: some View {
        VStack(spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}
