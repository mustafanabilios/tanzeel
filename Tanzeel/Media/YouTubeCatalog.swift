import Foundation

#if TANZEEL_INTERNAL

/// What to offer for one YouTube video: a master playlist, or a manifest built from direct URLs.
struct YouTubeOffer: Equatable {
    enum Source: Equatable {
        case hls(URL)
        case dash(URL)
        /// MPEG-DASH XML whose media URLs are already absolute.
        case manifest(String)
    }

    var title: String
    var source: Source
    /// `videoDetails.videoId` when the player response included one.
    var videoID: String? = nil

    /// Higher is a fuller list. An HLS master already carries every rendition, so it outranks
    /// a manifest built from whatever direct file URLs the web player happened to expose.
    var rank: Int {
        switch source {
        case .hls: return 10_000
        case .dash: return 9_000
        case .manifest(let xml):
            let videos = max(0, xml.components(separatedBy: "contentType=\"video\"").count - 1)
            if videos > 0 { return videos }
            let audios = max(0, xml.components(separatedBy: "contentType=\"audio\"").count - 1)
            return audios > 0 ? 1 : 0
        }
    }
}

/// Which catalog may be shown for the video currently on screen.
/// A higher score only wins against another catalog for the same video id.
struct YouTubeSlot: Equatable {
    var videoID: String
    var rank: Int
}

enum YouTubeSession {
    /// Navigating to a different video drops the previous catalog, even if it scored higher.
    static func slot(for videoID: String, replacing current: YouTubeSlot?) -> YouTubeSlot {
        if current?.videoID == videoID, let current { return current }
        return YouTubeSlot(videoID: videoID, rank: 0)
    }

    /// Nil means "ignore this response": it belongs to another video, or it is not richer
    /// than the catalog already kept for this video.
    static func accept(videoID: String?, pageID: String, rank: Int, slot: YouTubeSlot) -> YouTubeSlot? {
        guard slot.videoID == pageID else { return nil }
        if let videoID, videoID != pageID { return nil }
        guard rank > slot.rank else { return nil }
        return YouTubeSlot(videoID: pageID, rank: rank)
    }
}

/// Reads a YouTube player response (`streamingData`) into something the quality sheet can list.
///
/// The iOS player does not put `.m3u8` / `.mpd` on the `<video>` element (that stays a `blob:`).
/// The catalog arrives later in `/youtubei/v1/player`. A master playlist is preferred because it
/// already lists every quality. Otherwise playable MP4 video and AAC audio URLs are turned into
/// a small DASH manifest the existing reader understands. WebM, VP9, AV1, Opus, and SABR/UMP
/// URLs are skipped — this device cannot mux them, and SABR responses are not media files.
enum YouTubeCatalog {
    static func parse(json: String) -> YouTubeOffer? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return nil }

        let details = root["videoDetails"] as? [String: Any]
        let title = (string(details?["title"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = double(details?["lengthSeconds"])
        let videoID = string(details?["videoId"])
        func offer(_ source: YouTubeOffer.Source) -> YouTubeOffer {
            YouTubeOffer(title: title, source: source, videoID: videoID)
        }

        if let hls = httpsURL(streaming["hlsManifestUrl"]) {
            return offer(.hls(hls))
        }
        if let dash = httpsURL(streaming["dashManifestUrl"]) {
            return offer(.dash(dash))
        }

        let adaptive = dictionaries(streaming["adaptiveFormats"]).compactMap { track(from: $0) }
        let progressive = dictionaries(streaming["formats"]).compactMap { track(from: $0) }
        // One row per height: the highest-bitrate H.264. VP9 / AV1 never become tracks.
        let videos = bestByHeight(adaptive.filter { $0.kind == .video })
        let audios = adaptive.filter { $0.kind == .audio }
        let muxed = bestByHeight((adaptive + progressive).filter { $0.kind == .muxed })
        // Video-only files need a separate AAC or the saved movie is silent. When that audio
        // exists, keep every adaptive height and any progressive height not already covered
        // (m.youtube.com's itag 18 is often the only 360p). Without a pairable audio, a muxed
        // file is the only offer that still has sound.
        let chosenVideos: [Track]
        let chosenAudios: [Track]
        if !videos.isEmpty && !audios.isEmpty {
            let covered = Set(videos.compactMap(\.height))
            chosenVideos = videos + muxed.filter { !covered.contains($0.height ?? -1) }
            chosenAudios = audios
        } else if !muxed.isEmpty {
            // No separate AAC to mux onto video-only files. A progressive file already has audio.
            chosenVideos = muxed
            chosenAudios = []
        } else if !videos.isEmpty {
            chosenVideos = videos
            chosenAudios = []
        } else if !audios.isEmpty {
            chosenVideos = []
            chosenAudios = audios
        } else {
            return nil
        }
        guard !chosenVideos.isEmpty || !chosenAudios.isEmpty else { return nil }
        guard let xml = manifestXML(videos: chosenVideos, audios: chosenAudios, duration: duration) else {
            return nil
        }
        return offer(.manifest(xml))
    }

    // MARK: - Tracks

    private enum Kind {
        case video, audio, muxed
    }

    private struct Track {
        var itag: String
        var url: URL
        var bandwidth: Int
        var width: Int?
        var height: Int?
        var fps: Double?
        var codecs: String?
        var language: String?
        var name: String?
        var isDefault: Bool
        var kind: Kind
    }

    private static func track(from format: [String: Any]) -> Track? {
        guard let url = directURL(format) else { return nil }
        let mime = string(format["mimeType"]) ?? ""
        guard let kind = kind(of: mime) else { return nil }
        let codecs = codecList(mime)
        let codecText = codecs.isEmpty ? nil : codecs.joined(separator: ",")
        var language: String?
        var name: String?
        var isDefault = false
        if let audio = format["audioTrack"] as? [String: Any] {
            name = string(audio["displayName"])
            if let id = string(audio["id"]) {
                language = id.split(separator: ".").first.map(String.init)
            }
            isDefault = bool(audio["audioIsDefault"])
        }
        let itag = string(format["itag"]) ?? UUID().uuidString
        return Track(itag: itag, url: url, bandwidth: max(int(format["bitrate"]) ?? 0, 0),
                     width: int(format["width"]), height: int(format["height"]),
                     fps: double(format["fps"]), codecs: codecText,
                     language: language, name: name, isDefault: isDefault, kind: kind)
    }

    /// A URL the file reader can fetch. Cipher-only signatures and SABR/UMP endpoints are not.
    private static func directURL(_ format: [String: Any]) -> URL? {
        if let url = httpsURL(format["url"]), usable(url) { return url }
        let cipher = string(format["signatureCipher"]) ?? string(format["cipher"])
        guard let cipher, let embedded = queryItems(cipher)["url"],
              let url = URL(string: embedded), usable(url) else { return nil }
        let query = url.query?.lowercased() ?? ""
        // `s=` in the cipher still needs the player's decipher. Keep the URL only when it
        // already carries a signature.
        guard query.contains("sig=") || query.contains("signature=") else { return nil }
        return url
    }

    private static func usable(_ url: URL) -> Bool {
        let query = url.query?.lowercased() ?? ""
        if query.contains("sabr=1") || query.contains("ump=1") { return false }
        return true
    }

    private static func kind(of mime: String) -> Kind? {
        let lower = mime.lowercased()
        if lower.contains("webm") || lower.contains("vp9") || lower.contains("vp09")
            || lower.contains("av01") || lower.contains("opus") { return nil }
        let codecs = codecList(lower)
        let video = lower.contains("video/") || codecs.contains { $0.hasPrefix("avc1") || $0.hasPrefix("avc3") || $0.hasPrefix("hvc1") || $0.hasPrefix("hev1") || $0.hasPrefix("dvh1") }
        let audio = codecs.contains { $0.hasPrefix("mp4a") || $0.hasPrefix("ac-3") || $0.hasPrefix("ec-3") }
            || lower.contains("audio/")
        guard lower.contains("mp4") || video || audio else { return nil }
        if video && audio { return .muxed }
        if video { return .video }
        if audio { return .audio }
        return nil
    }

    private static func codecList(_ mime: String) -> [String] {
        guard let range = mime.range(of: "codecs=") else { return [] }
        var rest = mime[range.upperBound...]
        if rest.hasPrefix("\"") {
            rest = rest.dropFirst()
            if let end = rest.firstIndex(of: "\"") { rest = rest[..<end] }
        } else if let end = rest.firstIndex(where: { $0 == ";" || $0 == " " }) {
            rest = rest[..<end]
        }
        return rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
    }

    /// Highest bitrate wins when several H.264 streams share a height (30fps and 60fps).
    private static func bestByHeight(_ tracks: [Track]) -> [Track] {
        var best: [Int: Track] = [:]
        var rest: [Track] = []
        for track in tracks {
            guard let height = track.height, height > 0 else { rest.append(track); continue }
            if let current = best[height], current.bandwidth >= track.bandwidth { continue }
            best[height] = track
        }
        return best.values.sorted { ($0.height ?? 0) > ($1.height ?? 0) } + rest
    }

    // MARK: - Manifest

    private static func manifestXML(videos: [Track], audios: [Track], duration: Double?) -> String? {
        var sets = ""
        var seen = Set<String>()
        for track in videos where seen.insert(track.itag).inserted {
            sets += representationSet(track, content: "video")
        }
        for track in audios where seen.insert("a" + track.itag).inserted {
            sets += representationSet(track, content: "audio")
        }
        guard !sets.isEmpty else { return nil }
        let durationAttr = duration.flatMap { value -> String? in
            guard value > 0, let text = isoDuration(value) else { return nil }
            return " mediaPresentationDuration=\"\(text)\""
        } ?? ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static"\(durationAttr) profiles="urn:mpeg:dash:profile:isoff-on-demand:2011">
          <Period>
        \(sets)  </Period>
        </MPD>
        """
    }

    private static func representationSet(_ track: Track, content: String) -> String {
        let mime = content == "audio" ? "audio/mp4" : "video/mp4"
        var attrs = "contentType=\"\(content)\" mimeType=\"\(mime)\""
        if content == "audio", let language = track.language, !language.isEmpty {
            attrs += " lang=\"\(xml(language))\""
        }
        var inner = ""
        if content == "audio" {
            if track.isDefault {
                inner += "      <Role schemeIdUri=\"urn:mpeg:dash:role:2011\" value=\"main\"/>\n"
            }
            if let name = track.name, !name.isEmpty {
                inner += "      <Label>\(xml(name))</Label>\n"
            }
        }
        var rep = "id=\"\(xml(track.itag))\" bandwidth=\"\(max(track.bandwidth, 1))\""
        if let codecs = track.codecs, !codecs.isEmpty { rep += " codecs=\"\(xml(codecs))\"" }
        if content == "video" {
            if let width = track.width { rep += " width=\"\(width)\"" }
            if let height = track.height { rep += " height=\"\(height)\"" }
            if let fps = track.fps, fps > 0 { rep += " frameRate=\"\(Int(fps.rounded()))\"" }
        }
        return """
            <AdaptationSet \(attrs)>
        \(inner)      <Representation \(rep)>
                <BaseURL>\(xml(track.url.absoluteString))</BaseURL>
              </Representation>
            </AdaptationSet>

        """
    }

    private static func isoDuration(_ seconds: Double) -> String? {
        let total = Int(seconds.rounded())
        guard total > 0 else { return nil }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        var text = "PT"
        if hours > 0 { text += "\(hours)H" }
        if minutes > 0 { text += "\(minutes)M" }
        if secs > 0 || (hours == 0 && minutes == 0) { text += "\(secs)S" }
        return text
    }

    private static func xml(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - JSON

    private static func dictionaries(_ any: Any?) -> [[String: Any]] {
        any as? [[String: Any]] ?? []
    }

    private static func httpsURL(_ any: Any?) -> URL? {
        guard let text = string(any), let url = URL(string: text),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    private static func string(_ any: Any?) -> String? {
        switch any {
        case let text as String: return text
        case let number as Int: return String(number)
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    private static func int(_ any: Any?) -> Int? {
        switch any {
        case let number as Int: return number
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text)
        default: return nil
        }
    }

    private static func double(_ any: Any?) -> Double? {
        switch any {
        case let number as Double: return number
        case let number as Int: return Double(number)
        case let number as NSNumber: return number.doubleValue
        case let text as String: return Double(text)
        default: return nil
        }
    }

    private static func bool(_ any: Any?) -> Bool {
        switch any {
        case let value as Bool: return value
        case let number as NSNumber: return number.boolValue
        case let text as String: return text == "true" || text == "1"
        default: return false
        }
    }

    private static func queryItems(_ query: String) -> [String: String] {
        var items: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let name = parts.first else { continue }
            let raw = parts.count > 1 ? parts[1] : ""
            items[name.removingPercentEncoding ?? name] = raw.removingPercentEncoding ?? raw
        }
        return items
    }
}

/// In-memory DASH documents addressed by `tanzeel-manifest://` so the existing reader can
/// list qualities without a network round trip for the manifest itself.
final class CapturedManifestStore: @unchecked Sendable {
    static let shared = CapturedManifestStore()
    static let scheme = "tanzeel-manifest"

    private let lock = NSLock()
    private var texts: [String: String] = [:]

    static func isManifest(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
    }

    func save(_ xml: String) -> URL {
        let id = UUID().uuidString
        lock.lock()
        texts[id] = xml
        lock.unlock()
        return URL(string: "\(Self.scheme)://local/\(id).mpd")!
    }

    func text(for url: URL) -> String? {
        guard Self.isManifest(url) else { return nil }
        let id = url.deletingPathExtension().lastPathComponent
        lock.lock()
        defer { lock.unlock() }
        return texts[id]
    }
}

#endif
