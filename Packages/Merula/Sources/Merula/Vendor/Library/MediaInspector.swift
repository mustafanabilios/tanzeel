import AetherEngine
import AVFoundation
import CoreGraphics
import Foundation
import SahraCore
import UIKit
import VideoToolbox

/// Everything the library wants to know about a file, read from the file itself.
nonisolated struct MediaFacts: Sendable {
    var container = ContainerFormat.unknown
    var duration = 0.0
    var width = 0
    var height = 0
    var frameRate = 0.0
    var videoCodec: String?
    var dynamicRange: String?
    var audioTracks: [TrackFact] = []
    var subtitleTracks: [TrackFact] = []
    var title: String?
    var artist: String?
    var album: String?
    var artwork: Data?
    var appleReport: AppleCompatibilityReport?

    var hasVideo: Bool { width > 0 }
    var choice: EngineChoice { EngineChooser.choose(container: container, isRemote: false, report: appleReport) }
}

/// Opens files off the main thread and reports what is inside. Never trusts the extension.
nonisolated enum MediaInspector {
    @concurrent
    static func inspect(_ url: URL) async throws -> MediaFacts {
        var facts = MediaFacts()
        if url.isFileURL { facts.container = ContainerSniffer.sniff(fileAt: url) }
        if facts.container.isAppleContainer || !url.isFileURL { await readWithApple(url, into: &facts) }
        try Task.checkCancellation()

        let appleReadIt = facts.appleReport.map { $0.isPlayable && $0.videoTracks + $0.audioTracks > 0 } ?? false
        if !appleReadIt || facts.choice.primary == .universal { try readWithUniversal(url, into: &facts, required: !appleReadIt) }
        return facts
    }

    /// The report the engine choice needs, without reading metadata or artwork.
    @concurrent
    static func engineChoice(for url: URL, container known: ContainerFormat?) async -> EngineChoice {
        let isRemote = !url.isFileURL
        var container = known ?? .unknown
        if !isRemote, container == .unknown { container = ContainerSniffer.sniff(fileAt: url) }
        if isRemote {
            // A slow server must not hold up the film: after a few seconds the name of the file has to do.
            let probe = Task { await remoteContainer(url) }
            let limit = Task { try await Task.sleep(for: .seconds(4)); probe.cancel() }
            container = await withTaskCancellationHandler { await probe.value } onCancel: { probe.cancel() }
            limit.cancel()
            if container == .unknown { container = guess(url) }
        }
        guard container.isAppleContainer, container != .hls, !isRemote else {
            return EngineChooser.choose(container: container, isRemote: isRemote, report: nil)
        }
        var facts = MediaFacts(container: container)
        await readWithApple(url, into: &facts, tracksOnly: true)
        return EngineChooser.choose(container: container, isRemote: isRemote, report: facts.appleReport)
    }

    /// Only the formats the system player opens matter here. The other engine finds out the rest by itself.
    private static func guess(_ url: URL) -> ContainerFormat {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "m4a": .mp4
        case "mov": .quickTime
        case "mp3": .mp3
        default: .unknown
        }
    }

    /// Reads the first bytes of a remote file, so a stream is judged by content too.
    private static func remoteContainer(_ url: URL) async -> ContainerFormat {
        if url.pathExtension.lowercased() == "m3u8" { return .hls }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .unknown }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        guard let (stream, response) = try? await URLSession.shared.bytes(for: request) else { return .unknown }
        if let type = (response as? HTTPURLResponse)?.mimeType?.lowercased(), type.contains("mpegurl") { return .hls }
        var head = Data()
        do {
            for try await byte in stream {
                head.append(byte)
                if head.count >= ContainerSniffer.headLength { break }
            }
        } catch {}
        return ContainerSniffer.sniff(head: head)
    }

    // MARK: AVFoundation

    private static func readWithApple(_ url: URL, into facts: inout MediaFacts, tracksOnly: Bool = false) async {
        let asset = AVURLAsset(url: url)
        guard let (isPlayable, protected, tracks, duration) = try? await asset.load(.isPlayable, .hasProtectedContent, .tracks, .duration) else {
            facts.appleReport = AppleCompatibilityReport(isPlayable: false, videoTracks: 0, decodableVideoTracks: 0, audioTracks: 0, decodableAudioTracks: 0)
            return
        }
        var report = AppleCompatibilityReport(isPlayable: isPlayable, hasProtectedContent: protected, videoTracks: 0, decodableVideoTracks: 0,
                                              audioTracks: 0, decodableAudioTracks: 0)
        facts.duration = duration.seconds.finite ?? 0
        for track in tracks {
            let decodable = (try? await track.load(.isDecodable)) ?? false
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            let code = formats.first.map { CMFormatDescriptionGetMediaSubType($0) }
            switch track.mediaType {
            case .video:
                // Cover art is stored as a still "video" track in some files.
                let still = code.map { [kCMVideoCodecType_JPEG, FourCharCode(0x706E_6720)].contains($0) } ?? false
                if still { continue }
                report.videoTracks += 1
                if decodable { report.decodableVideoTracks += 1 }
                guard facts.width == 0, let (size, transform, rate) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { continue }
                let shown = size.applying(transform)
                facts.width = Int(abs(shown.width).rounded())
                facts.height = Int(abs(shown.height).rounded())
                facts.frameRate = Double(rate)
                facts.videoCodec = code.map { CodecNames.display($0) }
                facts.dynamicRange = formats.first.flatMap { dynamicRange($0, code: code) }
            case .audio:
                report.audioTracks += 1
                if decodable { report.decodableAudioTracks += 1 }
                let channels = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
                let language = (try? await track.load(.extendedLanguageTag)) ?? nil
                facts.audioTracks.append(TrackFact(name: "", language: language, codec: code.map { CodecNames.display($0) } ?? "", channels: channels.map(Int.init)))
            case .subtitle, .text, .closedCaption:
                let language = (try? await track.load(.extendedLanguageTag)) ?? nil
                facts.subtitleTracks.append(TrackFact(name: "", language: language, codec: code.map { CodecNames.display($0) } ?? ""))
            default: break
            }
        }
        facts.appleReport = report
        guard !tracksOnly, let metadata = try? await asset.load(.commonMetadata) else { return }
        for item in metadata {
            switch item.commonKey {
            case .commonKeyTitle: facts.title = (try? await item.load(.stringValue)) ?? nil
            case .commonKeyArtist: facts.artist = (try? await item.load(.stringValue)) ?? nil
            case .commonKeyAlbumName: facts.album = (try? await item.load(.stringValue)) ?? nil
            case .commonKeyArtwork: facts.artwork = (try? await item.load(.dataValue)) ?? nil
            default: break
            }
        }
    }

    private static func dynamicRange(_ format: CMFormatDescription, code: FourCharCode?) -> String? {
        if code == FourCharCode(0x6476_6831) || code == FourCharCode(0x6476_6865) { return "Dolby Vision" }
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "HDR10" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "HLG" }
        return nil
    }

    // MARK: Universal

    private static func readWithUniversal(_ url: URL, into facts: inout MediaFacts, required: Bool) throws {
        let probe: SourceProbe
        do { probe = try AetherEngine.probe(url: url) } catch {
            if required { throw error }
            return
        }
        if facts.duration <= 0 { facts.duration = probe.durationSeconds.finite ?? 0 }
        if probe.videoWidth > 0 {
            facts.width = Int(probe.videoWidth)
            facts.height = Int(probe.videoHeight)
            facts.frameRate = probe.videoFrameRate ?? facts.frameRate
            facts.videoCodec = probe.videoCodecName.map { CodecNames.display($0) }
            facts.dynamicRange = switch probe.videoFormat {
            case .hdr10: "HDR10"
            case .hdr10Plus: "HDR10+"
            case .dolbyVision: "Dolby Vision"
            case .hlg: "HLG"
            default: nil
            }
        }
        facts.audioTracks = probe.audioTracks.map { TrackFact(name: $0.name, language: $0.language, codec: CodecNames.display($0.codec), channels: $0.channels) }
        facts.subtitleTracks = probe.subtitleTracks.map { TrackFact(name: $0.name, language: $0.language, codec: CodecNames.display($0.codec)) }
        facts.title = facts.title ?? probe.metadata.title
        facts.artist = facts.artist ?? probe.metadata.artist
        facts.album = facts.album ?? probe.metadata.album
        facts.artwork = facts.artwork ?? probe.metadata.artworkData
    }

    // MARK: Thumbnails

    /// A frame that shows something: intros are often black, so a few moments are tried.
    @concurrent
    static func thumbnail(of url: URL, facts: MediaFacts) async -> CGImage? {
        let moments = facts.duration > 0 ? [0.12, 0.25, 0.42].map { $0 * facts.duration } : [1]
        var best: (image: CGImage, contrast: Double)?
        let usesApple = facts.choice.primary == .apple
        let generator: AVAssetImageGenerator? = usesApple ? {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 960, height: 960)
            return generator
        }() : nil
        let extractor = usesApple ? nil : FrameExtractor(url: url)

        for moment in moments {
            guard !Task.isCancelled else { break }
            let image = if let generator {
                try? await generator.image(at: CMTime(seconds: moment, preferredTimescale: 600)).image
            } else {
                await extractor?.thumbnail(at: moment, maxWidth: 960)
            }
            guard let image else { continue }
            let contrast = Self.contrast(of: image)
            if contrast > (best?.contrast ?? -1) { best = (image, contrast) }
            if contrast > 0.12 { break }
        }
        await extractor?.shutdown()
        return best?.image
    }

    /// Contrast of a tiny copy, 0 for a flat frame.
    private static func contrast(of image: CGImage) -> Double {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 0 }
        let values = pixels.map { Double($0) / 255 }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
    }
}
