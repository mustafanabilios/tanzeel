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

        if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.hasPrefix("W/"), !etag.isEmpty {
            result.validator = etag
        } else if let modified = http.value(forHTTPHeaderField: "Last-Modified"), !modified.isEmpty {
            result.validator = modified
        }

        // Only trust the server's name when it really sent one.
        if http.value(forHTTPHeaderField: "Content-Disposition") != nil {
            result.suggestedName = http.suggestedFilename
        }
        return result
    }
}

/// "bytes 200-1000/67589" → start, end, total (total nil for "*").
struct ContentRange {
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
    static let maximumPieces: Int64 = 128

    /// Splits the file into more pieces than connections ("work stealing"): when a
    /// connection finishes its piece, the system queue immediately hands it the next
    /// one — so a slow connection never holds the whole download back.
    static func plan(total: Int64, connections: Int) -> [DownloadPiece] {
        guard total > 0 else { return [] }
        let target = Int64(max(1, connections) * 4)
        var size = max(minimumPiece, (total + target - 1) / target)
        if (total + size - 1) / size > maximumPieces {
            size = (total + maximumPieces - 1) / maximumPieces
        }
        var pieces: [DownloadPiece] = []
        var start: Int64 = 0
        var index = 0
        while start < total {
            let end = min(total - 1, start + size - 1)
            pieces.append(DownloadPiece(index: index, start: start, end: end))
            start = end + 1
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

    static func deletePieces(for id: UUID) {
        let url = stagingFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: url)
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

        var errorDescription: String? {
            switch self {
            case .missingPiece: return tr("جزء من الملف مفقود — سيُعاد نقله", "A part of the file is missing — it will be transferred again")
            case .sizeMismatch: return tr("حجم الملف بعد الدمج غير مطابق", "The merged file has the wrong size")
            }
        }
    }

    /// Joins the pieces in order into the staged file. Runs off the main thread;
    /// each piece is deleted as soon as it's appended, so disk usage never doubles.
    static func merge(id: UUID, pieces: [DownloadPiece], total: Int64) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let ordered = pieces.sorted { $0.index < $1.index }
            for piece in ordered where !fm.fileExists(atPath: DownloadPaths.pieceURL(for: id, index: piece.index).path) {
                throw MergeError.missingPiece(piece.index)
            }

            let staged = DownloadPaths.stagedURL(for: id)
            if fm.fileExists(atPath: staged.path) { try fm.removeItem(at: staged) }
            guard let first = ordered.first else { throw MergeError.sizeMismatch }
            try fm.moveItem(at: DownloadPaths.pieceURL(for: id, index: first.index), to: staged)

            let output = try FileHandle(forWritingTo: staged)
            defer { try? output.close() }
            try output.seekToEnd()

            for piece in ordered.dropFirst() {
                let pieceURL = DownloadPaths.pieceURL(for: id, index: piece.index)
                let input = try FileHandle(forReadingFrom: pieceURL)
                while true {
                    let chunk = try autoreleasepool { try input.read(upToCount: 8 << 20) }
                    guard let chunk, !chunk.isEmpty else { break }
                    try output.write(contentsOf: chunk)
                }
                try input.close()
                try fm.removeItem(at: pieceURL)
            }
            try output.synchronize()

            if total > 0, let size = DownloadPaths.fileSize(staged), size != total {
                try? fm.removeItem(at: staged)
                throw MergeError.sizeMismatch
            }
            DownloadPaths.deletePieces(for: id)
        }.value
    }
}
