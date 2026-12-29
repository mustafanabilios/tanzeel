import Foundation

/// Finds connections that crawl.
///
/// On a bad link some requests get a fast path and others a hopeless one: 6 MB/s next to 15 KB/s
/// for the same file. A crawling connection isn't silent, so nothing else would ever replace it,
/// and with only a few connections allowed the whole file ends up waiting for it. Its part is
/// asked for again on a new connection, continuing from the bytes it already has.
///
/// "Slow" is only ever measured against what this very site has just shown it can do, so a slow
/// line or a site that is slow for everybody is left alone. And when new connections turn out no
/// better, the attempts get rarer by themselves.
struct PaceWatch {
    struct Line {
        /// One connection: a new request for the same part is a new line.
        var key: String
        var received: Int64
        var whole: Int64
        /// Asking again continues from the bytes that are here.
        var keeps: Bool
    }

    private static let window: TimeInterval = 6
    /// Hopeless from the start shows after this long; merely slow needs a little more.
    private static let firstSign: TimeInterval = 2.5
    private static let grownUp: TimeInterval = 4
    private static let memory: TimeInterval = 600
    private static let firstPatience: TimeInterval = 1
    private static let longestPatience: TimeInterval = 120

    private var seen: [String: [(at: TimeInterval, bytes: Int64)]] = [:]
    private var born: [String: (at: TimeInterval, bytes: Int64)] = [:]
    /// Pace of the parts that finished lately.
    private var finished: [(at: TimeInterval, rate: Double)] = []
    private var trial: (at: TimeInterval, old: Set<String>, rate: Double, won: Bool)?
    private var nextAt: TimeInterval = 0
    private var lastLook: TimeInterval = 0
    private var awakeSince: TimeInterval = 0
    private(set) var patience = Self.firstPatience
    /// Attempts in a row that brought nothing.
    private var misses = 0
    private var hasWon = false

    /// Once a second. Returns the lines to replace now.
    mutating func look(now: TimeInterval, lines: [Line]) -> [String] {
        if now - lastLook > 4 { seen = [:]; born = [:]; trial = nil; awakeSince = now }
        lastLook = now
        let keys = Set(lines.map(\.key))
        seen = seen.filter { keys.contains($0.key) }
        born = born.filter { keys.contains($0.key) }
        finished.removeAll { now - $0.at > Self.memory }
        for line in lines {
            if born[line.key] == nil { born[line.key] = (now, line.received) }
            seen[line.key, default: []].append((now, line.received))
            seen[line.key]?.removeAll { now - $0.at > Self.window }
        }

        var rates: [String: Double] = [:]
        for line in lines {
            guard let first = seen[line.key]?.first, now - first.at >= Self.firstSign - 0.6 else { continue }
            rates[line.key] = Double(max(0, line.received - first.bytes)) / (now - first.at)
        }

        if let running = trial {
            let better = running.won || rates.contains { !running.old.contains($0.key) && $0.value > max(5000, running.rate * 3) }
            if better {
                trial = nil; patience = Self.firstPatience; nextAt = now; misses = 0; hasWon = true
            } else if now - running.at >= Self.grownUp {
                // Where new connections have paid off before, bad luck a few times means little.
                trial = nil; misses += 1
                nextAt = hasWon && misses < 6 ? now : now + patience
                patience = min(patience * 1.6, hasWon && misses < 12 ? 6 : Self.longestPatience)
            }
        }
        guard trial == nil, now >= nextAt else { return [] }
        guard let best = reference(rates) else { return explore(now, lines, rates) }

        // What one connection would get if the line were shared evenly.
        let fair = best / Double(max(1, lines.count))
        let slow = lines.filter { line in
            guard let rate = rates[line.key] else { return false }
            let others = rates.filter { $0.key != line.key }.values.sorted()
            let middle = others.count >= 2 ? others[others.count / 2] : 0
            let young = now - (born[line.key]?.at ?? now) < Self.grownUp - 0.5
            guard rate < max(fair * 0.3, middle * 0.2) * (young ? 0.2 : 1) else { return false }
            let left = Double(max(0, line.whole - line.received))
            let stay = left / max(rate, 1)
            let again = (line.keeps ? left : Double(line.whole)) / max(fair, middle, 1) + 1.5
            return stay > 8 && stay > again * 3
        }
        guard !slow.isEmpty else { return [] }
        trial = (now, keys, slow.compactMap { rates[$0.key] }.max() ?? 0, false)
        return slow.map(\.key)
    }

    /// A part arrived on this line.
    mutating func arrived(_ key: String, bytes: Int64, now: TimeInterval) {
        // Parts handed over in one go after the app was away say nothing about speed.
        guard now - lastLook < 3, now - awakeSince > 5 else { return }
        let start = born[key]
        let rate = Double(max(0, bytes - (start?.bytes ?? 0))) / max(1, now - (start?.at ?? now))
        guard rate > 0 else { return }
        finished.append((now, rate))
        if finished.count > 60 { finished.removeFirst() }
        if let running = trial, !running.old.contains(key), rate > max(5000, running.rate * 3) { trial?.won = true }
    }

    /// Another network: what was measured before doesn't count any more.
    mutating func reset() { self = PaceWatch() }

    /// Nothing to compare with: every connection so far has been hopeless. One of them is asked
    /// again now and then, as long as that loses nothing.
    private mutating func explore(_ now: TimeInterval, _ lines: [Line], _ rates: [String: Double]) -> [String] {
        let hopeless = lines.filter { line in
            guard line.keeps, let rate = rates[line.key], rate < 40_000, now - (born[line.key]?.at ?? now) > 12 else { return false }
            return Double(line.whole - line.received) / max(rate, 1) > 45
        }
        guard hopeless.count == lines.count, let worst = hopeless.min(by: { rates[$0.key]! < rates[$1.key]! }) else { return [] }
        trial = (now, Set(lines.map(\.key)), rates[worst.key] ?? 0, false)
        return [worst.key]
    }

    /// The best this site has shown lately. A lucky part can set this too high: then new
    /// connections bring nothing and `patience` grows.
    private func reference(_ rates: [String: Double]) -> Double? {
        let known = finished.map(\.rate) + Array(rates.values)
        return known.max().flatMap { $0 > 60_000 ? $0 : nil }
    }
}

/// More connections, one at a time, on a site that once refused several together.
///
/// Many sites only refuse a burst, or were busy for a minute. Staying on two connections for the
/// rest of the day because of that throws most of the speed away. So while the app is open one
/// more is tried now and then; each one that is accepted stays, and a refusal means one fewer and
/// a longer pause before the next try. A site that names a time to wait is never tried again.
struct GentleClimb {
    private static let calm: TimeInterval = 45
    private(set) var allowed = 0
    private(set) var isClosed = false
    private var nextAt: TimeInterval?
    private var pause: TimeInterval = 20
    private var refusedAt: TimeInterval = -100
    private var fullSince: TimeInterval?

    /// Once a second. `delivering`: extra connections that are bringing bytes. `cap`: how many
    /// extra ones make up the normal number. True when the limit is evidently gone.
    mutating func tick(now: TimeInterval, delivering: Int, cap: Int) -> Bool {
        guard !isClosed, cap > 0 else { return false }
        allowed = min(allowed, cap)
        guard let next = nextAt else { nextAt = now + 5; return false }
        if allowed < cap {
            fullSince = nil
            if now >= next, delivering >= allowed { allowed += 1; nextAt = now + 3 }
            return false
        }
        // (Between two parts one or two are always just starting.)
        guard delivering * 2 >= cap else { fullSince = fullSince.map { _ in now }; return false }
        if fullSince == nil { fullSince = now }
        return now - (fullSince ?? now) >= Self.calm
    }

    mutating func refused(now: TimeInterval) {
        fullSince = nil
        // Answers from the same moment are one refusal.
        guard now - refusedAt > 2 else { return }
        refusedAt = now
        allowed = max(0, allowed - 1)
        nextAt = now + pause
        pause = min(pause * 2, 600)
    }

    mutating func close() { isClosed = true; allowed = 0 }
}
