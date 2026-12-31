import Foundation
import SahraCore

nonisolated struct SubtitleQuery: Sendable, Hashable {
    var identity: MediaIdentity
    var fileName: String
    var movieHash: String?
    var languages: [String]

    static func == (a: SubtitleQuery, b: SubtitleQuery) -> Bool {
        a.identity == b.identity && a.movieHash == b.movieHash && a.languages == b.languages
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identity.title)
        hasher.combine(movieHash)
        hasher.combine(languages)
    }
}

nonisolated struct SubtitleDownload: Sendable {
    let data: Data
    let fileName: String
}

/// One online source. More can be added without touching the rest of the app.
nonisolated protocol SubtitleProvider: Sendable {
    var name: String { get }
    var isConfigured: Bool { get }
    func search(_ query: SubtitleQuery) async throws -> [SubtitleCandidate]
    func download(_ candidate: SubtitleCandidate, for identity: MediaIdentity) async throws -> SubtitleDownload
}

// MARK: - OpenSubtitles

/// The official REST API of opensubtitles.com.
nonisolated struct OpenSubtitlesProvider: SubtitleProvider {
    let name = "OpenSubtitles"
    var isConfigured: Bool { ServiceKey.openSubtitles.value != nil }

    private static let agent = "Merula v1.0"

    @concurrent
    func search(_ query: SubtitleQuery) async throws -> [SubtitleCandidate] {
        var items = [URLQueryItem(name: "languages", value: query.languages.map(Self.code).sorted().joined(separator: ","))]
        if let hash = query.movieHash { items.append(URLQueryItem(name: "moviehash", value: hash)) }
        items.append(URLQueryItem(name: "query", value: query.identity.title.lowercased()))
        if let season = query.identity.season { items.append(URLQueryItem(name: "season_number", value: String(season))) }
        if let episode = query.identity.episode { items.append(URLQueryItem(name: "episode_number", value: String(episode))) }
        if let year = query.identity.year, !query.identity.isEpisode { items.append(URLQueryItem(name: "year", value: String(year))) }
        let page: Page = try await send("subtitles", query: items.sorted { $0.name < $1.name })
        return page.data.compactMap { entry in
            let a = entry.attributes
            guard let file = a.files.first?.file_id else { return nil }
            let feature = a.feature_details
            return SubtitleCandidate(provider: name, reference: String(file), language: a.language ?? "", releaseName: a.release ?? a.files.first?.file_name ?? "",
                                     title: feature?.parent_title ?? feature?.title, year: feature?.year, season: feature?.season_number,
                                     episode: feature?.episode_number, framesPerSecond: a.fps, downloads: a.download_count ?? 0,
                                     isHashMatch: a.moviehash_match ?? false, isTrusted: a.from_trusted ?? false,
                                     isHearingImpaired: a.hearing_impaired ?? false,
                                     isMachineTranslated: (a.machine_translated ?? false) || (a.ai_translated ?? false))
        }
    }

    @concurrent
    func download(_ candidate: SubtitleCandidate, for identity: MediaIdentity) async throws -> SubtitleDownload {
        guard let file = Int(candidate.reference) else { throw WebError.server(0) }
        let ticket: Ticket = try await send("download", body: ["file_id": file])
        guard let url = URL(string: ticket.link), url.scheme == "https" else { throw WebError.server(0) }
        return SubtitleDownload(data: try await Web.data(for: URLRequest(url: url, timeoutInterval: 20)), fileName: ticket.file_name ?? "subtitle.srt")
    }

    /// Signs in for the account's own daily allowance. The password is used once and never stored.
    @concurrent
    static func signIn(user: String, password: String) async throws {
        let session: Session = try await OpenSubtitlesProvider().send("login", body: ["username": user, "password": password], authorized: false)
        Keychain.write(session.token, "OpenSubtitlesToken")
        Keychain.write(user, "OpenSubtitlesUser")
    }

    static func signOut() {
        Keychain.write("", "OpenSubtitlesToken")
        Keychain.write("", "OpenSubtitlesUser")
    }

    static var signedInUser: String? { Keychain.read("OpenSubtitlesUser").flatMap { $0.isEmpty ? nil : $0 } }

    private func send<Answer: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = [], body: [String: any Sendable]? = nil,
                                                    authorized: Bool = true) async throws -> Answer {
        guard let key = ServiceKey.openSubtitles.value else { throw WebError.unauthorized }
        var parts = URLComponents(string: "https://api.opensubtitles.com/api/v1/" + path)
        if !query.isEmpty { parts?.queryItems = query }
        guard let url = parts?.url else { throw WebError.server(0) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(key, forHTTPHeaderField: "Api-Key")
        request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authorized, let token = Keychain.read("OpenSubtitlesToken"), !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do { return try JSONDecoder().decode(Answer.self, from: try await Web.data(for: request)) } catch WebError.unauthorized where authorized && Keychain.read("OpenSubtitlesToken")?.isEmpty == false {
            // An expired sign-in should not stop people from getting subtitles: go on without it.
            Keychain.write("", "OpenSubtitlesToken")
            return try await send(path, query: query, body: body, authorized: false)
        }
    }

    private static func code(_ language: String) -> String {
        switch LanguageTag.base(language) {
        case "pt": "pt-br,pt-pt"
        case "zh": "zh-cn,zh-tw"
        case "nb": "no"
        case let other: other
        }
    }

    private nonisolated struct Session: Decodable, Sendable { let token: String }
    private nonisolated struct Ticket: Decodable, Sendable { let link: String; let file_name: String? }
    private nonisolated struct Page: Decodable, Sendable { let data: [Entry] }
    private nonisolated struct Entry: Decodable, Sendable { let attributes: Attributes }
    private nonisolated struct File: Decodable, Sendable { let file_id: Int?; let file_name: String? }
    private nonisolated struct Feature: Decodable, Sendable {
        let title: String?, parent_title: String?
        let year: Int?, season_number: Int?, episode_number: Int?
    }
    private nonisolated struct Attributes: Decodable, Sendable {
        let language: String?, release: String?
        let download_count: Int?
        let fps: Double?
        let hearing_impaired: Bool?, from_trusted: Bool?, ai_translated: Bool?, machine_translated: Bool?, moviehash_match: Bool?
        let feature_details: Feature?
        let files: [File]
    }
}

// MARK: - SubDL

/// The official API of subdl.com, strong in Arabic. Subtitles arrive as ZIP files.
nonisolated struct SubDLProvider: SubtitleProvider {
    let name = "SubDL"
    var isConfigured: Bool { ServiceKey.subDL.value != nil }

    @concurrent
    func search(_ query: SubtitleQuery) async throws -> [SubtitleCandidate] {
        guard let key = ServiceKey.subDL.value else { throw WebError.unauthorized }
        var parts = URLComponents(string: "https://api.subdl.com/api/v1/subtitles")
        var items = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "film_name", value: query.identity.title),
                     URLQueryItem(name: "type", value: query.identity.isEpisode ? "tv" : "movie"),
                     URLQueryItem(name: "languages", value: query.languages.map(Self.code).joined(separator: ",")),
                     URLQueryItem(name: "subs_per_page", value: "30"), URLQueryItem(name: "client", value: "custom_integration")]
        if let season = query.identity.season { items.append(URLQueryItem(name: "season_number", value: String(season))) }
        if let episode = query.identity.episode { items.append(URLQueryItem(name: "episode_number", value: String(episode))) }
        if let year = query.identity.year, !query.identity.isEpisode { items.append(URLQueryItem(name: "year", value: String(year))) }
        parts?.queryItems = items
        guard let url = parts?.url else { throw WebError.server(0) }
        let answer = try JSONDecoder().decode(Answer.self, from: try await Web.data(for: URLRequest(url: url, timeoutInterval: 12)))
        guard answer.status else { return [] }
        let film = answer.results?.first
        return (answer.subtitles ?? []).map { entry in
            SubtitleCandidate(provider: name, reference: entry.url, language: entry.language ?? entry.lang ?? "", releaseName: entry.release_name ?? entry.name ?? "",
                              title: film?.name, year: film?.year, season: entry.season, episode: entry.full_season == true ? nil : entry.episode,
                              isHearingImpaired: entry.hi ?? false)
        }
    }

    @concurrent
    func download(_ candidate: SubtitleCandidate, for identity: MediaIdentity) async throws -> SubtitleDownload {
        guard candidate.reference.hasPrefix("/"), let url = URL(string: "https://dl.subdl.com" + candidate.reference) else { throw WebError.server(0) }
        let zip = try ZipReader(try await Web.data(for: URLRequest(url: url, timeoutInterval: 20)))
        let files = zip.entries.filter { MediaExtensions.textSubtitle.contains(($0.name as NSString).pathExtension.lowercased()) && !$0.name.contains("__MACOSX") }
        // A season pack holds every episode: take the right one.
        let right = files.first { entry in
            guard let episode = identity.episode else { return true }
            let parsed = FilenameParser.parse((entry.name as NSString).lastPathComponent)
            return parsed.episode == episode && (parsed.season == nil || identity.season == nil || parsed.season == identity.season)
        } ?? (files.count == 1 ? files.first : nil)
        guard let right else { throw SubtitleParserError.empty }
        return SubtitleDownload(data: try zip.contents(of: right), fileName: (right.name as NSString).lastPathComponent)
    }

    private static func code(_ language: String) -> String {
        switch LanguageTag.base(language) {
        case "pt": "PT,BR_PT"
        case "nb": "NO"
        case let other: other.uppercased()
        }
    }

    private nonisolated struct Answer: Decodable { let status: Bool; let results: [Film]?; let subtitles: [Entry]? }
    private nonisolated struct Film: Decodable { let name: String?; let year: Int? }
    private nonisolated struct Entry: Decodable {
        let release_name: String?, name: String?, lang: String?, language: String?
        let url: String
        let season: Int?, episode: Int?
        let full_season: Bool?, hi: Bool?
    }
}

// MARK: - Service

/// Asks every configured provider at once, remembers answers, and leaves a provider alone after it says "too many".
actor SubtitleService {
    nonisolated enum Failure: Error, Equatable, Sendable { case notConfigured, offline, limitReached, unavailable }

    private let providers: [any SubtitleProvider]
    private var cache: [SubtitleQuery: [SubtitleCandidate]] = [:]
    private var restingUntil: [String: Date] = [:]

    init(providers: [any SubtitleProvider] = [OpenSubtitlesProvider(), SubDLProvider()]) { self.providers = providers }

    nonisolated var isConfigured: Bool { providers.contains { $0.isConfigured } }

    func search(_ query: SubtitleQuery, framesPerSecond: Double?) async throws -> [RankedSubtitle] {
        let candidates: [SubtitleCandidate]
        if let known = cache[query] { candidates = known } else {
            candidates = try await ask(query)
            if !candidates.isEmpty { cache[query] = candidates }
        }
        return SubtitleMatcher.rank(candidates, for: query.identity, framesPerSecond: framesPerSecond, languages: query.languages)
    }

    private func ask(_ query: SubtitleQuery) async throws -> [SubtitleCandidate] {
        let ready = providers.filter { $0.isConfigured && (restingUntil[$0.name] ?? .distantPast) < Date() }
        guard !ready.isEmpty else { throw isConfigured ? Failure.limitReached : .notConfigured }
        var found: [SubtitleCandidate] = []
        var failures: [Failure] = []
        await withTaskGroup(of: (String, Result<[SubtitleCandidate], any Error>).self) { group in
            for provider in ready {
                group.addTask {
                    do { return (provider.name, .success(try await provider.search(query))) } catch { return (provider.name, .failure(error)) }
                }
            }
            for await (name, result) in group {
                switch result {
                case .success(let list): found += list
                case .failure(let error): failures.append(note(error, from: name))
                }
            }
        }
        try Task.checkCancellation()
        if found.isEmpty, let failure = failures.first, failures.count == ready.count { throw failure }
        return found
    }

    func download(_ candidate: SubtitleCandidate, for identity: MediaIdentity) async throws -> SubtitleDownload {
        guard let provider = providers.first(where: { $0.name == candidate.provider }) else { throw Failure.unavailable }
        do { return try await provider.download(candidate, for: identity) } catch is CancellationError { throw CancellationError() } catch { throw note(error, from: provider.name) }
    }

    private func note(_ error: any Error, from provider: String) -> Failure {
        switch error {
        case WebError.offline: return .offline
        case WebError.limitReached(let wait):
            restingUntil[provider] = Date().addingTimeInterval(min(max(wait ?? 60, 5), 3600))
            return .limitReached
        default:
            Log.subtitles.notice("\(provider, privacy: .public): \(String(describing: error), privacy: .public)")
            return .unavailable
        }
    }
}
