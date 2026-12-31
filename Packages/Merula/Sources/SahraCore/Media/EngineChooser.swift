import Foundation

public enum EngineKind: String, Sendable, Codable, CaseIterable {
    /// AVPlayer. Best battery life, AirPlay and system integration.
    case apple
    /// FFmpeg demuxing with VideoToolbox decoding, and software decoders behind it.
    case universal

    public var other: EngineKind { self == .apple ? .universal : .apple }
}

/// What AVFoundation says about a file after really opening it.
public struct AppleCompatibilityReport: Sendable, Equatable {
    public var isPlayable: Bool
    public var hasProtectedContent: Bool
    public var videoTracks: Int
    public var decodableVideoTracks: Int
    public var audioTracks: Int
    public var decodableAudioTracks: Int

    public init(isPlayable: Bool, hasProtectedContent: Bool = false, videoTracks: Int, decodableVideoTracks: Int,
                audioTracks: Int, decodableAudioTracks: Int) {
        self.isPlayable = isPlayable
        self.hasProtectedContent = hasProtectedContent
        self.videoTracks = videoTracks
        self.decodableVideoTracks = decodableVideoTracks
        self.audioTracks = audioTracks
        self.decodableAudioTracks = decodableAudioTracks
    }
}

public struct EngineChoice: Sendable, Equatable {
    public enum Reason: String, Sendable {
        case appleNative, appleStream, protectedContent
        case foreignContainer, foreignVideoCodec, foreignAudioCodec, rejectedByApple, unknownFormat
    }

    public let primary: EngineKind
    public let fallback: EngineKind?
    public let reason: Reason

    public init(primary: EngineKind, fallback: EngineKind?, reason: Reason) {
        self.primary = primary
        self.fallback = fallback
        self.reason = reason
    }

    /// Engines in the order they are tried.
    public var attempts: [EngineKind] { [primary] + (fallback.map { [$0] } ?? []) }
}

/// Picks the engine from what the media is and what this device can decode.
public enum EngineChooser {
    public static func choose(container: ContainerFormat, isRemote: Bool,
                              report: AppleCompatibilityReport?) -> EngineChoice {
        if let report, report.hasProtectedContent {
            // Protected media belongs to the system player. There is nothing to fall back to.
            return EngineChoice(primary: .apple, fallback: nil, reason: .protectedContent)
        }
        if container == .hls {
            return EngineChoice(primary: .apple, fallback: .universal, reason: .appleStream)
        }
        guard container.isAppleContainer else {
            let reason: EngineChoice.Reason = container == .unknown ? .unknownFormat : .foreignContainer
            return EngineChoice(primary: .universal, fallback: .apple, reason: reason)
        }
        guard let report else {
            // Nothing could be read ahead of time (a slow server). The system player is the lighter first try.
            return EngineChoice(primary: isRemote ? .apple : .universal,
                                fallback: isRemote ? .universal : .apple,
                                reason: isRemote ? .appleStream : .rejectedByApple)
        }
        if report.videoTracks > report.decodableVideoTracks {
            return EngineChoice(primary: .universal, fallback: .apple, reason: .foreignVideoCodec)
        }
        if report.audioTracks > report.decodableAudioTracks {
            return EngineChoice(primary: .universal, fallback: .apple, reason: .foreignAudioCodec)
        }
        guard report.isPlayable, report.videoTracks + report.audioTracks > 0 else {
            return EngineChoice(primary: .universal, fallback: .apple, reason: .rejectedByApple)
        }
        return EngineChoice(primary: .apple, fallback: .universal, reason: .appleNative)
    }
}
