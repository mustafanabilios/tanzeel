import Foundation
import SahraCore
import SwiftData

/// Where a title lives. Large files stay where they are; the library keeps a way back to them.
nonisolated enum MediaLocation: Codable, Sendable, Equatable {
    /// A file somewhere on the device or a connected drive, reachable through a security-scoped bookmark.
    case bookmark(Data)
    /// A file inside a linked folder.
    case linkedFolder(id: UUID, path: String)
    /// A file in Merula's own folder in the Files app.
    case ownFolder(path: String)
    case remote(URL)
}

nonisolated struct TrackFact: Codable, Sendable, Equatable, Hashable {
    var name: String
    var language: String?
    var codec: String
    var channels: Int?
}

/// A subtitle file kept for a title.
nonisolated struct StoredSubtitle: Codable, Sendable, Equatable, Hashable, Identifiable {
    nonisolated enum Origin: String, Codable, Sendable { case imported, sidecar, online }
    var id: UUID
    var fileName: String
    var name: String
    var language: String?
    var origin: Origin
    /// The provider's id, so the same file is not downloaded twice.
    var reference: String?
}

nonisolated enum SubtitleChoice: Codable, Sendable, Equatable, Hashable {
    case automatic
    case off
    case embedded(Int)
    case file(UUID)
}

@Model
final class MediaItem {
    @Attribute(.unique) var id: UUID
    var title: String
    var fileName: String
    var kindRaw: String
    var locationData: Data
    /// Recognises the same file after a rename or when it is shared again.
    var fingerprint: String?
    var movieHash: String?

    var addedAt: Date
    var lastPlayedAt: Date?
    var position: Double = 0
    var duration: Double = 0
    var isWatched: Bool = false
    var isFavorite: Bool = false
    var playCount: Int = 0

    var seriesName: String?
    var season: Int?
    var episode: Int?
    var year: Int?
    var artist: String?
    var album: String?
    var overview: String?

    var fileSize: Int64 = 0
    var width: Int = 0
    var height: Int = 0
    var frameRate: Double = 0
    var containerRaw: String = "unknown"
    var videoCodec: String?
    var dynamicRange: String?
    var audioTracksData: Data?
    var subtitleTracksData: Data?
    /// The engine that really played this file, so the next start needs no second try.
    var provenEngineRaw: String?
    var isInspected: Bool = false
    var hasArtwork: Bool = false
    var onlineArtworkChecked: Bool = false
    var isMissing: Bool = false

    var folderID: UUID?

    var subtitleFilesData: Data?
    var subtitleChoiceData: Data?
    var secondSubtitleData: Data?
    var subtitleOffset: Double = 0
    var audioTrackIndex: Int?

    init(title: String, fileName: String, kind: MediaKind, location: MediaLocation) {
        id = UUID()
        self.title = title
        self.fileName = fileName
        kindRaw = kind.rawValue
        locationData = (try? JSONEncoder().encode(location)) ?? Data()
        addedAt = Date()
    }
}

extension MediaItem {
    var kind: MediaKind {
        get { MediaKind(rawValue: kindRaw) ?? .video }
        set { kindRaw = newValue.rawValue }
    }

    var container: ContainerFormat {
        get { ContainerFormat(rawValue: containerRaw) ?? .unknown }
        set { containerRaw = newValue.rawValue }
    }

    var location: MediaLocation? {
        get { try? JSONDecoder().decode(MediaLocation.self, from: locationData) }
        set { if let newValue, let data = try? JSONEncoder().encode(newValue) { locationData = data } }
    }

    var audioTracks: [TrackFact] {
        get { Self.decode(audioTracksData) ?? [] }
        set { audioTracksData = try? JSONEncoder().encode(newValue) }
    }

    var subtitleTracks: [TrackFact] {
        get { Self.decode(subtitleTracksData) ?? [] }
        set { subtitleTracksData = try? JSONEncoder().encode(newValue) }
    }

    var subtitleFiles: [StoredSubtitle] {
        get { Self.decode(subtitleFilesData) ?? [] }
        set { subtitleFilesData = try? JSONEncoder().encode(newValue) }
    }

    var subtitleChoice: SubtitleChoice {
        get { Self.decode(subtitleChoiceData) ?? .automatic }
        set { subtitleChoiceData = try? JSONEncoder().encode(newValue) }
    }

    var secondSubtitle: SubtitleChoice {
        get { Self.decode(secondSubtitleData) ?? .off }
        set { secondSubtitleData = try? JSONEncoder().encode(newValue) }
    }

    var provenEngine: EngineKind? {
        get { provenEngineRaw.flatMap(EngineKind.init) }
        set { provenEngineRaw = newValue?.rawValue }
    }

    var isRemote: Bool { if case .remote = location { true } else { false } }
    var isInOwnFolder: Bool { if case .ownFolder = location { true } else { false } }
    var isAudio: Bool { kind == .audio }

    var progress: Double { isWatched ? 1 : ResumePolicy.progress(position: position, duration: duration) }
    var isInProgress: Bool {
        !isWatched && position >= 5 && (duration <= 0 || !ResumePolicy.isFinished(position: position, duration: duration))
    }
    var remaining: Double { max(0, duration - position) }

    /// The series for an episode, otherwise the title.
    var headline: String { seriesName ?? title }

    var identity: MediaIdentity {
        var parsed = FilenameParser.parse(fileName)
        parsed.title = seriesName ?? title
        parsed.season = season
        parsed.episode = episode
        parsed.year = year ?? parsed.year
        return parsed
    }

    private static func decode<Value: Decodable>(_ data: Data?) -> Value? {
        data.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
}

/// A folder the library keeps in step with: on the device, a USB drive, or a server connected in Files.
@Model
final class LinkedFolder {
    @Attribute(.unique) var id: UUID
    var name: String
    var bookmark: Data
    var addedAt: Date

    init(name: String, bookmark: Data) {
        id = UUID()
        self.name = name
        self.bookmark = bookmark
        addedAt = Date()
    }
}
