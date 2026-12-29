import Foundation

enum DownloadState: String, Codable {
    /// Task created, waiting for the first bytes (or waiting to retry).
    case waiting
    case downloading
    case paused
    case completed
    case failed

    var isActive: Bool { self == .waiting || self == .downloading }
}

struct DownloadItem: Identifiable, Codable, Equatable {
    let id: UUID
    var url: URL
    var fileName: String
    /// True when the user typed the name, so the server name won't override it.
    var hasCustomName: Bool
    var state: DownloadState
    var bytesWritten: Int64 = 0
    /// -1 = unknown.
    var totalBytes: Int64 = -1
    var createdAt: Date = Date()
    var completedAt: Date?
    var errorMessage: String?
    var retryCount: Int = 0
    /// Final file name inside the app's Documents folder (visible in Files).
    var localFileName: String?
    /// Extra headers captured from the in-app browser (Cookie, Referer, User-Agent)
    /// so links that need the site's session still download in the background.
    var requestHeaders: [String: String]?

    // MARK: Multi-connection engine (all optional so older saved lists still decode)

    /// Byte ranges downloaded in parallel. nil = classic single-connection transfer
    /// (server without range support or unknown size).
    var pieces: [DownloadPiece]?
    /// Strong ETag or Last-Modified sent as If-Range, so a file that changed on the
    /// server is never stitched together from two different versions.
    var validator: String?
    /// Other ETags / dates whose bytes were compared and are the same file (mirrors often disagree).
    var trustedTags: [String]?
    /// `If-Range` brings the wrong answers here: not sent, every part is checked on arrival instead.
    var ifRangeOff: Bool?
    /// This server's ETags mean nothing (a new one for every answer).
    var tagsUnreliable: Bool?
    /// Some parts came without anything that names their version: compare before joining.
    var unproven: Bool?
    /// How often the file changed on the server while it was arriving.
    var versionRestarts: Int?
    /// The page the link was caught on — opened again to refresh an expired link.
    var pageURL: URL?
    /// The server rejected the link (401/403/410) — waiting for a fresh link.
    var linkExpired: Bool?
    /// The server accepted only this many parallel connections (nil = no limit seen).
    var connectionLimit: Int?
    /// The server advertised byte ranges but didn't really serve them for this file: stay on
    /// one classic connection (no more switching to pieces).
    var rangesUnreliable: Bool?
    /// Short live status ("Preparing connections…", "Merging…", "Converting to MP4…").
    var note: String?

    // MARK: Video streams (HLS)

    var stream: StreamDetails?
    /// Progress for transfers whose byte size is only estimated (streams).
    var fractionOverride: Double?

    // MARK: Pro / free-tier scheduling

    /// Waiting for its turn in the transfer queue.
    var queued: Bool?
    /// Place in the transfer queue (lower goes first). Older items use their creation time.
    var rank: Double?
    /// Pro: the transfer begins at this time (background session `earliestBeginDate`).
    var scheduledAt: Date?
    /// Pro: only over Wi-Fi.
    var wifiOnly: Bool?
    /// Pro: kept in the Face ID folder instead of the Files app.
    var isPrivate: Bool?

    var isStream: Bool { stream != nil }
    var isQueued: Bool { queued == true }
    var queueRank: Double { rank ?? createdAt.timeIntervalSinceReferenceDate }
    var isScheduled: Bool { (scheduledAt ?? .distantPast) > Date() }
    var isSegmented: Bool { (pieces?.count ?? 0) > 1 }
    var needsNewLink: Bool { linkExpired == true }
    /// Completed pieces are kept, so a fresh link continues where this one stopped.
    var canRefreshLink: Bool { !isStream && state != .completed && (state == .failed || state == .paused) }

    var fraction: Double {
        if let fractionOverride, state != .completed { return min(1, max(0, fractionOverride)) }
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(bytesWritten) / Double(totalBytes))
    }

    var hasKnownSize: Bool { totalBytes > 0 }

    var localURL: URL? {
        guard let localFileName else { return nil }
        if isPrivate == true { return DownloadPaths.privateFolder.appendingPathComponent(localFileName) }
        return DownloadPaths.documents.appendingPathComponent(localFileName)
    }

    func secondsRemaining(speed: Double) -> Double? {
        guard totalBytes > 0, speed > 1 else { return nil }
        return Double(max(0, totalBytes - bytesWritten)) / speed
    }
}

/// One byte range of a multi-connection download.
struct DownloadPiece: Codable, Equatable, Hashable {
    var index: Int
    var start: Int64
    /// Inclusive.
    var end: Int64
    var done: Bool = false

    var length: Int64 { end - start + 1 }
    var rangeHeader: String { "bytes=\(start)-\(end)" }
}

/// What the user picked in the video quality sheet.
struct StreamDetails: Codable, Equatable {
    var peakBitrate: Int
    var audioOnly: Bool
    var title: String
    var qualityLabel: String
    var estimatedBytes: Int64?
    /// nil = HLS (builds before 1.3.1).
    var kind: StreamKind?
    /// DASH: the chosen video / audio Representation ids.
    var videoID: String?
    var audioID: String?
    /// HLS: the chosen alternate audio rendition.
    var audioLanguage: String?
    var audioName: String?
    /// HLS (1.3.1+): the chosen quality's media playlist and its audio rendition playlist.
    var mediaURL: URL?
    var audioURL: URL?
    var height: Int?
}

/// Aggregate view of the current batch — drives the summary card,
/// the Live Activity and the iOS 26 continued-processing progress.
struct DownloadSnapshot: Equatable {
    var activeCount = 0
    var pausedCount = 0
    var failedCount = 0
    var completedInBatch = 0
    var batchTotal = 0
    var writtenBytes: Int64 = 0
    var expectedBytes: Int64 = 0
    var speed: Double = 0
    /// The last minute's average: what the time left is worked out from.
    var steadySpeed: Double = 0
    var currentName = ""
    var lastFinishedName = ""
    /// Progress of a stream being merged (0…1), nil when nothing is merging.
    var mergeFraction: Double?

    var fraction: Double {
        guard expectedBytes > 0 else { return 0 }
        return min(1, Double(writtenBytes) / Double(expectedBytes))
    }

    var eta: Double? {
        guard speed > 1, expectedBytes > writtenBytes else { return nil }
        return Double(expectedBytes - writtenBytes) / (steadySpeed > 1 ? steadySpeed : speed)
    }

    var isBusy: Bool { activeCount > 0 || pausedCount > 0 }
}
