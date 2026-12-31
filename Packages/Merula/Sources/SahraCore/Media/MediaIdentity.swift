import Foundation

public enum MediaKind: String, Sendable, Codable, CaseIterable {
    case movie, episode, video, audio
}

/// What a file name says about its content.
public struct MediaIdentity: Sendable, Equatable, Codable {
    public enum Source: String, Sendable, Codable { case bluRay, web, hdtv, dvd, cam }

    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var episodeTitle: String?
    public var releaseGroup: String?
    public var source: Source?
    public var resolution: Int?
    /// True when the name carries release tags, so it is a published title and not a home video.
    public var looksLikeRelease: Bool

    public init(title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil, episodeTitle: String? = nil,
                releaseGroup: String? = nil, source: Source? = nil, resolution: Int? = nil, looksLikeRelease: Bool = false) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
        self.releaseGroup = releaseGroup
        self.source = source
        self.resolution = resolution
        self.looksLikeRelease = looksLikeRelease
    }

    public var isEpisode: Bool { episode != nil }

    /// "S1 · E4" for an episode.
    public var episodeCode: String? {
        guard let episode else { return nil }
        return season.map { "S\($0) · E\(episode)" } ?? "E\(episode)"
    }

    public func kind(duration: Double, hasVideo: Bool) -> MediaKind {
        guard hasVideo else { return .audio }
        if isEpisode { return .episode }
        if looksLikeRelease, duration >= 40 * 60 || duration == 0 { return .movie }
        if duration >= 75 * 60, !FilenameParser.isCameraName(title) { return .movie }
        return .video
    }
}

/// Reads titles, years, seasons and release tags out of file names, in English and Arabic.
public enum FilenameParser {
    public static func parse(_ fileName: String) -> MediaIdentity {
        var name = westernDigits(fileName)
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 6,
           MediaExtensions.video.union(MediaExtensions.audio).union(MediaExtensions.subtitle)
               .contains(name[name.index(after: dot)...].lowercased()) {
            name = String(name[..<dot])
        }
        let original = name

        var leadingGroup: String?
        if let match = first(#"^\s*\[([^\]]{2,24})\]\s*"#, in: name) {
            leadingGroup = match.groups[0]
            name.removeSubrange(match.range)
        }

        let source = detectSource(name)
        let resolution = detectResolution(name)
        let hasTags = first(tagPattern, in: name) != nil
        let trailingGroup = hasTags ? first(#"-([A-Za-z0-9]{2,16})(?:\[[^\]]*\])?\s*$"#, in: name)?.groups[0] : nil

        // Everything before the first marker (episode, year, tag) is the title.
        var cut = name.endIndex
        var season: Int?, episode: Int?
        var afterEpisode: String.Index?
        if let hit = detectEpisode(name, allowBareNumber: leadingGroup != nil) {
            (season, episode) = (hit.season, hit.episode)
            cut = min(cut, hit.range.lowerBound)
            afterEpisode = hit.range.upperBound
        }
        var year: Int?
        if let match = all(#"(?<![0-9])((?:19[0-9]{2})|(?:20[0-9]{2}))(?![0-9pP])"#, in: name).last(where: {
            // A year at the very start is the title itself ("1917", "2012").
            name[..<$0.range.lowerBound].contains(where: \.isLetter) || all(#"(?<![0-9])(?:19|20)[0-9]{2}(?![0-9pP])"#, in: name).count > 1
        }) {
            year = Int(match.groups[0])
            if match.range.lowerBound > name.startIndex { cut = min(cut, match.range.lowerBound) }
        }
        if let tag = first(tagPattern, in: name), tag.range.lowerBound > name.startIndex { cut = min(cut, tag.range.lowerBound) }

        var title = clean(String(name[..<cut]))
        if title.isEmpty { title = clean(original) }
        if title.isEmpty { title = fileName }

        var episodeTitle: String?
        if let afterEpisode {
            var rest = name[afterEpisode...]
            if let tag = first(tagPattern, in: String(rest)) {
                let text = String(rest)
                rest = Substring(text[..<tag.range.lowerBound])
            }
            let cleaned = clean(String(rest))
            if cleaned.count > 1, cleaned.contains(where: \.isLetter) { episodeTitle = cleaned }
        }

        return MediaIdentity(title: title, year: year, season: season, episode: episode, episodeTitle: episodeTitle,
                             releaseGroup: trailingGroup ?? leadingGroup, source: source, resolution: resolution,
                             looksLikeRelease: hasTags || (year != nil && !isCameraName(original)))
    }

    /// Names phones and screen recorders give to files.
    public static func isCameraName(_ name: String) -> Bool {
        first(#"(?i)^\s*(img|vid|dsc|mov|mvi|dji|gopr|gh01|pxl|video|screen ?recording|rpreplay|whatsapp|telegram|trim|document|تسجيل الشاشة|فيديو)[\s_\-.0-9]"#, in: name + " ") != nil
            || first(#"^[\s_\-.0-9:]+$"#, in: name) != nil
    }

    /// Lowercased letters and digits only, for comparing titles.
    public static func normalized(_ title: String) -> String {
        let folded = westernDigits(title).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
        let words = folded.replacingOccurrences(of: "&", with: " and ").split { !$0.isLetter && !$0.isNumber }
        return words.joined(separator: " ")
    }

    // MARK: Pieces

    private static let tagPattern = #"(?i)(?<![a-z0-9])(2160p|1440p|1080[pi]|720p|576p|480p|360p|4k|uhd|bluray|blu-ray|bdrip|brrip|bdremux|remux|web-?dl|web-?rip|webrip|hdtv|hdrip|dvdrip|dvdscr|dvd5|dvd9|hdcam|camrip|telesync|x26[45]|h\.?26[45]|hevc|av1|xvid|divx|10bit|hdr10?|dts(?:-hd)?|aac[0-9.]*|ac3|eac3|ddp?[0-9.]+|truehd|atmos|proper|repack|multi|amzn|nf|dsnp|hmax|yify|yts)(?![a-z0-9])"#

    private static func detectSource(_ name: String) -> MediaIdentity.Source? {
        let table: [(String, MediaIdentity.Source)] = [
            (#"(?i)blu-?ray|bdrip|brrip|bdremux|(?<![a-z])remux"#, .bluRay),
            (#"(?i)web-?dl|web-?rip|(?<![a-z])web(?![a-z])|amzn|(?<![a-z])nf(?![a-z])|dsnp|hmax"#, .web),
            (#"(?i)hdtv|pdtv|dsr"#, .hdtv),
            (#"(?i)dvd"#, .dvd),
            (#"(?i)hdcam|camrip|telesync|(?<![a-z])(cam|ts)(?![a-z0-9])"#, .cam),
        ]
        return table.first { first($0.0, in: name) != nil }?.1
    }

    private static func detectResolution(_ name: String) -> Int? {
        if let match = first(#"(?i)(2160|1440|1080|720|576|480|360)[pi]"#, in: name) { return Int(match.groups[0]) }
        return first(#"(?i)(?<![a-z0-9])(4k|uhd)(?![a-z0-9])"#, in: name) == nil ? nil : 2160
    }

    private static func detectEpisode(_ name: String, allowBareNumber: Bool) -> (season: Int?, episode: Int, range: Range<String.Index>)? {
        // S01E02, s1.e2, S01E02E03
        if let m = first(#"(?i)(?<![a-z0-9])s([0-9]{1,2})[\s._\-]*e([0-9]{1,3})(?:[\s._\-]*e[0-9]{1,3})*(?![0-9])"#, in: name) {
            return (Int(m.groups[0]), Int(m.groups[1]) ?? 0, m.range)
        }
        // Season 1 Episode 2
        if let m = first(#"(?i)season[\s._\-]*([0-9]{1,2})[\s._\-]*(?:episode|ep)[\s._\-]*([0-9]{1,3})"#, in: name) {
            return (Int(m.groups[0]), Int(m.groups[1]) ?? 0, m.range)
        }
        // 1x02
        if let m = first(#"(?<![0-9a-zA-Z])([0-9]{1,2})x([0-9]{2,3})(?![0-9])"#, in: name) {
            return (Int(m.groups[0]), Int(m.groups[1]) ?? 0, m.range)
        }
        // الموسم 2 الحلقة 5
        if let m = first(#"(?:ال)?موسم[\s._\-]*([0-9]{1,2}).{0,6}?(?:ال)?حلقة[\s._\-]*([0-9]{1,3})"#, in: name) {
            return (Int(m.groups[0]), Int(m.groups[1]) ?? 0, m.range)
        }
        // الحلقة 5
        if let m = first(#"(?:ال)?حلقة[\s._\-]*([0-9]{1,3})"#, in: name) {
            return (nil, Int(m.groups[0]) ?? 0, m.range)
        }
        // Episode 5, Ep 05
        if let m = first(#"(?i)(?<![a-z])(?:episode|ep)[\s._\-]*([0-9]{1,3})(?![0-9])"#, in: name) {
            return (nil, Int(m.groups[0]) ?? 0, m.range)
        }
        // [Group] Title - 05
        if allowBareNumber, let m = first(#"\s-\s([0-9]{1,3})(?:v[0-9])?(?=\s|\[|\(|$)"#, in: name) {
            return (nil, Int(m.groups[0]) ?? 0, m.range)
        }
        return nil
    }

    private static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "_", with: " ")
        // Dots separate words in release names, but "Mr. Robot" keeps its own.
        if !t.contains(" ") || all(#"[^\s]\.[^\s]"#, in: t).count > 1 { t = t.replacingOccurrences(of: ".", with: " ") }
        t = t.replacingOccurrences(of: #"[\[\(\{][^\]\)\}]*[\]\)\}]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[\[\]\(\)\{\}]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " -–—_.،,:|"))
    }

    static func westernDigits(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x0660...0x0669).contains($0.value) || (0x06F0...0x06F9).contains($0.value) }) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0660...0x0669: out.append(Unicode.Scalar(UInt8(48 + scalar.value - 0x0660)))
            case 0x06F0...0x06F9: out.append(Unicode.Scalar(UInt8(48 + scalar.value - 0x06F0)))
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private struct Match { let range: Range<String.Index>; let groups: [String] }

    private static func all(_ pattern: String, in text: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            let groups = (1..<max(1, result.numberOfRanges)).map { Range(result.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            return Match(range: range, groups: groups)
        }
    }

    private static func first(_ pattern: String, in text: String) -> Match? { all(pattern, in: text).first }
}
