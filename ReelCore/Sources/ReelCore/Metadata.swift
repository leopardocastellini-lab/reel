import Foundation

public struct MetadataCandidate: Identifiable, Equatable, Hashable, Sendable {
    public enum Provider: String, Sendable { case tmdb, cinemeta }
    public var provider: Provider
    /// TMDB number, or IMDb identifier for Cinemeta.
    public var remoteID: String
    public var kind: TitleKind
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    public var overview: String?
    public var posterURL: String?
    public var popularity: Double = 0
    public var id: String { "\(provider.rawValue)/\(kind.rawValue)/\(remoteID)" }
}

public struct EpisodeMetadata: Codable, Equatable, Sendable {
    public var season: Int
    public var episode: Int
    public var name: String?
    public var overview: String?
    public var stillURL: String?
    public var runtimeMinutes: Int?
    public var airDate: String?
}

public enum MetadataError: Error, Equatable, Sendable { case invalidKey, notFound, unavailable }

/// Only titles, years and episode numbers are ever sent to a provider. Links never are.
public protocol MetadataProvider: Sendable {
    func search(_ query: String, year: Int?, kind: TitleKind, language: String) async throws -> [MetadataCandidate]
    func details(_ candidate: MetadataCandidate, language: String) async throws -> MediaTitle
    func episodes(of title: MediaTitle, season: Int, language: String) async throws -> [EpisodeMetadata]
    /// Looks up a title from the IMDb identifier found in a Stremio link.
    func find(imdbID: String, language: String) async throws -> MetadataCandidate?
}

private func fetchJSON(_ request: HTTPRequest, _ transport: HTTPTransport) async throws -> [String: Any] {
    let response: HTTPResponse
    do { response = try await transport.send(request) } catch is CancellationError { throw CancellationError() } catch { throw MetadataError.unavailable }
    switch response.status {
    case 200: break
    case 401, 403: throw MetadataError.invalidKey
    case 404: throw MetadataError.notFound
    default: throw MetadataError.unavailable
    }
    guard let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else { throw MetadataError.unavailable }
    return object
}

private func text(_ value: Any?) -> String? {
    guard let string = value as? String, !string.isEmpty else { return nil }
    return string
}
private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0) } }
private func integer(_ value: Any?) -> Int? { number(value).map { Int($0) } }
private func year(_ value: Any?) -> Int? { text(value).flatMap { Int($0.prefix(4)) } }
private func objects(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

// MARK: - TMDB

public struct TMDBProvider: MetadataProvider {
    private let key: String
    private let transport: HTTPTransport
    private let base = "https://api.themoviedb.org/3"
    private static let images = "https://image.tmdb.org/t/p"

    public init(key: String, transport: HTTPTransport) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    private func get(_ path: String, _ query: [String: String?] = [:]) async throws -> [String: Any] {
        var items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        var headers = ["Accept": "application/json"]
        // Read Access Tokens travel in a header; the older short keys only work as a parameter.
        if key.count > 40 { headers["Authorization"] = "Bearer \(key)" } else { items.append(URLQueryItem(name: "api_key", value: key)) }
        var components = URLComponents(string: base + path)!
        components.queryItems = items.sorted { $0.name < $1.name }
        return try await fetchJSON(HTTPRequest(components.url!, headers: headers), transport)
    }

    public func validate() async throws { _ = try await get("/configuration") }

    public func search(_ query: String, year: Int?, kind: TitleKind, language: String) async throws -> [MetadataCandidate] {
        let path = kind == .movie ? "/search/movie" : "/search/tv"
        let yearKey = kind == .movie ? "year" : "first_air_date_year"
        func run(_ year: Int?) async throws -> [MetadataCandidate] {
            objects(try await get(path, ["query": query, "language": language, yearKey: year.map(String.init), "include_adult": "false"])["results"])
                .compactMap { Self.candidate($0, kind: kind) }
        }
        let results = try await run(year)
        // Release names often carry the wrong year; widen the search before giving up.
        return results.isEmpty && year != nil ? try await run(nil) : results
    }

    private static func candidate(_ object: [String: Any], kind: TitleKind) -> MetadataCandidate? {
        guard let id = integer(object["id"]), let title = text(object["title"]) ?? text(object["name"]) else { return nil }
        return MetadataCandidate(provider: .tmdb, remoteID: "\(id)", kind: kind, title: title,
                                 originalTitle: text(object["original_title"]) ?? text(object["original_name"]),
                                 year: ReelCore.year(object["release_date"]) ?? ReelCore.year(object["first_air_date"]), overview: text(object["overview"]),
                                 posterURL: image(object["poster_path"], "w342"), popularity: number(object["popularity"]) ?? 0)
    }

    private static func image(_ path: Any?, _ size: String) -> String? { text(path).map { "\(images)/\(size)\($0)" } }

    public func details(_ candidate: MetadataCandidate, language: String) async throws -> MediaTitle {
        let path = "/\(candidate.kind == .movie ? "movie" : "tv")/\(candidate.remoteID)"
        let query = ["append_to_response": "credits,external_ids", "language": language]
        let object = try await get(path, query)
        var title = MediaTitle(kind: candidate.kind, title: text(object["title"]) ?? text(object["name"]) ?? candidate.title,
                               year: ReelCore.year(object["release_date"]) ?? ReelCore.year(object["first_air_date"]) ?? candidate.year)
        title.originalTitle = text(object["original_title"]) ?? text(object["original_name"])
        title.releaseDate = text(object["release_date"]) ?? text(object["first_air_date"])
        title.overview = text(object["overview"])
        if title.overview == nil, !language.hasPrefix("en") {
            title.overview = text(try? await get(path, ["language": "en-US"])["overview"]) // Not everything is translated.
        }
        title.genres = objects(object["genres"]).compactMap { text($0["name"]) }
        title.runtimeMinutes = integer(object["runtime"]) ?? (object["episode_run_time"] as? [Any])?.first.flatMap(integer)
        title.rating = number(object["vote_average"]).flatMap { $0 > 0 ? ($0 * 10).rounded() / 10 : nil }
        title.originalLanguage = text(object["original_language"])
        title.cast = objects((object["credits"] as? [String: Any])?["cast"]).prefix(12).compactMap { member in
            text(member["name"]).map { CastMember(name: $0, role: text(member["character"])) }
        }
        title.tmdbID = Int(candidate.remoteID)
        title.imdbID = text((object["external_ids"] as? [String: Any])?["imdb_id"]) ?? text(object["imdb_id"])
        title.posterURL = Self.image(object["poster_path"], "w780")
        title.backdropURL = Self.image(object["backdrop_path"], "w1280")
        title.metadataState = .matched
        title.metadataLanguage = language
        return title
    }

    public func episodes(of title: MediaTitle, season: Int, language: String) async throws -> [EpisodeMetadata] {
        guard let id = title.tmdbID else { return [] }
        return objects(try await get("/tv/\(id)/season/\(season)", ["language": language])["episodes"]).compactMap { object in
            guard let episode = integer(object["episode_number"]) else { return nil }
            return EpisodeMetadata(season: season, episode: episode, name: text(object["name"]), overview: text(object["overview"]),
                                   stillURL: Self.image(object["still_path"], "w780"), runtimeMinutes: integer(object["runtime"]), airDate: text(object["air_date"]))
        }
    }

    public func find(imdbID: String, language: String) async throws -> MetadataCandidate? {
        let object = try await get("/find/\(imdbID)", ["external_source": "imdb_id", "language": language])
        return objects(object["movie_results"]).first.flatMap { Self.candidate($0, kind: .movie) } ?? objects(object["tv_results"]).first.flatMap { Self.candidate($0, kind: .show) }
    }
}

// MARK: - Cinemeta

/// Stremio's own public catalogue. English only and less detailed, but it needs
/// no account, so artwork works before (or without) a TMDB key.
public struct CinemetaProvider: MetadataProvider {
    private let transport: HTTPTransport
    private let base = "https://v3-cinemeta.strem.io"

    public init(transport: HTTPTransport) { self.transport = transport }

    private func get(_ path: String) async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw MetadataError.notFound }
        var request = HTTPRequest(url, headers: ["Accept": "application/json"])
        for _ in 0..<3 { // Answers may be redirected to a cache host.
            let response: HTTPResponse
            do { response = try await transport.send(request) } catch is CancellationError { throw CancellationError() } catch { throw MetadataError.unavailable }
            if (300..<400).contains(response.status), let location = response.headers["location"], let next = URL(string: location, relativeTo: request.url)?.absoluteURL,
               let safe = try? LinkPolicy.standard.validate(next) { request.url = safe; continue }
            guard response.status == 200, let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
                throw response.status == 404 ? MetadataError.notFound : MetadataError.unavailable
            }
            return object
        }
        throw MetadataError.unavailable
    }

    private static func type(_ kind: TitleKind) -> String { kind == .movie ? "movie" : "series" }

    private func candidate(_ object: [String: Any], kind: TitleKind) -> MetadataCandidate? {
        guard let id = text(object["imdb_id"]) ?? text(object["id"]), id.hasPrefix("tt"), let name = text(object["name"]) else { return nil }
        return MetadataCandidate(provider: .cinemeta, remoteID: id, kind: kind, title: name, year: year(object["releaseInfo"]) ?? year(object["year"]),
                                 overview: text(object["description"]), posterURL: text(object["poster"]))
    }

    public func search(_ query: String, year: Int?, kind: TitleKind, language: String) async throws -> [MetadataCandidate] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let results = objects(try await get("/catalog/\(Self.type(kind))/top/search=\(encoded).json")["metas"])
        return results.enumerated().compactMap { index, object in
            var candidate = candidate(object, kind: kind)
            candidate?.popularity = Double(results.count - index) // Already sorted by relevance.
            return candidate
        }
    }

    public func details(_ candidate: MetadataCandidate, language: String) async throws -> MediaTitle {
        let object = try await meta(candidate.remoteID, candidate.kind)
        var title = MediaTitle(kind: candidate.kind, title: text(object["name"]) ?? candidate.title, year: year(object["releaseInfo"]) ?? year(object["year"]) ?? candidate.year)
        title.releaseDate = text(object["released"]).map { String($0.prefix(10)) }
        title.overview = text(object["description"])
        title.genres = (object["genres"] ?? object["genre"]) as? [String] ?? []
        title.runtimeMinutes = text(object["runtime"]).flatMap { Pattern(#"(\d+)"#).first(in: $0)?.int(1) }
        title.rating = number(object["imdbRating"])
        title.cast = (object["cast"] as? [String] ?? []).prefix(12).map { CastMember(name: $0) }
        title.tmdbID = integer(object["moviedb_id"])
        title.imdbID = candidate.remoteID
        title.posterURL = text(object["poster"])
        title.backdropURL = text(object["background"])
        title.metadataState = .matched
        title.metadataLanguage = "en-US"
        return title
    }

    private func meta(_ id: String, _ kind: TitleKind) async throws -> [String: Any] {
        guard let object = try await get("/meta/\(Self.type(kind))/\(id).json")["meta"] as? [String: Any], !object.isEmpty else { throw MetadataError.notFound }
        return object
    }

    public func episodes(of title: MediaTitle, season: Int, language: String) async throws -> [EpisodeMetadata] {
        guard let id = title.imdbID else { return [] }
        return objects(try await meta(id, .show)["videos"]).compactMap { object in
            guard integer(object["season"]) == season, let episode = integer(object["episode"]) ?? integer(object["number"]) else { return nil }
            return EpisodeMetadata(season: season, episode: episode, name: text(object["name"]) ?? text(object["title"]), overview: text(object["overview"]) ?? text(object["description"]),
                                   stillURL: text(object["thumbnail"]), airDate: text(object["released"]).map { String($0.prefix(10)) })
        }
    }

    public func find(imdbID: String, language: String) async throws -> MetadataCandidate? {
        for kind in TitleKind.allCases { if let object = try? await meta(imdbID, kind), let match = candidate(object, kind: kind) { return match } }
        return nil
    }
}

// MARK: - Matching

public enum MetadataMatcher {
    public struct Ranked: Equatable, Sendable {
        public var candidate: MetadataCandidate
        public var score: Double
        /// How closely the name alone matches, from 0 to 1.
        public var similarity: Double
    }

    public static func rank(_ candidates: [MetadataCandidate], title: String, year: Int?) -> [Ranked] {
        let wanted = TitleNormalizer.key(title)
        let peak = max(candidates.map(\.popularity).max() ?? 0, 1)
        return candidates.map { candidate in
            let names = [candidate.title, candidate.originalTitle].compactMap { $0 }.map(TitleNormalizer.key)
            let similarity = names.map { Self.similarity($0, wanted) }.max() ?? 0
            var score = similarity
            if let year, let other = candidate.year {
                switch abs(year - other) {
                case 0: score += 0.25
                case 1: score += 0.12
                default: score -= 0.3
                }
            }
            return Ranked(candidate: candidate, score: score + 0.08 * candidate.popularity / peak, similarity: similarity)
        }.sorted { $0.score > $1.score }
    }

    /// The best match and whether it is good enough not to bother the user. A wrong film
    /// is worse than none, so loose matches are left to the manual search.
    public static func best(_ candidates: [MetadataCandidate], title: String, year: Int?) -> (candidate: MetadataCandidate, confident: Bool)? {
        let ranked = rank(candidates, title: title, year: year)
        guard let first = ranked.first else { return nil }
        let sameYear = year != nil && first.candidate.year == year
        guard first.similarity >= 0.85 || (sameYear && first.similarity >= 0.6) else { return nil }
        let clear = ranked.count < 2 || first.score - ranked[1].score > 0.04
        return (first.candidate, first.score >= 0.95 && (clear || year != nil))
    }

    /// Dice coefficient over letter pairs: 1 for equal strings, tolerant of small differences.
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        func pairs(_ text: String) -> [String: Int] {
            let characters = Array(text)
            guard characters.count > 1 else { return [text: 1] }
            return (0..<(characters.count - 1)).reduce(into: [:]) { $0[String(characters[$1...($1 + 1)]), default: 0] += 1 }
        }
        let (left, right) = (pairs(a), pairs(b))
        let shared = left.reduce(0) { $0 + min($1.value, right[$1.key] ?? 0) }
        return 2 * Double(shared) / Double(max(1, left.values.reduce(0, +) + right.values.reduce(0, +)))
    }
}

/// Uses TMDB when a key is set and falls back to Cinemeta when it is missing or fails.
public struct MetadataService: Sendable {
    public var tmdb: TMDBProvider?
    public var cinemeta: CinemetaProvider
    public var language: String

    public init(tmdbKey: String?, language: String, transport: HTTPTransport) {
        tmdb = tmdbKey.flatMap { $0.isEmpty ? nil : TMDBProvider(key: $0, transport: transport) }
        cinemeta = CinemetaProvider(transport: transport)
        self.language = language
    }

    private var providers: [any MetadataProvider] {
        if let tmdb { return [tmdb, cinemeta] }
        return [cinemeta]
    }

    public func search(_ query: String, year: Int?, kind: TitleKind) async throws -> [MetadataCandidate] {
        var last: Error = MetadataError.unavailable
        for provider in providers {
            do {
                let results = try await provider.search(query, year: year, kind: kind, language: language)
                if !results.isEmpty { return MetadataMatcher.rank(results, title: query, year: year).map(\.candidate) }
                last = MetadataError.notFound
            } catch is CancellationError { throw CancellationError() } catch { last = error }
        }
        if last as? MetadataError == .notFound { return [] }
        throw last
    }

    public func details(_ candidate: MetadataCandidate) async throws -> MediaTitle {
        if candidate.provider == .tmdb, let tmdb { return try await tmdb.details(candidate, language: language) }
        return try await cinemeta.details(candidate, language: language)
    }

    public func episodes(of title: MediaTitle, season: Int) async throws -> [EpisodeMetadata] {
        if title.tmdbID != nil, let tmdb, let found = try? await tmdb.episodes(of: title, season: season, language: language), !found.isEmpty { return found }
        return try await cinemeta.episodes(of: title, season: season, language: language)
    }

    /// Identifies a release. Always returns a usable title, even offline.
    public func identify(_ release: ReleaseName) async -> MediaTitle {
        var fallback = MediaTitle(kind: release.isSeries ? .show : .movie, title: release.title, year: release.year)
        do {
            let candidates = try await search(release.title, year: release.isSeries ? nil : release.year, kind: fallback.kind)
            guard let best = MetadataMatcher.best(candidates, title: release.title, year: release.year) else { return fallback }
            var title = try await details(best.candidate)
            title.metadataState = best.confident ? .matched : .uncertain
            return title
        } catch {
            fallback.metadataState = .missing
            return fallback
        }
    }

    /// Looks a known title up again, for a refresh or a language change.
    public func refresh(_ title: MediaTitle) async throws -> MediaTitle {
        var fresh: MediaTitle
        if let id = title.tmdbID, let tmdb {
            fresh = try await tmdb.details(MetadataCandidate(provider: .tmdb, remoteID: "\(id)", kind: title.kind, title: title.title), language: language)
        } else if let id = title.imdbID {
            fresh = try await cinemeta.details(MetadataCandidate(provider: .cinemeta, remoteID: id, kind: title.kind, title: title.title), language: language)
        } else {
            var release = ReleaseName()
            release.title = title.title
            release.year = title.year
            if title.kind == .show { release.season = 1 }
            fresh = await identify(release)
            guard fresh.metadataState != .missing else { throw MetadataError.notFound }
        }
        if title.metadataState == .confirmed { fresh.metadataState = .confirmed }
        return title.merging(fresh)
    }
}
