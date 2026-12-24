import Foundation

// MARK: - Task tags

/// Every URLSession task carries its owner in `taskDescription`:
/// "<item UUID>" for a classic transfer, "<item UUID>#<piece index>" for one piece, and
/// "<item UUID>#<piece index>@<lane>" for a piece on a reduced-connection session (2 or 1).
struct TaskTag: Hashable {
    let id: UUID
    let piece: Int?
    /// 0 = the full-speed session; 2 / 1 = sessions limited to that many connections per server.
    let lane: Int

    init(id: UUID, piece: Int?, lane: Int = 0) {
        self.id = id
        self.piece = piece
        self.lane = lane
    }

    init?(_ description: String?) {
        guard let description else { return nil }
        var body = Substring(description)
        var lane = 0
        if let at = body.lastIndex(of: "@") {
            lane = Int(body[body.index(after: at)...]) ?? 0
            body = body[..<at]
        }
        let parts = body.split(separator: "#", maxSplits: 1).map(String.init)
        guard let first = parts.first, let id = UUID(uuidString: first) else { return nil }
        self.id = id
        self.lane = lane
        if parts.count == 2 {
            guard let index = Int(parts[1]) else { return nil }
            self.piece = index
        } else {
            self.piece = nil
        }
    }

    var description: String {
        guard let piece else { return id.uuidString }
        return lane == 0 ? "\(id.uuidString)#\(piece)" : "\(id.uuidString)#\(piece)@\(lane)"
    }
}

extension URLSessionTask {
    /// Task identifiers repeat across sessions: this one is unique across the lanes.
    var laneKey: Int {
        taskIdentifier &+ (TaskTag(taskDescription)?.lane ?? 0) &* 100_000_000
    }
}

// MARK: - Probe

/// What the server told us before the transfer starts.
struct ProbeResult {
    var statusCode: Int
    /// The server really honours byte ranges (answered our Range request with 206).
    var acceptsRanges: Bool
    /// -1 when unknown.
    var totalBytes: Int64
    var validator: String?
    var suggestedName: String?
    var mimeType: String?
    /// The server asked to be left alone for this many seconds.
    var retryAfter: TimeInterval?
}

/// Asks for the first byte only (`Range: bytes=0-0`). This detects range support even on
/// servers that don't advertise `Accept-Ranges`, and reads the size, name and validator —
/// without downloading the file.
enum RangeProbe {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }()

    static func run(_ base: URLRequest) async -> ProbeResult? {
        var request = base
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel() // never pull the body (a server that ignores Range sends it all)
            guard let http = response as? HTTPURLResponse else { return nil }
            return analyse(http)
        } catch {
            return nil
        }
    }

    static func analyse(_ http: HTTPURLResponse) -> ProbeResult {
        var result = ProbeResult(statusCode: http.statusCode, acceptsRanges: false, totalBytes: -1,
                                 validator: nil, suggestedName: nil, mimeType: http.mimeType)
        if http.statusCode == 206, let range = ContentRange(http.value(forHTTPHeaderField: "Content-Range")),
           let total = range.total, total > 0 {
            result.acceptsRanges = true
            result.totalBytes = total
        } else if (200..<300).contains(http.statusCode), http.expectedContentLength > 0 {
            result.totalBytes = http.expectedContentLength
        }

        result.validator = tag(of: http)
        result.retryAfter = http.retryAfter

        // Only trust the server's name when it really sent one.
        if http.value(forHTTPHeaderField: "Content-Disposition") != nil {
            result.suggestedName = http.suggestedFilename
        }
        return result
    }

    /// What names this version of the file: a strong ETag, otherwise its date.
    static func tag(of http: HTTPURLResponse) -> String? {
        if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.hasPrefix("W/"), !etag.isEmpty { return etag }
        if let modified = http.value(forHTTPHeaderField: "Last-Modified"), !modified.isEmpty { return modified }
        return nil
    }
}

extension HTTPURLResponse {
    /// Only an error can ask to come back later.
    var retryAfter: TimeInterval? {
        guard [403, 408, 413, 420, 425, 429, 509].contains(statusCode) || (500...599).contains(statusCode) else { return nil }
        return RetryAfter.seconds(value(forHTTPHeaderField: "Retry-After"), serverDate: value(forHTTPHeaderField: "Date"))
    }
}

/// "bytes 200-1000/67589" → start, end, total (total nil for "*").
struct ContentRange: Codable {
    let start: Int64
    let end: Int64
    let total: Int64?

    init?(_ header: String?) {
        guard let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes") else { return nil }
        let body = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        let halves = body.split(separator: "/", maxSplits: 1).map(String.init)
        guard halves.count == 2 else { return nil }
        let bounds = halves[0].split(separator: "-", maxSplits: 1).map(String.init)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]), end >= start else { return nil }
        self.start = start
        self.end = end
        self.total = Int64(halves[1])
    }
}

// MARK: - Planning

enum PiecePlanner {
    static let minimumPiece: Int64 = 1 << 20      // 1 MB
    static let smallestChunk: Int64 = 2 << 20     // 2 MB
    static let largestChunk: Int64 = 16 << 20     // 16 MB
    static let maximumPieces: Int64 = 1024

    /// Small pieces, all queued in the system's background session at once. The system
    /// works through the queue by itself (the app may be suspended for hours), and a dropped
    /// connection costs at most one small piece — even on servers that can't resume a
    /// half-finished request (no ETag / Last-Modified).
    static func chunkSize(total: Int64) -> Int64 {
        min(largestChunk, max(smallestChunk, (total + 511) / 512))
    }

    /// `film`: the beginning and the end (where many films keep their index) are cut into small
    /// pieces, so it can be watched within seconds.
    static func plan(total: Int64, connections: Int, film: Bool = false) -> [DownloadPiece] {
        guard total > 0 else { return [] }
        let opening: Int64 = 4 << 20
        if film, total > opening * 4 {
            let first = split(start: 0, end: opening - 1, size: 512 << 10, firstIndex: 0)
            let size = max(chunkSize(total: total), (total + maximumPieces - 40) / (maximumPieces - 40))
            let middle = split(start: opening, end: total - opening - 1, size: size, firstIndex: first.count)
            return first + middle + split(start: total - opening, end: total - 1, size: 512 << 10, firstIndex: first.count + middle.count)
        }
        var size = chunkSize(total: total)
        // Small files still spread over every connection.
        let perConnection = (total + Int64(max(1, connections)) - 1) / Int64(max(1, connections))
        size = max(minimumPiece, min(size, perConnection))
        if (total + size - 1) / size > maximumPieces {
            size = (total + maximumPieces - 1) / maximumPieces
        }
        return split(start: 0, end: total - 1, size: size, firstIndex: 0)
    }

    /// Breaks large unfinished pieces (planned by older builds) into small ones.
    /// New pieces get fresh indices; order in the file is always by `start`.
    static func refine(_ pieces: [DownloadPiece], total: Int64, keep: (DownloadPiece) -> Bool) -> [DownloadPiece]? {
        let size = chunkSize(total: total)
        guard pieces.contains(where: { !$0.done && $0.length > size * 2 && !keep($0) }) else { return nil }
        var next = (pieces.map(\.index).max() ?? -1) + 1
        var out: [DownloadPiece] = []
        for piece in pieces {
            if piece.done || piece.length <= size * 2 || keep(piece) {
                out.append(piece)
                continue
            }
            let parts = split(start: piece.start, end: piece.end, size: size, firstIndex: next)
            next += parts.count
            out += parts
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func split(start: Int64, end: Int64, size: Int64, firstIndex: Int) -> [DownloadPiece] {
        var pieces: [DownloadPiece] = []
        var position = start
        var index = firstIndex
        while position <= end {
            let last = min(end, position + size - 1)
            pieces.append(DownloadPiece(index: index, start: position, end: last))
            position = last + 1
            index += 1
        }
        return pieces
    }
}

// MARK: - Piece files

extension DownloadPaths {
    static func piecesFolder(for id: UUID) -> URL {
        let url = stagingFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    static func pieceURL(for id: UUID, index: Int) -> URL {
        piecesFolder(for: id).appendingPathComponent("\(index).part")
    }

    /// A finished piece waiting for verification on the main actor.
    static func incomingPieceURL(for id: UUID, index: Int) -> URL {
        piecesFolder(for: id).appendingPathComponent("\(index).incoming")
    }

    static func pieceResumeURL(for id: UUID, index: Int) -> URL {
        piecesFolder(for: id).appendingPathComponent("\(index).resume")
    }

    /// How far the pieces have been joined into the staged file (see `PartJoiner`).
    static func joinNoteURL(for id: UUID) -> URL {
        stagingFolder.appendingPathComponent(id.uuidString + ".join")
    }

    /// Where a finished piece's bytes are: in its own file, or already joined.
    static func bytesOnDisk(for id: UUID, piece: DownloadPiece) -> (url: URL, offset: Int64) {
        let own = pieceURL(for: id, index: piece.index)
        if FileManager.default.fileExists(atPath: own.path) { return (own, 0) }
        return (stagedURL(for: id), piece.start)
    }

    static func deletePieces(for id: UUID) {
        let url = stagingFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: joinNoteURL(for: id))
    }

    /// Starting over: also drops what was already joined.
    static func discardPieces(for id: UUID) {
        deletePieces(for: id)
        try? FileManager.default.removeItem(at: stagedURL(for: id))
    }

    static func deletePieceResumeData(for id: UUID) {
        let folder = stagingFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "resume" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }
}

enum PieceMerger {
    enum MergeError: LocalizedError {
        case missingPiece(Int)
        case sizeMismatch
        case noRoom

        var errorDescription: String? {
            switch self {
            case .missingPiece: return tr("جزء من الملف مفقود — سيُعاد نقله", "A part of the file is missing — it will be transferred again")
            case .sizeMismatch: return tr("حجم الملف بعد الدمج غير مطابق", "The merged file has the wrong size")
            case .noRoom: return tr("ما في مساحة كافية لتجميع الملف — كل الأجزاء محفوظة. فضّي مساحة واضغط متابعة.",
                                    "Not enough space to put the file together — every part is kept. Free up some space, then resume.")
            }
        }
    }

    private static func parts(_ id: UUID, _ pieces: [DownloadPiece]) -> [PartJoiner.Part] {
        pieces.sorted { $0.start < $1.start }.map {
            PartJoiner.Part(index: $0.index, url: DownloadPaths.pieceURL(for: id, index: $0.index), length: $0.length)
        }
    }

    /// How far an interrupted join got, when it can carry on.
    static func checkpoint(_ id: UUID, _ pieces: [DownloadPiece]) -> PartJoiner.Checkpoint? {
        PartJoiner.checkpoint(note: DownloadPaths.joinNoteURL(for: id), file: DownloadPaths.stagedURL(for: id),
                              plan: PartJoiner.plan(parts(id, pieces)))
    }

    /// Joins the pieces in order into the staged file, off the main thread. Can be interrupted at
    /// any moment and carries on where it stopped (see `PartJoiner`).
    static func merge(id: UUID, pieces: [DownloadPiece], total: Int64) async throws {
        try await Task.detached(priority: .userInitiated) {
            let parts = parts(id, pieces)
            guard parts.reduce(0, { $0 + $1.length }) == total else { throw MergeError.sizeMismatch }
            do {
                let file = DownloadPaths.stagedURL(for: id), note = DownloadPaths.joinNoteURL(for: id)
                #if DEBUG
                try PartJoiner.join(parts, into: file, note: note, commitEvery: ReliabilityProbe.joinCommitEvery,
                                    beforePart: ReliabilityProbe.whileJoining)
                #else
                try PartJoiner.join(parts, into: file, note: note)
                #endif
            } catch let error as PartJoiner.JoinError {
                switch error {
                case .missing(let index): throw MergeError.missingPiece(index)
                case .wrongSize: throw MergeError.sizeMismatch
                }
            } catch {
                throw CompletionInfo.isFullDisk(error) ? MergeError.noRoom : error
            }
        }.value
    }
}
