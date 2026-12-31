import AetherEngine
import AVFoundation
import Combine
import OSLog
import SahraCore
import UIKit

/// Plays what Apple's player cannot open: FFmpeg reads the file, VideoToolbox decodes it in hardware where the
/// device can, and software decoders cover the rest. Built on AetherEngine (LGPL 3.0 with an App Store exception).
final class UniversalEngine: PlaybackEngine {
    let kind = EngineKind.universal
    var onEvent: ((EngineEvent) -> Void)?

    private let engine: AetherEngine
    private let view = AetherPlayerView()
    var surface: UIView { view }

    private var observers = Set<AnyCancellable>()
    private var isLoaded = false
    private var wantsPlayback = false
    private var hasEnded = false
    private var hasFailed = false
    private var rate = 1.0
    private var url: URL?
    private lazy var pip = UniversalPictureInPicture(engine: engine)

    init() throws {
        engine = try AetherEngine()
        // The interface here is Sahra's own, so the audio session and the Now Playing card stay with PlaybackCenter.
        engine.nativeAudioSessionActivationEnabled = true
        engine.bind(view: view)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .black
        observe()
    }

    private func observe() {
        engine.$playbackPhase.receive(on: DispatchQueue.main).sink { [weak self] phase in self?.follow(phase) }.store(in: &observers)
        engine.$subtitleTracks.map { _ in () }
            .merge(with: engine.$audioTracks.map { _ in () }, engine.$activeAudioTrackIndex.map { _ in () }, engine.$duration.map { _ in () })
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.onEvent?(.changed) }.store(in: &observers)
        engine.clock.$bufferedPosition.throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.onEvent?(.changed) }.store(in: &observers)
    }

    private func follow(_ phase: PlaybackPhase) {
        guard isLoaded else { return }
        switch phase {
        case .ended:
            guard !hasEnded else { return }
            hasEnded = true
            wantsPlayback = false
            onEvent?(.ended)
        case .error:
            guard !hasFailed else { return }
            hasFailed = true
            onEvent?(.failed(Self.failure(from: engine.errorInfo?.kind)))
        case .paused:
            // Parked on the last frame is the end of a title that reported no `.ended`.
            if wantsPlayback, engine.duration > 0, engine.clock.currentTime >= engine.duration - 0.35 {
                hasEnded = true
                wantsPlayback = false
                onEvent?(.ended)
            } else {
                onEvent?(.changed)
            }
        default: onEvent?(.changed)
        }
    }

    var signals: EngineSignals {
        let stalled: Bool = switch engine.playbackPhase {
        case .loading, .rebuffering, .stalled, .seeking: true
        default: false
        }
        return EngineSignals(isLoaded: isLoaded, wantsPlayback: wantsPlayback, isStalled: stalled, hasEnded: hasEnded, hasFailed: hasFailed)
    }

    var time: Double { engine.clock.currentTime }
    var duration: Double { engine.duration }
    var bufferedUntil: Double { engine.clock.bufferedPosition }
    var isSeekable: Bool { engine.isSourceSeekable ?? (engine.duration > 0) }
    var pictureSize: CGSize? {
        engine.sourceVideoWidth > 0 ? CGSize(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight)) : nil
    }
    var fastestRate: Double { Double(engine.maxSupportedRate) }

    // MARK: Loading

    func load(_ request: EngineRequest) async throws {
        unload()
        url = request.url
        rate = request.rate
        var options = LoadOptions()
        options.autoplay = false
        options.audioOnly = request.isAudioOnly
        // Keeps audio files on the host that leaves the Now Playing card alone.
        if request.isAudioOnly { options.preferredDecodePath = .software }
        options.preferredAudioLanguages = request.audioLanguages
        options.prepareNativeSubtitles = true
        do {
            _ = try await engine.load(url: request.url, startPosition: request.startTime > 0 ? request.startTime : nil, options: options,
                                      audioSourceStreamIndex: request.audioTrack.map { Int32($0) })
        } catch is CancellationError {
            throw PlaybackFailure.cancelled
        } catch {
            Log.playback.error("Universal engine could not open the file: \(String(describing: error), privacy: .public)")
            throw Self.failure(from: engine.errorInfo?.kind)
        }
        if case .error = engine.state { throw Self.failure(from: engine.errorInfo?.kind) }
        guard engine.audioTracks.count + (pictureSize == nil ? 0 : 1) > 0 else { throw PlaybackFailure.unsupported }
        isLoaded = true
        engine.setRate(Float(request.rate))
        if request.autoplay { play() } else { onEvent?(.changed) }
        if !request.isAudioOnly { await firstPicture() }
    }

    private func firstPicture() async {
        let deadline = ContinuousClock.now + .seconds(4)
        while !engine.hasFirstFrameReadyForDisplay, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private static func failure(from kind: PlaybackErrorKind?) -> PlaybackFailure {
        switch kind {
        case .sourceRefused, .sourceRateLimited, .sourceCertificateRejected, .liveSourceUnavailable, .vodSourceFailed, .hlsIngestFailed: .serverProblem
        case .storageExhausted: .storageFull
        default: .unsupported
        }
    }

    // MARK: Transport

    func play() {
        hasEnded = false
        wantsPlayback = true
        engine.play()
        onEvent?(.changed)
    }

    func pause() {
        wantsPlayback = false
        engine.pause()
        onEvent?(.changed)
    }

    func seek(to time: Double, precisely: Bool) async {
        guard time.isFinite else { return }
        hasEnded = false
        let limit = duration > 0 ? max(0, duration - 0.2) : time
        await engine.seek(to: min(max(0, time), limit), exact: precisely)
        onEvent?(.changed)
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        engine.setRate(Float(rate))
    }

    func setFit(_ fit: PictureFit) { engine.videoGravity = fit.gravity }
    func setPictureEnabled(_ enabled: Bool) { view.isHidden = !enabled }
    func setContinuesInBackground(_ continues: Bool) { engine.backgroundPlaybackEnabled = continues }

    // MARK: Tracks

    var audioTracks: [EngineTrack] { engine.audioTracks.map(Self.track) }
    var subtitleTracks: [EngineTrack] { engine.subtitleTracks.filter { !$0.isExternal }.map(Self.track) }
    var selectedAudioTrack: Int? { engine.activeAudioTrackIndex }

    private static func track(_ info: TrackInfo) -> EngineTrack {
        let layout = switch info.channels {
        case 0: ""
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(info.channels)"
        }
        let detail = [CodecNames.display(info.codec), layout].filter { !$0.isEmpty }.joined(separator: " · ")
        return EngineTrack(id: info.id, name: info.name, language: info.language, detail: detail.isEmpty ? nil : detail, isDefault: info.isDefault,
                           isForced: info.isForced, isHearingImpaired: info.isHearingImpaired)
    }

    func selectAudioTrack(_ id: Int) { engine.selectAudioTrack(index: id) }

    func selectSubtitleTrack(_ id: Int?) {
        if let id { engine.selectSubtitleTrack(index: id) } else { engine.clearSubtitle() }
    }

    func selectSecondSubtitleTrack(_ id: Int?) -> Bool {
        if let id { engine.selectSecondarySubtitleTrack(index: id) } else if engine.isSecondarySubtitleActive { engine.clearSecondarySubtitle() }
        return true
    }

    func captions(at time: Double) -> [DisplayedCaption] { Self.active(engine.subtitleCues, at: captionTime(time), source: "a") }
    func secondCaptions(at time: Double) -> [DisplayedCaption] { Self.active(engine.secondarySubtitleCues, at: captionTime(time), source: "b") }

    /// Cues are stamped with the file's own timestamps, which do not always start at zero.
    private func captionTime(_ time: Double) -> Double { time + (engine.clock.sourceTime - engine.clock.currentTime) }

    private static func active(_ cues: [SubtitleCue], at time: Double, source: String) -> [DisplayedCaption] {
        cues.lazy.filter { $0.startTime <= time && $0.endTime > time }.compactMap { cue -> DisplayedCaption? in
            let content: DisplayedCaption.Content
            switch cue.body {
            case .text(let text):
                content = .text(runs: [CaptionRun(text)], placement: placement(cue))
            case .richText(let runs):
                content = .text(runs: runs.map {
                    CaptionRun($0.text, bold: $0.isBold, italic: $0.isItalic, underline: $0.isUnderlined, strikethrough: $0.isStruckThrough,
                               color: $0.color.map { CaptionColor(red: $0.r, green: $0.g, blue: $0.b) })
                }, placement: placement(cue))
            case .image(let image):
                content = .picture(CaptionPicture(image: image.cgImage, frame: image.position))
            }
            return DisplayedCaption(id: "\(source).\(cue.id)", start: cue.startTime, end: cue.endTime, content: content)
        }
    }

    private static func placement(_ cue: SubtitleCue) -> CaptionPlacement? {
        cue.placement.map { CaptionPlacement(alignment: $0.alignment ?? 2, x: $0.position.map { Double($0.x) }, y: $0.position.map { Double($0.y) }) }
    }

    // MARK: Extras

    func thumbnail(at time: Double) async -> CGImage? {
        guard engine.supportsCacheBackedStills else { return nil }
        return await engine.scrubThumbnail(atSeconds: time, maxWidth: 360)
    }

    var pictureInPicture: PictureInPictureControl { pip }

    func unload() {
        if isLoaded || url != nil { engine.stop() }
        url = nil
        view.isHidden = false
        (isLoaded, wantsPlayback, hasEnded, hasFailed) = (false, false, false, false)
    }
}

private final class UniversalPictureInPicture: PictureInPictureControl {
    private let session: PictureInPictureSession
    private weak var engine: AetherEngine?
    private var observers = Set<AnyCancellable>()
    var onChange: (() -> Void)?
    var onRestore: ((@escaping (Bool) -> Void) -> Void)?

    init(engine: AetherEngine) {
        session = PictureInPictureSession(engine: engine)
        self.engine = engine
        session.onRestoreUserInterface = { [weak self] done in
            if let restore = self?.onRestore { restore(done) } else { done(false) }
        }
        session.$isPossible.combineLatest(session.$isActive).receive(on: DispatchQueue.main).sink { [weak self] _, active in
            // Sahra's overlay cannot follow the picture into its window, so the engine draws the subtitles there.
            self?.engine?.setNativeSubtitleRendering(active)
            self?.onChange?()
        }.store(in: &observers)
    }

    var isPossible: Bool { session.isPossible }
    var isActive: Bool { session.isActive }
    func setStartsAutomatically(_ automatic: Bool) { session.canStartAutomaticallyFromInline = automatic }
    func start() { session.start() }
    func stop() { session.stop() }
}
