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

    var fraction: Double {
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(bytesWritten) / Double(totalBytes))
    }

    var hasKnownSize: Bool { totalBytes > 0 }

    var localURL: URL? {
        guard let localFileName else { return nil }
        return DownloadPaths.documents.appendingPathComponent(localFileName)
    }

    func secondsRemaining(speed: Double) -> Double? {
        guard totalBytes > 0, speed > 1 else { return nil }
        return Double(max(0, totalBytes - bytesWritten)) / speed
    }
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
    var currentName = ""
    var lastFinishedName = ""

    var fraction: Double {
        guard expectedBytes > 0 else { return 0 }
        return min(1, Double(writtenBytes) / Double(expectedBytes))
    }

    var eta: Double? {
        guard speed > 1, expectedBytes > writtenBytes else { return nil }
        return Double(expectedBytes - writtenBytes) / speed
    }

    var isBusy: Bool { activeCount > 0 || pausedCount > 0 }
}
