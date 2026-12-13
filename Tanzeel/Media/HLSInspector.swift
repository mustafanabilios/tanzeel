import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One downloadable quality of an HLS stream.
struct StreamVariant: Identifiable, Hashable, Codable {
    var id: String
    /// The media playlist for this quality.
    var url: URL
    /// Peak bandwidth (BANDWIDTH), bits per second.
    var bandwidth: Int
    var averageBandwidth: Int?
    var width: Int?
    var height: Int?
    var codecs: String?
    var frameRate: Double?
    var isAudioOnly: Bool
    /// "1080p", "720p 60", "Audio"…
    var label: String
    /// HLS: the AUDIO group this quality plays with (EXT-X-MEDIA renditions).
    var audioGroup: String? = nil

    func estimatedBytes(duration: Double?) -> Int64? {
        guard let duration, duration > 0 else { return nil }
        let rate = averageBandwidth ?? bandwidth
        guard rate > 0 else { return nil }
        return Int64(Double(rate) / 8 * duration)
    }

    /// "H.264", "HEVC", "AV1"… for display.
    var codecName: String? {
        guard let codecs = codecs?.lowercased() else { return nil }
        if codecs.contains("hvc1") || codecs.contains("hev1") { return "HEVC" }
        if codecs.contains("dvh1") || codecs.contains("dvhe") { return "Dolby Vision" }
        if codecs.contains("av01") { return "AV1" }
        if codecs.contains("avc1") || codecs.contains("avc3") { return "H.264" }
        if codecs.contains("vp09") { return "VP9" }
        if codecs.contains("ec-3") { return "Dolby Digital+" }
        if codecs.contains("ac-3") { return "Dolby Digital" }
        if codecs.contains("mp4a") { return "AAC" }
        return nil
    }
}

/// HLS (.m3u8, read by AVFoundation) or MPEG-DASH (.mpd, read by `DASHDownloader`).
enum StreamKind: String, Codable {
    case hls, dash
}

/// One alternate audio rendition (language / commentary / 5.1 mix).
struct StreamAudioTrack: Identifiable, Hashable, Codable {
    /// HLS: "group|name". DASH: the Representation id.
    var id: String
    var language: String?
    var name: String?
    var bandwidth: Int
    var codecs: String?
    var isDefault: Bool
    /// HLS: the rendition's own playlist (nil when its audio is inside the video segments).
    var uri: URL? = nil
    /// HLS: GROUP-ID.
    var group: String? = nil

    /// "Arabic", "English (Commentary)", "Audio 2"…
    var label: String {
        let languageName = language.flatMap { code -> String? in
            let base = String(code.split(separator: "-").first ?? Substring(code))
            return Locale.current.localizedString(forLanguageCode: base)
        }
        switch (languageName, name?.trimmingCharacters(in: .whitespaces)) {
        case let (lang?, name?) where !name.isEmpty && name.lowercased() != lang.lowercased()
                                         && name.lowercased() != language?.lowercased():
            return "\(lang) · \(name)"
        case let (lang?, _):
            return lang
        case let (nil, name?) where !name.isEmpty:
            return name
        default:
            return tr("صوت", "Audio")
        }
    }
}

/// Everything the quality picker needs to know about a stream.
struct StreamInfo {
    var kind: StreamKind = .hls
    var masterURL: URL
    /// Best first; audio-only variants (if any) last.
    var variants: [StreamVariant]
    /// Seconds — sum of EXTINF of one media playlist.
    var duration: Double?
    /// DRM (SAMPLE-AES, FairPlay, Widevine, PlayReady). Plain AES-128 is not DRM.
    var isProtected: Bool
    /// The media playlist has no EXT-X-ENDLIST.
    var isLive: Bool
    /// Alternate audio renditions; empty when the stream has a single audio track.
    var audioTracks: [StreamAudioTrack] = []
    /// HLS: every audio rendition of every group (not de-duplicated), to match a quality's group.
    var audioRenditions: [StreamAudioTrack] = []
}

/// Picks the right reader for a stream link.
enum StreamInspector {
    static func kind(of url: URL) -> StreamKind? {
        #if TANZEEL_INTERNAL
        if CapturedManifestStore.isManifest(url) { return .dash }
        #endif
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return .hls
        case "mpd": return .dash
        default: break
        }
        // Players often omit the file extension (YouTube's manifest host, some CDNs).
        let blob = (url.path + "?" + (url.query ?? "")).lowercased()
        if blob.contains(".m3u8") || blob.contains("mpegurl") || blob.contains("/hls_playlist")
            || blob.contains("/hls_variant") || blob.contains("/api/manifest/hls") || blob.contains("format=m3u8") {
            return .hls
        }
        if blob.contains(".mpd") || blob.contains("dash+xml") || blob.contains("/api/manifest/dash")
            || blob.contains("format=mpd") {
            return .dash
        }
        return nil
    }

    static func inspect(url: URL, headers: [String: String]) async throws -> StreamInfo {
        if kind(of: url) == .dash {
            return try await DASHManifest.inspect(url: url, headers: headers)
        }
        do {
            return try await HLSInspector.inspect(url: url, headers: headers)
        } catch HLSInspectorError.notPlaylist {
            // Some servers hide the extension: try DASH before giving up.
            return try await DASHManifest.inspect(url: url, headers: headers)
        }
    }
}

enum HLSInspectorError: LocalizedError {
    case notPlaylist
    case http(Int)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notPlaylist:
            return tr("الرابط مش بث فيديو صالح", "This link isn't a valid video stream")
        case .http(let code):
            return tr("الخادم رفض الطلب (\(code))", "The server refused the request (\(code))")
        case .network(let message):
            return tr("تعذّر الاتصال: \(message)", "Couldn't connect: \(message)")
        }
    }
}

/// Reads an HLS (.m3u8) playlist and lists its qualities.
enum HLSInspector {
    static func inspect(url: URL, headers: [String: String]) async throws -> StreamInfo {
        let text = try await fetch(url, headers: headers)
        guard text.contains("#EXTM3U") || text.contains("#EXTINF") || text.contains("#EXT-X-STREAM-INF") else {
            throw HLSInspectorError.notPlaylist
        }

        if text.contains("#EXT-X-STREAM-INF") {
            return try await inspectMaster(text: text, url: url, headers: headers)
        }
        guard text.contains("#EXTINF") || text.contains("#EXT-X-TARGETDURATION") else {
            throw HLSInspectorError.notPlaylist
        }
        let media = MediaPlaylistSummary(text: text)
        let variant = StreamVariant(id: "original",
                                    url: url,
                                    bandwidth: 0,
                                    averageBandwidth: nil,
                                    width: nil,
                                    height: nil,
                                    codecs: nil,
                                    frameRate: nil,
                                    isAudioOnly: false,
                                    label: tr("الجودة الأصلية", "Original"))
        return StreamInfo(masterURL: url,
                          variants: [variant],
                          duration: media.duration,
                          isProtected: media.isProtected,
                          isLive: media.isLive)
    }

    // MARK: - Master playlist

    private static func inspectMaster(text: String, url: URL, headers: [String: String]) async throws -> StreamInfo {
        var variants: [StreamVariant] = []
        var seen = Set<String>()
        var masterProtected = false
        var pending: [String: String]?
        var audioTracks: [StreamAudioTrack] = []
        var audioRenditions: [StreamAudioTrack] = []
        var audioSeen = Set<String>()

        for rawLine in lines(of: text) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-SESSION-KEY:") || line.hasPrefix("#EXT-X-KEY:") {
                if isDRM(attributes(of: line)) { masterProtected = true }
                continue
            }
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = attributes(of: line)
                if (attrs["TYPE"] ?? "").uppercased() == "AUDIO" {
                    let language = attrs["LANGUAGE"].flatMap { $0.isEmpty ? nil : $0 }
                    let name = attrs["NAME"]
                    let rendition = StreamAudioTrack(id: "\(attrs["GROUP-ID"] ?? "")|\(name ?? "")",
                                                     language: language, name: name, bandwidth: 0, codecs: nil,
                                                     isDefault: (attrs["DEFAULT"] ?? "").uppercased() == "YES",
                                                     uri: attrs["URI"].flatMap { URL(string: $0, relativeTo: url)?.absoluteURL },
                                                     group: attrs["GROUP-ID"])
                    audioRenditions.append(rendition)
                    let dedupe = "\(language ?? "")|\(name ?? "")"
                    if audioSeen.insert(dedupe).inserted {
                        audioTracks.append(rendition)
                    }
                }
                continue
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = attributes(of: line)
                continue
            }
            if line.hasPrefix("#") { continue }

            // A URI line: belongs to the preceding EXT-X-STREAM-INF.
            guard let attrs = pending else { continue }
            pending = nil
            guard let variantURL = URL(string: line, relativeTo: url)?.absoluteURL else { continue }

            let bandwidth = Int(attrs["BANDWIDTH"] ?? "") ?? 0
            let average = Int(attrs["AVERAGE-BANDWIDTH"] ?? "")
            var width: Int?
            var height: Int?
            if let resolution = attrs["RESOLUTION"] {
                let parts = resolution.lowercased().split(separator: "x")
                if parts.count == 2 {
                    width = Int(parts[0])
                    height = Int(parts[1])
                }
            }
            let codecs = attrs["CODECS"]
            let frameRate = Double(attrs["FRAME-RATE"] ?? "")
            let audioOnly = height == nil && isAudioOnly(codecs: codecs)

            let key = "\(height ?? 0)-\(bandwidth)-\(audioOnly)"
            guard seen.insert(key).inserted else { continue }

            variants.append(StreamVariant(id: key,
                                          url: variantURL,
                                          bandwidth: bandwidth,
                                          averageBandwidth: average,
                                          width: width,
                                          height: height,
                                          codecs: codecs,
                                          frameRate: frameRate,
                                          isAudioOnly: audioOnly,
                                          label: label(height: height, frameRate: frameRate,
                                                       bandwidth: bandwidth, audioOnly: audioOnly),
                                          audioGroup: attrs["AUDIO"]))
        }

        guard !variants.isEmpty else { throw HLSInspectorError.notPlaylist }

        variants.sort { a, b in
            if a.isAudioOnly != b.isAudioOnly { return !a.isAudioOnly }
            let ha = a.height ?? 0, hb = b.height ?? 0
            if ha != hb { return ha > hb }
            return a.bandwidth > b.bandwidth
        }

        // Read the best quality's media playlist for duration / live / DRM.
        var duration: Double?
        var isLive = false
        var mediaProtected = false
        if let best = variants.first {
            do {
                let mediaText = try await fetch(best.url, headers: headers)
                let summary = MediaPlaylistSummary(text: mediaText)
                duration = summary.duration
                isLive = summary.isLive
                mediaProtected = summary.isProtected
            } catch {
                // The master is still usable without the details (size estimates just stay hidden).
            }
        }

        return StreamInfo(masterURL: url,
                          variants: variants,
                          duration: duration,
                          isProtected: masterProtected || mediaProtected,
                          isLive: isLive,
                          audioTracks: audioTracks.count > 1 ? audioTracks : [],
                          audioRenditions: audioRenditions)
    }

    // MARK: - Media playlist

    private struct MediaPlaylistSummary {
        var duration: Double?
        var isLive: Bool
        var isProtected: Bool

        init(text: String) {
            var total = 0.0
            var segments = 0
            var ended = false
            var vod = false
            var protected = false
            for rawLine in HLSInspector.lines(of: text) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#EXTINF:") {
                    let value = line.dropFirst("#EXTINF:".count)
                    let number = value.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                    if let seconds = Double(number.trimmingCharacters(in: .whitespaces)) {
                        total += seconds
                        segments += 1
                    }
                } else if line.hasPrefix("#EXT-X-ENDLIST") {
                    ended = true
                } else if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:") {
                    vod = line.uppercased().hasSuffix("VOD")
                } else if line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:") {
                    if HLSInspector.isDRM(HLSInspector.attributes(of: line)) { protected = true }
                }
            }
            duration = segments > 0 ? total : nil
            isLive = !(ended || vod)
            isProtected = protected
        }
    }

    // MARK: - Helpers

    static func fetch(_ url: URL, headers: [String: String]) async throws -> String {
        #if TANZEEL_INTERNAL
        if let cached = CapturedManifestStore.shared.text(for: url) { return cached }
        #endif
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if headers.keys.contains(where: { $0.caseInsensitiveCompare("Cookie") == .orderedSame }) {
            request.httpShouldHandleCookies = false
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HLSInspectorError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HLSInspectorError.http(http.statusCode)
        }
        guard data.count < 8_000_000 else { throw HLSInspectorError.notPlaylist }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        throw HLSInspectorError.notPlaylist
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        return URLSession(configuration: config)
    }()

    fileprivate static func lines(of text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: true) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
    }

    /// Parses `#TAG:KEY=VALUE,KEY="quoted, value",…`.
    static func attributes(of line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        let list = line[line.index(after: colon)...]
        var result: [String: String] = [:]
        var key = ""
        var value = ""
        var readingKey = true
        var inQuotes = false

        func commit() {
            let name = key.trimmingCharacters(in: .whitespaces).uppercased()
            if !name.isEmpty { result[name] = value.trimmingCharacters(in: .whitespaces) }
            key = ""
            value = ""
            readingKey = true
        }

        for char in list {
            if readingKey {
                if char == "=" { readingKey = false } else if char != "," { key.append(char) }
            } else if char == "\"" {
                inQuotes.toggle()
            } else if char == "," && !inQuotes {
                commit()
            } else {
                value.append(char)
            }
        }
        commit()
        return result
    }

    static func isDRM(_ attrs: [String: String]) -> Bool {
        let method = (attrs["METHOD"] ?? "NONE").uppercased()
        if method.hasPrefix("SAMPLE-AES") { return true }
        let format = (attrs["KEYFORMAT"] ?? "").lowercased()
        let drmFormats = [
            "com.apple.streamingkeydelivery",                     // FairPlay
            "urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed",      // Widevine
            "urn:uuid:9a04f079-9840-4286-ab92-e65be0885f95",      // PlayReady
            "com.microsoft.playready"
        ]
        return drmFormats.contains { format.contains($0) }
    }

    private static func isAudioOnly(codecs: String?) -> Bool {
        guard let codecs = codecs?.lowercased(), !codecs.isEmpty else { return false }
        let videoMarkers = ["avc", "hvc", "hev", "dvh", "av01", "vp0", "vp8", "vp9", "mp4v"]
        return !videoMarkers.contains { codecs.contains($0) }
    }

    private static func label(height: Int?, frameRate: Double?, bandwidth: Int, audioOnly: Bool) -> String {
        if audioOnly { return tr("صوت", "Audio") }
        if let height {
            if let frameRate, frameRate > 31 {
                return "\(height)p \(Int(frameRate.rounded()))"
            }
            return "\(height)p"
        }
        if bandwidth > 0 {
            return "\(bandwidth / 1000) kbps"
        }
        return tr("الجودة الأصلية", "Original")
    }
}
