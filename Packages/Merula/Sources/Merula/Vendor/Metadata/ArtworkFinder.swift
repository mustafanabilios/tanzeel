import Foundation
import SahraCore

/// Titles and pictures for films and series from TMDB, when a key is configured. Playback never waits for it.
nonisolated struct ArtworkFinder: Sendable {
    nonisolated struct Match: Sendable {
        let title: String
        let year: Int?
        let overview: String?
        let image: Data?
    }

    let key: @Sendable () -> String?
    var isConfigured: Bool { key() != nil }

    @concurrent
    func find(for media: MediaIdentity) async throws -> Match? {
        guard let key = key() else { return nil }
        let kind = media.isEpisode ? "tv" : "movie"
        var parts = URLComponents(string: "https://api.themoviedb.org/3/search/\(kind)")
        parts?.queryItems = [URLQueryItem(name: "query", value: media.title),
                             URLQueryItem(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en")]
        if let year = media.year { parts?.queryItems?.append(URLQueryItem(name: media.isEpisode ? "first_air_date_year" : "year", value: String(year))) }
        guard let url = parts?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let results = try JSONDecoder().decode(Page.self, from: try await Web.data(for: request)).results
        guard let best = results.first(where: {
            max(SubtitleMatcher.titleSimilarity($0.name, media.title), SubtitleMatcher.titleSimilarity($0.originalName, media.title)) >= 0.8
        }) else { return nil }
        var image: Data?
        if let path = best.backdrop_path ?? best.poster_path, let url = URL(string: "https://image.tmdb.org/t/p/w1280\(path)") {
            image = try? await Web.data(for: URLRequest(url: url, timeoutInterval: 20))
        }
        return Match(title: best.name, year: best.year, overview: best.overview, image: image)
    }

    private nonisolated struct Page: Decodable { let results: [Entry] }
    private nonisolated struct Entry: Decodable {
        let title: String?, original_title: String?, original_name: String?
        let overview: String?, release_date: String?, first_air_date: String?, backdrop_path: String?, poster_path: String?
        private let seriesName: String?
        nonisolated enum CodingKeys: String, CodingKey {
            case title, original_title, original_name, overview, release_date, first_air_date, backdrop_path, poster_path
            case seriesName = "name"
        }
        var name: String { title ?? seriesName ?? "" }
        var originalName: String { original_title ?? original_name ?? "" }
        var year: Int? { (release_date ?? first_air_date).flatMap { Int($0.prefix(4)) } }
    }
}
