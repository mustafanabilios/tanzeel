import QuickLookThumbnailing
import SwiftUI

/// The last minute of speed of every running transfer, one value a second.
@MainActor
@Observable
final class SpeedHistory {
    static let shared = SpeedHistory()
    static let length = 60
    private(set) var values: [UUID: [Double]] = [:]

    func record(_ speeds: [UUID: Double], running: [UUID]) {
        var next: [UUID: [Double]] = [:]
        for id in running {
            next[id] = Array(((values[id] ?? []) + [speeds[id] ?? 0]).suffix(Self.length))
        }
        values = next
    }
}

/// Everything about one transfer: numbers, the parts of the file and its speed.
struct TransferDetail: View {
    let row: TransferBoard.Row
    let isFirst: Bool
    /// The phone's sheet: no card of its own, and narrower.
    let inSheet: Bool
    let actions: TransferDetailHost.Actions

    private var item: DownloadItem { row.item }
    private var speed: Double { row.speed }
    private var done: Bool { item.state == .completed }
    private var tint: Color {
        switch item.state {
        case .downloading, .waiting: return .teal
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if done {
                    if let url = item.localURL {
                        FileThumbnail(url: url, symbol: "doc")
                            .frame(maxWidth: .infinity)
                            .frame(height: 320)
                    }
                } else {
                    numbers
                    parts
                    if item.state == .downloading { chart }
                }
                buttons
            }
            .padding(inSheet ? EdgeInsets(top: 28, leading: 20, bottom: 24, trailing: 20) : EdgeInsets(top: 24, leading: 24, bottom: 24, trailing: 24))
            .measured(inSheet ? "sheet-detail" : "pane-detail")
        }
        .scrollBounceBehavior(.basedOnSize)
        .modifier(DetailCard(isOn: !inSheet))
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 16) {
            FileIconView(fileName: item.fileName, tint: tint).scaleEffect(1.25).frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.fileName)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(item.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: actions.primary) {
                Image(systemName: primarySymbol)
                    .font(.system(size: 19, weight: .bold))
                    .frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(tint)
            .accessibilityLabel(primaryTitle)
        }
    }

    private var subtitle: String {
        if item.state == .failed { return item.errorMessage ?? tr("تعذّر النقل", "Transfer failed") }
        if let note = item.note, !done { return note }
        if item.isQueued {
            let place = row.place.map { tr(" · رقم \($0)", " · #\($0)") } ?? ""
            return tr("في الدور", "In line") + place
        }
        if item.state == .paused { return tr("متوقف مؤقتاً", "Paused") }
        if done, let date = item.completedAt {
            return TanzeelFormat.bytes(item.totalBytes > 0 ? item.totalBytes : item.bytesWritten)
                + " • " + date.formatted(.relative(presentation: .named))
        }
        return item.url.host ?? ""
    }

    private var primarySymbol: String {
        switch item.state {
        case .waiting, .downloading: return "pause.fill"
        case .paused: return "play.fill"
        case .failed: return item.needsNewLink ? "link.badge.plus" : "arrow.clockwise"
        case .completed: return "eye.fill"
        }
    }

    private var primaryTitle: String {
        switch item.state {
        case .waiting, .downloading: return tr("إيقاف مؤقت", "Pause")
        case .paused, .failed: return tr("استئناف", "Resume")
        case .completed: return tr("معاينة", "Preview")
        }
    }

    @ViewBuilder
    private var numbers: some View {
        let first = Group {
            number(tr("السرعة", "Speed"), TanzeelFormat.speed(speed))
            number(tr("المتبقي", "Time left"), TanzeelFormat.duration(item.secondsRemaining(speed: speed > 0 ? (row.pace ?? speed) : 0)))
        }
        let arrived = number(tr("وصل", "Arrived"), TanzeelFormat.bytes(item.bytesWritten)
                             + (item.hasKnownSize ? " / " + TanzeelFormat.bytes(item.totalBytes) : ""))
        if inSheet {
            VStack(spacing: 12) {
                HStack(spacing: 12) { first }
                arrived
            }
        } else {
            HStack(spacing: 12) {
                first
                arrived
            }
        }
    }

    private func number(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.primary.opacity(0.07), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private var arrived: [Double] {
        item.isStream ? StreamEngine.shared.arrivalMap(item.id) : row.pieces
    }

    @ViewBuilder
    private var parts: some View {
        let map = arrived
        let lines = row.connections
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("أجزاء الملف", "Parts of the file")).font(.subheadline.weight(.semibold))
                Spacer()
                if item.state == .downloading, lines > 1 {
                    Label("×\(lines)", systemImage: "bolt.fill")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color.bolt)
                        .accessibilityLabel(tr("\(lines) اتصالات مع بعض", "\(lines) connections at once"))
                }
                Text(TanzeelFormat.percent(item.fraction))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(tint)
            }
            if map.count > 1 {
                PartsGrid(fractions: map, tint: tint)
            } else {
                CapsuleBar(fraction: item.fraction, tint: tint, height: 10)
            }
        }
    }

    private var chart: some View {
        let values = SpeedHistory.shared.values[item.id] ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text(tr("السرعة بآخر دقيقة", "Speed in the last minute")).font(.subheadline.weight(.semibold))
            SpeedChart(values: values, tint: tint).frame(height: 130)
        }
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: inSheet ? 150 : 170), spacing: 10)], spacing: 10) {
            if done, let url = item.localURL {
                ShareLink(item: url) { wide(tr("مشاركة", "Share"), "square.and.arrow.up") }
                if item.isPrivate != true {
                    Button { actions.reveal(url) } label: {
                        wide(tr("إظهار في ملفاتي", "Show in My Files"), "folder")
                    }
                    if MerulaHost.offers(url) {
                        Button { actions.merula(url) } label: { wide(tr("افتح بـ Merula", "Open with Merula"), "play.rectangle") }
                    }
                    Button { actions.barq(url) } label: {
                        wide(tr("أرسل بواسطة برق", "Send with Barq"), "bolt.fill")
                    }
                }
            } else {
                if PlaybackCenter.shared.canPlay(item) {
                    Button(action: actions.play) { wide(tr("احضر وهو بيوصل", "Watch while it arrives"), "play.fill") }
                }
                if item.state.isActive || isFirst {
                    Button(action: actions.first) {
                        wide(isFirst ? tr("رجّعه للترتيب العادي", "Back to normal order") : tr("انقله أولاً", "Transfer first"),
                             isFirst ? "arrow.uturn.down" : "arrow.up.to.line")
                    }
                }
                if item.canRefreshLink {
                    Button(action: actions.newLink) { wide(tr("تحديث الرابط", "Refresh link"), "link.badge.plus") }
                }
            }
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }

    private func wide(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
    }
}

private struct DetailCard: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        if isOn { content.clipShape(.rect(cornerRadius: 28)).glassEffect(.regular, in: .rect(cornerRadius: 28)) } else { content }
    }
}

/// Every part of the file as a cell that fills up. Reads from the first part to the last like text does.
private struct PartsGrid: View {
    let fractions: [Double]
    let tint: Color
    private static let columns = 16

    var body: some View {
        let rows = (fractions.count + Self.columns - 1) / Self.columns
        Canvas { context, size in
            let gap: CGFloat = 5
            let width = (size.width - gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            let height: CGFloat = 20
            for (index, fraction) in fractions.enumerated() {
                let cell = CGRect(x: CGFloat(index % Self.columns) * (width + gap),
                                  y: CGFloat(index / Self.columns) * (height + gap), width: width, height: height)
                let shape = Path(roundedRect: cell, cornerRadius: 5)
                context.fill(shape, with: .color(.primary.opacity(0.12)))
                guard fraction > 0 else { continue }
                if fraction >= 1 {
                    context.fill(shape, with: .color(tint))
                } else {
                    context.drawLayer { layer in
                        layer.clip(to: shape)
                        layer.fill(Path(CGRect(x: cell.minX, y: cell.minY, width: cell.width * fraction, height: cell.height)),
                                   with: .color(.yellow))
                    }
                }
            }
        }
        .frame(height: CGFloat(rows) * 25 - 5)
        .flipsForRightToLeftLayoutDirection(true)
        .animation(.smooth(duration: 0.4), value: fractions)
        .accessibilityElement()
        .accessibilityLabel(tr("أجزاء الملف", "Parts of the file"))
        .accessibilityValue("\(fractions.filter { $0 >= 1 }.count) / \(fractions.count)")
    }
}

/// Time runs from left to right in every language, like the player's bar.
private struct SpeedChart: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, let top = values.max(), top > 0 else { return }
            let step = size.width / CGFloat(SpeedHistory.length - 1)
            let start = size.width - step * CGFloat(values.count - 1)
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(x: start + CGFloat(index) * step, y: size.height - 4 - (size.height - 14) * CGFloat(value / top))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: start, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(tint.opacity(0.18)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 16))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// The first page or picture of a file, drawn by iOS; the file's symbol until it is ready or when there is none.
struct FileThumbnail: View {
    let url: URL
    let symbol: String
    var tint: Color = .teal
    var side: CGFloat = 900
    @State private var picture: UIImage?
    @State private var shown: URL?

    var body: some View {
        ZStack {
            if let picture, shown == url {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 14))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tint.opacity(0.08), in: .rect(cornerRadius: 18))
            }
        }
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 1,
                                                       representationTypes: .thumbnail)
            let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled else { return }
            picture = made?.uiImage
            shown = url
        }
        .accessibilityHidden(true)
    }
}
