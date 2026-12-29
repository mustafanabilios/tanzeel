// Tests of the RAR reader (Linux or Mac): tools/archive/rartest.sh
import Foundation
#if canImport(Glibc)
import Glibc
#endif
setlocale(LC_ALL, "C.UTF-8")
func tr(_ ar: String, _ en: String) -> String { en }
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
let root = URL(fileURLWithPath: CommandLine.arguments[1]), files = FileManager.default
let out = files.temporaryDirectory.appendingPathComponent("rar-out"); try? files.removeItem(at: out)

func open(_ name: String, _ password: String? = nil, in folder: URL = root) -> Result<RarArchive, Error> {
    Result { try RarArchive(url: folder.appendingPathComponent(name + ".rar"), password: password) }
}
func failure<T>(_ r: Result<T, Error>) -> ArchiveFailure? { if case .failure(let e) = r { return e as? ArchiveFailure }; return nil }
/// Takes entries out by name; returns path → content or failure.
func take(_ rar: RarArchive, _ paths: [String], _ password: String? = nil, to name: String, stopAfter: Int64 = .max) -> (got: [String: Data], bad: [String: ArchiveFailure], calls: Int, last: ArchiveProgress) {
    var got: [String: Data] = [:], bad: [String: ArchiveFailure] = [:], calls = 0, last = ArchiveProgress()
    let wanted = paths.compactMap { path in rar.entries.firstIndex { $0.path == path } }
    let folder = out.appendingPathComponent(name)
    rar.unpack(wanted, password: password, place: { rar.entries[$0].parts.reduce(folder) { $0.appendingPathComponent($1) } },
               progress: { last = $0 }, finished: { index, result in
        calls += 1
        switch result {
        case .success(let url): got[rar.entries[index].path] = try? Data(contentsOf: url)
        case .failure(let error): bad[rar.entries[index].path] = error as? ArchiveFailure
        }
    }, isCancelled: { last.bytes >= stopAfter })
    return (got, bad, calls, last)
}
func names(_ r: RarArchive) -> [String] { r.entries.map(\.path) }
func onDisk(_ name: String) -> [String] {
    (files.enumerator(atPath: out.appendingPathComponent(name).path)?.allObjects as? [String] ?? []).sorted()
}

for name in ["rar3-solid", "rar5-solid", "rar5-crc", "rar5-blake"] {
    let rar = try open(name).get()
    let one = take(rar, ["stest2.txt"], to: name)
    check(names(rar) == ["stest1.txt", "stest2.txt"] && one.got["stest2.txt"]?.count == 2048 && onDisk(name) == ["stest2.txt"], "\(name): the second file alone, solid=\(rar.isSolid)")
    check(rar.isSolid == name.contains("solid") && rar.work(for: [1]) == (rar.isSolid ? 4096 : 2048) && one.last.bytes == rar.work(for: [1]), "\(name): progress reaches \(one.last.bytes)")
}
let sub = try open("rar5-subdirs").get()
let odd = take(sub, ["sub/üȵĩöḋè/file.txt", "sub/with space/long fn.txt"], to: "sub")
check(odd.got.count == 2 && onDisk("sub").filter { $0.hasSuffix(".txt") }.count == 2, "folders, spaces and accents: \(onDisk("sub"))")
let letters = try open("unicode").get()
check(names(letters) == ["уииоотивл.txt", "𝐀𝐁𝐁𝐂.txt"], "names in other alphabets: \(names(letters))")
let twins = try open("rar5-dups").get(), pair = take(twins, ["stest3.txt", "stest9.txt"], to: "dups")
check(twins.entries.count == 9 && pair.got["stest3.txt"]?.count == 2048 && pair.got["stest3.txt"] == pair.got["stest9.txt"], "a file stored once and listed nine times")
let evil = try open("rar5-evil-symlink-traversal").get(), trap = take(evil, names(evil), to: "evil/in")
check(names(evil) == ["up/pwned.txt"] && onDisk("evil") == ["in", "in/up", "in/up/pwned.txt"] && trap.bad.isEmpty, "a link that leads outside is ignored: \(onDisk("evil"))")

for name in ["rar3-vols", "rar5-vols"] {
    let first = try open(name + ".part1").get(), later = try open(name + ".part3").get()
    let big = take(later, ["vols/bigfile.txt"], to: name)
    check(names(first) == ["vols/bigfile.txt", "vols/smallfile.txt"] && names(later) == names(first) && later.first.lastPathComponent == name + ".part1.rar", "\(name): any part opens the whole archive")
    check(big.got["vols/bigfile.txt"]?.count == 205_000, "\(name): a file that runs through all parts")
}
check(names(try open("rar3-old").get()).count == 2, "parts named .r00, .r01")
let alone = files.temporaryDirectory.appendingPathComponent("rar-alone"); try? files.removeItem(at: alone)
try files.createDirectory(at: alone, withIntermediateDirectories: true)
for part in ["part1", "part3"] { try files.copyItem(at: root.appendingPathComponent("rar5-vols.\(part).rar"), to: alone.appendingPathComponent("x.\(part).rar")) }
check(failure(open("x.part1", in: alone)) == .missingPart("x.part2.rar"), "a missing part is named: \(failure(open("x.part1", in: alone)).map { "\($0)" } ?? "-")")
try files.removeItem(at: alone.appendingPathComponent("x.part1.rar"))
check(failure(open("x.part3", in: alone)) == .missingPart("x.part1.rar"), "… also the first one")

let locked = try open("rar5-psw").get()
check(locked.entries.allSatisfy(\.isEncrypted), "RAR 5 with a password: names are visible")
check(take(locked, ["stest2.txt"], to: "p0").bad["stest2.txt"] == .needsPassword, "… asks for it")
let wrong = take(locked, names(locked), "wrong", to: "p1")
check(wrong.bad.count == 2 && wrong.bad.values.allSatisfy { $0 == .wrongPassword } && wrong.calls == 2 && onDisk("p1").isEmpty, "… says it's wrong, leaves nothing: \(wrong.bad)")
check(take(locked, names(locked), "password", to: "p2").got.values.map(\.count) == [2048, 2048], "… opens with the right one")
check(failure(open("rar5-hpsw")) == .needsPassword && failure(open("rar5-hpsw", "wrong")) == .wrongPassword && (try? open("rar5-hpsw", "password").get().entries.count) == 2, "RAR 5 with hidden names")
check(failure(open("rar3-comment-hpsw")) == .needsPassword && failure(open("rar3-comment-hpsw", "wrong")) == .wrongPassword && (try? open("rar3-comment-hpsw", "password").get().entries.count) == 2, "RAR 4 with hidden names")
let old = try open("rar3-psw").get()
check(take(old, names(old), "wrong", to: "p3").bad.values.first == .wrongPassword && take(old, names(old), "test", to: "p4").got.values.first?.count == 35, "RAR 4 with a password")

let bad = try open("corrupted").get()
check(take(bad, names(bad), to: "bad").bad.values.first == .corrupt && onDisk("bad").isEmpty, "a damaged file is noticed, nothing is left")
check(take(try open("rar5-crc").get(), ["stest1.txt"], to: "after").got.count == 1, "… and the next archive is fine")
let stopped = take(try open("rar3-vols.part1").get(), ["vols/bigfile.txt", "vols/smallfile.txt"], to: "stop", stopAfter: 1)
check(stopped.bad.count == 2 && stopped.bad.values.allSatisfy { $0 == .cancelled } && !onDisk("stop").contains { $0.contains("txt") || $0.contains("unzipping") }, "stopping in the middle leaves nothing: \(onDisk("stop"))")

// Rubbish: an error is fine, a crash isn't.
var random = SystemRandomNumberGenerator(), survived = 0
let fuzz = files.temporaryDirectory.appendingPathComponent("rar-fuzz"); try? files.removeItem(at: fuzz); try files.createDirectory(at: fuzz, withIntermediateDirectories: true)
for name in ["rar3-solid", "rar5-solid", "rar5-dups", "rar5-psw", "rar5-subdirs", "rar3-comment-hpsw"] {
    let good = try Data(contentsOf: root.appendingPathComponent(name + ".rar"))
    for i in 0..<100 {
        var broken = good
        for _ in 0...Int.random(in: 0..<12, using: &random) { broken[Int.random(in: 8..<broken.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
        if i % 5 == 0 { broken = broken.prefix(Int.random(in: 8..<broken.count, using: &random)) }
        try broken.write(to: fuzz.appendingPathComponent("x.rar"))
        if let rar = try? open("x", "password", in: fuzz).get() { survived += 1; _ = take(rar, names(rar), "password", to: "fuzz\(name)\(i)") }
    }
}
check(true, "600 damaged archives, \(survived) could still be listed, no crash")
print(failures == 0 ? "ALL GOOD" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
