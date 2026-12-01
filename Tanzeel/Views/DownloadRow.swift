import SwiftUI

struct DownloadRow: View {
    let item: DownloadItem
    let speed: Double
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
            FileIconView(fileName: item.fileName, tint: tint)

            VStack(alignment: .leading, spacing: 7) {
                Text(item.fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if item.state != .completed {
                    CapsuleBar(fraction: item.fraction, tint: tint, height: 6)
                        .animation(.smooth(duration: 0.4), value: item.fraction)
                }

                HStack(spacing: 6) {
                    statusIcon
                    Text(statusLine)
                        .lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actionButton
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.state {
        case .downloading: Image(systemName: "arrow.down")
        case .waiting: Image(systemName: "hourglass")
        case .paused: Image(systemName: "pause")
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill")
        }
    }

    private var sizeText: String {
        item.hasKnownSize
            ? tr("\(TanzeelFormat.bytes(item.bytesWritten)) من \(TanzeelFormat.bytes(item.totalBytes))", "\(TanzeelFormat.bytes(item.bytesWritten)) of \(TanzeelFormat.bytes(item.totalBytes))")
            : TanzeelFormat.bytes(item.bytesWritten)
    }

    private var statusLine: String {
        switch item.state {
        case .downloading:
            var parts = [sizeText, TanzeelFormat.speed(speed)]
            if let eta = item.secondsRemaining(speed: speed) {
                parts.append(TanzeelFormat.remaining(eta))
            }
            if item.hasKnownSize { parts.insert(TanzeelFormat.percent(item.fraction), at: 0) }
            return parts.joined(separator: " • ")
        case .waiting:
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
            return item.errorMessage ?? tr("فشل التحميل", "Download failed")
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        let symbol: String = {
            switch item.state {
            case .waiting, .downloading: return "pause.fill"
            case .paused: return "play.fill"
            case .failed: return "arrow.clockwise"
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
    }
}

/// File-type icon inside a tinted glass circle.
struct FileIconView: View {
    let fileName: String
    var tint: Color

    private var symbol: String {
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
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 48, height: 48)
            .glassEffect(.regular.tint(tint.opacity(0.18)), in: .circle)
    }
}
