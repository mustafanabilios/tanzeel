import Foundation

/// The arithmetic behind the player's gestures, kept apart from UIKit so it can be tested.
public enum PlayerGestures {
    public enum Zone: Sendable { case leading, center, trailing }
    public enum Drag: Sendable, Equatable { case seek, brightness, volume }

    /// Physical sides: left is always back, whatever the interface language.
    public static func zone(x: Double, width: Double) -> Zone {
        guard width > 0 else { return .center }
        let position = x / width
        return position < 0.35 ? .leading : position > 0.65 ? .trailing : .center
    }

    /// What a drag means, or nil while it is too short, starts on a system edge, or is too diagonal to tell.
    public static func drag(start: (x: Double, y: Double), translation: (x: Double, y: Double),
                            size: (width: Double, height: Double), edge: (top: Double, bottom: Double, side: Double)) -> Drag? {
        guard size.width > 0, size.height > 0 else { return nil }
        guard start.y > edge.top, start.y < size.height - edge.bottom, start.x > edge.side, start.x < size.width - edge.side else { return nil }
        let (dx, dy) = (abs(translation.x), abs(translation.y))
        guard max(dx, dy) >= 12 else { return nil }
        if dx > dy * 1.25 { return .seek }
        if dy > dx * 1.25 { return start.x < size.width / 2 ? .brightness : .volume }
        return nil
    }

    /// Seconds a horizontal drag moves. Short drags are fine-grained, long ones cover ground.
    public static func seekOffset(translation: Double, width: Double, duration: Double, sensitivity: Double) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        let fraction = min(max(translation / width, -1), 1)
        let span = min(max(duration * 0.12, 90), 900)
        let curve = pow(abs(fraction), 1.35)
        let seconds = curve * span * sensitivity
        return fraction < 0 ? -seconds : seconds
    }

    /// Change in brightness or volume for a vertical drag. Up is more.
    public static func levelOffset(translation: Double, height: Double) -> Double {
        height > 0 ? -translation / (height * 0.7) : 0
    }
}

/// Playback speeds offered in the player.
public enum PlaybackSpeed {
    public static let all: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    public static let boost = 2.0
}
