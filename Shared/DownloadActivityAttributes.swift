import ActivityKit
import Foundation

/// Shared between the app (which starts/updates the Live Activity)
/// and the widget extension (which renders it).
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case downloading
            case waiting
            case paused
            case finished
            case failed
        }

        var phase: Phase
        /// The file currently being downloaded (or the last one).
        var currentFileName: String
        /// Overall progress of the current batch, 0...1.
        var fractionCompleted: Double
        var bytesWritten: Int64
        /// -1 when the total size is unknown.
        var totalBytes: Int64
        var bytesPerSecond: Double
        /// nil when it cannot be estimated.
        var secondsRemaining: Double?
        var activeCount: Int
        var completedCount: Int
        var totalCount: Int
        var updatedAt: Date
        /// "ar" or "en" — the widget renders in the app's chosen language.
        var language: String
    }

    var title: String
}
