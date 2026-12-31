// Tests of the ZIP reader on a Mac: swiftc tools/archive/main.swift Tanzeel/Files/{ArchiveReader,ZipArchive}.swift -o t && ./t <folder from make.py>
import Foundation
func tr(_ ar: String, _ en: String) -> String { en }
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
let root = URL(fileURLWithPath: CommandLine.arguments[1]), files = FileManager.default
let out = root.appendingPathComponent("out"); try? files.removeItem(at: out)
func open(_ name: String) -> Result<ZipArchive, Error> { Result { try ZipArchive(url: root.appendingPathComponent(name)) } }
func take(_ zip: ZipArchive, _ index: Int, _ to: String, cancel: Bool = false) -> Result<URL, Error> {
    var said: Result<URL, Error> = .failure(ArchiveFailure.notArchive)
    zip.unpack([index], password: nil, place: { _ in out.appendingPathComponent(to) }, progress: { _ in }, finished: { said = $1 }, isCancelled: { cancel })
    return said
}
func take(_ zip: ZipArchive, _ path: String, _ to: String, cancel: Bool = false) -> Result<URL, Error> {
    zip.entries.firstIndex { $0.path == path }.map { take(zip, $0, to, cancel: cancel) } ?? .failure(ArchiveFailure.notArchive)
}
func failure<T>(_ r: Result<T, Error>) -> ArchiveFailure? { if case .failure(let e) = r { return e as? ArchiveFailure }; return nil }
func same(_ r: Result<URL, Error>, _ name: String) -> Bool { (try? Data(contentsOf: r.get())) == (try? Data(contentsOf: root.appendingPathComponent(name))) }
func leftovers() -> [String] { (files.enumerator(atPath: out.path)?.allObjects as? [String] ?? []).filter { $0.contains("unzipping") } }

let mixed = try open("mixed.zip").get()
check(mixed.entries.map(\.path) == ["كتاب/الفصل الأول.txt", "photos/2026/a.bin", "photos/2026/b.bin", "photos/empty", "zero.txt"], "list: names, folders, Arabic, nothing of macOS's own: \(mixed.entries.count)")
check(mixed.entries[3].isFolder && !mixed.entries[4].isFolder, "list: an empty folder and an empty file")
check(same(take(mixed, "كتاب/الفصل الأول.txt", "1.txt"), "chapter.txt"), "one deflated file, identical")
check(same(take(mixed, "photos/2026/a.bin", "x/y/a.bin"), "a.bin"), "one stored file, identical")
check(same(take(mixed, "photos/2026/b.bin", "x/y/b.bin"), "a.bin"), "deflated noise, identical")
check((try? Data(contentsOf: take(mixed, "zero.txt", "zero.txt").get()))?.isEmpty == true, "an empty file")
let made = files.enumerator(atPath: out.path)?.allObjects.count ?? 0
check(made == 6, "only what was asked for is unpacked: \(made) items")
check(failure(take(mixed, "photos/2026/a.bin", "stopped.bin", cancel: true)) == .cancelled && !files.fileExists(atPath: out.appendingPathComponent("stopped.bin").path), "stopping leaves nothing behind")
let began = Date(), big = try open("zip64.zip").get(), took = Date().timeIntervalSince(began)
check(big.entries.count == 70_001, "ZIP64 with \(big.entries.count) entries, listed in \(Int(took * 1000)) ms")
check(same(take(big, "big/text.txt", "64.txt"), "chapter.txt"), "ZIP64 entry, identical")
check((try? String(contentsOf: take(big, "many/69/69999.txt", "last.txt").get(), encoding: .utf8)) == "69999", "the last of 70,000")
let evil = try open("evil.zip").get()
check(Array(evil.entries.map(\.path).prefix(3)) == ["outside.txt", "abs/inside.txt", "win/dir/file.txt"], "nothing leads outside")
let long = evil.entries.last?.path ?? ""
check(long.hasSuffix(".pdf") && long.utf8.count <= 240 && (try? String(contentsOf: take(evil, long, long).get(), encoding: .utf8)) == "long", "a name of 600 bytes is shortened: \(long.utf8.count)")
check(failure(take(try open("damaged.zip").get(), "photos/2026/a.bin", "bad.bin")) == .corrupt, "one wrong bit is noticed")
check(same(take(try open("damaged.zip").get(), "photos/2026/b.bin", "good.bin"), "a.bin"), "… and the other files still come out")
check(failure(take(try open("bomb.zip").get(), "photos/2026/b.bin", "bomb.bin")) == .corrupt, "bigger than it says: stopped")
check(failure(take(try open("locked.zip").get(), "photos/2026/b.bin", "l.bin")) == .encrypted, "locked entry says so")
check(same(take(try open("locked.zip").get(), "photos/2026/a.bin", "unlocked.bin"), "a.bin"), "… and its neighbour comes out")
check(failure(take(try open("deflate64.zip").get(), "photos/2026/b.bin", "d.bin")) == .unsupported, "unknown method says so")
check(failure(open("cut.zip")) == .notArchive && failure(open("text.zip")) == .notArchive, "half an archive, and no archive")
check(leftovers().isEmpty, "no half files left: \(leftovers())")
var opened = 0
for i in 0..<300 { if let zip = try? open("fuzz\(i).zip").get() { opened += 1; for n in zip.entries.indices.prefix(8) { _ = take(zip, n, "fuzz\(i)-\(n)") } } }
check(true, "300 damaged archives, \(opened) could still be listed, no crash")
print(failures == 0 ? "ALL GOOD" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)
