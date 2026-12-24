// Fast checks of the engine parts that need no phone: joining (killed at random moments, full
// disk), Retry-After, and Turbo's decisions against simulated lines.
//   swiftc tools/engine-tests/main.swift Tanzeel/Core/{PartJoiner,ServerWait,TurboGovernor}.swift -o t && ./t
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
print(failures == 0 ? "ALL GOOD" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
