import Foundation
import SwiftUI

/// Formatting helpers used by the app and the Live Activity.
/// Latin digits + short units so the numbers stay readable in both RTL and LTR layouts.
enum TanzeelFormat {
    static func bytes(_ value: Int64) -> String {
        guard value >= 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(value)
        var index = 0
        while size >= 1024, index < units.count - 1 {
            size /= 1024
            index += 1
        }
        if index == 0 { return "\(value) B" }
        let number = size >= 100 ? String(format: "%.0f", size) : String(format: "%.1f", size)
        return number + " " + units[index]
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 KB/s" }
        return bytes(Int64(bytesPerSecond)) + "/s"
    }

    /// "2 h 5 m" / "2 س 5 د". Pass `lang` explicitly from places that don't share the app's
    /// language setting (the Live Activity); otherwise the app language is used.
    static func duration(_ seconds: Double?, lang: String = L10n.current) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let ar = lang == "ar"
        let h = ar ? "س" : "h", m = ar ? "د" : "m", s = ar ? "ث" : "s"
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 99 { return "+99 \(h)" }
        if hours > 0 { return "\(hours) \(h) \(minutes) \(m)" }
        if minutes > 0 { return "\(minutes) \(m) \(secs) \(s)" }
        return "\(secs) \(s)"
    }

    /// "متبقٍ 3 د" / "3 m left".
    static func remaining(_ seconds: Double?, lang: String = L10n.current) -> String {
        let value = duration(seconds, lang: lang)
        switch lang {
        case "ar": return "متبقٍ " + value
        case "es", "pt": return value + " restante"
        case "fr": return value + " restant"
        case "de": return "noch " + value
        case "tr": return value + " kaldı"
        case "id": return value + " lagi"
        default: return value + " left"
        }
    }

    static func percent(_ fraction: Double) -> String {
        let clamped = max(0, min(1, fraction.isFinite ? fraction : 0))
        return "\(Int((clamped * 100).rounded(.down)))%"
    }
}

/// Circular progress ring used by the app and the Live Activity.
struct ProgressRing: View {
    var fraction: Double
    var lineWidth: CGFloat = 6
    var tint: Color = .cyan

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.22), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.001, min(1, fraction))))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Capsule progress bar (fills from the leading edge, so right-to-left in Arabic).
struct CapsuleBar: View {
    var fraction: Double
    var tint: Color = .cyan
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.2))
                Capsule()
                    .fill(tint)
                    .frame(width: max(height, geo.size.width * CGFloat(max(0, min(1, fraction)))))
            }
        }
        .frame(height: height)
    }
}
