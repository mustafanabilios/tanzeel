import Foundation
import UnRAR
#if os(iOS)
import os
#endif

/// Reads a RAR (RAR 2.9 to 7) through the UnRAR library: lists it, and takes out single files.
/// Several parts, passwords and solid archives included.
struct RarArchive: ArchiveReader {
    /// What the library needs to know about an entry.
    private struct Source: Sendable {
        var index: Int
        var dictionary: UInt64
        /// The same content as another entry, which is where the bytes are.
        var copyOf: Int?
    }

    let entries: [ArchiveEntry]
    let isSolid: Bool
    let takesPassword = true
    /// The first part, where every pass begins.
    let first: URL
    private let sources: [Source]
    /// Sizes of all entries in the archive's own order, for the way to a file in a solid archive.
    private let sizes: [Int64]

    /// The library keeps some of its state in globals: one pass at a time.
    private static let one = NSLock()

    static func looksLikeRar(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 6)) == Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])
    }

    init(url: URL, password: String?) throws {
        var list = Listing(), info = tz_rar_info()
        var first = url
        var result = Self.walk(url, password, &info, &list)
        if info.is_volume != 0, info.is_first_volume == 0, let start = Self.firstPart(of: url), start != url {
            // A later part was opened: the archive begins at the first one.
            guard FileManager.default.fileExists(atPath: start.path) else { throw ArchiveFailure.missingPart(start.lastPathComponent) }
            first = start
            list = Listing()
            info = tz_rar_info()
            result = Self.walk(first, password, &info, &list)
        }
        if let failure = Self.failure(result, missing: list.missing, isLocked: info.has_locked_names != 0, hasPassword: password?.isEmpty == false) { throw failure }
        self.first = first
        isSolid = info.is_solid != 0
        sizes = list.raw.map { max(0, $0.size) }

        var byName: [String: Int] = [:]
        for raw in list.raw where raw.link == 0 && !raw.isFolder && byName[raw.path] == nil { byName[raw.path] = raw.index }
        var entries: [ArchiveEntry] = [], sources: [Source] = []
        for raw in list.raw {
            // Links to other places have no content of their own.
            guard raw.link == 0 || raw.link >= 4, let parts = ArchiveEntry.parts(of: Self.readable(raw.path)) else { continue }
            let origin = raw.link >= 4 ? byName[raw.target] : nil
            if raw.link >= 4, origin == nil { continue }
            entries.append(ArchiveEntry(parts: parts, isFolder: raw.isFolder, size: max(0, raw.size),
                                        modified: raw.modified > 0 ? Date(timeIntervalSince1970: TimeInterval(raw.modified)) : nil,
                                        isEncrypted: raw.isEncrypted || (origin.map { list.raw[$0].isEncrypted } ?? false)))
            sources.append(Source(index: raw.index, dictionary: origin.map { list.raw[$0].dictionary } ?? raw.dictionary, copyOf: origin))
        }
        self.entries = entries
        self.sources = sources
    }

    // MARK: - Taking files out

    func work(for wanted: [Int]) -> Int64 {
        guard isSolid, let last = wanted.map({ sources[$0].copyOf ?? sources[$0].index }).max() else { return wanted.reduce(0) { $0 + entries[$1].size } }
        return sizes[...last].reduce(0, +)
    }

    func unpack(_ wanted: [Int], password: String?, place: @escaping (Int) -> URL, progress: @escaping (ArchiveProgress) -> Void,
                finished: @escaping (Int, Result<URL, Error>) -> Void, isCancelled: @escaping () -> Bool) {
        Self.one.lock()
        defer { Self.one.unlock() }
        let job = Job(archive: self, password: password, place: place, progress: progress, finished: finished, isCancelled: isCancelled)
        let memory = Self.freeMemory
        for entry in wanted {
            if entries[entry].isFolder {
                let target = place(entry)
                finished(entry, Result { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true); return target })
            } else if sources[entry].dictionary > memory {
                finished(entry, .failure(ArchiveFailure.tooLarge))
            } else {
                job.wanted[sources[entry].copyOf ?? sources[entry].index, default: []].append(entry)
            }
        }
        if !job.wanted.isEmpty { job.run() }
    }

    /// One pass through the archive, in its own order.
    private final class Job {
        let archive: RarArchive, password: String?
        let place: (Int) -> URL, progress: (ArchiveProgress) -> Void, finished: (Int, Result<URL, Error>) -> Void, isCancelled: () -> Bool
        /// Place in the archive → the entries that want its bytes.
        var wanted: [Int: [Int]] = [:]
        private var file: UnpackedFile?
        private var trouble: Error?
        private var current: [Int] = []
        private var limit: Int64 = 0, passed: Int64 = 0, here: Int64 = 0, reach: Int64 = 1, reachStart: Int64 = 0
        private var hasSucceeded = false
        private var missing: String?

        init(archive: RarArchive, password: String?, place: @escaping (Int) -> URL, progress: @escaping (ArchiveProgress) -> Void,
             finished: @escaping (Int, Result<URL, Error>) -> Void, isCancelled: @escaping () -> Bool) {
            self.archive = archive; self.password = password; self.place = place
            self.progress = progress; self.finished = finished; self.isCancelled = isCancelled
        }

        func run() {
            aim(from: 0)
            var callbacks = tz_rar_callbacks()
            callbacks.context = Unmanaged.passUnretained(self).toOpaque()
            callbacks.entry = { context, index, entry in Job.at(context).entry(Int(index), entry!.pointee) }
            callbacks.data = { context, bytes, count in Job.at(context).data(UnsafeRawBufferPointer(start: bytes, count: count)) }
            callbacks.done = { context, index, result in Job.at(context).done(Int(index), Int(result)) }
            callbacks.missing = { context, path in Job.at(context).missing = path.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } }
            var info = tz_rar_info()
            let result = withExtendedLifetime(self) { tz_rar_walk(archive.first.path, password ?? "", 1, &callbacks, &info) }
            file?.discard() // stopped in the middle of it
            file = nil
            // Whatever is left was never finished.
            let left = wanted.values.flatMap { $0 }.sorted()
            wanted = [:]
            guard !left.isEmpty else { return }
            let why: Error = isCancelled() ? ArchiveFailure.cancelled : (trouble as? ArchiveFailure) == .noSpace ? ArchiveFailure.noSpace
                : RarArchive.failure(Int(result), missing: missing, isLocked: info.has_locked_names != 0, hasPassword: password?.isEmpty == false) ?? ArchiveFailure.corrupt
            for entry in left { finished(entry, .failure(why)) }
        }

        private static func at(_ context: UnsafeMutableRawPointer?) -> Job { Unmanaged<Job>.fromOpaque(context!).takeUnretainedValue() }

        /// The next wanted file, and how much is in the way (solid archives).
        private func aim(from index: Int) {
            guard let next = wanted.keys.filter({ $0 >= index }).min() else { return }
            reachStart = passed
            reach = archive.isSolid ? max(1, archive.sizes[index...next].reduce(0, +)) : max(1, archive.sizes[next])
        }

        private func entry(_ index: Int, _ raw: tz_rar_entry) -> tz_rar_action {
            if isCancelled() || wanted.isEmpty { return TZ_RAR_STOP }
            here = 0
            current = wanted[index] ?? []
            // On the way through a solid archive: read, but keep nothing.
            guard let entry = current.first else { return archive.isSolid && raw.is_folder == 0 && raw.link_kind == 0 ? TZ_RAR_READ : TZ_RAR_SKIP }
            limit = archive.entries[entry].size
            trouble = nil
            do { file = try UnpackedFile(target: place(entry)) } catch { trouble = error }
            return TZ_RAR_READ
        }

        private func data(_ bytes: UnsafeRawBufferPointer) -> Int32 {
            if isCancelled() { trouble = ArchiveFailure.cancelled; return 1 }
            if let file, trouble == nil {
                do {
                    // An entry that grows past what the list says is broken, or a trap.
                    guard file.written + Int64(bytes.count) <= limit || limit == 0 else { throw ArchiveFailure.corrupt }
                    try file.write(bytes)
                } catch {
                    trouble = error
                    if (error as? ArchiveFailure) == .noSpace { return 1 }
                }
            }
            here += Int64(bytes.count)
            report()
            return 0
        }

        private func report() {
            let next = current.first ?? wanted.keys.min().flatMap { wanted[$0]?.first }
            progress(ArchiveProgress(bytes: passed + here, current: next, fraction: min(1, Double(passed + here - reachStart) / Double(reach))))
        }

        private func done(_ index: Int, _ result: Int) {
            passed += here
            here = 0
            guard let entries = wanted.removeValue(forKey: index) else { return }
            defer { file = nil; current = []; aim(from: index + 1) }
            let isLocked = archive.entries[entries[0]].isEncrypted
            var why = trouble ?? RarArchive.failure(result, missing: missing, isLocked: isLocked && !hasSucceeded, hasPassword: password?.isEmpty == false)
            if why == nil, let file {
                do {
                    try file.finish(modified: archive.entries[entries[0]].modified)
                    hasSucceeded = true
                    finished(entries[0], .success(file.target))
                    for twin in entries.dropFirst() {
                        let target = place(twin)
                        finished(twin, Result {
                            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try FileManager.default.copyItem(at: file.target, to: target)
                            return target
                        })
                    }
                    return
                } catch { why = error }
            }
            file?.discard()
            for entry in entries { finished(entry, .failure(why ?? ArchiveFailure.corrupt)) }
        }
    }

    /// Room for the library's window. iOS ends an app that takes more than its share.
    private static var freeMemory: UInt64 {
        #if os(iOS)
        let left = UInt64(os_proc_available_memory())
        if left > 0 { return left / 10 * 8 }
        #endif
        return ProcessInfo.processInfo.physicalMemory / 2
    }

    // MARK: - The list

    private struct Raw { var index: Int; var path: String; var target: String; var size: Int64; var modified: Int64; var dictionary: UInt64; var isFolder: Bool; var isEncrypted: Bool; var link: Int }
    private struct Listing { var raw: [Raw] = []; var missing: String? }

    private static func walk(_ url: URL, _ password: String?, _ info: inout tz_rar_info, _ list: inout Listing) -> Int {
        one.lock()
        defer { one.unlock() }
        return withUnsafeMutablePointer(to: &list) { pointer in
            var callbacks = tz_rar_callbacks()
            callbacks.context = UnsafeMutableRawPointer(pointer)
            callbacks.entry = { context, index, entry in
                let e = entry!.pointee
                context!.assumingMemoryBound(to: Listing.self).pointee.raw.append(Raw(
                    index: Int(index), path: String(cString: e.path), target: String(cString: e.link_target), size: e.size, modified: e.modified,
                    dictionary: e.dictionary, isFolder: e.is_folder != 0, isEncrypted: e.is_encrypted != 0, link: Int(e.link_kind)))
                return TZ_RAR_SKIP
            }
            callbacks.data = { _, _, _ in 0 }
            callbacks.done = { _, _, _ in }
            callbacks.missing = { context, path in
                context!.assumingMemoryBound(to: Listing.self).pointee.missing = path.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent }
            }
            return Int(tz_rar_walk(url.path, password ?? "", 0, &callbacks, &info))
        }
    }

    private static func firstPart(of url: URL) -> URL? {
        // "x.part3.rar" is the newer way of naming parts, "x.r01" the older one.
        guard let path = tz_rar_first_volume(url.path, url.pathExtension.lowercased() == "rar" ? 1 : 0) else { return nil }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    private static func failure(_ result: Int, missing: String?, isLocked: Bool, hasPassword: Bool) -> ArchiveFailure? {
        switch result {
        case 0: return nil
        case Int(TZ_RAR_STOPPED): return .cancelled
        case Int(TZ_RAR_NEEDS_PASSWORD): return .needsPassword
        case Int(TZ_RAR_WRONG_PASSWORD): return .wrongPassword
        // RAR 4 can't tell a wrong password from damage.
        case Int(TZ_RAR_DAMAGED) where isLocked && hasPassword: return .wrongPassword
        case Int(TZ_RAR_NOT_RAR): return .notArchive
        case Int(TZ_RAR_NO_MEMORY), Int(TZ_RAR_LARGE_DICTIONARY): return .tooLarge
        case Int(TZ_RAR_CANNOT_OPEN): return missing.map { .missingPart($0) } ?? .corrupt
        default: return .corrupt
        }
    }

    /// Names whose bytes the library couldn't read come as private characters behind a mark:
    /// they are usually plain UTF-8.
    private static func readable(_ name: String) -> String {
        guard name.unicodeScalars.contains("\u{FFFE}") else { return name }
        var bytes: [UInt8] = []
        for scalar in name.unicodeScalars where scalar != "\u{FFFE}" {
            if (0xE080...0xE0FF).contains(scalar.value) { bytes.append(UInt8(scalar.value - 0xE000)) } else { bytes += Array(String(scalar).utf8) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
