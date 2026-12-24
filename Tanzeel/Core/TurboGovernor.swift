import Foundation

/// How many extra connections Turbo may use right now, for all files and streams together.
///
/// Starts with a few and looks at the only thing that counts: new bytes per second. More
/// connections stay only when they bring clearly more; when they don't (the line or the router is
/// the limit), it goes back down, as far as nothing is lost, and leaves things alone for a while.
struct TurboGovernor {
    static let levels = [0, 4, 8, 12, 16]
    private static let settle: TimeInterval = 1.5
    private static let window: TimeInterval = 3
    private static let gain = 1.08
    private static let harmless = 0.95

    private enum Trial { case none, up, down }
    private(set) var step = 1
    private var trial = Trial.none
    /// Bytes per second before the change that is being tried.
    private var base: Double?
    private var start: (at: TimeInterval, bytes: Int64, wasted: Int64)?
    private var quietUntil: TimeInterval = 0
    private var holdUntil: TimeInterval = 0
    private var hold: TimeInterval = 30
    private var lastTick: TimeInterval = 0

    var allowed: Int { Self.levels[step] }

    /// Once a second. `useful` and `wasted` only ever grow: new bytes, and bytes of copies that lost.
    mutating func tick(now: TimeInterval, useful: Int64, wasted: Int64, running: Int) {
        if now - lastTick > 4 { start = nil; if trial != .none { undo(now) }; base = nil }
        lastTick = now
        // Connections above the allowance finish what they carry: judge once they're gone.
        if running > allowed { start = nil; quietUntil = now + Self.settle; return }
        guard now >= quietUntil else { return }
        guard let start else { self.start = (now, useful, wasted); return }
        let seconds = now - start.at
        guard seconds >= Self.window else { return }
        self.start = nil
        let gained = useful - start.bytes
        let rate = Double(gained) / seconds
        // A dead moment says nothing about the number of connections.
        guard rate > 1000 else { return }

        // Too many copies arrived for nothing.
        if step > 0, Double(wasted - start.wasted) > 0.15 * Double(gained) {
            trial = .none
            change(to: step - 1, now)
            rest(now)
            return
        }
        switch trial {
        case .up:
            guard running > Self.levels[step - 1] else {
                // Nothing left to hand out to more connections: that says nothing about the line.
                trial = .none
                change(to: step - 1, now)
                holdUntil = now + 10
                return
            }
            if let base, rate >= base * Self.gain {
                self.base = rate
                hold = 30
                tryMore(now)
            } else {
                // No gain: back to where we were, then see if fewer are just as good.
                change(to: step - 1, now)
                if step > 0, let base {
                    trial = .down
                    self.base = max(base, rate)
                    change(to: step - 1, now)
                } else {
                    rest(now)
                }
            }
        case .down:
            if let base, rate >= base * Self.harmless {
                if step > 0 { change(to: step - 1, now) } else { rest(now) }
            } else {
                change(to: step + 1, now)
                rest(now)
            }
        case .none:
            base = rate
            if now >= holdUntil { tryMore(now) }
        }
    }

    /// The server turned an extra connection away.
    mutating func refused(now: TimeInterval) {
        trial = .none
        change(to: max(0, step - 1), now)
        rest(now, atLeast: 60)
    }

    /// Another network, or other files: what was learned may be wrong now.
    mutating func newConditions() {
        holdUntil = 0
        hold = 30
        start = nil
        base = nil
        if trial == .down { step = min(step + 1, Self.levels.count - 1) }
        trial = .none
        if step == 0 { step = 1 }
    }

    private mutating func tryMore(_ now: TimeInterval) {
        guard step + 1 < Self.levels.count else { trial = .none; rest(now); return }
        trial = .up
        change(to: step + 1, now)
    }

    private mutating func undo(_ now: TimeInterval) {
        if trial == .up { step = max(0, step - 1) }
        if trial == .down { step = min(step + 1, Self.levels.count - 1) }
        trial = .none
    }

    private mutating func change(to next: Int, _ now: TimeInterval) {
        step = next
        start = nil
        quietUntil = now + Self.settle
    }

    private mutating func rest(_ now: TimeInterval, atLeast: TimeInterval = 0) {
        trial = .none
        holdUntil = now + max(atLeast, hold)
        hold = min(hold * 2, 240)
    }
}
