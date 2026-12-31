import Foundation
import Observation
import SwiftUI

nonisolated enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var colorScheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
}

nonisolated protocol PreferenceSection: Codable, Equatable, Sendable { init() }

nonisolated struct PlaybackPreferences: PreferenceSection {
    var skipSeconds = 10
    /// Multiplier for horizontal seeking: 0.6 slow, 1 normal, 1.6 fast.
    var seekSensitivity = 1.0
    var remembersSpeed = true
    var speed = 1.0
    var resumes = true
    var playsNextAutomatically = true
    var continuesInBackground = true
    var startsPictureInPicture = true
    var longPressBoosts = true
    var showsDetails = false
}

nonisolated enum CaptionTint: String, Codable, CaseIterable, Identifiable {
    case white, yellow, cream, blue
    var id: Self { self }
    var color: Color {
        switch self {
        case .white: .white
        case .yellow: Color(red: 1, green: 0.87, blue: 0.33)
        case .cream: Color(red: 0.98, green: 0.93, blue: 0.80)
        case .blue: Color(red: 0.62, green: 0.84, blue: 1)
        }
    }
}

nonisolated struct SubtitlePreferences: PreferenceSection {
    /// Empty means the phone's own languages.
    var primaryLanguage = ""
    var secondaryLanguage = ""
    var turnsOnAutomatically = true
    var searchesOnline = true
    /// Whether this person has been told what a search sends and to whom. Nothing goes out before that.
    var knowsAboutOnline = false
    /// 1 is the normal size.
    var size = 1.0
    var tint = CaptionTint.white
    var isBold = true
    var backgroundOpacity = 0.0
    /// Distance from the bottom edge, 0 to 1.
    var height = 0.06

    var languages: [String] {
        let system = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        var list = [primaryLanguage.isEmpty ? system.first ?? "en" : primaryLanguage]
        if !secondaryLanguage.isEmpty { list.append(secondaryLanguage) } else if primaryLanguage.isEmpty { list += system.dropFirst() }
        return list.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

nonisolated struct AudioPreferences: PreferenceSection {
    /// Empty keeps the file's own choice.
    var language = ""
}

nonisolated enum LibrarySort: String, Codable, CaseIterable, Identifiable {
    case added, played, title, duration, size
    var id: Self { self }
}

nonisolated struct LibraryPreferences: PreferenceSection {
    var usesGrid = true
    var sort = LibrarySort.added
    var isAscending = false
    /// Off until someone wants it: a search tells TMDB the title.
    var findsArtworkOnline = false
}

/// Settings that survive launches. Each section is one JSON value merged over its defaults,
/// so an update that adds a setting never loses the old ones.
@Observable
final class Preferences {
    var playback: PlaybackPreferences { didSet { save(playback, "playback") } }
    var subtitles: SubtitlePreferences { didSet { save(subtitles, "subtitles") } }
    var audio: AudioPreferences { didSet { save(audio, "audio") } }
    var library: LibraryPreferences { didSet { save(library, "library") } }
    /// The version of the introduction this person has seen. 0 shows it at the next chance.
    var welcomeVersion: Int { didSet { store.set(welcomeVersion, forKey: "welcome.version") } }
    var appearance: AppAppearance { didSet { store.set(appearance.rawValue, forKey: "preferences.appearance") } }

    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = .merula) {
        self.store = store
        playback = Self.load("playback", from: store)
        subtitles = Self.load("subtitles", from: store)
        audio = Self.load("audio", from: store)
        library = Self.load("library", from: store)
        welcomeVersion = store.integer(forKey: "welcome.version")
        appearance = store.string(forKey: "preferences.appearance").flatMap(AppAppearance.init) ?? .system
    }

    private func save(_ value: some Encodable, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { store.set(data, forKey: "preferences." + key) }
    }

    private static func load<Section: PreferenceSection>(_ key: String, from store: UserDefaults) -> Section {
        guard let data = store.data(forKey: "preferences." + key),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONEncoder().encode(Section()),
              var merged = try? JSONSerialization.jsonObject(with: base) as? [String: Any] else { return Section() }
        merged.merge(saved) { _, new in new }
        let result = try? JSONSerialization.data(withJSONObject: merged)
        return result.flatMap { try? JSONDecoder().decode(Section.self, from: $0) } ?? Section()
    }
}
