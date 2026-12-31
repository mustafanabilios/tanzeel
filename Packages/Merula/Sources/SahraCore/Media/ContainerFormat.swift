import Foundation

/// The container a file really is, read from its first bytes and never from its extension.
public enum ContainerFormat: String, Sendable, Codable, CaseIterable {
    case mp4, quickTime, threeGP
    case matroska, webM
    case avi, asf, flv
    case mpegTS, mpegPS
    case ogg, realMedia
    case discImage
    case hls, dash
    case mp3, aac, flac, wav, aiff, caf, ac3, dts
    case unknown

    /// Containers AVFoundation can open. The codecs inside still have to be checked.
    public var isAppleContainer: Bool {
        switch self {
        case .mp4, .quickTime, .threeGP, .hls, .mp3, .aac, .flac, .wav, .aiff, .caf, .ac3: true
        default: false
        }
    }

    public var isAudioOnly: Bool {
        switch self {
        case .mp3, .aac, .flac, .wav, .aiff, .caf, .ac3, .dts: true
        default: false
        }
    }

    /// Short name for the details panel.
    public var displayName: String {
        switch self {
        case .mp4: "MP4"
        case .quickTime: "QuickTime"
        case .threeGP: "3GP"
        case .matroska: "MKV"
        case .webM: "WebM"
        case .avi: "AVI"
        case .asf: "WMV"
        case .flv: "FLV"
        case .mpegTS: "MPEG-TS"
        case .mpegPS: "MPEG"
        case .ogg: "Ogg"
        case .realMedia: "RealMedia"
        case .discImage: "ISO"
        case .hls: "HLS"
        case .dash: "DASH"
        case .mp3: "MP3"
        case .aac: "AAC"
        case .flac: "FLAC"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .caf: "CAF"
        case .ac3: "AC-3"
        case .dts: "DTS"
        case .unknown: "—"
        }
    }
}

/// Recognises containers by signature.
public enum ContainerSniffer {
    /// Bytes worth reading from the head of a file.
    public static let headLength = 4096
    /// ISO 9660 and UDF volumes carry their signature here.
    public static let discSignatureOffset: UInt64 = 0x8000

    public static func sniff(head: Data, discSector: Data? = nil) -> ContainerFormat {
        let bytes = [UInt8](head.prefix(headLength))
        guard bytes.count >= 4 else { return .unknown }

        func ascii(_ offset: Int, _ text: String) -> Bool {
            let wanted = Array(text.utf8)
            guard bytes.count >= offset + wanted.count else { return false }
            return Array(bytes[offset..<(offset + wanted.count)]) == wanted
        }

        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) {
            return contains(bytes, "webm") ? .webM : .matroska
        }
        if ascii(4, "ftyp") {
            if ascii(8, "qt") { return .quickTime }
            if ascii(8, "3g") { return .threeGP }
            return .mp4
        }
        if ascii(4, "moov") || ascii(4, "mdat") || ascii(4, "wide") || ascii(4, "free") || ascii(4, "skip") {
            return .quickTime
        }
        if ascii(4, "styp") || ascii(4, "sidx") { return .mp4 }
        if ascii(0, "RIFF") || ascii(0, "RF64") {
            if ascii(8, "AVI") { return .avi }
            if ascii(8, "WAVE") { return .wav }
        }
        if ascii(0, "FORM"), ascii(8, "AIFF") || ascii(8, "AIFC") { return .aiff }
        if ascii(0, "caff") { return .caf }
        if ascii(0, "fLaC") { return .flac }
        if ascii(0, "OggS") { return .ogg }
        if ascii(0, "FLV") { return .flv }
        if ascii(0, ".RMF") { return .realMedia }
        if bytes.starts(with: [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11]) { return .asf }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0xBA]) || bytes.starts(with: [0x00, 0x00, 0x01, 0xB3]) { return .mpegPS }
        if isTransportStream(bytes) { return .mpegTS }

        let text = String(decoding: bytes.prefix(1024), as: UTF8.self)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if trimmed.hasPrefix("#EXTM3U") { return .hls }
        if trimmed.hasPrefix("<"), trimmed.contains("<MPD") { return .dash }

        if ascii(0, "ID3") { return .mp3 }
        if bytes.starts(with: [0x0B, 0x77]) { return .ac3 }
        if bytes.starts(with: [0x7F, 0xFE, 0x80, 0x01]) { return .dts }
        if bytes[0] == 0xFF {
            // ADTS has layer bits 00, MPEG audio never does.
            if bytes[1] & 0xF6 == 0xF0 { return .aac }
            if bytes[1] & 0xE0 == 0xE0, bytes[1] & 0x06 != 0 { return .mp3 }
        }

        if let disc = discSector, disc.count >= 6 {
            let id = [UInt8](disc.prefix(6)).dropFirst().prefix(5)
            if ["CD001", "BEA01", "NSR02", "NSR03"].contains(where: { Array($0.utf8) == Array(id) }) { return .discImage }
        }
        return .unknown
    }

    /// Reads just enough of a local file to name its container.
    public static func sniff(fileAt url: URL) -> ContainerFormat {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: headLength)) ?? Data()
        let direct = sniff(head: head)
        guard direct == .unknown, (try? handle.seek(toOffset: discSignatureOffset)) != nil else { return direct }
        return sniff(head: head, discSector: try? handle.read(upToCount: 16))
    }

    private static func isTransportStream(_ bytes: [UInt8]) -> Bool {
        // 188-byte packets, or 192-byte ones with a four-byte timecode (M2TS, MTS).
        for (packet, offset) in [(188, 0), (192, 4)] {
            let positions = stride(from: offset, to: min(bytes.count, offset + packet * 5), by: packet)
            let hits = positions.map { bytes[$0] == 0x47 }
            if hits.count >= 3, hits.allSatisfy({ $0 }) { return true }
        }
        return false
    }

    private static func contains(_ bytes: [UInt8], _ word: String) -> Bool {
        let wanted = Array(word.utf8)
        let limit = min(bytes.count, 256) - wanted.count
        guard limit > 0 else { return false }
        return (0..<limit).contains { Array(bytes[$0..<($0 + wanted.count)]) == wanted }
    }
}

/// File name extensions the pickers and folder scans look at. Detection itself goes by signature.
public enum MediaExtensions {
    public static let video: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mkv", "webm", "avi", "divx", "wmv", "asf", "flv", "f4v",
        "mpg", "mpeg", "m2v", "vob", "ts", "mts", "m2ts", "3gp", "3g2", "ogv", "ogm", "rm", "rmvb", "iso",
    ]
    public static let audio: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "flac", "alac", "wav", "aif", "aiff", "caf", "opus", "ogg", "oga",
        "ac3", "eac3", "ec3", "dts", "wma", "mka", "mp2", "amr",
    ]
    public static let subtitle: Set<String> = ["srt", "vtt", "ass", "ssa", "ttml", "dfxp", "xml", "sup", "idx", "sub"]
    /// Subtitle files the app reads itself. Picture subtitles go to the playback engine.
    public static let textSubtitle: Set<String> = ["srt", "vtt", "ass", "ssa", "ttml", "dfxp", "xml"]

    public static func isMedia(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return video.contains(ext) || audio.contains(ext)
    }
}
