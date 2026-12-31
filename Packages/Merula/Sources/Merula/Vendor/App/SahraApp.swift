import SahraCore
import SwiftData
import SwiftUI

/// Builds the app's parts once and connects them.
@Observable
final class AppModel {
    @ObservationIgnored let container: ModelContainer
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored let subtitleService: SubtitleService
    @ObservationIgnored let player: PlaybackCenter
    /// Screens over the app that have to make room when a film starts.
    var sheet: AppSheet?
    /// The opening scene covers the app until it has played.
    var showsSplash = Merula.shared.playsSplash
    var showsWelcome: Bool { false } // Tanzeel introduces Merula

    init(inMemory: Bool = LaunchOptions.usesTemporaryLibrary, subtitleService: SubtitleService = SubtitleService()) {
        let schema = Schema([MediaItem.self, LinkedFolder.self])
        do {
            container = try ModelContainer(for: schema, configurations: [ModelConfiguration("Merula", schema: schema, isStoredInMemoryOnly: inMemory)])
        } catch {
            // A damaged store must not lock people out of their films. The files themselves are untouched.
            Log.app.fault("The library store could not be opened: \(error.localizedDescription, privacy: .public)")
            Self.setAside(ModelConfiguration("Merula", schema: schema).url)
            do { container = try ModelContainer(for: schema, configurations: [ModelConfiguration("Merula", schema: schema)]) } catch {
                fatalError("No library store can be created: \(error)")
            }
        }
        preferences = inMemory ? Preferences(store: LaunchOptions.temporaryDefaults) : Preferences()
        if let appearance = LaunchOptions.appearance { preferences.appearance = appearance }
        let finder = ArtworkFinder(key: { ServiceKey.tmdb.value })
        library = LibraryStore(context: container.mainContext, preferences: preferences, artworkFinder: finder)
        self.subtitleService = subtitleService
        player = PlaybackCenter(library: library, preferences: preferences,
                                subtitles: SubtitleController(library: library, service: subtitleService, preferences: preferences))
    }

    /// A file or link from another app: into the library and straight onto the screen.
    func open(_ url: URL) async {
        sheet = nil
        if url.isFileURL {
            if MediaExtensions.subtitle.contains(url.pathExtension.lowercased()) {
                if player.item != nil { player.subtitles.add(url) } else { await library.add([url]) }
                return
            }
            if let item = await library.receive(url) { player.play(item) }
        } else if let item = try? library.addLink(url.absoluteString) {
            player.play(item)
        }
    }

    private static func setAside(_ store: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let file = URL(filePath: store.path + suffix)
            try? FileManager.default.moveItem(at: file, to: URL(filePath: store.path + ".damaged-\(stamp)" + suffix))
        }
    }
}

enum AppSheet: Identifiable, Hashable {
    case settings, addLink
    case details(UUID)
    var id: Self { self }
}

/// Switches for automated tests. The App Store build ignores all of them.
nonisolated enum LaunchOptions {
    #if DEBUG
    static var arguments: [String] { ProcessInfo.processInfo.arguments }
    /// The unit tests run inside the app. Its own screens would only take time away from them.
    static let hostsTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #else
    static var arguments: [String] { [] }
    static let hostsTests = false
    #endif
    /// Tests start in the library, unless they came for the opening scene.
    static var skipsIntroduction: Bool { usesTemporaryLibrary && !arguments.contains("-SahraIntroduction") }
    /// Pretends that the screen is folded, on Simulators that cannot fold: "table" or "book".
    static func fold(in size: CGSize) -> Fold? {
        switch value("-SahraFold") {
        case "table": Fold(frame: CGRect(x: 0, y: size.height / 2 - 20, width: size.width, height: 40), isHorizontal: true)
        case "book": Fold(frame: CGRect(x: size.width / 2 - 20, y: 0, width: 40, height: size.height), isHorizontal: false)
        default: nil
        }
    }
    static var usesTemporaryLibrary: Bool { arguments.contains("-SahraTemporaryLibrary") }
    /// Folder with sample media, readable in the Simulator only.
    static var sampleFolder: String? { value("-SahraSamples") }
    /// "light" or "dark", for screenshots.
    static var appearance: AppAppearance? { value("-SahraAppearance").flatMap(AppAppearance.init) }
    /// A film or song that opens by itself, by the start of its file name, and the library instead of Home.
    static var opens: String? { value("-SahraOpen") }
    static var startsInLibrary: Bool { value("-SahraPlace") == "library" }
    static var isForStore: Bool { arguments.contains("-SahraStore") }
    /// Slow test machines need more than a few seconds to find a button.
    static var keepsControls: Bool { arguments.contains("-SahraKeepsControls") }
    static var temporaryDefaults: UserDefaults {
        let name = "sahra.temporary"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name) ?? .standard
    }

    private static func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

/// Keyboard shortcuts, also listed when ⌘ is held on iPad.
struct PlaybackCommands: Commands {
    let player: PlaybackCenter

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play or Pause") { player.togglePlayPause() }.keyboardShortcut(.space, modifiers: []).disabled(!player.isPlayerPresented)
            Button("Back") { player.skip(-player.skipSeconds) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(!player.isPlayerPresented)
            Button("Forward") { player.skip(player.skipSeconds) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(!player.isPlayerPresented)
            Divider()
            Button("Next") { player.next() }.keyboardShortcut(.rightArrow, modifiers: .command).disabled(!player.hasNext)
            Button("Previous") { player.previous() }.keyboardShortcut(.leftArrow, modifiers: .command).disabled(!player.hasPrevious)
            Button("Change Picture Size") { player.setFit(player.fit.next) }.keyboardShortcut("f", modifiers: []).disabled(!player.isPlayerPresented)
        }
    }
}
