import Foundation
import Observation
import SahraCore
import SwiftUI

/// Everything about subtitles for the title that is playing: what exists, what is chosen, what is on screen.
@Observable
final class SubtitleController {
    enum Status: Equatable {
        case idle, searching, downloading
        case failed(SubtitleService.Failure)
        /// Nothing online was a safe match, so the person decides.
        case needsChoice
        case nothingFound
    }

    /// Lines on screen now, split so two languages never mix.
    private(set) var visible: [DisplayedCaption] = []
    private(set) var secondVisible: [DisplayedCaption] = []

    private(set) var embedded: [EngineTrack] = []
    private(set) var files: [StoredSubtitle] = []
    private(set) var choice: SubtitleChoice = .off
    private(set) var secondChoice: SubtitleChoice = .off
    private(set) var status: Status = .idle
    private(set) var results: [RankedSubtitle] = []
    private(set) var offset = 0.0
    var supportsTwoEmbedded = false
    /// The film is ready to look for subtitles online, but nobody has said yet that this is fine.
    var asksAboutOnline = false

    @ObservationIgnored private var item: MediaItem?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private weak var engine: (any PlaybackEngine)?
    @ObservationIgnored private var timeline: CaptionTimeline?
    @ObservationIgnored private var secondTimeline: CaptionTimeline?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let service: SubtitleService
    @ObservationIgnored private let preferences: Preferences
    /// Tells the player what just happened, for the short message over the video.
    @ObservationIgnored var onAnnouncement: ((String) -> Void)?

    init(library: LibraryStore, service: SubtitleService, preferences: Preferences) {
        self.library = library
        self.service = service
        self.preferences = preferences
    }

    var canSearchOnline: Bool { service.isConfigured }
    var hasAnything: Bool { !embedded.isEmpty || !files.isEmpty }
    var isOn: Bool { choice != .off && choice != .automatic }

    // MARK: Session

    func begin(_ item: MediaItem, engine: any PlaybackEngine, fileURL: URL?) {
        end()
        self.item = item
        self.engine = engine
        self.fileURL = fileURL
        files = item.subtitleFiles
        offset = item.subtitleOffset
        refreshTracks()
        guard !item.isAudio else { return }
        work = Task { await chooseAutomatically() }
    }

    func end() {
        work?.cancel()
        work = nil
        item = nil
        engine = nil
        fileURL = nil
        timeline = nil
        secondTimeline = nil
        (visible, secondVisible, embedded, files, results) = ([], [], [], [], [])
        (choice, secondChoice, status, offset) = (.off, .off, .idle, 0)
        asksAboutOnline = false
    }

    /// The engine changed under the same title: keep every choice.
    func moveTo(_ engine: any PlaybackEngine) {
        self.engine = engine
        refreshTracks()
        apply(choice)
        applySecond(secondChoice)
    }

    func refreshTracks() {
        let tracks = engine?.subtitleTracks ?? []
        if tracks != embedded { embedded = tracks }
        supportsTwoEmbedded = engine?.kind == .universal
    }

    /// Called many times a second. Views only hear about it when a line appears or goes.
    func update(at time: Double) {
        let now = switch choice {
        case .off, .automatic: [DisplayedCaption]()
        case .embedded: engine?.captions(at: time - offset) ?? []
        case .file: timeline?.active(at: time, offset: offset).map { DisplayedCaption($0, source: "f") } ?? []
        }
        if now != visible { visible = now }
        let second = switch secondChoice {
        case .off, .automatic: [DisplayedCaption]()
        case .embedded: engine?.secondCaptions(at: time - offset) ?? []
        case .file: secondTimeline?.active(at: time, offset: offset).map { DisplayedCaption($0, source: "s") } ?? []
        }
        if second != secondVisible { secondVisible = second }
    }

    // MARK: Choosing

    func select(_ new: SubtitleChoice, announce: Bool = true) {
        work?.cancel()
        apply(new)
        item?.subtitleChoice = new
        library.save()
        if announce { onAnnouncement?(name(of: new) ?? String(here: "Subtitles off")) }
    }

    func selectSecond(_ new: SubtitleChoice) {
        applySecond(new)
        item?.secondSubtitle = new
        library.save()
    }

    func setOffset(_ seconds: Double) {
        offset = (min(max(seconds, -120), 120) * 10).rounded() / 10
        item?.subtitleOffset = offset
    }

    func name(of choice: SubtitleChoice) -> String? {
        switch choice {
        case .off, .automatic: nil
        case .embedded(let id): embedded.first { $0.id == id }.map(Self.label)
        case .file(let id): files.first { $0.id == id }.map(Self.label)
        }
    }

    static func label(_ track: EngineTrack) -> String {
        let language = track.language.flatMap(Self.languageName)
        let base = language ?? (track.name.isEmpty ? String(here: "Subtitles") : track.name)
        if track.isForced { return String(here: "\(base) (signs only)") }
        return track.isHearingImpaired ? String(here: "\(base) (with sounds)") : base
    }

    static func label(_ file: StoredSubtitle) -> String { file.language.flatMap(languageName) ?? file.name }

    static func languageName(_ code: String) -> String? {
        guard !code.isEmpty, code != "und" else { return nil }
        return Locale.current.localizedString(forLanguageCode: LanguageTag.base(code)).map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    private func apply(_ new: SubtitleChoice) {
        timeline = nil
        visible = []
        switch new {
        case .off, .automatic: engine?.selectSubtitleTrack(nil)
        case .embedded(let id): engine?.selectSubtitleTrack(id)
        case .file(let id):
            engine?.selectSubtitleTrack(nil)
            load(id) { [weak self] in self?.timeline = $0 }
        }
        choice = new
    }

    private func applySecond(_ new: SubtitleChoice) {
        secondTimeline = nil
        secondVisible = []
        var id: Int?
        if case .embedded(let track) = new { id = track }
        let accepted = engine?.selectSecondSubtitleTrack(id) ?? false
        if case .file(let file) = new { load(file) { [weak self] in self?.secondTimeline = $0 } }
        secondChoice = id != nil && !accepted ? .off : new
    }

    private func load(_ id: UUID, then use: @escaping (CaptionTimeline?) -> Void) {
        guard let file = files.first(where: { $0.id == id }) else { return }
        let frameRate = item?.frameRate ?? 0
        Task {
            let timeline = await Self.parse(file, frameRate: frameRate)
            guard files.contains(file) else { return }
            use(timeline)
            if timeline == nil { onAnnouncement?(String(here: "This subtitle file can’t be read")) }
        }
    }

    @concurrent
    private nonisolated static func parse(_ file: StoredSubtitle, frameRate: Double) async -> CaptionTimeline? {
        guard let data = try? Data(contentsOf: AppFolders.subtitles.appending(path: file.fileName)),
              let parsed = try? SubtitleParser.parse(data, language: file.language, framesPerSecond: frameRate > 0 ? frameRate : nil) else { return nil }
        return CaptionTimeline(parsed.captions)
    }

    // MARK: The automatic path: film opens, subtitles are there

    private func chooseAutomatically() async {
        guard let item else { return }
        applySecond(item.secondSubtitle)
        let wanted = preferences.subtitles
        if item.subtitleChoice != .automatic {
            if isAvailable(item.subtitleChoice) { return apply(item.subtitleChoice) }
            if item.subtitleChoice == .off { return }
        }
        guard wanted.turnsOnAutomatically else { return apply(.off) }

        // The first language counts most: it is looked for everywhere, online too, before another one is good enough.
        let main = wanted.languages.first ?? "en"
        if let found = atHand(main) { return finishAutomatic(found) }
        await adoptSidecars()
        guard !Task.isCancelled else { return }
        // A file beside the film that does not name its language was put there for a reason.
        if let found = atHand(main) ?? files.first(where: { $0.language == nil }).map({ SubtitleChoice.file($0.id) }) { return finishAutomatic(found) }

        // Until the first language arrives, the second one is on.
        let standIn = wanted.languages.dropFirst().compactMap { atHand($0) }.first
        // Home videos have nothing to look up.
        guard wanted.searchesOnline, service.isConfigured, item.kind == .movie || item.kind == .episode else {
            if let standIn { finishAutomatic(standIn) }
            return
        }
        if let standIn { apply(standIn) }
        guard wanted.knowsAboutOnline else { return asksAboutOnline = true }
        await searchOnline(automatically: true, only: standIn == nil ? nil : main)
        guard !Task.isCancelled, let standIn, choice == standIn else { return }
        if status == .needsChoice || status == .nothingFound { status = .idle }
        if let name = name(of: standIn) { onAnnouncement?(name) }
    }

    private func atHand(_ language: String) -> SubtitleChoice? {
        if let track = bestEmbedded(language) { return .embedded(track.id) }
        return files.first { LanguageTag.matches($0.language, language) }.map { SubtitleChoice.file($0.id) }
    }

    /// Another language was picked in the player: find it the same way as when the film opened.
    func languageChanged() {
        guard let item else { return }
        work?.cancel()
        item.subtitleChoice = .automatic
        apply(.off)
        status = .idle
        work = Task { await chooseAutomatically() }
    }

    /// The answer to the one question before the first search.
    func answerAboutOnline(_ isWelcome: Bool) {
        asksAboutOnline = false
        preferences.subtitles.searchesOnline = isWelcome
        preferences.subtitles.knowsAboutOnline = true
        if isWelcome { languageChanged() }
    }

    private func finishAutomatic(_ new: SubtitleChoice) {
        apply(new)
        if let name = name(of: new) { onAnnouncement?(name) }
    }

    private func isAvailable(_ choice: SubtitleChoice) -> Bool {
        switch choice {
        case .automatic: false
        case .off: true
        case .embedded(let id): embedded.contains { $0.id == id }
        case .file(let id): files.contains { $0.id == id }
        }
    }

    private func bestEmbedded(_ language: String) -> EngineTrack? {
        let matches = embedded.filter { LanguageTag.matches($0.language, language) && !$0.isForced }
        return matches.first { !$0.isHearingImpaired } ?? matches.first
    }

    /// Subtitle files beside the video. Only possible when its folder is readable.
    private func adoptSidecars() async {
        guard let item, let fileURL, fileURL.isFileURL else { return }
        for match in await Self.sidecars(of: fileURL) where !files.contains(where: { $0.reference == match.url.lastPathComponent }) {
            guard let data = await Self.read(match.url), !Task.isCancelled else { continue }
            if let stored = try? library.store(data, named: match.url.lastPathComponent, language: match.language, origin: .sidecar,
                                               reference: match.url.lastPathComponent, for: item) { files.append(stored) }
        }
    }

    @concurrent
    private nonisolated static func sidecars(of video: URL) async -> [SidecarMatcher.Match] {
        let folder = video.deletingLastPathComponent()
        let nearby = [folder] + ["Subs", "Subtitles", "subs", "ترجمة"].map { folder.appending(path: $0) }
        let files = nearby.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        return SidecarMatcher.matches(for: video, among: files).filter { MediaExtensions.textSubtitle.contains($0.url.pathExtension.lowercased()) }
    }

    @concurrent
    private nonisolated static func read(_ url: URL) async -> Data? { try? Data(contentsOf: url) }

    // MARK: Online

    /// `only`: the single language that may be loaded without asking.
    func searchOnline(automatically: Bool = false, only: String? = nil, title: String? = nil) async {
        guard let item else { return }
        guard service.isConfigured else {
            status = .failed(.notConfigured)
            return
        }
        status = .searching
        results = []
        var identity = item.identity
        if let title, !title.isEmpty { identity.title = title }
        let languages = preferences.subtitles.languages
        let query = SubtitleQuery(identity: identity, fileName: item.fileName, movieHash: item.movieHash, languages: Array(languages.prefix(3)))
        do {
            let ranked = try await service.search(query, framesPerSecond: item.frameRate > 0 ? item.frameRate : nil)
            guard self.item?.id == item.id, !Task.isCancelled else { return }
            results = Array(ranked.prefix(40))
            if automatically, let best = SubtitleMatcher.automaticChoice(ranked, languages: only.map { [$0] } ?? languages) {
                await download(best, automatically: true)
            } else {
                status = results.isEmpty ? .nothingFound : automatically ? .needsChoice : .idle
                if status == .needsChoice, only == nil { onAnnouncement?(String(here: "Subtitles found. Pick one under Subtitles.")) }
            }
        } catch is CancellationError {
            status = .idle
        } catch {
            guard self.item?.id == item.id else { return }
            status = .failed(error as? SubtitleService.Failure ?? .unavailable)
        }
    }

    func search(title: String? = nil) {
        work?.cancel()
        work = Task { await searchOnline(title: title) }
    }

    func use(_ result: RankedSubtitle) {
        work?.cancel()
        work = Task { await download(result, automatically: false) }
    }

    private func download(_ result: RankedSubtitle, automatically: Bool) async {
        guard let item else { return }
        if let known = files.first(where: { $0.reference == result.candidate.id }) { return select(.file(known.id)) }
        status = .downloading
        do {
            let file = try await service.download(result.candidate, for: item.identity)
            // Never keep an error page that calls itself a subtitle.
            _ = try SubtitleParser.parse(file.data, language: result.candidate.language)
            guard self.item?.id == item.id, !Task.isCancelled else { return }
            let stored = try library.store(file.data, named: file.fileName, language: result.candidate.language, origin: .online,
                                           reference: result.candidate.id, for: item)
            files = item.subtitleFiles
            status = .idle
            if automatically { finishAutomatic(.file(stored.id)) } else { select(.file(stored.id)) }
        } catch is CancellationError {
            status = .idle
        } catch {
            guard self.item?.id == item.id else { return }
            status = .failed(error as? SubtitleService.Failure ?? .unavailable)
        }
    }

    // MARK: Own files

    func add(_ url: URL) {
        guard let item else { return }
        let scope = url.startAccessingSecurityScopedResource() ? url : nil
        defer { scope?.stopAccessingSecurityScopedResource() }
        guard let data = try? Data(contentsOf: url), (try? SubtitleParser.parse(data)) != nil else {
            onAnnouncement?(String(here: "This subtitle file can’t be read"))
            return
        }
        let language = SidecarMatcher.matches(for: URL(filePath: "/" + item.fileName), among: [url]).first?.language
            ?? url.deletingPathExtension().lastPathComponent.split { ". _-".contains($0) }.map(String.init).last { LanguageTag.isKnown($0) }.map(LanguageTag.base)
        guard let stored = try? library.store(data, named: url.lastPathComponent, language: language, origin: .imported, for: item) else { return }
        files = item.subtitleFiles
        select(.file(stored.id))
    }

    func delete(_ file: StoredSubtitle) {
        guard let item else { return }
        if choice == .file(file.id) { select(.off, announce: false) }
        if secondChoice == .file(file.id) { selectSecond(.off) }
        library.delete(file, from: item)
        files = item.subtitleFiles
    }
}
