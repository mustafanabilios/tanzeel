import Observation
import SahraCore
import SwiftData
import SwiftUI
import UIKit

/// Merula as Tanzeel sees it: one player, one library, and the free minutes.
///
/// Merula's own code is in `Vendor` and is replaced by `scripts/sync_merula.sh`; this folder is never touched by a sync.
@Observable
public final class Merula {
    public static let shared = Merula()

    /// Everybody can try Merula with every title for this long.
    public nonisolated static let trialSeconds = 180.0

    // What Tanzeel hands in.
    @ObservationIgnored public var isPro: @MainActor () -> Bool = { false }
    @ObservationIgnored public var onTrialEnd: @MainActor () -> Void = {}
    @ObservationIgnored public var onClose: @MainActor () -> Void = {}

    /// Home, library and search, or only the player over black when a file was opened from My Files.
    public private(set) var isLibraryShown = false
    private(set) var model: AppModel?
    @ObservationIgnored private var splashPlayed = false
    @ObservationIgnored private(set) var playsSplash = false
    @ObservationIgnored private var watch: Timer?
    /// Seconds of the free minutes left for the title that is open. Nil with Pro.
    public private(set) var trialLeft: Double?

    private init() {}

    // MARK: What it can do

    public nonisolated static let version = MerulaInfo.version

    /// Video and sound by name. Disc images stay with Tanzeel: they are rarely films.
    public nonisolated static func plays(_ url: URL) -> Bool { MediaExtensions.isMedia(url) && url.pathExtension.lowercased() != "iso" }
    public nonisolated static func isAudio(_ url: URL) -> Bool { MediaExtensions.audio.contains(url.pathExtension.lowercased()) }

    public var orientations: UIInterfaceOrientationMask { AppDelegate.orientations }

    public func setLanguage(folder: String, locale: Locale) {
        MerulaText.bundle = Bundle.main.path(forResource: folder, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        MerulaText.locale = locale
    }

    /// Built the first time Merula is needed, so it costs nothing before that.
    @discardableResult
    private func ready() -> AppModel {
        if let model { return model }
        let new = AppModel()
        new.showsSplash = false
        model = new
        UserDefaults.merula.set(true, forKey: "tanzeel.used")
        return new
    }

    // MARK: Opening

    /// Plays a file, with the songs next to it as the queue. False if nothing in it can be played.
    public func open(_ url: URL, among neighbours: [URL] = [], fromStart: Bool = false) async -> Bool {
        let model = ready()
        // The songs of a folder play on into each other. A film stands alone, and an episode finds its series by itself.
        let around = Self.isAudio(url) ? neighbours.filter(Self.isAudio).prefix(300) : []
        guard let item = await model.library.add([url]).first else {
            model.library.problem = nil
            return false
        }
        var list: [MediaItem] = []
        if around.count > 1 { list = await model.library.add(Array(around)) }
        model.library.problem = nil
        isLibraryShown = false
        model.showsSplash = false
        play(item, among: list, fromStart: fromStart)
        return true
    }

    /// A video that is still arriving, read from Tanzeel's little server on this device. It leaves the library again when it closes.
    public func open(stream url: URL, title: String, at position: Double) {
        let model = ready()
        guard let item = try? model.library.addLink(url.absoluteString) else { return }
        item.title = title
        item.fileName = title
        item.position = position
        item.isWatched = false
        isLibraryShown = false
        model.showsSplash = false
        play(item, among: [])
    }

    private func play(_ item: MediaItem, among list: [MediaItem], fromStart: Bool = false) {
        guard let model else { return }
        model.player.play(item, among: list, fromStart: fromStart)
        // The music screen is shown by `MerulaView` itself here, without a second cover.
        if item.isAudio { model.player.isListeningPresented = false }
        startWatching()
    }

    /// Merula with its own first page.
    public func openLibrary() {
        let model = ready()
        isLibraryShown = true
        playsSplash = !splashPlayed
        splashPlayed = true
        model.showsSplash = playsSplash
        startWatching()
    }

    /// The person taps close, or the last thing it was opened for is gone.
    func close() { onClose() }

    /// After Tanzeel's cover has gone. Sound goes on; a film ends unless it has a window of its own.
    public func closed() {
        guard let player = model?.player else { return }
        if player.item?.isAudio != true, !player.isPictureInPictureActive { player.stop() }
        player.isPlayerPresented = false
        player.isListeningPresented = false
        model?.sheet = nil
        isLibraryShown = false
    }

    public func stop() { model?.player.stop() }

    // MARK: What Tanzeel shows of it

    /// A film came back from its own window and needs the screen.
    public var wantsScreen: Bool { model?.player.isPlayerPresented == true }

    /// Something plays on while Merula's screens are closed.
    public struct NowPlaying: Equatable {
        public let id: UUID
        public let title: String
        public let caption: String?
        public let isPlaying: Bool
        public let isAudio: Bool
    }

    public var nowPlaying: NowPlaying? {
        guard let player = model?.player, let item = player.item else { return nil }
        return NowPlaying(id: item.id, title: item.title, caption: item.caption, isPlaying: player.isPlayingOrAboutTo, isAudio: item.isAudio)
    }

    public func togglePlayPause() { model?.player.togglePlayPause() }

    /// Back to the screen of what is playing.
    public func showNowPlaying() {
        guard let player = model?.player, let item = player.item else { return }
        isLibraryShown = false
        player.isPlayerPresented = !item.isAudio
    }

    public struct Unfinished: Identifiable, Equatable {
        public let id: UUID
        public let title: String
        public let progress: Double
        public let remaining: String
        public let url: URL?
    }

    /// Films someone stopped in the middle, the last one first. Files that are gone and streams are left out.
    public func unfinished(limit: Int = 6) -> [Unfinished] {
        // Nobody pays for a library they never used.
        guard model != nil || UserDefaults.merula.bool(forKey: "tanzeel.used") else { return [] }
        return ready().library.items().filter { $0.lastPlayedAt != nil && $0.isInProgress && !$0.isAudio && !$0.isRemote && !$0.isMissing }
            .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
            .lazy.compactMap { item in
                guard case .ownFolder(let path) = item.location else { return nil }
                let url = AppFolders.own.appending(path: path)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return Unfinished(id: item.id, title: item.headline, progress: item.progress, remaining: item.remainingText, url: url)
            }
            .prefix(limit).map { $0 }
    }

    public func picture(of id: UUID) async -> UIImage? { await ArtworkStore.shared.image(for: id, pixels: 360) }

    /// Where a stream was when it closed, and the entry goes: the file itself joins the library once it is complete.
    public func leaveStream(_ url: URL) -> Double {
        guard let library = model?.library, let item = library.items().first(where: { $0.location == .remote(url) }) else { return 0 }
        let position = item.isWatched ? 0 : item.position
        if model?.player.item?.id == item.id { model?.player.stop() }
        library.remove([item], deletingFiles: false)
        return position
    }

    /// The place reached while the file was still arriving.
    public func setPosition(_ seconds: Double, of url: URL) async {
        guard seconds > 5, let item = await ready().library.add([url]).first, item.position < seconds else { return }
        item.position = seconds
        item.lastPlayedAt = Date()
        model?.library.save()
    }

    // MARK: The free minutes

    private static let trialKey = "tanzeel.trial"
    @ObservationIgnored private var used: [String: Double] = UserDefaults.merula.dictionary(forKey: trialKey) as? [String: Double] ?? [:]

    private func key(_ item: MediaItem) -> String { item.isRemote ? item.fileName : item.fingerprint ?? item.fileName }

    func mayPlay(_ item: MediaItem) -> Bool { isPro() || used[key(item), default: 0] < Self.trialSeconds }

    func trialEnded() {
        onTrialEnd()
    }

    private func startWatching() {
        updateTrial()
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Merula.shared.second() } }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    private func updateTrial() {
        guard !isPro(), let item = model?.player.item else {
            if trialLeft != nil { trialLeft = nil }
            return
        }
        trialLeft = max(0, Self.trialSeconds - used[key(item), default: 0])
    }

    private func second() {
        guard let player = model?.player, let item = player.item else {
            watch?.invalidate()
            watch = nil
            updateTrial()
            return
        }
        guard !isPro() else { return updateTrial() }
        if player.phase == .playing {
            let name = key(item)
            used[name, default: 0] += 1
            if used.count > 500 { used = used.filter { $0.key == name || $0.value >= Self.trialSeconds } }
            let over = used[name, default: 0] >= Self.trialSeconds
            if over || Int(used[name, default: 0]) % 5 == 0 { UserDefaults.merula.set(used, forKey: Self.trialKey) }
            if over {
                player.pause()
                trialEnded()
            }
        }
        updateTrial()
    }

    /// Pro was bought on the page that came after the free minutes.
    public func proArrived() {
        updateTrial()
        model?.player.resume()
    }

    #if DEBUG
    // For the self-test.
    public struct Report: Sendable { public let phase, engine: String; public let time, duration: Double; public let subtitles, audio: Int; public let failure: String }
    public var report: Report {
        let player = model?.player
        return Report(phase: player.map { "\($0.phase)" } ?? "none", engine: player?.engineKind?.rawValue ?? "none", time: player?.clock.time ?? 0,
                      duration: player?.clock.duration ?? 0, subtitles: (player?.subtitles.embedded.count ?? 0) + (player?.subtitles.files.count ?? 0), audio: player?.audioTracks.count ?? 0,
                      failure: player?.failure.map { "\($0)" } ?? "")
    }
    public func seek(to time: Double) { model?.player.seek(to: time) }
    public func spendTrial(of seconds: Double) {
        guard let item = model?.player.item else { return }
        used[key(item)] = Self.trialSeconds - seconds
    }
    public var libraryCount: Int { model?.library.items().count ?? 0 }
    public func resetTrial() { used = [:] }
    #endif
}
