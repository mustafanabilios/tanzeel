import AVFoundation
import AVKit
import Combine
import SahraCore
import UIKit

/// AVPlayer. Plays everything Apple's frameworks decode, with the best battery life and full AirPlay.
final class AppleEngine: NSObject, PlaybackEngine {
    let kind = EngineKind.apple
    var onEvent: ((EngineEvent) -> Void)?

    private let player = AVPlayer()
    private let layerView = PlayerLayerView()
    var surface: UIView { layerView }

    private var item: AVPlayerItem?
    private var asset: AVURLAsset?
    private var observers = Set<AnyCancellable>()
    private var wantsPlayback = false
    private var isLoaded = false
    private var hasEnded = false
    private var hasFailed = false
    private var rate = 1.0
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var fallbackAudio: [EngineTrack] = []

    private let captionOutput = AVPlayerItemLegibleOutput()
    private lazy var captionReceiver = CaptionReceiver()
    private lazy var pip = LayerPictureInPicture(layer: layerView.playerLayer)

    private(set) var audioTracks: [EngineTrack] = []
    private(set) var subtitleTracks: [EngineTrack] = []

    override init() {
        super.init()
        layerView.playerLayer.player = player
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.onEvent?(.changed) }.store(in: &observers)
    }

    var signals: EngineSignals {
        EngineSignals(isLoaded: isLoaded, wantsPlayback: wantsPlayback,
                      isStalled: wantsPlayback && player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                      hasEnded: hasEnded, hasFailed: hasFailed)
    }

    var time: Double { player.currentTime().seconds.finite ?? 0 }
    var duration: Double { item?.duration.seconds.finite ?? 0 }
    var bufferedUntil: Double {
        let now = time
        let range = item?.loadedTimeRanges.map(\.timeRangeValue).first { $0.start.seconds <= now + 0.5 && $0.end.seconds >= now }
        return range?.end.seconds.finite ?? now
    }
    var isSeekable: Bool { duration > 0 || !(item?.seekableTimeRanges.isEmpty ?? true) }
    var pictureSize: CGSize? { item.map(\.presentationSize).flatMap { $0.width > 0 ? $0 : nil } }
    var fastestRate: Double { 2 }

    // MARK: Loading

    func load(_ request: EngineRequest) async throws {
        unload()
        let asset = AVURLAsset(url: request.url)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        captionReceiver.reset()
        captionOutput.suppressesPlayerRendering = true
        captionOutput.advanceIntervalForDelegateInvocation = 4
        captionOutput.setDelegate(captionReceiver, queue: .main)
        item.add(captionOutput)
        self.asset = asset
        self.item = item
        rate = request.rate
        player.defaultRate = Float(request.rate)
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.replaceCurrentItem(with: item)
        observe(item)

        try await ready(item, isRemote: !request.url.isFileURL)
        try Task.checkCancellation()
        await loadTracks(asset, item: item, request: request)
        try Task.checkCancellation()
        guard self.item === item else { throw PlaybackFailure.cancelled }

        if request.startTime > 0 { await seek(to: request.startTime, precisely: true) }
        try Task.checkCancellation()
        isLoaded = true
        if request.autoplay { play() } else { onEvent?(.changed) }
        if !request.isAudioOnly { await firstPicture() }
    }

    private func ready(_ item: AVPlayerItem, isRemote: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(isRemote ? 25 : 12)
        while item.status == .unknown {
            guard ContinuousClock.now < deadline else { throw isRemote ? PlaybackFailure.serverProblem : .unsupported }
            try await Task.sleep(for: .milliseconds(20))
        }
        if item.status == .failed { throw Self.failure(from: item.error) }
    }

    private func firstPicture() async {
        let deadline = ContinuousClock.now + .seconds(4)
        while !layerView.playerLayer.isReadyForDisplay, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func loadTracks(_ asset: AVURLAsset, item: AVPlayerItem, request: EngineRequest) async {
        audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
        subtitleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
        if let audioGroup {
            audioTracks = audioGroup.options.enumerated().map { index, option in
                EngineTrack(id: index, name: option.displayName, language: option.extendedLanguageTag, isDefault: option == audioGroup.defaultOption)
            }
            let wanted = request.audioTrack.flatMap { audioGroup.options.indices.contains($0) ? $0 : nil }
                ?? request.audioLanguages.lazy.compactMap { language in
                    self.audioTracks.first { LanguageTag.matches($0.language, language) }?.id
                }.first
            if let wanted { item.select(audioGroup.options[wanted], in: audioGroup) }
        } else if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            let language = try? await track.load(.extendedLanguageTag)
            fallbackAudio = [EngineTrack(id: 0, name: "", language: language ?? nil, isDefault: true)]
            audioTracks = fallbackAudio
        }
        if let subtitleGroup {
            subtitleTracks = subtitleGroup.options.enumerated().compactMap { index, option in
                guard option.mediaType == .subtitle || option.mediaType == .closedCaption || option.mediaType == .text else { return nil }
                return EngineTrack(id: index, name: option.displayName, language: option.extendedLanguageTag,
                                   isForced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                                   isHearingImpaired: option.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility))
            }
            item.select(nil, in: subtitleGroup)
        }
    }

    private func observe(_ item: AVPlayerItem) {
        let center = NotificationCenter.default
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] status in
            guard let self, status == .failed, self.isLoaded, self.item === item else { return }
            self.fail(Self.failure(from: item?.error))
        }.store(in: &itemObservers)
        item.publisher(for: \.loadedTimeRanges).throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.onEvent?(.changed) }.store(in: &itemObservers)
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.hasEnded = true
                self.wantsPlayback = false
                self.onEvent?(.ended)
            }.store(in: &itemObservers)
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.fail(Self.failure(from: note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error))
            }.store(in: &itemObservers)
    }
    private var itemObservers = Set<AnyCancellable>()

    private func fail(_ failure: PlaybackFailure) {
        guard !hasFailed else { return }
        hasFailed = true
        onEvent?(.failed(failure))
    }

    nonisolated static func failure(from error: (any Error)?) -> PlaybackFailure {
        guard let error = error as NSError? else { return .unsupported }
        let chain = [error] + (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { [$0] }.orEmpty
        for part in chain {
            switch (part.domain, part.code) {
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
                 (NSURLErrorDomain, NSURLErrorDataNotAllowed): return .offline
            case (NSURLErrorDomain, NSURLErrorFileDoesNotExist), (NSCocoaErrorDomain, NSFileReadNoSuchFileError): return .missingFile
            case (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile), (NSCocoaErrorDomain, NSFileReadNoPermissionError): return .accessDenied
            case (NSURLErrorDomain, _): return .serverProblem
            case (AVFoundationErrorDomain, AVError.contentIsProtected.rawValue), (AVFoundationErrorDomain, AVError.contentIsNotAuthorized.rawValue): return .protected
            default: continue
            }
        }
        return .unsupported
    }

    // MARK: Transport

    func play() {
        guard item != nil else { return }
        hasEnded = false
        wantsPlayback = true
        player.playImmediatelyIfLocal(at: Float(rate), isLocal: asset?.url.isFileURL ?? true)
        onEvent?(.changed)
    }

    func pause() {
        wantsPlayback = false
        player.pause()
        onEvent?(.changed)
    }

    func seek(to time: Double, precisely: Bool) async {
        guard time.isFinite else { return }
        let limit = duration > 0 ? max(0, duration - 0.1) : time
        let target = CMTime(seconds: min(max(0, time), limit), preferredTimescale: 600)
        let tolerance = precisely ? CMTime.zero : CMTime(seconds: 0.6, preferredTimescale: 600)
        hasEnded = false
        captionReceiver.reset()
        _ = await player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
        onEvent?(.changed)
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        player.defaultRate = Float(rate)
        if wantsPlayback { player.rate = Float(rate) }
    }

    func setFit(_ fit: PictureFit) {
        layerView.playerLayer.videoGravity = fit.gravity
    }

    func setPictureEnabled(_ enabled: Bool) {
        // Without a layer the system stops decoding video and only the sound uses power.
        layerView.playerLayer.player = enabled ? player : nil
    }

    func setContinuesInBackground(_ continues: Bool) {
        player.audiovisualBackgroundPlaybackPolicy = continues ? .continuesIfPossible : .pauses
    }

    // MARK: Tracks

    var selectedAudioTrack: Int? {
        guard let audioGroup, let option = item?.currentMediaSelection.selectedMediaOption(in: audioGroup) else { return audioTracks.first?.id }
        return audioGroup.options.firstIndex(of: option)
    }

    func selectAudioTrack(_ id: Int) {
        guard let audioGroup, audioGroup.options.indices.contains(id) else { return }
        item?.select(audioGroup.options[id], in: audioGroup)
        onEvent?(.changed)
    }

    func selectSubtitleTrack(_ id: Int?) {
        captionReceiver.reset()
        guard let subtitleGroup else { return }
        item?.select(id.flatMap { subtitleGroup.options.indices.contains($0) ? subtitleGroup.options[$0] : nil }, in: subtitleGroup)
    }

    func selectSecondSubtitleTrack(_ id: Int?) -> Bool { id == nil }
    func captions(at time: Double) -> [DisplayedCaption] { captionReceiver.captions(at: time) }
    func secondCaptions(at time: Double) -> [DisplayedCaption] { [] }

    // MARK: Extras

    func thumbnail(at time: Double) async -> CGImage? {
        guard let asset, asset.url.isFileURL else { return nil }
        return await Self.still(from: asset, at: time)
    }

    @concurrent
    private nonisolated static func still(from asset: AVURLAsset, at time: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        return try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }

    var droppedFrames: Int? { item?.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) } }

    /// The system draws the captions itself while the picture is in its own window.
    func setSystemDrawsCaptions(_ draws: Bool) { captionOutput.suppressesPlayerRendering = !draws }

    var pictureInPicture: PictureInPictureControl { pip }

    func unload() {
        itemObservers.removeAll()
        item?.remove(captionOutput)
        player.pause()
        player.replaceCurrentItem(with: nil)
        layerView.playerLayer.player = player
        item = nil
        asset = nil
        audioGroup = nil
        subtitleGroup = nil
        audioTracks = []
        subtitleTracks = []
        (isLoaded, wantsPlayback, hasEnded, hasFailed) = (false, false, false, false)
        captionReceiver.reset()
    }
}

private extension AVPlayer {
    func playImmediatelyIfLocal(at rate: Float, isLocal: Bool) {
        // Local files never need to wait for a buffer; streams should.
        automaticallyWaitsToMinimizeStalling = !isLocal
        if isLocal { playImmediately(atRate: rate) } else { play() }
    }
}

private extension Optional where Wrapped == [NSError] {
    nonisolated var orEmpty: [NSError] { self ?? [] }
}

extension Double {
    nonisolated var finite: Double? { isFinite ? self : nil }
}

extension PictureFit {
    nonisolated var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }
}

final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer } // swiftlint:disable:this force_cast — guaranteed by layerClass

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

/// Collects the captions AVFoundation reads out of a file, a few seconds ahead of time.
@MainActor
private final class CaptionReceiver: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private struct Entry { let time: Double; let runs: [CaptionRun] }
    private var entries: [Entry] = []

    func reset() { entries = [] }

    func captions(at time: Double) -> [DisplayedCaption] {
        guard let index = entries.lastIndex(where: { $0.time <= time }), !entries[index].runs.isEmpty else { return [] }
        let end = index + 1 < entries.count ? entries[index + 1].time : .infinity
        return [DisplayedCaption(id: "apple.\(entries[index].time)", start: entries[index].time, end: end,
                                 content: .text(runs: entries[index].runs, placement: nil))]
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        guard let time = itemTime.seconds.finite else { return }
        var runs: [CaptionRun] = []
        for (index, string) in strings.enumerated() {
            if index > 0 { runs.append(CaptionRun("\n")) }
            string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attributes, range, _ in
                func isOn(_ key: CFString) -> Bool { (attributes[NSAttributedString.Key(key as String)] as? NSNumber)?.boolValue ?? false }
                runs.append(CaptionRun(string.attributedSubstring(from: range).string, bold: isOn(kCMTextMarkupAttribute_BoldStyle),
                                       italic: isOn(kCMTextMarkupAttribute_ItalicStyle), underline: isOn(kCMTextMarkupAttribute_UnderlineStyle)))
            }
        }
        let found = runs
        // The output was given the main queue.
        MainActor.assumeIsolated { add(found, at: time) }
    }

    private func add(_ runs: [CaptionRun], at time: Double) {
        entries.removeAll { $0.time >= time }
        entries.append(Entry(time: time, runs: runs))
        if entries.count > 60 { entries.removeFirst(20) }
    }
}

/// Picture in Picture around a player layer.
final class LayerPictureInPicture: NSObject, PictureInPictureControl, AVPictureInPictureControllerDelegate {
    private let controller: AVPictureInPictureController?
    private var observer: AnyCancellable?
    var onChange: (() -> Void)?
    var onRestore: ((@escaping (Bool) -> Void) -> Void)?
    private(set) var isActive = false

    init(layer: AVPlayerLayer) {
        controller = AVPictureInPictureController.isPictureInPictureSupported() ? AVPictureInPictureController(playerLayer: layer) : nil
        super.init()
        controller?.delegate = self
        observer = controller?.publisher(for: \.isPictureInPicturePossible).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.onChange?() }
    }

    var isPossible: Bool { controller?.isPictureInPicturePossible ?? false }
    func setStartsAutomatically(_ automatic: Bool) { controller?.canStartPictureInPictureAutomaticallyFromInline = automatic }
    func start() { controller?.startPictureInPicture() }
    func stop() { controller?.stopPictureInPicture() }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) { update(true) }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { update(false) }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) { update(false) }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        if let onRestore { onRestore(completionHandler) } else { completionHandler(false) }
    }

    private func update(_ active: Bool) {
        isActive = active
        onChange?()
    }
}
