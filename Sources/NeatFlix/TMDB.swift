import Foundation

enum APIError: LocalizedError {
    case noKey(String)
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .noKey(let s): return s
        case .http(let code, let msg): return "HTTP \(code)" + (msg.isEmpty ? "" : ": \(msg)")
        case .badResponse: return "Unexpected response"
        }
    }
}

struct EpisodeInfo {
    let name: String
    let overview: String
    let stillPath: String?
    var airDate = ""          // "2024-03-17", empty if not announced
}

struct SeasonInfo {
    var posterPath: String?
    var episodes: [Int: EpisodeInfo] = [:]
}

/// The Movie Database. Accepts either a v3 API key or a v4 read access token.
actor TMDB {
    private var key = ""
    private(set) var language = "en-US"
    private var searchCache: [String: [Match]] = [:]
    private var seasonCache: [String: SeasonInfo] = [:]

    func configure(key: String, language: String) {
        if key != self.key { searchCache = [:]; seasonCache = [:] }
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language.isEmpty ? "en-US" : language
    }

    func get(_ path: String, _ params: [String: String]) async throws -> [String: Any] {
        guard !key.isEmpty else { throw APIError.noKey("Add your TMDB API key in Settings (Cmd+,)") }
        var comps = URLComponents(string: "https://api.themoviedb.org/3" + path)!
        var items = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "language", value: language))
        let isToken = key.hasPrefix("eyJ")
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if isToken { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard code == 200, let json else {
            throw APIError.http(code, json?["status_message"] as? String ?? "")
        }
        return json
    }

    /// Settings / Setup Assistant "Test": a cheap call that only succeeds with a valid key
    func test() async throws {
        _ = try await get("/configuration", [:])
    }

    func search(_ kind: MatchKind, query: String, year: Int?) async throws -> [Match] {
        let cacheKey = "\(kind.rawValue)|\(query.lowercased())|\(year ?? 0)"
        if let hit = searchCache[cacheKey] { return hit }

        var params = ["query": query, "include_adult": "false"]
        if let year {
            params[kind == .movie ? "primary_release_year" : "first_air_date_year"] = String(year)
        }
        var results = try await parse(kind, try await get("/search/\(kind.rawValue)", params))
        if results.isEmpty && year != nil {
            params.removeValue(forKey: "primary_release_year")
            params.removeValue(forKey: "first_air_date_year")
            results = try await parse(kind, try await get("/search/\(kind.rawValue)", params))
        }
        searchCache[cacheKey] = results
        return results
    }

    private func parse(_ kind: MatchKind, _ json: [String: Any]) async throws -> [Match] {
        let list = json["results"] as? [[String: Any]] ?? []
        return list.prefix(20).compactMap { r in
            guard let id = r["id"] as? Int else { return nil }
            let title = (kind == .movie ? r["title"] : r["name"]) as? String ?? ""
            let date = (kind == .movie ? r["release_date"] : r["first_air_date"]) as? String ?? ""
            let year = date.count >= 4 ? Int(date.prefix(4)) : nil
            return Match(kind: kind, tmdbID: id, title: title, year: year, overview: r["overview"] as? String ?? "",
                         posterPath: r["poster_path"] as? String,
                         popularity: (r["popularity"] as? Double) ?? Double(r["popularity"] as? Int ?? 0),
                         originalLanguage: r["original_language"] as? String ?? "")
        }
    }

    /// Season poster plus name, description and still image of every episode.
    func season(show id: Int, season: Int) async throws -> SeasonInfo {
        let cacheKey = "\(id)|\(season)"
        if let hit = seasonCache[cacheKey] { return hit }
        let json = try await get("/tv/\(id)/season/\(season)", [:])
        var info = SeasonInfo(posterPath: json["poster_path"] as? String)
        for e in json["episodes"] as? [[String: Any]] ?? [] {
            if let n = e["episode_number"] as? Int {
                info.episodes[n] = EpisodeInfo(name: e["name"] as? String ?? "",
                                               overview: e["overview"] as? String ?? "",
                                               stillPath: e["still_path"] as? String,
                                               airDate: e["air_date"] as? String ?? "")
            }
        }
        seasonCache[cacheKey] = info
        return info
    }

    /// Season numbers of a show (0 = specials), for finding an episode by its title in another season
    func seasonNumbers(show id: Int) async throws -> [Int] {
        let json = try await get("/tv/\(id)", [:])
        return (json["seasons"] as? [[String: Any]] ?? []).compactMap { $0["season_number"] as? Int }
    }

    /// Looks up a show or movie by its IMDb or TVDB id (used with TVmaze results)
    func find(externalID: String, source: String) async throws -> [Match] {
        let json = try await get("/find/\(externalID)", ["external_source": source])
        let tv = try await parse(.tv, ["results": json["tv_results"] as? [[String: Any]] ?? []])
        let movies = try await parse(.movie, ["results": json["movie_results"] as? [[String: Any]] ?? []])
        return tv + movies
    }

    static func imageURL(_ path: String, size: String = "w780") -> URL? {
        if path.hasPrefix("file://") { return URL(string: path) }      // your own image (Choose Poster…)
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }
}
