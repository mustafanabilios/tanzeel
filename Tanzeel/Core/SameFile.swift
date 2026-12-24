import Foundation

/// What a finished part says about the file it came from. Travels with the parked bytes (as an
/// extended attribute of the file), so a part found after a relaunch is judged like any other.
extension PieceArrival {
    private struct Stamp: Codable {
        var status: Int
        var range: ContentRange?
        var tag: String?
    }
    private static let attribute = "com.mustafanabil.tanzeel.arrival"

    func stamp(_ url: URL) {
        guard let data = try? JSONEncoder().encode(Stamp(status: statusCode, range: contentRange, tag: tag)) else { return }
        data.withUnsafeBytes { bytes in
            url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return }
                _ = setxattr(path, Self.attribute, bytes.baseAddress, bytes.count, 0, 0)
            }
        }
    }

    static func removeStamp(_ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = removexattr(path, attribute, 0)
        }
    }

    /// nil when the file has no stamp: nobody can say what's in it.
    init?(parked url: URL) {
        var data = Data(count: 4096)
        let length = data.withUnsafeMutableBytes { bytes in
            url.withUnsafeFileSystemRepresentation { path in
                path.map { getxattr($0, Self.attribute, bytes.baseAddress, bytes.count, 0, 0) } ?? -1
            }
        }
        guard length > 0, let stamp = try? JSONDecoder().decode(Stamp.self, from: data.prefix(length)) else { return nil }
        self.init(statusCode: stamp.status, contentRange: stamp.range, tag: stamp.tag,
                  fileSize: DownloadPaths.fileSize(url) ?? -1, incoming: url)
    }
}

enum PieceVerdict {
    case good
    /// Not these bytes: ask for the part again.
    case wrongBytes
    /// Maybe another version of the file: never used before the server's file was compared.
    case otherVersion
}

extension DownloadItem {
    /// Whether a finished part may be used. Its size alone proves nothing: every part must come
    /// from a file of the planned size and from a version known to be the same.
    func judge(_ arrival: PieceArrival, for piece: DownloadPiece) -> PieceVerdict {
        guard arrival.statusCode == 206, let range = arrival.contentRange else { return .wrongBytes }
        if let total = range.total, total != totalBytes { return .otherVersion }
        // A resumed part answers with a later start; its size proves that it's complete.
        guard arrival.fileSize == piece.length, range.end == piece.end,
              range.start >= piece.start, range.start <= piece.end else { return .wrongBytes }
        if tagsUnreliable != true, let tag = arrival.tag, !knownTags.isEmpty, !knownTags.contains(tag) { return .otherVersion }
        return .good
    }

    /// ETags / dates of the version the finished parts came from.
    var knownTags: [String] { (validator.map { [$0] } ?? []) + (trustedTags ?? []) }

    var finishedPieces: [DownloadPiece] { (pieces ?? []).filter(\.done) }
}

/// Compares finished parts with what a link serves now: a few small samples, byte for byte.
enum SameFile {
    enum Answer {
        /// Same bytes everywhere we looked, and the ETags / dates those answers carried.
        case same(tags: Set<String>)
        case different
        /// The server didn't answer with ranges.
        case noRanges
        /// Nobody can say right now. Never a reason to mix, nor to throw anything away.
        case unreachable
    }

    private enum Sample { case match(String?), mismatch, whole, refused, failed }
    private static let count = 8
    private static let length = 8 << 10

    static func check(_ base: URLRequest, id: UUID, pieces: [DownloadPiece], total: Int64) async -> Answer {
        let samples = pick(id: id, pieces: pieces.filter(\.done))
        guard !samples.isEmpty else { return .unreachable }
        // Fresh connections: mirrors behind one address each get a chance to answer.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let results = await withTaskGroup(of: Sample.self) { group in
            for sample in samples {
                group.addTask { await ask(session, base, start: sample.start, bytes: sample.bytes, total: total) }
            }
            var all: [Sample] = []
            for await result in group { all.append(result) }
            return all
        }
        var tags: Set<String> = [], matches = 0, whole = 0
        for result in results {
            switch result {
            case .mismatch: return .different
            case .match(let tag): matches += 1; if let tag { tags.insert(tag) }
            case .whole: whole += 1
            case .refused, .failed: break
            }
        }
        if matches * 2 >= samples.count { return .same(tags: tags) }
        return whole > 0 ? .noRanges : .unreachable
    }

    private static func ask(_ session: URLSession, _ base: URLRequest, start: Int64, bytes: Data, total: Int64) async -> Sample {
        var request = base
        let end = start + Int64(bytes.count) - 1
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { stream.task.cancel(); return .failed }
            let header = http.value(forHTTPHeaderField: "Content-Range")
            if http.statusCode == 416 {
                stream.task.cancel()
                // "bytes */123": the file ends before this place, so it's another file.
                let size = header?.split(separator: "/").last.flatMap { Int64($0) }
                return size.map { $0 != total } == true ? .mismatch : .refused
            }
            guard http.statusCode == 206, let range = ContentRange(header) else {
                stream.task.cancel()
                return http.statusCode == 200 ? .whole : .refused
            }
            if let now = range.total, now != total { stream.task.cancel(); return .mismatch }
            guard range.start == start, range.end == end else { stream.task.cancel(); return .refused }
            var got = Data(capacity: bytes.count)
            for try await byte in stream {
                got.append(byte)
                if got.count == bytes.count { break }
            }
            guard got.count == bytes.count else { return .failed }
            return got == bytes ? .match(RangeProbe.tag(of: http)) : .mismatch
        } catch {
            return .failed
        }
    }

    /// From the parts that arrived first and last, both ends of the file, and in between.
    private static func pick(id: UUID, pieces: [DownloadPiece]) -> [(start: Int64, bytes: Data)] {
        guard !pieces.isEmpty else { return [] }
        let place = pieces.sorted { $0.start < $1.start }
        let age = pieces.map { piece in
            let url = DownloadPaths.bytesOnDisk(for: id, piece: piece).url
            return (piece, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 < $1.1 }.map(\.0)
        var chosen = [place.first!, age.first!, age.last!, place.last!]
        for step in 1...count { chosen.append(age[(age.count - 1) * step / count]) }
        var seen: Set<Int> = []
        chosen = chosen.filter { seen.insert($0.index).inserted }
        // Only a few parts so far: look at several places in each.
        let places = (0..<count).map { (piece: chosen[$0 % chosen.count], again: $0 >= chosen.count) }
        return places.compactMap { piece, again in
            let disk = DownloadPaths.bytesOnDisk(for: id, piece: piece)
            guard let handle = try? FileHandle(forReadingFrom: disk.url) else { return nil }
            defer { try? handle.close() }
            let size = min(Int64(length), piece.length)
            guard !again || piece.length > size else { return nil }
            var best: (start: Int64, bytes: Data)?
            for attempt in 0..<4 {
                // The very beginning of the file differs most often between versions.
                let inside = piece.start == 0 && attempt == 0 && !again ? 0 : Int64.random(in: 0...(piece.length - size))
                try? handle.seek(toOffset: UInt64(disk.offset + inside))
                guard let bytes = try? handle.read(upToCount: Int(size)), bytes.count == Int(size) else { continue }
                best = (piece.start + inside, bytes)
                // A stretch of one repeated byte says nothing: look somewhere else.
                if Set(bytes).count > 8 { break }
            }
            return best
        }
    }
}
