import CoreMedia
import Foundation

nonisolated enum CodecNames {
    static func display(_ name: String) -> String {
        let key = name.lowercased()
        // FFmpeg names some decoders by how they calculate.
        for ending in ["float", "_fixed", "_latm"] where key.hasSuffix(ending) && key != ending { return display(String(name.dropLast(ending.count))) }
        return table[key] ?? (key.hasPrefix("pcm") ? "PCM" : key.hasPrefix("wma") ? "WMA" : name.uppercased())
    }

    static func display(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
        return display(text)
    }

    private static let table: [String: String] = [
        "h264": "H.264", "avc1": "H.264", "avc3": "H.264", "hevc": "HEVC", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "HEVC", "dvhe": "HEVC",
        "av1": "AV1", "av01": "AV1", "vp8": "VP8", "vp9": "VP9", "vp09": "VP9", "vp08": "VP8",
        "mpeg2video": "MPEG-2", "mpeg1video": "MPEG-1", "mpeg4": "MPEG-4", "mp4v": "MPEG-4", "msmpeg4v3": "DivX 3", "theora": "Theora",
        "prores": "ProRes", "apcn": "ProRes 422", "apch": "ProRes 422 HQ", "apcs": "ProRes 422 LT", "apco": "ProRes Proxy", "ap4h": "ProRes 4444",
        "wmv3": "WMV 9", "wmv2": "WMV 8", "wmv1": "WMV 7", "vc1": "VC-1", "flv1": "Sorenson", "mjpeg": "Motion JPEG", "jpeg": "Motion JPEG",
        "aac": "AAC", "mp4a": "AAC", "mp3": "MP3", ".mp3": "MP3", "mp2": "MP2", "flac": "FLAC", "alac": "ALAC", "opus": "Opus", "vorbis": "Vorbis",
        "ac3": "Dolby Digital", "ac-3": "Dolby Digital", "eac3": "Dolby Digital Plus", "ec-3": "Dolby Digital Plus",
        "truehd": "Dolby TrueHD", "dts": "DTS", "dca": "DTS", "dtsc": "DTS", "dtsh": "DTS-HD", "lpcm": "PCM", "sowt": "PCM", "twos": "PCM",
        "subrip": "SRT", "ass": "ASS", "ssa": "SSA", "webvtt": "WebVTT", "mov_text": "Text", "tx3g": "Text",
        "hdmv_pgs_subtitle": "PGS", "pgssub": "PGS", "dvd_subtitle": "VobSub", "dvdsub": "VobSub", "dvb_subtitle": "DVB",
    ]
}
