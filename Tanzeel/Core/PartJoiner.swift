import Foundation

/// Puts finished parts together into one file, and can be stopped at any moment (iOS closing the
/// app, a full phone, an empty battery) without losing a part.
///
/// After every few parts: the bytes are forced to the disk, a small note says how far the file is
/// good, and only then are those parts deleted. The next run cuts off whatever came after the last
/// note and carries on from there. Never needs room for a second copy of the file.
enum PartJoiner {
    struct Part: Equatable {
        let index: Int
        let url: URL
        let length: Int64
    }

    /// The note kept next to the unfinished file.
    struct Checkpoint: Codable, Equatable {
        /// Which parts, in which order: a note from another plan is worthless.
        var plan: String
        /// Parts that are in the file for good, and the size of the file up to there.
        var joined: Int
        var offset: Int64
    }

    enum JoinError: Error, Equatable {
        case missing(Int)
        case wrongSize
    }

    /// Joined parts may wait this long (in bytes) for their note, so a big file isn't slowed down.
    static let commitEvery: Int64 = 32 << 20

    static func plan(_ parts: [Part]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for part in parts {
            for value in [UInt64(bitPattern: Int64(part.index)), UInt64(bitPattern: part.length)] {
                for shift in stride(from: 0, to: 64, by: 8) {
                    hash = (hash ^ ((value >> UInt64(shift)) & 0xff)) &* 0x100_0000_01b3
                }
            }
        }
        return "\(parts.count)-" + String(hash, radix: 16)
    }

    /// How far `file` is good according to its note (nil: nothing usable).
    static func checkpoint(note: URL, file: URL, plan: String?) -> Checkpoint? {
        guard let data = try? Data(contentsOf: note),
              let saved = try? JSONDecoder().decode(Checkpoint.self, from: data),
              plan == nil || saved.plan == plan, let size = size(of: file), size >= saved.offset else { return nil }
        return saved
    }

    /// `beforePart` is for tests: it can slow the work down or throw.
    static func join(_ parts: [Part], into file: URL, note: URL, commitEvery: Int64 = commitEvery,
                     beforePart: (Int) throws -> Void = { _ in }) throws {
        let fm = FileManager.default
        guard let first = parts.first else { throw JoinError.wrongSize }
        let plan = plan(parts)
        let found = checkpoint(note: note, file: file, plan: plan)
        for part in parts.dropFirst(found?.joined ?? 0) where size(of: part.url) != part.length {
            throw JoinError.missing(part.index)
        }

        var good: Checkpoint
        if let found {
            good = found
        } else {
            // The first part becomes the file. The note comes first: without the file it counts
            // for nothing, and the part is still in its place.
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            good = Checkpoint(plan: plan, joined: 1, offset: first.length)
            try save(good, to: note)
            try fm.moveItem(at: first.url, to: file)
        }
        // Left over when the app was closed between the note and deleting the parts.
        for part in parts.prefix(good.joined) { try? fm.removeItem(at: part.url) }

        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        do {
            try output.truncate(atOffset: UInt64(good.offset))
            try output.seek(toOffset: UInt64(good.offset))
            var next = good
            for position in good.joined..<max(good.joined, parts.count) {
                try beforePart(position)
                try append(parts[position], to: output)
                next.joined = position + 1
                next.offset += parts[position].length
                guard next.offset - good.offset >= commitEvery || next.joined == parts.count else { continue }
                try output.synchronize()
                try save(next, to: note)
                for part in parts[good.joined..<next.joined] { try? fm.removeItem(at: part.url) }
                good = next
            }
        } catch {
            // Give the room of the unfinished stretch back; its parts are all still here.
            try? output.truncate(atOffset: UInt64(good.offset))
            throw error
        }
        guard good.joined == parts.count, size(of: file) == good.offset else { throw JoinError.wrongSize }
    }

    private static func append(_ part: Part, to output: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: part.url)
        defer { try? input.close() }
        var copied: Int64 = 0
        while true {
            #if canImport(ObjectiveC)
            let chunk = try autoreleasepool { try input.read(upToCount: 4 << 20) }
            #else
            let chunk = try input.read(upToCount: 4 << 20)
            #endif
            guard let chunk, !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
            copied += Int64(chunk.count)
        }
        guard copied == part.length else { throw JoinError.missing(part.index) }
    }

    private static func save(_ checkpoint: Checkpoint, to note: URL) throws {
        try JSONEncoder().encode(checkpoint).write(to: note, options: [.atomic])
    }

    private static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value }
    }
}
