import Foundation

/// What the player is doing, in the words the interface needs.
public enum PlayerPhase: Sendable, Equatable {
    case idle, loading, playing, paused, buffering, ended, failed

    public var isActive: Bool { self == .playing || self == .buffering }
    public var showsSpinner: Bool { self == .loading || self == .buffering }
}

/// Raw signals from an engine, reduced to one phase so two engines can never disagree about the same state.
public struct EngineSignals: Sendable, Equatable {
    public var isLoaded = false
    public var wantsPlayback = false
    public var isStalled = false
    public var hasEnded = false
    public var hasFailed = false

    public init(isLoaded: Bool = false, wantsPlayback: Bool = false, isStalled: Bool = false, hasEnded: Bool = false, hasFailed: Bool = false) {
        self.isLoaded = isLoaded
        self.wantsPlayback = wantsPlayback
        self.isStalled = isStalled
        self.hasEnded = hasEnded
        self.hasFailed = hasFailed
    }

    public var phase: PlayerPhase {
        if hasFailed { return .failed }
        if !isLoaded { return .loading }
        if hasEnded { return .ended }
        if !wantsPlayback { return .paused }
        return isStalled ? .buffering : .playing
    }
}

/// Where to start again, and when a title counts as watched.
public enum ResumePolicy {
    /// Credits usually start in the last few percent.
    public static func isFinished(position: Double, duration: Double) -> Bool {
        guard duration > 0 else { return false }
        return position >= duration * 0.95 || (duration > 600 && duration - position < 45)
    }

    /// A few seconds of context after a long break, and none right after leaving.
    public static func start(position: Double, duration: Double, sinceLastPlayed: TimeInterval?) -> Double {
        guard position >= 5, duration <= 0 || !isFinished(position: position, duration: duration) else { return 0 }
        let rewind = (sinceLastPlayed ?? 0) > 3600 ? 5.0 : 0
        return max(0, position - rewind)
    }

    public static func progress(position: Double, duration: Double) -> Double {
        duration > 0 ? min(max(position / duration, 0), 1) : 0
    }
}

/// Repeats the part between two points.
public struct LoopRange: Sendable, Equatable {
    public var start: Double?
    public var end: Double?
    public init(start: Double? = nil, end: Double? = nil) {
        self.start = start
        self.end = end
    }

    public var isComplete: Bool { start != nil && end != nil }

    /// One button walks through the steps: set the start, set the end, clear.
    public mutating func mark(at time: Double) {
        if let start, end == nil {
            if time > start + 0.5 { end = time } else { self.start = time }
        } else if isComplete {
            start = nil
            end = nil
        } else {
            start = time
        }
    }

    /// Where to jump when the end was passed.
    public func jump(at time: Double) -> Double? {
        guard let start, let end, time >= end || time < start - 1 else { return nil }
        return start
    }
}
