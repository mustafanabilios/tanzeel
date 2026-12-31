import Foundation

/// Keeps an average speed: open while there is credit, closed until enough has come back.
///
/// A file arrives in gulps, so the speed of one moment can't be steered; what is steered is how
/// much has arrived over the last seconds. Unused credit is worth one second at most, so a pause
/// on the way is never followed by a rush.
struct SpeedGate {
    /// Bytes per second.
    var limit: Double { didSet { if limit != oldValue { credit = min(credit, limit) } } }
    private(set) var isOpen = true
    private var credit: Double
    private var last: TimeInterval?

    init(limit: Double) { self.limit = limit; credit = limit / 2 }

    /// `arrived`: the bytes since the last call.
    mutating func tick(now: TimeInterval, arrived: Int64) -> Bool {
        let passed = last.map { min(max(0, now - $0), 5) } ?? 0
        last = now
        // One gulp may cost a while, but not more: something odd in the count must not stop everything.
        credit = max(-limit * 20, min(limit, credit + limit * passed - Double(max(0, arrived))))
        // A little of a run-up before opening again: fewer, longer turns.
        if isOpen { if credit <= 0 { isOpen = false } } else if credit >= limit * 0.25 { isOpen = true }
        return isOpen
    }
}

/// How many connections a limit needs. Few connections make it smooth, and they are what is left
/// of the limit if iOS stops the app. A site that is slow per connection gets more of them.
struct LimitWidth {
    /// 1 or 2 connections, 0 = as many as usual.
    private(set) var lane: Int
    private var slowSince: TimeInterval?

    init(limit: Double) { lane = limit <= 1.1 * 1_048_576 ? 1 : (limit <= 3.1 * 1_048_576 ? 2 : 0) }

    /// Once a second. True when it needs more connections than so far.
    mutating func tick(now: TimeInterval, speed: Double, limit: Double, wasClosed: Bool) -> Bool {
        guard lane != 0, !wasClosed, speed > 0, speed < limit * 0.7 else { slowSince = nil; return false }
        guard let since = slowSince else { slowSince = now; return false }
        guard now - since >= 10 else { return false }
        lane = lane == 1 ? 2 : 0
        slowSince = nil
        return true
    }

    /// Two reasons for few connections, the site's and the limit's: the smaller number counts.
    static func fewer(_ a: Int, _ b: Int) -> Int { [a, b].filter { $0 != 0 }.min() ?? 0 }
}
