import SwiftUI

struct DownloadRow: View {
    let item: DownloadItem
    let speed: Double
    /// The last minute's average, for the time left.
    var pace: Double?
    /// Per-piece progress for multi-connection downloads (empty = classic bar).
    var pieceFractions: [Double] = []
    var connections: Int = 0
    /// Free tier: tap on the "Pro" speed hint.
    var onUpgrade: (() -> Void)? = nil
    /// Place among the files waiting their turn (1 = next).
    var queuePosition: Int? = nil
    /// This file goes first and has the connection to itself.
    var isFirst: Bool = false
    /// Set when the film can be watched while it arrives.
    var onPlay: (() -> Void)? = nil
    var onPrimaryAction: () -> Void

    private var tint: Color {
        switch item.state {
        case .downloading: return .teal
        case .waiting: return .cyan
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            if item.state == .completed, let url = item.localURL, FilePicture.hasPicture(url) {
                FilePicture(url: url, stamp: "\(item.completedAt?.timeIntervalSince1970 ?? 0)", symbol: FileIconView.symbol(for: item.fileName),
                            tint: tint, side: 48, radius: 14, symbolSize: 20)
            } else {
                FileIconView(fileName: item.fileName, tint: tint)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(item.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    badges
                }

                if item.state != .completed {
                    if pieceFractions.count > 1 {
                        PieceBar(fractions: pieceFractions, tint: tint, isLive: item.state == .downloading)
                    } else {
                        CapsuleBar(fraction: item.fraction, tint: tint, height: 6)
                            .animation(.smooth(duration: 0.4), value: item.fraction)
                    }
                }

                HStack(spacing: 6) {
                    statusIcon
                    Text(statusLine)
                        .lineLimit(2)
                }

                .font(.caption)
                .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                .monospacedDigit()
                if showsSpeedHint, let onUpgrade {
                    Button(action: onUpgrade) {
                        Label(tr("الخادم بطيء؟ Pro يفتح ×16 اتصال", "Slow server? Pro opens ×16 connections"),
                              systemImage: "bolt.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.bolt)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.yellow.opacity(0.18), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onPlay {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(.teal)
                .accessibilityLabel(tr("احضر وهو بيوصل", "Watch while it arrives"))
            }
            actionButton
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    /// Free tier, a segmented file crawling below ~2 MB/s: the moment more connections help.
    private var showsSpeedHint: Bool {
        !ProAccess.isPro && !SpeedLimiter.shared.isOn && item.state == .downloading && item.isSegmented
            && speed > 0 && speed < 2_000_000 && item.fraction < 0.9
    }

    /// ⚡︎×8 while several connections are pulling, quality label for videos.
    @ViewBuilder
    private var badges: some View {
        if isFirst, item.state.isActive {
            Image(systemName: "arrow.up.to.line")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.cyan)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.cyan.opacity(0.18), in: .capsule)
                .accessibilityLabel(tr("أولاً", "First"))
        }
        if item.state == .downloading, connections > 1 {
            Label("×\(connections)", systemImage: "bolt.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(Color.bolt)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.yellow.opacity(0.2), in: .capsule)
                .contentTransition(.numericText(value: Double(connections)))
                .animation(.smooth, value: connections)
                .fixedSize()
        }
        if let stream = item.stream, item.state != .completed {
            Text(stream.qualityLabel)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.purple)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.purple.opacity(0.16), in: .capsule)
                .fixedSize()
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.state {
        case .downloading: Image(systemName: "arrow.down")
        case .waiting: Image(systemName: item.isScheduled ? "clock" : "hourglass")
        case .paused: Image(systemName: "pause")
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill")
        }
    }

    private var sizeText: String {
        if item.isStream, item.state != .completed {
            return item.hasKnownSize ? "~" + TanzeelFormat.bytes(item.totalBytes) : TanzeelFormat.percent(item.fraction)
        }
        return item.hasKnownSize
            ? tr("\(TanzeelFormat.bytes(item.bytesWritten)) من \(TanzeelFormat.bytes(item.totalBytes))", "\(TanzeelFormat.bytes(item.bytesWritten)) of \(TanzeelFormat.bytes(item.totalBytes))")
            : TanzeelFormat.bytes(item.bytesWritten)
    }

    private var statusLine: String {
        switch item.state {
        case .downloading:
            if let note = item.note { return note }
            var parts = [sizeText]
            if speed > 0 { parts.append(TanzeelFormat.speed(speed)) }
            if let eta = item.secondsRemaining(speed: speed > 0 ? (pace ?? speed) : 0) {
                parts.append(TanzeelFormat.remaining(eta))
            }
            if item.hasKnownSize { parts.insert(TanzeelFormat.percent(item.fraction), at: 0) }
            return parts.joined(separator: " • ")
        case .waiting:
            if item.isQueued {
                let place = queuePosition.map { tr(" · رقم \($0)", " · #\($0)") } ?? ""
                let kept = item.bytesWritten > 0 ? " • " + sizeText : ""
                return tr("في الدور", "In line") + place + kept
            }
            if let note = item.note { return note }
            if let message = item.errorMessage { return message }
            return item.bytesWritten > 0 ? tr("\(sizeText) • بانتظار الشبكة…", "\(sizeText) • Waiting for network…") : tr("بانتظار البدء…", "Waiting to start…")
        case .paused:
            return item.bytesWritten > 0 ? tr("متوقف مؤقتاً • \(sizeText)", "Paused • \(sizeText)") : tr("متوقف مؤقتاً", "Paused")
        case .completed:
            var parts = [TanzeelFormat.bytes(item.totalBytes > 0 ? item.totalBytes : item.bytesWritten)]
            if let date = item.completedAt {
                parts.append(date.formatted(.relative(presentation: .named)))
            }
            return parts.joined(separator: " • ")
        case .failed:
            return item.errorMessage ?? tr("تعذّر النقل", "Transfer failed")
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        let symbol: String = {
            switch item.state {
            case .waiting, .downloading: return "pause.fill"
            case .paused: return "arrow.down"
            case .failed: return item.needsNewLink ? "link.badge.plus" : "arrow.clockwise"
            case .completed: return "eye.fill"
            }
        }()

        Button(action: onPrimaryAction) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(tint)
        .accessibilityLabel(actionTitle)
    }

    private var actionTitle: String {
        switch item.state {
        case .waiting, .downloading: return tr("إيقاف مؤقت", "Pause")
        case .paused: return tr("استئناف", "Resume")
        case .failed: return item.needsNewLink ? tr("تحديث الرابط", "Refresh link") : tr("استئناف", "Resume")
        case .completed: return tr("معاينة", "Preview")
        }
    }
}

/// One cell per piece, filling independently — the multi-connection download made visible.
struct PieceBar: View {
    let fractions: [Double]
    let tint: Color
    var isLive: Bool

    var body: some View {
        Canvas { context, size in
            let count = fractions.count
            guard count > 0 else { return }
            let gap: CGFloat = count > 48 ? 0.5 : 1.5
            let width = max(0.5, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            for (index, fraction) in fractions.enumerated() {
                let x = CGFloat(index) * (width + gap)
                let track = CGRect(x: x, y: 0, width: width, height: size.height)
                context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(tint.opacity(0.16)))
                guard fraction > 0 else { continue }
                let fill = CGRect(x: x, y: 0, width: width * CGFloat(fraction), height: size.height)
                let color = fraction >= 1 ? tint : tint.opacity(isLive ? 0.75 : 0.5)
                context.fill(Path(roundedRect: fill, cornerRadius: 1.5), with: .color(color))
            }
        }
        .frame(height: 7)
        .clipShape(Capsule())
        .animation(.smooth(duration: 0.4), value: fractions)
        .accessibilityElement()
        .accessibilityValue(TanzeelFormat.percent(fractions.reduce(0, +) / Double(max(1, fractions.count))))
    }
}

/// File-type icon in a tinted circle. (No glass: it sits on a glass card, and glass on glass costs the scrolling.)
struct FileIconView: View {
    let fileName: String
    var tint: Color

    static func symbol(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "mkv", "mov", "avi", "webm", "m4v", "wmv", "flv", "ts":
            return "film"
        case "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus":
            return "music.note"
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "bmp", "tiff":
            return "photo"
        case "pdf":
            return "doc.richtext"
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz":
            return "doc.zipper"
        case "ipa", "apk", "dmg", "exe", "pkg":
            return "app.badge"
        case "epub", "mobi", "azw3":
            return "book.closed"
        case "doc", "docx", "txt", "rtf", "pages", "md":
            return "doc.text"
        case "xls", "xlsx", "csv", "numbers":
            return "tablecells"
        case "ppt", "pptx", "key":
            return "rectangle.on.rectangle"
        case "srt", "vtt", "ass":
            return "captions.bubble"
        default:
            return "doc"
        }
    }

    var body: some View {
        Image(systemName: Self.symbol(for: fileName))
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 48, height: 48)
            .background(tint.opacity(0.17), in: .circle)
    }
}

extension Color {
    /// The lightning yellow, dark enough to read on a light screen.
    static let bolt = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemYellow : UIColor(red: 0.62, green: 0.38, blue: 0, alpha: 1) })
}
