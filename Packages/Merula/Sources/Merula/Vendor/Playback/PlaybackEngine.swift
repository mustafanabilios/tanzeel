import CoreGraphics
import Foundation
import SahraCore
import UIKit

/// How the picture sits in the screen.
nonisolated enum PictureFit: String, CaseIterable, Sendable {
    case fit, fill, stretch
    var next: PictureFit { self == .fit ? .fill : self == .fill ? .stretch : .fit }
}

nonisolated struct EngineTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let language: String?
    /// "AC-3 · 5.1", for tracks that share a language.
    let detail: String?
    let isDefault: Bool
    let isForced: Bool
    let isHearingImpaired: Bool

    init(id: Int, name: String, language: String?, detail: String? = nil, isDefault: Bool = false, isForced: Bool = false, isHearingImpaired: Bool = false) {
        self.id = id
        self.name = name
        self.language = language
        self.detail = detail
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
    }
}

/// A picture subtitle (Blu-ray, DVD) with its place in the frame, 0 to 1 on both axes.
nonisolated struct CaptionPicture: Equatable, @unchecked Sendable {
    let image: CGImage
    let frame: CGRect
}

/// Something to show over the video for a while.
nonisolated struct DisplayedCaption: Identifiable, Equatable, Sendable {
    nonisolated enum Content: Equatable, Sendable {
        case text(runs: [CaptionRun], placement: CaptionPlacement?)
        case picture(CaptionPicture)
    }

    let id: String
    let start: Double
    let end: Double
    let content: Content

    init(_ caption: Caption, source: String) {
        id = "\(source).\(caption.id)"
        start = caption.start
        end = caption.end
        content = .text(runs: caption.runs, placement: caption.placement)
    }

    init(id: String, start: Double, end: Double, content: Content) {
        self.id = id
        self.start = start
        self.end = end
        self.content = content
    }

    static func == (a: DisplayedCaption, b: DisplayedCaption) -> Bool { a.id == b.id && a.end == b.end }
}

nonisolated struct EngineRequest: Sendable {
    var url: URL
    var startTime: Double
    var rate: Double
    var isAudioOnly: Bool
    var autoplay: Bool
    var audioLanguages: [String]
    var audioTrack: Int?
}

nonisolated enum PlaybackFailure: Error, Equatable, Sendable {
    /// The file is gone or its drive is not connected.
    case missingFile
    case accessDenied
    case offline
    case serverProblem
    case protected
    case storageFull
    /// No engine could play it.
    case unsupported
    case cancelled
}

/// Numbers that describe how playback really went.
nonisolated struct PlaybackMetrics: Equatable, Sendable {
    /// How often a stuck engine had to be pushed on.
    var nudges = 0
    var timeToFirstFrame: Double?
    var stalls = 0
    var droppedFrames: Int?
    var lastSeek: Double?
}

enum EngineEvent {
    /// State, tracks, duration or buffering changed.
    case changed
    case ended
    case failed(PlaybackFailure)
}

/// What the player needs from any playback technology. The interface never learns which one is running.
protocol PlaybackEngine: AnyObject {
    var kind: EngineKind { get }
    var onEvent: ((EngineEvent) -> Void)? { get set }
    /// The view that shows the picture. It stays the same for the life of the engine.
    var surface: UIView { get }

    var signals: EngineSignals { get }
    var time: Double { get }
    var duration: Double { get }
    var bufferedUntil: Double { get }
    var isSeekable: Bool { get }
    var pictureSize: CGSize? { get }
    var fastestRate: Double { get }

    var audioTracks: [EngineTrack] { get }
    var selectedAudioTrack: Int? { get }
    var subtitleTracks: [EngineTrack] { get }

    /// Returns once the first picture can be shown at the start position.
    func load(_ request: EngineRequest) async throws
    func play()
    func pause()
    func seek(to time: Double, precisely: Bool) async
    func setRate(_ rate: Double)
    func setFit(_ fit: PictureFit)
    func setPictureEnabled(_ enabled: Bool)
    func setContinuesInBackground(_ continues: Bool)

    func selectAudioTrack(_ id: Int)
    func selectSubtitleTrack(_ id: Int?)
    /// A second embedded track at the same time. False when the engine cannot.
    func selectSecondSubtitleTrack(_ id: Int?) -> Bool
    func captions(at time: Double) -> [DisplayedCaption]
    func secondCaptions(at time: Double) -> [DisplayedCaption]

    func thumbnail(at time: Double) async -> CGImage?
    var pictureInPicture: PictureInPictureControl { get }
    func unload()
}

protocol PictureInPictureControl: AnyObject {
    var isPossible: Bool { get }
    var isActive: Bool { get }
    var onChange: (() -> Void)? { get set }
    /// Bring the player back, then call the block.
    var onRestore: ((@escaping (Bool) -> Void) -> Void)? { get set }
    func setStartsAutomatically(_ automatic: Bool)
    func start()
    func stop()
}
