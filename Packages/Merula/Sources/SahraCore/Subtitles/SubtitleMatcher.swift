import Foundation

/// One subtitle an online service offers.
public struct SubtitleCandidate: Sendable, Hashable, Identifiable, Codable {
    public var provider: String
    /// What the provider needs to download it.
    public var reference: String
    public var language: String
    public var releaseName: String
    public var title: String?
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var framesPerSecond: Double?
    public var downloads: Int
    public var isHashMatch: Bool
    public var isTrusted: Bool
    public var isHearingImpaired: Bool
    public var isMachineTranslated: Bool

    public var id: String { provider + ":" + reference }

    public init(provider: String, reference: String, language: String, releaseName: String, title: String? = nil,
                year: Int? = nil, season: Int? = nil, episode: Int? = nil, framesPerSecond: Double? = nil, downloads: Int = 0,
                isHashMatch: Bool = false, isTrusted: Bool = false, isHearingImpaired: Bool = false, isMachineTranslated: Bool = false) {
        self.provider = provider
        self.reference = reference
        self.language = LanguageTag.base(language)
        self.releaseName = releaseName
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.framesPerSecond = framesPerSecond
        self.downloads = downloads
        self.isHashMatch = isHashMatch
        self.isTrusted = isTrusted
        self.isHearingImpaired = isHearingImpaired
        self.isMachineTranslated = isMachineTranslated
    }
}

public struct RankedSubtitle: Sendable, Hashable, Identifiable {
    public let candidate: SubtitleCandidate
    /// 0 to 100.
    public let score: Double
    /// Certainly the right film or episode, so it can be loaded without asking. How well it fits the cut is what the score says.
    public let isReliable: Bool
    public var id: String { candidate.id }
}

/// Decides which subtitle belongs to a file, and whether the answer is safe enough to load on its own.
public enum SubtitleMatcher {
    public static func rank(_ candidates: [SubtitleCandidate], for media: MediaIdentity, framesPerSecond: Double? = nil,
                            languages: [String]) -> [RankedSubtitle] {
        let order = languages.map(LanguageTag.base)
        func position(_ language: String) -> Int { order.firstIndex(of: language) ?? order.count }
        let known = soleYear(of: candidates, for: media)
        return candidates.compactMap { candidate in
            var media = media
            if let known, exactlyNamed(candidate, media) { media.year = known }
            return evaluate(candidate, for: media, framesPerSecond: framesPerSecond)
        }.sorted {
            let (a, b) = (position($0.candidate.language), position($1.candidate.language))
            if a != b { return a < b }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.candidate.downloads > $1.candidate.downloads
        }
    }

    /// "Caravan.mkv" does not say which Caravan. When every film of exactly that name comes from one year, there is only one it can be.
    private static func soleYear(of candidates: [SubtitleCandidate], for media: MediaIdentity) -> Int? {
        let vague: Set = ["movie", "film", "video", "sample", "فيلم", "فيديو"]
        guard !media.isEpisode, media.year == nil, !vague.contains(FilenameParser.normalized(media.title)) else { return nil }
        let years = Set(candidates.filter { exactlyNamed($0, media) }.compactMap { $0.year ?? FilenameParser.parse($0.releaseName).year })
        return years.count == 1 ? years.first : nil
    }

    private static func exactlyNamed(_ candidate: SubtitleCandidate, _ media: MediaIdentity) -> Bool {
        titleSimilarity(candidate.title ?? FilenameParser.parse(candidate.releaseName).title, media.title) == 1
    }

    /// The subtitle to load without asking: the first language wins whenever it has a reliable match.
    public static func automaticChoice(_ ranked: [RankedSubtitle], languages: [String]) -> RankedSubtitle? {
        for language in languages {
            if let hit = ranked.first(where: { $0.isReliable && LanguageTag.matches($0.candidate.language, language) }) { return hit }
        }
        return nil
    }

    static func evaluate(_ candidate: SubtitleCandidate, for media: MediaIdentity, framesPerSecond: Double?) -> RankedSubtitle? {
        if candidate.isHashMatch {
            return RankedSubtitle(candidate: candidate, score: candidate.isMachineTranslated ? 90 : 100, isReliable: true)
        }
        let release = FilenameParser.parse(candidate.releaseName)
        let season = candidate.season ?? release.season, episode = candidate.episode ?? release.episode
        let year = candidate.year ?? release.year

        if let wanted = media.episode {
            // The wrong episode is worse than no subtitle.
            if let episode, episode != wanted { return nil }
            if let season, let wantedSeason = media.season, season != wantedSeason { return nil }
        } else if episode != nil {
            return nil
        }

        let similarity = max(titleSimilarity(candidate.title ?? "", media.title), titleSimilarity(release.title, media.title))
        var score = 45 * similarity
        let episodeMatches = media.isEpisode && episode == media.episode
        if episodeMatches { score += 25 }
        var yearMatches = false
        if let year, let wanted = media.year {
            if year == wanted { score += 15; yearMatches = true }
            else if abs(year - wanted) == 1 { score += 4 }
            else if !media.isEpisode { score -= 35 }
        }
        var sameCut = false
        if let group = media.releaseGroup, let other = release.releaseGroup, group.lowercased() == other.lowercased() {
            score += 15
            sameCut = true
        }
        if let source = media.source, let other = release.source {
            score += source == other ? 10 : -6
            sameCut = sameCut || source == other
        }
        if let resolution = media.resolution, resolution == release.resolution { score += 3 }
        if let fps = framesPerSecond, let other = candidate.framesPerSecond, other > 0 { score += abs(fps - other) < 0.02 ? 5 : -10 }
        score += min(Double(max(candidate.downloads, 1)).logarithm10 * 1.5, 7)
        if candidate.isTrusted { score += 4 }
        if candidate.isMachineTranslated { score -= 15 }
        if candidate.isHearingImpaired { score -= 2 }
        score = min(max(score, 0), 99)

        let identified = media.isEpisode ? episodeMatches : (yearMatches || (media.year == nil && sameCut))
        return RankedSubtitle(candidate: candidate, score: score, isReliable: similarity >= 0.8 && identified && !candidate.isMachineTranslated)
    }

    /// Word overlap (Dice), so "The Office US" and "The Office" stay close and unrelated titles do not.
    public static func titleSimilarity(_ a: String, _ b: String) -> Double {
        let left = FilenameParser.normalized(a), right = FilenameParser.normalized(b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 1 }
        let x = left.split(separator: " "), y = right.split(separator: " ")
        var rest = y
        var common = 0
        for word in x { if let index = rest.firstIndex(of: word) { rest.remove(at: index); common += 1 } }
        return 2 * Double(common) / Double(x.count + y.count)
    }
}

private extension Double {
    var logarithm10: Double { log10(self) }
}

/// Finds subtitle files that sit next to a video.
public enum SidecarMatcher {
    public struct Match: Sendable, Hashable {
        public let url: URL
        public let language: String?
        public let isForced: Bool
    }

    public static func matches(for video: URL, among files: [URL]) -> [Match] {
        let base = video.deletingPathExtension().lastPathComponent
        let media = FilenameParser.parse(video.lastPathComponent)
        return files.compactMap { file -> Match? in
            guard MediaExtensions.subtitle.contains(file.pathExtension.lowercased()) else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            var suffix = ""
            if name.lowercased().hasPrefix(base.lowercased()) {
                suffix = String(name.dropFirst(base.count))
                // "Movie 2.srt" does not belong to "Movie.mkv".
                if let first = suffix.first, first.isLetter || first.isNumber { return nil }
                if suffix.range(of: #"^[\s._-]*[0-9]{1,3}([\s._-]|$)"#, options: .regularExpression) != nil { return nil }
            } else {
                // A series folder often names subtitles by episode only.
                let other = FilenameParser.parse(file.lastPathComponent)
                guard media.isEpisode, other.episode == media.episode, other.season == media.season else { return nil }
                suffix = name
            }
            let parts = suffix.split { ". _-()[]".contains($0) }.map(String.init)
            let language = parts.last { LanguageTag.isKnown($0) }.map(LanguageTag.base)
            return Match(url: file, language: language, isForced: parts.contains { $0.lowercased() == "forced" })
        }
        .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }
}
