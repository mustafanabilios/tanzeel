import AVFoundation
import Combine
import Foundation
import Observation
import SahraCore
import SwiftUI
import UIKit

/// The moving parts of playback time. Separate from everything else, so a tick redraws only what shows time.
@Observable
final class PlaybackClock {
    fileprivate(set) var time = 0.0
    fileprivate(set) var duration = 0.0
    fileprivate(set) var buffered = 0.0
    var remaining: Double { max(0, duration - time) }
    var progress: Double { ResumePolicy.progress(position: time, duration: duration) }
}

enum SleepTimer: Hashable {
    case minutes(Int)
    case endOfTitle
}

/// Runs playback for the whole app: one title at a time, whichever engine it takes, wherever it is shown.
@Observable
final class PlaybackCenter {
    private(set) var item: MediaItem?
    private(set) var phase: PlayerPhase = .idle
    private(set) var failure: PlaybackFailure?
    let clock = PlaybackClock()
    let subtitles: SubtitleController

    private(set) var surface: UIView?
    private(set) var pictureSize: CGSize?
    private(set) var audioTracks: [EngineTrack] = []
    private(set) var selectedAudioTrack: Int?
    private(set) var isSeekable = true
    private(set) var speed = 1.0
    private(set) var isBoosting = false
    private(set) var fit: PictureFit = .fit
    private(set) var loop = LoopRange()
    private(set) var isSoundOnly = false
    private(set) var queue = PlayQueue()
    private(set) var sleepTimer: SleepTimer?
    private(set) var sleepDate: Date?
    private(set) var canUsePictureInPicture = false
    private(set) var isPictureInPictureActive = false
    private(set) var metrics = PlaybackMetrics()
    private(set) var engineKind: EngineKind?
    private(set) var message: Message?

    /// The film screen covers the app.
    var isPlayerPresented = false
    /// The music screen covers the app.
    var isListeningPresented = false

    struct Message: Equatable, Identifiable { let id = UUID(); let text: String; let symbol: String }

    @ObservationIgnored private var engine: (any PlaybackEngine)?
    @ObservationIgnored private lazy var apple = AppleEngine()
    @ObservationIgnored private var universal: UniversalEngine?
    @ObservationIgnored private var lease: FileLease?
    @ObservationIgnored private var remainingAttempts: [EngineKind] = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var watchedTime = -1.0
    @ObservationIgnored private var stuckSince: ContinuousClock.Instant?
    @ObservationIgnored private var nudges = 0
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var observers = Set<AnyCancellable>()
    /// How often this title broke while playing, and when it last did.
    @ObservationIgnored private var breaks = 0
    @ObservationIgnored private var lastBreak: ContinuousClock.Instant?

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let nowPlaying = NowPlayingCard()

    init(library: LibraryStore, preferences: Preferences, subtitles: SubtitleController) {
        self.library = library
        self.preferences = preferences
        self.subtitles = subtitles
        speed = preferences.playback.remembersSpeed ? preferences.playback.speed : 1
        subtitles.onAnnouncement = { [weak self] in self?.show($0, symbol: "captions.bubble") }
        nowPlaying.connect(to: self)
        observeSystem()
    }

    var isPlaying: Bool { phase.isActive }
    /// For play buttons that are visible while a title opens: it starts by itself, so they should not ask for it.
    var isPlayingOrAboutTo: Bool { isPlaying || phase == .loading }
    var hasNext: Bool { queue.hasNext }
    var hasPrevious: Bool { queue.hasPrevious }
    var skipSeconds: Double { Double(preferences.playback.skipSeconds) }

    // MARK: Starting

    /// Plays a title, with the titles around it as the queue.
    func play(_ item: MediaItem, among items: [MediaItem] = [], fromStart: Bool = false) {
        if self.item?.id == item.id, phase != .failed, phase != .ended, engine != nil {
            present(item)
            if fromStart { seek(to: 0) }
            return resume()
        }
        let shuffled = queue.isShuffled, mode = queue.repeatMode
        var next = PlayQueue(surroundings(of: item, among: items), startingAt: item.id)
        next.repeatMode = item.isAudio ? mode : .off
        if item.isAudio, shuffled { next.setShuffled(true) }
        queue = next
        present(item)
        start(item, fromStart: fromStart)
    }

    /// Episodes bring their whole series, wherever they were tapped. A film stands alone.
    private func surroundings(of item: MediaItem, among items: [MediaItem]) -> [UUID] {
        guard item.kind == .episode, let series = item.seriesName else { return items.isEmpty ? [item.id] : items.map(\.id) }
        return library.items(#Predicate { $0.seriesName == series }).filter { $0.kind == .episode }
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }.map(\.id)
    }

    private func present(_ item: MediaItem) {
        if item.isAudio { isListeningPresented = true } else { isPlayerPresented = true }
    }

    private func start(_ item: MediaItem, fromStart: Bool = false, at chosen: Double? = nil) {
        guard Merula.shared.mayPlay(item) else { return refused(item) }
        savePosition()
        loading?.cancel()
        subtitles.end()
        let previous = engine
        previous?.onEvent = nil
        (breaks, lastBreak) = (0, nil)
        self.item = item
        failure = nil
        phase = .loading
        metrics = PlaybackMetrics()
        loop = LoopRange()
        isSoundOnly = false
        isBoosting = false
        audioTracks = []
        pictureSize = nil
        let sinceLast = item.lastPlayedAt.map { Date().timeIntervalSince($0) }
        let start = chosen ?? (fromStart || !preferences.playback.resumes || item.isWatched ? 0
            : ResumePolicy.start(position: item.position, duration: item.duration, sinceLastPlayed: sinceLast))
        clock.time = start
        clock.duration = item.duration
        clock.buffered = start
        nowPlaying.update(for: self)

        loading = Task {
            previous?.pause()
            do {
                let lease = try await library.open(item)
                try Task.checkCancellation()
                self.lease = lease
                await AudioSession.activate(forVideo: !item.isAudio)
                let choice = await MediaInspector.engineChoice(for: lease.url, container: item.isInspected && !item.isRemote ? item.container : nil)
                try Task.checkCancellation()
                var attempts = choice.attempts
                // What worked last time goes first.
                if let proven = item.provenEngine, attempts.contains(proven), attempts.first != proven { attempts = [proven] + attempts.filter { $0 != proven } }
                Log.playback.info("Engine order \(attempts.map(\.rawValue).joined(separator: ", "), privacy: .public) because \(choice.reason.rawValue, privacy: .public)")
                remainingAttempts = attempts
                await tryNextEngine(url: lease.url, at: start, autoplay: true)
            } catch is CancellationError {
            } catch {
                // Another title was chosen while this one was being looked for.
                guard !Task.isCancelled else { return }
                let access = error as? FileAccessError
                fail(access == .missing ? .missingFile : access == .denied ? .accessDenied : .unsupported)
            }
        }
    }

    /// Tries engines in order from the same position. People only see a slightly longer start.
    private func tryNextEngine(url: URL, at time: Double, autoplay: Bool, after earlier: PlaybackFailure? = nil, isContinuing: Bool = false) async {
        guard let item else { return }
        guard !remainingAttempts.isEmpty else { return fail(earlier ?? .unsupported) }
        let kind = remainingAttempts.removeFirst()
        let began = ContinuousClock.now
        let interval = Log.signposter.beginInterval("Start playback")
        defer { Log.signposter.endInterval("Start playback", interval) }
        do {
            let next = try makeEngine(kind)
            if let engine, engine !== next { engine.unload(); engine.onEvent = nil }
            use(next)
            let language = preferences.audio.language
            try await next.load(EngineRequest(url: url, startTime: time, rate: speed, isAudioOnly: item.isAudio, autoplay: autoplay,
                                              audioLanguages: language.isEmpty ? [] : [language],
                                              audioTrack: item.provenEngine == kind ? item.audioTrackIndex : nil))
            try Task.checkCancellation()
            guard self.item?.id == item.id, engine === next else { return }
            metrics.timeToFirstFrame = (ContinuousClock.now - began).seconds
            Log.playback.info("Started with \(kind.rawValue, privacy: .public) in \(self.metrics.timeToFirstFrame ?? 0, format: .fixed(precision: 2)) s")
            if item.provenEngine != kind { item.provenEngine = kind }
            item.lastPlayedAt = Date()
            if !isContinuing { item.playCount += 1 }
            if item.isWatched { item.isWatched = false }
            refresh()
            if item.duration <= 0, next.duration > 0 { item.duration = next.duration }
            library.save()
            if isContinuing { subtitles.moveTo(next) } else { subtitles.begin(item, engine: next, fileURL: url) }
            startTicking()
            nowPlaying.update(for: self)
        } catch is CancellationError {
        } catch PlaybackFailure.cancelled {
        } catch {
            guard self.item?.id == item.id, !Task.isCancelled else { return }
            let reason = error as? PlaybackFailure ?? .unsupported
            Log.playback.notice("\(kind.rawValue, privacy: .public) could not start: \(String(describing: reason), privacy: .public)")
            // Another engine cannot bring back a missing file, a connection or a licence.
            guard [.unsupported, .serverProblem].contains(reason) else { return fail(reason) }
            await tryNextEngine(url: url, at: time, autoplay: autoplay, after: reason, isContinuing: isContinuing)
        }
    }

    private func makeEngine(_ kind: EngineKind) throws -> any PlaybackEngine {
        switch kind {
        case .apple: return apple
        case .universal:
            if let universal { return universal }
            let new = try UniversalEngine()
            universal = new
            return new
        }
    }

    private func use(_ next: any PlaybackEngine) {
        engine = next
        engineKind = next.kind
        surface = next.surface
        next.onEvent = { [weak self] in self?.handle($0) }
        next.setFit(fit)
        next.setPictureEnabled(true)
        next.setContinuesInBackground(item?.isAudio == true || preferences.playback.continuesInBackground)
        let pip = next.pictureInPicture
        pip.setStartsAutomatically(preferences.playback.startsPictureInPicture)
        pip.onChange = { [weak self, weak pip] in
            guard let self, let pip else { return }
            self.canUsePictureInPicture = pip.isPossible
            let active = pip.isActive
            if active != self.isPictureInPictureActive {
                self.isPictureInPictureActive = active
                (self.engine as? AppleEngine)?.setSystemDrawsCaptions(active)
            }
        }
        pip.onRestore = { [weak self] done in
            self?.isPlayerPresented = true
            done(true)
        }
        canUsePictureInPicture = pip.isPossible
    }

    // MARK: Events

    private func handle(_ event: EngineEvent) {
        switch event {
        case .changed: refresh()
        case .ended: finished()
        case .failed(let reason):
            // Broke in the middle. It played until here, so the file is opened again at the same moment, and only then by the other engine.
            // Ten good seconds in between make it a new incident.
            if let lastBreak, ContinuousClock.now - lastBreak > .seconds(10) { breaks = 0 }
            guard let lease, reason == .unsupported, let kind = engineKind, breaks < 3 else { return fail(reason) }
            breaks += 1
            lastBreak = .now
            Log.playback.notice("Playback broke at \(self.clock.time, format: .fixed(precision: 1)) s, opening the file again")
            remainingAttempts = breaks == 1 ? [kind, kind.other] : [kind.other, kind]
            let wasPlaying = engine?.signals.wantsPlayback ?? true
            isSeeking = false
            seekGeneration += 1
            phase = .loading
            loading?.cancel()
            loading = Task { await tryNextEngine(url: lease.url, at: clock.time, autoplay: wasPlaying, after: reason, isContinuing: true) }
        }
    }

    private func refresh() {
        guard let engine else { return }
        let new = engine.signals.phase
        if new != phase, failure == nil {
            if new == .buffering, phase == .playing, !isSeeking { metrics.stalls += 1 }
            phase = new
            nowPlaying.update(for: self)
            UIApplication.shared.isIdleTimerDisabled = new.isActive && item?.isAudio == false
        }
        if engine.duration > 0, clock.duration != engine.duration { clock.duration = engine.duration }
        if clock.buffered != engine.bufferedUntil { clock.buffered = engine.bufferedUntil }
        if audioTracks != engine.audioTracks { audioTracks = engine.audioTracks }
        if selectedAudioTrack != engine.selectedAudioTrack { selectedAudioTrack = engine.selectedAudioTrack }
        if isSeekable != engine.isSeekable { isSeekable = engine.isSeekable }
        if pictureSize != engine.pictureSize { pictureSize = engine.pictureSize }
        subtitles.refreshTracks()
    }

    private func finished() {
        guard let item else { return }
        if loop.isComplete, let start = loop.start {
            if engine?.kind == .universal {
                // That engine cannot go back once it has reached the end, so it opens the file again.
                let range = loop
                self.start(item, at: start)
                loop = range
                return
            }
            Task {
                await engine?.seek(to: start, precisely: true)
                resume()
            }
            return
        }
        item.position = 0
        item.isWatched = true
        library.save()
        phase = .ended
        clock.time = clock.duration
        nowPlaying.update(for: self)
        if sleepTimer == .endOfTitle { return setSleepTimer(nil) }
        guard item.isAudio || preferences.playback.playsNextAutomatically else { return stayAtEnd() }
        if queue.repeatMode == .one { return start(item, fromStart: true) }
        if let id = queue.advance(automatically: true), let next = library.item(id), id != item.id || queue.repeatMode == .all {
            start(next, fromStart: item.isAudio)
        } else {
            stayAtEnd()
        }
    }

    private func stayAtEnd() {
        UIApplication.shared.isIdleTimerDisabled = false
        stopTicking()
    }

    private func fail(_ reason: PlaybackFailure) {
        savePosition()
        engine?.unload()
        failure = reason
        phase = .failed
        stopTicking()
        UIApplication.shared.isIdleTimerDisabled = false
        nowPlaying.update(for: self)
    }

    /// Try again after the reason went away.
    func retry() {
        guard let item else { return }
        item.provenEngine = nil
        start(item)
    }

    // MARK: Transport

    func togglePlayPause() { isPlaying ? pause() : resume() }

    func resume() {
        guard let item, let engine else { return }
        guard Merula.shared.mayPlay(item) else { return Merula.shared.trialEnded() }
        if phase == .ended { return start(item, fromStart: true) }
        guard failure == nil else { return retry() }
        Task { await AudioSession.activate(forVideo: !item.isAudio) }
        engine.play()
        startTicking()
        refresh()
    }

    func pause() {
        engine?.pause()
        refresh()
        savePosition()
        if item?.isAudio == true { stopTicking() }
    }

    func seek(to time: Double, precisely: Bool = true) {
        guard let engine, failure == nil else { return }
        let target = min(max(0, time), clock.duration > 0 ? clock.duration : .greatestFiniteMagnitude)
        // An engine that reached the end has let go of the file.
        if phase == .ended, let item { return start(item, at: target) }
        seekGeneration += 1
        let generation = seekGeneration
        isSeeking = true
        clock.time = target
        subtitles.update(at: target)
        let began = ContinuousClock.now
        Task {
            await engine.seek(to: target, precisely: precisely)
            // A newer seek owns the clock now.
            guard generation == seekGeneration else { return }
            isSeeking = false
            // Pressing play during a jump can get lost.
            if engine.signals.wantsPlayback { engine.play() }
            metrics.lastSeek = (ContinuousClock.now - began).seconds
            refresh()
            nowPlaying.update(for: self)
            savePosition()
        }
    }

    func skip(_ seconds: Double) { seek(to: clock.time + seconds) }

    func stepFrame(_ frames: Int) {
        guard phase != .loading else { return }
        if isPlaying { pause() }
        let rate = (item?.frameRate).flatMap { $0 > 1 ? $0 : nil } ?? 25
        seek(to: clock.time + Double(frames) / rate)
    }

    func setSpeed(_ value: Double) {
        speed = min(value, engine?.fastestRate ?? 2)
        engine?.setRate(speed)
        if preferences.playback.remembersSpeed { preferences.playback.speed = speed }
        nowPlaying.update(for: self)
    }

    /// Twice the speed while a finger rests on the picture.
    func setBoost(_ on: Bool) {
        guard on != isBoosting, !on || phase.isActive else { return }
        isBoosting = on
        engine?.setRate(on ? PlaybackSpeed.boost : speed)
    }

    func setFit(_ new: PictureFit) {
        fit = new
        engine?.setFit(new)
    }

    func markLoop() { loop.mark(at: clock.time) }

    func setSoundOnly(_ on: Bool) {
        isSoundOnly = on
        engine?.setPictureEnabled(!on)
        if on { engine?.setContinuesInBackground(true) } else { engine?.setContinuesInBackground(preferences.playback.continuesInBackground) }
    }

    func selectAudioTrack(_ track: EngineTrack) {
        engine?.selectAudioTrack(track.id)
        selectedAudioTrack = track.id
        item?.audioTrackIndex = track.id
        library.save()
        show(Self.label(track, index: audioTracks.firstIndex(of: track) ?? 0), symbol: "waveform")
    }

    static func label(_ track: EngineTrack, index: Int) -> String {
        if let language = track.language.flatMap(SubtitleController.languageName) { return language }
        return track.name.isEmpty ? String(here: "Audio \(index + 1)") : track.name
    }

    func thumbnail(at time: Double) async -> CGImage? { await engine?.thumbnail(at: time) }

    func startPictureInPicture() { engine?.pictureInPicture.start() }
    func stopPictureInPicture() { engine?.pictureInPicture.stop() }

    // MARK: Queue

    func next() {
        guard let id = queue.advance(automatically: false), let next = library.item(id) else { return }
        start(next, fromStart: next.isAudio)
    }

    func previous() {
        if clock.time > 4, item?.isAudio == true { return seek(to: 0) }
        guard let id = queue.goBack(), let previous = library.item(id) else { return seek(to: 0) }
        start(previous, fromStart: previous.isAudio)
    }

    func jump(to item: MediaItem) {
        queue.jump(to: item.id)
        start(item, fromStart: item.isAudio)
    }

    func playNext(_ item: MediaItem) {
        guard self.item != nil else { return play(item) }
        queue.playNext(item.id)
        show(String(here: "Plays next"), symbol: "text.line.first.and.arrowtriangle.forward")
    }

    func addToQueue(_ item: MediaItem) {
        guard self.item != nil else { return play(item) }
        queue.append(item.id)
        show(String(here: "Added to the queue"), symbol: "text.append")
    }

    func removeFromQueue(_ id: UUID) { queue.remove(id) }
    func moveUpcoming(from offsets: IndexSet, to destination: Int) { queue.moveUpcoming(from: offsets, to: destination) }
    func toggleShuffle() { queue.setShuffled(!queue.isShuffled) }
    func cycleRepeat() { queue.repeatMode = queue.repeatMode.next }

    // MARK: Leaving

    /// Closes the player. The picture goes on in its own window when that is open.
    func closePlayer() {
        isPlayerPresented = false
        if !isPictureInPictureActive { stop() }
    }

    /// The free minutes of this title are over.
    private func refused(_ item: MediaItem) {
        stop()
        Merula.shared.trialEnded()
    }

    func stop() {
        savePosition()
        loading?.cancel()
        subtitles.end()
        engine?.unload()
        engine?.onEvent = nil
        engine = nil
        engineKind = nil
        surface = nil
        lease = nil
        item = nil
        failure = nil
        phase = .idle
        queue = PlayQueue()
        setSleepTimer(nil)
        stopTicking()
        isPlayerPresented = false
        isListeningPresented = false
        UIApplication.shared.isIdleTimerDisabled = false
        nowPlaying.update(for: self)
        Task { await AudioSession.deactivate() }
    }

    /// Something was removed from the library while it was playing.
    func forget(_ ids: Set<UUID>) {
        if let item, ids.contains(item.id) { stop() } else { ids.forEach { queue.remove($0) } }
    }

    func savePosition() {
        guard let item, engine != nil, failure == nil, phase != .loading, phase != .ended, phase != .idle, clock.time.isFinite else { return }
        lastSave = Date()
        PlaybackCheckpoint.clear()
        item.position = clock.time
        if clock.duration > 0 {
            item.duration = clock.duration
            if !item.isAudio, ResumePolicy.isFinished(position: clock.time, duration: clock.duration) { item.isWatched = true }
        }
        library.save()
    }

    // MARK: Time

    private func startTicking() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard let engine, !isSeeking, failure == nil, phase != .ended, phase != .loading else { return }
        let time = engine.time
        if phase != .paused || abs(time - clock.time) > 0.2 {
            // Labels change once a second and the bar moves slowly, so four updates a second are plenty.
            if abs(time - clock.time) >= 0.25 { clock.time = time }
            subtitles.update(at: time)
        } else {
            subtitles.update(at: time)
        }
        if let start = loop.jump(at: time) { return seek(to: start) }
        watch(time)
        if phase == .playing, Date().timeIntervalSince(lastSave) > 5, let item {
            // The library is written on pause and close. In between a tiny note is enough, and no list has to redraw.
            lastSave = Date()
            PlaybackCheckpoint(id: item.id, position: time, duration: clock.duration, date: Date()).store()
        }
        if let dropped = (engine as? AppleEngine)?.droppedFrames, preferences.playback.showsDetails, metrics.droppedFrames != dropped { metrics.droppedFrames = dropped }
    }

    /// Playing, but the clock stands still: an engine can miss its start right after a jump. A file on the device never has a reason to
    /// wait this long, so it is started again, and if that does not help, sent to the same place once more.
    private func watch(_ time: Double) {
        guard phase.isActive, item?.isRemote == false, clock.duration <= 0 || time < clock.duration - 1 else { return stuckSince = nil }
        guard abs(time - watchedTime) < 0.05 else {
            watchedTime = time
            stuckSince = nil
            nudges = 0
            return
        }
        guard let since = stuckSince else { return stuckSince = .now }
        // An engine that says it is filling its buffer gets time. One that claims to play does not need it.
        guard ContinuousClock.now - since > .seconds(phase == .buffering ? 6 : nudges == 0 ? 1.2 : 3), nudges < 3 else { return }
        stuckSince = nil
        nudges += 1
        metrics.nudges += 1
        Log.playback.notice("Stuck at \(time, format: .fixed(precision: 2)) s, push \(self.nudges)")
        if nudges == 1 { engine?.play() } else { seek(to: time) }
    }

    // MARK: Sleep

    func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = timer
        sleepDate = nil
        guard case .minutes(let minutes) = timer else { return }
        let date = Date().addingTimeInterval(Double(minutes) * 60)
        sleepDate = date
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(Double(minutes) * 60))
            guard !Task.isCancelled else { return }
            pause()
            sleepTimer = nil
            sleepDate = nil
        }
    }

    // MARK: Messages

    func show(_ text: String, symbol: String) {
        let new = Message(text: text, symbol: symbol)
        message = new
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if message?.id == new.id { message = nil }
        }
    }

    // MARK: System

    private func observeSystem() {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self.resumeAfterInterruption = self.isPlaying
                if self.isPlaying { self.pause() }
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if self.resumeAfterInterruption, options.contains(.shouldResume) { self.resume() }
                self.resumeAfterInterruption = false
            }
        }.store(in: &observers)
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            // Headphones came out: silence is what people expect.
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable, self?.isPlaying == true else { return }
            self?.pause()
        }.store(in: &observers)
        center.publisher(for: UIApplication.didEnterBackgroundNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.savePosition()
            guard let self, let item = self.item, !item.isAudio, !self.isSoundOnly, !self.preferences.playback.continuesInBackground,
                  !self.isPictureInPictureActive else { return }
            self.pause()
        }.store(in: &observers)
        center.publisher(for: UIApplication.willTerminateNotification).sink { [weak self] _ in self?.savePosition() }.store(in: &observers)
    }
}

/// The last known moment of the running title. It brings the position back after a crash or a flat battery.
nonisolated struct PlaybackCheckpoint: Codable, Equatable {
    let id: UUID
    let position: Double
    let duration: Double
    let date: Date

    private static let key = "playback.checkpoint"

    func store(in defaults: UserDefaults = .merula) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    static func clear(in defaults: UserDefaults = .merula) { defaults.removeObject(forKey: key) }
    static func read(from defaults: UserDefaults = .merula) -> PlaybackCheckpoint? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PlaybackCheckpoint.self, from: $0) }
    }
}

extension Duration {
    nonisolated var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
