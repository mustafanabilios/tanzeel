import Foundation
import SwiftUI

/// Formatting helpers used by the app and the Live Activity.
/// Latin digits + short units so the numbers stay readable in an RTL layout.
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

    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 99 { return "+99 س" }
        if hours > 0 { return "\(hours) س \(minutes) د" }
        if minutes > 0 { return "\(minutes) د \(secs) ث" }
        return "\(secs) ث"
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
