// Fast checks of the engine parts that need no phone: joining (killed at random moments, full
// disk), Retry-After, and Turbo's decisions against simulated lines.
//   swiftc tools/engine-tests/main.swift Tanzeel/Core/{PartJoiner,ServerWait,TurboGovernor,Pace,SpeedGate}.swift -o t && ./t
import Foundation
#if canImport(Glibc)
import Glibc
#endif

func tr(_ ar: String, _ en: String) -> String { en }
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }

let fm = FileManager.default
struct Work {
    let folder: URL
    var file: URL { folder.appendingPathComponent("file") }
    var note: URL { folder.appendingPathComponent("note") }
    let sizes = [900_000, 1, 350_000, 700_123, 64_000, 1_200_000, 512, 800_000, 333_333, 450_000]
    var parts: [PartJoiner.Part] {
        sizes.enumerated().map { PartJoiner.Part(index: $0, url: folder.appendingPathComponent("\($0).part"), length: Int64($1)) }
    }
    var bytes: Data {
        var x: UInt64 = 7, out = Data(capacity: sizes.reduce(0, +))
        for _ in 0..<(sizes.reduce(0, +)) { x = x &* 6364136223846793005 &+ 1442695040888963407; out.append(UInt8(truncatingIfNeeded: x >> 33)) }
        return out
    }
    func lay(_ whole: Data) throws {
        try? fm.removeItem(at: folder); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var at = 0
        for part in parts { try whole.subdata(in: at..<(at + Int(part.length))).write(to: part.url); at += Int(part.length) }
    }
    func join(slow: Double = 0, every: Int64 = 1_000_000) throws {
        try PartJoiner.join(parts, into: file, note: note, commitEvery: every) { _ in if slow > 0 { usleep(UInt32(slow * 1e6)) } }
    }
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "join" {
    // The child that gets killed.
    do { try Work(folder: URL(fileURLWithPath: arguments[2])).join(slow: 0.02); exit(0) } catch { print("child:", error); exit(3) }
}

// MARK: Joining
do {
    let work = Work(folder: fm.temporaryDirectory.appendingPathComponent("join-\(getpid())"))
    let whole = work.bytes
    try work.lay(whole); try work.join()
    check(try Data(contentsOf: work.file) == whole, "join: bytes are right")
    check(work.parts.allSatisfy { !fm.fileExists(atPath: $0.url.path) }, "join: parts are gone afterwards")
    try work.join()
    check(try Data(contentsOf: work.file) == whole, "join: running it again on a finished file changes nothing")

    var kills = 0, bad = 0, carriedOn = 0
    for round in 0..<60 {
        try work.lay(whole)
        while true {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: arguments[0]); child.arguments = ["join", work.folder.path]
            try child.run()
            let patience = Double((round * 7919 + kills * 104729) % 260) / 1000
            let end = Date().addingTimeInterval(patience)
            while child.isRunning, Date() < end { usleep(1000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); kills += 1
                let have = PartJoiner.checkpoint(note: work.note, file: work.file, plan: nil)
                if (have?.joined ?? 0) > 1 { carriedOn += 1 }
                // Nothing may be lost: every part is either in the file for good or still there.
                for (i, part) in work.parts.enumerated() where i >= (have?.joined ?? 0) && !fm.fileExists(atPath: part.url.path) { bad += 1 }
            } else { if child.terminationStatus != 0 { bad += 1 }; break }
        }
        if try Data(contentsOf: work.file) != whole { bad += 1 }
    }
    check(bad == 0 && kills > 60 && carriedOn > 10, "join: killed \(kills) times (\(carriedOn) after a note), always finished right, bad=\(bad)")

    try work.lay(whole)
    struct Stop: Error {}
    try? PartJoiner.join(work.parts, into: work.file, note: work.note, commitEvery: 1_000_000) { if $0 == 6 { throw Stop() } }
    var other = work.parts; other.swapAt(8, 9)
    check(PartJoiner.checkpoint(note: work.note, file: work.file, plan: PartJoiner.plan(other)) == nil, "join: a note from another plan isn't used")
    try fm.removeItem(at: work.parts[9].url)
    do { try work.join(); check(false, "join: a missing part is noticed") }
    catch { check(error as? PartJoiner.JoinError == .missing(9), "join: a missing part is noticed") }
    try whole.suffix(work.sizes[9]).write(to: work.parts[9].url); try work.join()
    check(try Data(contentsOf: work.file) == whole, "join: carries on once the part is back")

    if let small = ProcessInfo.processInfo.environment["SMALL_DISK"] {
        // A really full disk: the parts, the note and nothing more fit.
        let tight = Work(folder: URL(fileURLWithPath: small).appendingPathComponent("w"))
        try tight.lay(whole)
        let filler = URL(fileURLWithPath: small).appendingPathComponent("filler")
        fm.createFile(atPath: filler.path, contents: nil)
        let handle = try FileHandle(forWritingTo: filler)
        while (try? handle.write(contentsOf: Data(count: 4096))) != nil {}
        try handle.close()
        var said: Error?
        do { try tight.join() } catch { said = error }
        let left = tight.parts.enumerated().filter { fm.fileExists(atPath: $1.url.path) }.count
        let joined = PartJoiner.checkpoint(note: tight.note, file: tight.file, plan: nil)?.joined ?? 0
        check(said != nil && left + joined >= tight.parts.count, "join: full disk stops it (\(said.map { "\(($0 as NSError).code)" } ?? "-")), nothing lost: \(joined) joined + \(left) parts")
        try fm.removeItem(at: filler); try tight.join()
        check(try Data(contentsOf: tight.file) == whole, "join: finishes once there is room")
    }
    try? fm.removeItem(at: work.folder)
} catch { check(false, "join threw \(error)") }

// MARK: Retry-After
let now = Date(timeIntervalSince1970: 1_790_000_000)
check(RetryAfter.seconds("120") == 120, "wait: seconds")
check(RetryAfter.seconds("Wed, 21 Oct 2026 07:28:30 GMT", serverDate: "Wed, 21 Oct 2026 07:28:00 GMT", now: now) == 30, "wait: date on the server's clock")
check(RetryAfter.seconds("Wed, 21 Oct 2026 07:28:00 GMT", serverDate: "Wed, 21 Oct 2026 07:28:30 GMT") == nil, "wait: a date in the past is no wait")
check(RetryAfter.seconds("999999") == 3600 && RetryAfter.seconds("soon") == nil && RetryAfter.seconds(nil) == nil && RetryAfter.seconds("-5") == nil && RetryAfter.seconds("nan") == nil, "wait: nonsense and very long waits")

// MARK: Turbo
struct Line { var perConnection: Double; var total: Double; var noise: Double = 0; var background = 8.0 }
func run(_ line: Line, seconds: Int, seed: UInt64 = 1, governor: inout TurboGovernor, from: Int = 0, work: Double = 99) -> (at: [Int], bytes: Double) {
    var useful = Double(from) * 1e6, x = seed, history: [Int] = [], running = 0.0, done = 0.0
    for second in from..<(from + seconds) {
        x = x &* 6364136223846793005 &+ 1442695040888963407
        let shake = 1 + line.noise * (Double(x >> 40) / Double(1 << 24) * 2 - 1)
        let want = min(work, Double(governor.allowed)) // `work`: parts left that nobody fetches yet
        running = want >= running ? want : max(want, running - 2) // running copies finish first
        let speed = min(line.total, (line.background + running) * line.perConnection) * shake
        useful += speed; done += speed
        governor.tick(now: Double(second) + 100, useful: Int64(useful), wasted: 0, running: Int(running))
        history.append(governor.allowed)
    }
    return (history, done)
}
var g = TurboGovernor()
var r = run(Line(perConnection: 90_000, total: 1e9), seconds: 60, governor: &g)
check(r.at.last == 16 && (r.at.firstIndex(of: 16) ?? 99) < 25, "turbo: slow connections → all 16, after \(r.at.firstIndex(of: 16) ?? -1) s")
g = TurboGovernor(); r = run(Line(perConnection: 90_000, total: 700_000), seconds: 300, governor: &g)
check(Double(r.at.reduce(0, +)) / 300 < 2, "turbo: full line → average \(Double(r.at.reduce(0, +)) / 300) extra")
g = TurboGovernor(); r = run(Line(perConnection: 90_000, total: 1_150_000), seconds: 300, governor: &g)
check((3...9).contains(Double(r.at.reduce(0, +)) / 300), "turbo: line full with 5 extra → average \(Double(r.at.reduce(0, +)) / 300)")
var gained: [Double] = [], extras: [Double] = []
for seed in 1...40 {
    g = TurboGovernor(); r = run(Line(perConnection: 90_000, total: 1e9, noise: 0.15), seconds: 120, seed: UInt64(seed), governor: &g)
    gained.append(r.bytes / (120 * 24 * 90_000))
    g = TurboGovernor(); r = run(Line(perConnection: 90_000, total: 700_000, noise: 0.15), seconds: 300, seed: UInt64(seed), governor: &g)
    extras.append(Double(r.at.reduce(0, +)) / 300)
}
check(gained.reduce(0, +) / 40 > 0.8, "turbo: shaky slow connections → \(Int(gained.reduce(0, +) / 40 * 100)) % of the best possible (worst \(Int(gained.min()! * 100)) %)")
check(extras.reduce(0, +) / 40 < 5, "turbo: shaky full line → average \(extras.reduce(0, +) / 40) extra")
g = TurboGovernor(); r = run(Line(perConnection: 90_000, total: 1e9), seconds: 60, governor: &g, work: 4)
check(r.at.min()! >= 4, "turbo: a small file keeps the four that help")
g = TurboGovernor(); _ = run(Line(perConnection: 90_000, total: 1e9), seconds: 40, governor: &g)
g.refused(now: 141); check(g.allowed == 12, "turbo: one refusal → fewer")
r = run(Line(perConnection: 90_000, total: 1e9), seconds: 50, governor: &g, from: 42)
check(r.at.max()! <= 12, "turbo: no more for a minute after a refusal")

// MARK: Pace: crawling connections on a bad link
/// A site where each new connection gets its own speed. Returns the time a file took.
struct Road { var lanes: Int; var fly = 2_500_000.0; var crawl = 16_000.0; var share = 0.29; var line = 6e6; var shared: Double? = nil; var keeps = true }
func drive(_ road: Road, parts: Int, size: Double = 6e6, watch: Bool, seed: UInt64) -> (seconds: Int, replaced: Int, crawling: Double) {
    var x = seed &* 7919 &+ 3; func roll() -> Double { x = x &* 6364136223846793005 &+ 1442695040888963407; return Double(x >> 40) / Double(1 << 24) }
    struct Going { var part: Int; var key: Int; var speed: Double }
    var have = [Double](repeating: 0, count: parts), open = Array(0..<parts), going: [Going] = [], next = 0, pace = PaceWatch(), replaced = 0, low = 0
    let mean = Double(parts) * size
    for second in 1...20_000 {
        let now = Double(second) + 50
        while going.count < road.lanes, !open.isEmpty {
            next += 1; going.append(Going(part: open.removeFirst(), key: next, speed: roll() < road.share ? road.fly : road.crawl))
        }
        if going.isEmpty { return (second, replaced, Double(low) / Double(second)) }
        var total = going.reduce(0) { $0 + $1.speed }
        if let shared = road.shared, second > 6 { total = shared }
        let scale = min(1, road.line / max(1, total)); var got = 0.0
        for i in going.indices {
            let speed = road.shared != nil && second > 6 ? road.shared! / Double(going.count) : going[i].speed * scale
            let add = min(speed, size - have[going[i].part]); have[going[i].part] += add; got += add
        }
        if got < 150_000 { low += 1 }
        for one in going where have[one.part] >= size { pace.arrived("\(one.key)", bytes: Int64(size), now: now) }
        going.removeAll { have[$0.part] >= size }
        if watch {
            let slow = Set(pace.look(now: now, lines: going.map { .init(key: "\($0.key)", received: Int64(have[$0.part]), whole: Int64(size), keeps: road.keeps) }))
            for one in going where slow.contains("\(one.key)") { open.insert(one.part, at: 0); replaced += 1; if !road.keeps { have[one.part] = 0 } }
            going.removeAll { slow.contains("\($0.key)") }
        }
    }
    _ = mean
    return (20_000, replaced, 1)
}
func average(_ road: Road, parts: Int, size: Double = 6e6, watch: Bool) -> (seconds: Double, replaced: Double, crawling: Double) {
    let all = (1...30).map { drive(road, parts: parts, size: size, watch: watch, seed: UInt64($0)) }
    return (Double(all.reduce(0) { $0 + $1.seconds }) / 30, Double(all.reduce(0) { $0 + $1.replaced }) / 30, all.reduce(0) { $0 + $1.crawling } / 30)
}
for (name, road, least) in [("two connections", Road(lanes: 2), 8.0), ("eight connections", Road(lanes: 8), 3.0), ("one connection", Road(lanes: 1), 8.0),
                            ("two, nothing can be continued", Road(lanes: 2, keeps: false), 6.0), ("two, one in ten flies", Road(lanes: 2, share: 0.1), 3.0)] {
    let before = average(road, parts: 60, watch: false), after = average(road, parts: 60, watch: true)
    check(before.seconds / after.seconds > least, "pace: \(name): \(Int(before.seconds)) s → \(Int(after.seconds)) s, crawling \(Int(before.crawling * 100)) % → \(Int(after.crawling * 100)) % of the time, \(Int(after.replaced)) replaced")
}
var steady = average(Road(lanes: 8, fly: 90_000, crawl: 90_000), parts: 40, size: 2e6, watch: true)
check(steady.replaced == 0, "pace: a site that is slow for everybody is left alone (\(steady.replaced))")
steady = average(Road(lanes: 8, fly: 90_000, crawl: 60_000, share: 0.5), parts: 40, size: 2e6, watch: true)
check(steady.replaced == 0, "pace: a bit slower isn't crawling (\(steady.replaced))")
steady = average(Road(lanes: 8, fly: 2e6, crawl: 2e6, line: 1e6), parts: 40, watch: true)
check(steady.replaced == 0, "pace: a full line shared by eight is left alone (\(steady.replaced))")
let empty = average(Road(lanes: 4, fly: 2e6, crawl: 2e6, shared: 60_000), parts: 12, size: 4e6, watch: true)
check(empty.replaced < 40, "pace: when a new connection never helps, the attempts get rare: \(Int(empty.replaced)) in \(Int(empty.seconds)) s")

// MARK: Climbing back from two connections
/// `limit(second)`: how many connections the site takes at that moment, two of them being ours already.
func climb(seconds: Int, cap: Int = 6, limit: (Int) -> Int) -> (allowed: [Int], refusals: Int, free: Int?) {
    var c = GentleClimb(), refusals = 0, delivering = 0, history: [Int] = [], free: Int?
    for s in 0..<seconds {
        if c.tick(now: Double(s) + 100, delivering: delivering, cap: cap), free == nil { free = s }
        if 2 + c.allowed > limit(s) { refusals += 1; c.refused(now: Double(s) + 100) }
        delivering = min(c.allowed, max(0, limit(s) - 2)); history.append(c.allowed)
    }
    return (history, refusals, free)
}
var up = climb(seconds: 200) { _ in 8 }
check((up.allowed.firstIndex(of: 6) ?? 999) < 30 && (up.free ?? 999) < 90, "climb: no limit any more → all of them after \(up.allowed.firstIndex(of: 6) ?? -1) s, limit forgotten after \(up.free ?? -1) s")
up = climb(seconds: 3600) { _ in 2 }
check(up.refusals <= 10 && up.free == nil, "climb: a real limit of two → \(up.refusals) refusals in an hour")
up = climb(seconds: 600) { _ in 5 }
check(up.allowed.last! >= 2 && up.refusals < 8 && up.free == nil, "climb: takes five → stays at \(2 + up.allowed.last!), \(up.refusals) refusals in ten minutes")
up = climb(seconds: 300) { $0 < 60 ? 2 : 8 }
check(up.allowed.last! == 6, "climb: busy for a minute → back to all of them")
var shut = GentleClimb(); _ = shut.tick(now: 1, delivering: 0, cap: 6); shut.close()
check((2...500).allSatisfy { !shut.tick(now: Double($0), delivering: 0, cap: 6) } && shut.allowed == 0, "climb: a site that named a time is never tried again")

// MARK: Speed limit
/// A line of `line` bytes/s; whatever is open reads at full speed, and `late` bytes per opening
/// arrive after it was closed. Returns the average and the most in any ten seconds.
func limited(_ limit: Double, line: Double, late: Double = 0, gulp: Double = 0, seconds: Int = 300) -> (average: Double, worst: Double, opens: Int, longest: Double) {
    var gate = SpeedGate(limit: limit), open = true, waiting = 0.0, held = 0.0, got: [Double] = [], opens = 0, closed = 0.0, longest = 0.0
    for i in 0..<(seconds * 5) {
        var arrived = 0.0
        if open { arrived = line * 0.2 + waiting; waiting = 0 }
        if gulp > 0 { held += arrived; arrived = 0; if held >= gulp { arrived = held; held = 0 } } // counted only in big pieces
        got.append(arrived)
        let next = gate.tick(now: Double(i) * 0.2, arrived: Int64(arrived))
        if open, !next { waiting += late }
        if next, !open { opens += 1 }
        closed = next ? 0 : closed + 0.2; longest = max(longest, closed); open = next
    }
    var worst = 0.0
    for i in stride(from: 50, to: got.count, by: 1) { worst = max(worst, got[(i - 50)..<i].reduce(0, +) / 10) }
    return (got.dropFirst(50).reduce(0, +) / Double(seconds - 10), worst, opens, longest)
}
let mb = 1_048_576.0
for (limit, line) in [(0.1, 6.0), (0.25, 6), (0.5, 6), (1, 6), (1, 40), (5, 40)] {
    let one = limited(limit * mb, line: line * mb)
    check(abs(one.average / (limit * mb) - 1) < 0.05 && one.worst < limit * mb * 1.6 + line * mb * 0.02, String(format: "limit: %.2f MB/s on a %.0f MB/s line → %.2f on average, %.2f in the fastest ten seconds, closed for %.1f s at most", limit, line, one.average / mb, one.worst / mb, one.longest))
}
var flow = limited(1 * mb, line: 6 * mb, late: 2 * mb)
check(abs(flow.average / mb - 1) < 0.06, String(format: "limit: two late megabytes after every closing are counted too: %.2f", flow.average / mb))
flow = limited(1 * mb, line: 6 * mb, gulp: 6 * mb)
check(abs(flow.average / mb - 1) < 0.12, String(format: "limit: seen only in pieces of 6 MB: %.2f", flow.average / mb))
flow = limited(1 * mb, line: 0.4 * mb)
check(abs(flow.average / mb - 0.4) < 0.01 && flow.opens == 0, "limit: a line slower than the limit is never held back")
var rest = SpeedGate(limit: mb); _ = rest.tick(now: 0, arrived: 0); _ = rest.tick(now: 500, arrived: 0)
check(!rest.tick(now: 500.2, arrived: Int64(1.3 * mb)), "limit: a long pause saves up no more than a second")
_ = rest.tick(now: 501, arrived: 400 << 20); check((1...30).contains { rest.tick(now: 501 + Double($0), arrived: 0) }, "limit: an odd count can't stop everything for long")
var wide = LimitWidth(limit: mb, usual: 8); check(wide.lane == 1 && LimitWidth(limit: 2 * mb, usual: 8).lane == 2 && LimitWidth(limit: 10 * mb, usual: 8).lane == 0, "limit: one, two or all connections")
var widened: [Int] = []; for s in 0..<60 where wide.tick(now: Double(s), speed: 0.1 * mb, limit: mb, wasClosed: false) { widened.append(s) }
check(widened.count == 1 && wide.lane == 0, "limit: a site that is slow per connection gets more of them, after \(widened) s")
// A slow start took it to all eight; each brings 4 MB/s, so for 2 MB/s the gate is open a sixteenth of the time.
var back = LimitWidth(limit: 2 * mb, usual: 8); var steps: [Int] = []
for s in 0..<20 where back.tick(now: Double(s), speed: 0.5 * mb, limit: 2 * mb, wasClosed: false) { steps.append(back.lane) }
for s in 20..<200 {
    let share = 2.0 / (4.0 * Double(back.lane == 0 ? 8 : back.lane))
    for k in 0..<5 { back.saw(isOpen: Double((s * 5 + k) % 100) < share * 100) }
    if back.tick(now: Double(s), speed: 2 * mb, limit: 2 * mb, wasClosed: true) { steps.append(back.lane) }
}
check(steps == [0, 2], "limit: more connections than it needs are given back, and it settles: \(steps)")
var flood = LimitWidth(limit: 2 * mb, usual: 8), jumps: [Int] = []
for s in 0..<30 { if flood.tick(now: Double(s), speed: 0.5 * mb, limit: 2 * mb, wasClosed: false, flooded: flood.lane == 0) { jumps.append(flood.lane) } }
check(jumps == [0, 2], "limit: flooded by too many connections, back to the first number at once: \(jumps)")
var full = LimitWidth(limit: 10 * mb, usual: 8), moved = 0
for s in 0..<200 { for _ in 0..<5 { full.saw(isOpen: true) }; if full.tick(now: Double(s), speed: 6 * mb, limit: 10 * mb, wasClosed: false) { moved += 1 } }
check(moved == 0, "limit: a line slower than the limit keeps its connections")
var single = LimitWidth(limit: 2 * mb, usual: 1), told = 0
for s in 0..<100 { single.saw(isOpen: true); if single.tick(now: Double(s), speed: 0.2 * mb, limit: 2 * mb, wasClosed: false) { told += 1 } }
check(told == 0, "limit: never more than the person's own number")
var some = LimitWidth(limit: mb, usual: 8); for s in 0..<30 { _ = some.tick(now: Double(s), speed: (some.lane == 1 ? 0.55 : 1.1) * mb, limit: mb, wasClosed: false) }
check(some.lane == 2, "limit: two connections where two are enough")
check(LimitWidth.fewer(0, 1) == 1 && LimitWidth.fewer(2, 0) == 2 && LimitWidth.fewer(1, 2) == 1 && LimitWidth.fewer(0, 0) == 0, "limit: the smaller number of connections counts")

print(failures == 0 ? "ALL GOOD" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
