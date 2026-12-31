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
    /// So many seconds of the limit arrived at once: more connections than it can steer.
    var isFlooded: Bool { credit < -4 * limit }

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
/// of the limit if iOS stops the app. A site that is slow per connection gets more of them, and
/// gives them back when it turns out that the first number would do.
struct LimitWidth {
    /// 1 or 2 connections, 0 = as many as usual.
    private(set) var lane: Int
    private let usual: Int
    private let start: Int
    private var slowSince: TimeInterval?
    private var looks = 0, open = 0
    /// Longer after every step back, so it settles.
    private var patience: TimeInterval = 10

    init(limit: Double, usual: Int) {
        self.usual = max(1, usual)
        start = limit <= 1.1 * 1_048_576 ? 1 : (limit <= 3.1 * 1_048_576 ? 2 : 0)
        lane = start
    }

    private func count(_ lane: Int) -> Int { lane == 0 ? usual : min(lane, usual) }

    /// Every look at the gate, open or closed.
    mutating func saw(isOpen: Bool) { looks += 1; if isOpen { open += 1 } }

    /// Once a second. True when another number of connections fits better than the one so far.
    mutating func tick(now: TimeInterval, speed: Double, limit: Double, wasClosed: Bool, flooded: Bool = false) -> Bool {
        if flooded || looks >= 75 {
            // Open for a tenth of the time means that a tenth of these connections would do.
            let share = Double(open) / Double(max(1, looks))
            looks = 0; open = 0
            if count(start) < count(lane), flooded || Double(count(start)) >= 1.5 * share * Double(count(lane)) {
                lane = start
                slowSince = nil
                patience = min(120, patience * 3)
                return true
            }
        }
        guard lane != 0, count(lane) < usual, !wasClosed, speed > 0, speed < limit * 0.6 else { slowSince = nil; return false }
        guard let since = slowSince else { slowSince = now; return false }
        guard now - since >= patience else { return false }
        // As many as it needs at what one of them brings, in one step.
        lane = lane == 1 && usual > 2 && speed * 2 >= limit ? 2 : 0
        slowSince = nil; looks = 0; open = 0
        return true
    }

    /// Two reasons for few connections, the site's and the limit's: the smaller number counts.
    static func fewer(_ a: Int, _ b: Int) -> Int { [a, b].filter { $0 != 0 }.min() ?? 0 }
}
