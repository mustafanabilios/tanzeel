import Foundation
import OSLog

/// Diagnostics stay on the device. File names are private in the system log.
nonisolated enum Log {
    static let app = Logger(subsystem: "com.mustafanabil.sahra", category: "app")
    static let playback = Logger(subsystem: "com.mustafanabil.sahra", category: "playback")
    static let library = Logger(subsystem: "com.mustafanabil.sahra", category: "library")
    static let subtitles = Logger(subsystem: "com.mustafanabil.sahra", category: "subtitles")
    static let signposter = OSSignposter(subsystem: "com.mustafanabil.sahra", category: "performance")
}
