import Foundation

/// Times as the player shows them.
public enum TimeText {
    /// "4:05", or "1:04:05" from one hour on. `reference` keeps the width of both labels alike.
    public static func clock(_ seconds: Double, reference: Double = 0) -> String {
        guard seconds.isFinite else { return "–:––" }
        let total = Int(max(0, seconds).rounded(.down))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 || reference >= 3600 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    public static func remaining(_ seconds: Double, reference: Double = 0) -> String { "−" + clock(seconds, reference: reference) }

    /// "+0:35" while dragging.
    public static func signed(_ seconds: Double) -> String { (seconds < 0 ? "−" : "+") + clock(abs(seconds)) }
}
