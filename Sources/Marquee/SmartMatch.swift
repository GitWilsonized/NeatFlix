import Foundation
#if canImport(FoundationModels) && arch(arm64)
import FoundationModels
#endif

/// What Identify settled on for one file
struct IdentifyResult {
    let match: Match
    let season: Int?
    let episodes: [Int]
    let note: String          // e.g. "found by episode title in season 2"
}

/// Context-aware identification. Instead of one literal search it:
/// 1. strips junk words and website names ("Watch", "Download", "www.site.com"…) from the title,
/// 2. tries shorter versions of the title and the folder names when the full title finds nothing,
/// 3. scores every candidate by how well its title fits, its year and its popularity,
/// 4. for TV, checks the season/episode really exists and that the episode title in the file name fits,
///    and finds the right season/episode by title when the numbering in the file name is off,
/// 5. falls back to TVmaze (different search engine, mapped back to TMDB) for shows,
/// 6. and as a last resort asks Apple's on-device model (macOS 26+) to read the file name.
enum SmartMatch {

    // MARK: Title cleanup

    static let junkWords: Set<String> = [
        "watch", "download", "downloads", "free", "online", "stream", "streaming", "full", "hd", "hq", "fhd",
        "uhd", "tv", "series", "show", "episode", "episodes", "season", "seasons", "complete", "new", "latest",
        "official", "torrent", "rip", "eng", "english", "subs", "subbed", "dual", "audio", "movie", "film",
        "mp4", "mkv", "avi", "web", "www", "com"
    ]
    static let stopWords: Set<String> = ["the", "a", "an", "and", "of", "&"]
    /// Folder names that say nothing about the title
    static let genericFolders: Set<String> = [
        "downloads", "download", "desktop", "documents", "movies", "movie", "films", "tv", "tv shows", "shows",
        "series", "videos", "video", "media", "plex", "complete", "completed", "incoming", "torrents", "new folder"
    ]

    /// Removes website names, bracketed tags and junk words at the start and end
    static func clean(_ title: String) -> String {
        var s = title
            .replacingOccurrences(of: #"(?i)(?:\bwww\s)?\b[a-z0-9-]{3,}\s(?:com|net|org|xyz|lol|cc|ws)\b"#,
                                  with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\[\(\{][^\]\)\}]*[\]\)\}]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–:,."))
        var words = s.split(separator: " ").map(String.init)
        while let f = words.first, junkWords.contains(f.lowercased()), words.count > 1 { words.removeFirst() }
        while let l = words.last, junkWords.contains(l.lowercased()), words.count > 1 { words.removeLast() }
        s = words.joined(separator: " ")
        return s
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "&", with: " and ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !stopWords.contains($0) }
    }

    /// Token match that forgives truncation and plurals ("dumba" ~ "dumbasses", "judges" ~ "judge")
    private static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return short.count >= 4 && long.hasPrefix(short)
    }

    /// 0…1: how much of the candidate title appears in the query, and vice versa
    static func titleScore(query: String, candidate: String) -> Double {
        let q = tokens(query), c = tokens(candidate)
        guard !q.isEmpty, !c.isEmpty else { return 0 }
        let cInQ = Double(c.filter { t in q.contains { same($0, t) } }.count) / Double(c.count)
        let qInC = Double(q.filter { t in c.contains { same($0, t) } }.count) / Double(q.count)
        return cInQ * 0.65 + qInC * 0.35
    }

    /// Full title, cleaned title, then shorter pieces of it, then folder names
    static func variants(_ title: String, folders: [String]) -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2, !out.contains(where: { $0.lowercased() == t.lowercased() }) else { return }
            out.append(t)
        }
        let cleaned = clean(title)
        add(cleaned)
        add(title)
        let words = cleaned.split(separator: " ").map(String.init)
        if words.count > 2 {
            // Drop leading words ("Mike Judges Beavis and Butt-Head" -> "Beavis and Butt-Head"), then trailing ones
            for i in 1..<min(words.count - 1, 4) { add(words[i...].joined(separator: " ")) }
            for i in stride(from: words.count - 1, to: max(1, words.count - 3), by: -1) { add(words[..<i].joined(separator: " ")) }
        }
        for f in folders { add(clean(f)) }
        return Array(out.prefix(9))
    }

    /// Titles from the parent and grandparent folder, skipping "Season 2", "Downloads" and the like
    static func folderTitles(for url: URL) -> [String] {
        var out: [String] = []
        var dir = url.deletingLastPathComponent()
        for _ in 0..<2 {
            let name = dir.lastPathComponent
            let lower = name.lowercased()
            let isSeason = lower.range(of: #"^(season|series|s)\s*\d{1,2}$"#, options: .regularExpression) != nil
            if !isSeason && !genericFolders.contains(lower) && name != "/" {
                let t = FilenameParser.parse(name: name).title
                if !t.isEmpty { out.append(t) }
            }
            dir = dir.deletingLastPathComponent()
        }
        return out
    }

    // MARK: Identify

    static func identify(url: URL, parsed: ParsedName, tmdb: TMDB, tvmaze: TVmaze,
                         known: [Match], useAI: Bool) async throws -> IdentifyResult? {
        let folders = folderTitles(for: url)
        if let r = try await attempt(parsed, folders: folders, tmdb: tmdb, tvmaze: tvmaze, known: known) { return r }

        // Last resort: let the on-device model read the whole path
        guard useAI, let guess = await AIGuess.guess(path: url) else { return nil }
        var p = parsed
        p.title = guess.title
        if let y = guess.year { p.year = y }
        if let s = guess.season, let e = guess.episode { p.season = s; p.episodes = [e] }
        if !guess.episodeTitle.isEmpty { p.episodeHint = guess.episodeTitle }
        if guess.isTV == false && guess.season == nil { p.season = nil; p.episodes = [] }
        if let r = try await attempt(p, folders: [], tmdb: tmdb, tvmaze: tvmaze, known: known) {
            return IdentifyResult(match: r.match, season: r.season, episodes: r.episodes,
                                  note: r.note.isEmpty ? "read by Apple Intelligence" : r.note + ", read by Apple Intelligence")
        }
        return nil
    }

    private struct Candidate {
        var match: Match
        var score: Double
    }

    private static func attempt(_ p: ParsedName, folders: [String], tmdb: TMDB, tvmaze: TVmaze,
                                known: [Match]) async throws -> IdentifyResult? {
        let queries = variants(p.title, folders: folders)
        guard !queries.isEmpty else { return nil }
        // A name with a real episode marker (S01E02, 1x02) is never a film: "Top Gear - 12.02.2008 [10x08]" once
        // matched a movie called "12.02.2024" when the episode wasn't found
        let kinds: [MatchKind] = p.isEpisode ? (p.seasonAssumed ? [.tv, .movie] : [.tv]) : [.movie, .tv]

        for kind in kinds {
            var cands = try await gather(kind, queries: queries, year: p.year, tmdb: tmdb, known: known)
            if cands.isEmpty, kind == .tv {
                cands = await viaTVmaze(queries, tmdb: tmdb, tvmaze: tvmaze)
            }
            guard !cands.isEmpty else { continue }
            cands.sort { $0.score > $1.score }

            if kind == .tv, p.isEpisode, let season = p.season {
                if let r = try await verifyEpisodes(cands, season: season, episodes: p.episodes, hint: p.episodeHint,
                                                    airDates: p.airDates, tmdb: tmdb) {
                    return r
                }
                // The show is clear but TMDB doesn't list this episode number: keep the show and the file's numbering
                if !p.seasonAssumed, let best = cands.first, best.score >= 0.9 {
                    return IdentifyResult(match: best.match, season: season, episodes: p.episodes, note: "episode not listed on TMDB")
                }
            } else if let best = cands.first, best.score >= 0.55 {
                return IdentifyResult(match: best.match, season: kind == .tv ? p.season : nil,
                                      episodes: kind == .tv ? p.episodes : [], note: "")
            }
        }
        return nil
    }

    /// Searches each query variant until a strong candidate turns up. Results are cached by the TMDB actor.
    private static func gather(_ kind: MatchKind, queries: [String], year: Int?, tmdb: TMDB,
                               known: [Match]) async throws -> [Candidate] {
        var byID: [Int: Candidate] = [:]
        let ref = queries[0]
        for (i, q) in queries.enumerated() {
            // A show's first-air year rarely matches the year in an episode's file name, so TV ignores it
            let results = try await tmdb.search(kind, query: q, year: kind == .movie ? year : nil)
            for (rank, m) in results.prefix(6).enumerated() {
                var s = max(titleScore(query: ref, candidate: m.title), titleScore(query: q, candidate: m.title))
                s -= Double(i) * 0.02                       // later (shorter) variants are slightly less trusted
                s -= Double(rank) * 0.01
                if let y = year, let my = m.year {
                    if y == my { s += 0.2 } else if kind == .movie && abs(y - my) > 1 { s -= 0.25 }
                }
                s += min(0.1, log10(max(m.popularity, 1)) / 30)
                if known.contains(where: { $0.tmdbID == m.tmdbID && $0.kind == m.kind }) { s += 0.3 }   // sibling files
                if s > (byID[m.tmdbID]?.score ?? -1) { byID[m.tmdbID] = Candidate(match: m, score: s) }
            }
            if byID.values.contains(where: { $0.score >= 0.95 }) { break }
        }
        return Array(byID.values)
    }

    /// TVmaze's search copes better with odd titles; its IMDb/TVDB ids map back to TMDB
    private static func viaTVmaze(_ queries: [String], tmdb: TMDB, tvmaze: TVmaze) async -> [Candidate] {
        var out: [Candidate] = []
        for q in queries.prefix(3) {
            for show in await tvmaze.search(q).prefix(3) {
                var found: [Match] = []
                if let imdb = show.imdb { found = (try? await tmdb.find(externalID: imdb, source: "imdb_id")) ?? [] }
                if found.isEmpty, let tvdb = show.tvdb { found = (try? await tmdb.find(externalID: String(tvdb), source: "tvdb_id")) ?? [] }
                for m in found where m.kind == .tv && !out.contains(where: { $0.match.tmdbID == m.tmdbID }) {
                    out.append(Candidate(match: m, score: 0.5 + show.score * 0.4))
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    /// Picks the show where this season/episode exists and the episode title fits best.
    /// If the title in the file name matches an episode elsewhere in the show, uses that season/episode.
    private static func verifyEpisodes(_ cands: [Candidate], season: Int, episodes: [Int], hint: String,
                                       airDates: [String] = [], tmdb: TMDB) async throws -> IdentifyResult? {
        var best: (score: Double, result: IdentifyResult)?
        for c in cands.prefix(4) where c.score >= 0.35 {
            var score = c.score
            var s = season, eps = episodes
            var note = ""
            var info = try? await tmdb.season(show: c.match.tmdbID, season: season)
            var exists = info.map { i in episodes.allSatisfy { i.episodes[$0] != nil } } ?? false
            // A pack's "Season 2" folder holding a sequel series that TMDB lists as its own one-season show
            // (Planet Earth II): the episode is that show's season 1
            if !exists && season > 1, let seasons = try? await tmdb.seasonNumbers(show: c.match.tmdbID),
               seasons.filter({ $0 > 0 }) == [1],
               let one = try? await tmdb.season(show: c.match.tmdbID, season: 1),
               episodes.allSatisfy({ one.episodes[$0] != nil }) {
                info = one; exists = true; s = 1
                note = "season 1 (the show has only one season)"
            }
            // An air date in the name is the surest guide: numbering differs between sources (Top Gear, specials)
            if !airDates.isEmpty, let found = await findByAirDate(airDates, show: c.match.tmdbID, prefer: season, tmdb: tmdb) {
                if found.0 != s || [found.1] != eps {
                    note = "found by air date as S\(String(format: "%02d", found.0))E\(String(format: "%02d", found.1))"
                }
                s = found.0; eps = [found.1]; exists = true
                score += 0.8
            }
            if exists { score += 0.6 }
            if !hint.isEmpty && note.isEmpty {
                let here = info.flatMap { i in episodes.first.flatMap { i.episodes[$0]?.name } } ?? ""
                let fit = titleScore(query: hint, candidate: here)
                if fit >= 0.5 {
                    score += 0.8
                } else if let found = await findByTitle(hint, show: c.match.tmdbID, tmdb: tmdb), found.2 >= 0.6 {
                    let (fs, fe) = (found.0, found.1)
                    s = fs; eps = [fe]; score += 0.6
                    note = "found by episode title as S\(String(format: "%02d", fs))E\(String(format: "%02d", fe))"
                }
            }
            guard exists || !note.isEmpty else { continue }
            let r = IdentifyResult(match: c.match, season: s, episodes: eps, note: note)
            if score > (best?.score ?? 0) { best = (score, r) }
        }
        guard let best, best.score >= 1.0 else { return nil }
        return best.result
    }

    /// The episode that aired on one of these dates: the file's season first, then every season (specials too)
    private static func findByAirDate(_ dates: [String], show: Int, prefer: Int, tmdb: TMDB) async -> (Int, Int)? {
        func look(_ s: Int) async -> (Int, Int)? {
            guard let info = try? await tmdb.season(show: show, season: s) else { return nil }
            return info.episodes.first(where: { dates.contains($0.value.airDate) }).map { (s, $0.key) }
        }
        if let hit = await look(prefer) { return hit }
        guard let seasons = try? await tmdb.seasonNumbers(show: show) else { return nil }
        for s in seasons.prefix(40) where s != prefer {
            if let hit = await look(s) { return hit }
        }
        return nil
    }

    /// Searches every season of a show for an episode whose title fits the hint
    private static func findByTitle(_ hint: String, show: Int, tmdb: TMDB) async -> (Int, Int, Double)? {
        guard let seasons = try? await tmdb.seasonNumbers(show: show) else { return nil }
        var best: (Int, Int, Double)?
        for s in seasons.prefix(30) {
            guard let info = try? await tmdb.season(show: show, season: s) else { continue }
            for (e, ep) in info.episodes {
                let f = titleScore(query: hint, candidate: ep.name)
                if f > (best?.2 ?? 0) { best = (s, e, f) }
            }
        }
        return best
    }
}

// MARK: - TVmaze (no key needed)

struct TVmazeShow {
    let name: String
    let score: Double
    let imdb: String?
    let tvdb: Int?
}

actor TVmaze {
    private var cache: [String: [TVmazeShow]] = [:]

    func search(_ query: String) async -> [TVmazeShow] {
        let key = query.lowercased()
        if let hit = cache[key] { return hit }
        var comps = URLComponents(string: "https://api.tvmaze.com/search/shows")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url,
              let reply = try? await URLSession.shared.data(from: url),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let list = (try? JSONSerialization.jsonObject(with: reply.0)) as? [[String: Any]] else { return [] }
        let shows: [TVmazeShow] = list.compactMap { r in
            guard let show = r["show"] as? [String: Any], let name = show["name"] as? String else { return nil }
            let ext = show["externals"] as? [String: Any] ?? [:]
            return TVmazeShow(name: name, score: r["score"] as? Double ?? 0,
                              imdb: ext["imdb"] as? String, tvdb: ext["thetvdb"] as? Int)
        }
        cache[key] = shows
        return shows
    }
}

// MARK: - Apple Intelligence (macOS 26+, on-device)

struct AIGuessResult {
    var isTV: Bool?
    var title = ""
    var year: Int?
    var season: Int?
    var episode: Int?
    var episodeTitle = ""
}

enum AIGuess {
    static var isAvailable: Bool {
        #if canImport(FoundationModels) && arch(arm64)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var statusText: String {
        #if canImport(FoundationModels) && arch(arm64)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Apple Intelligence is ready."
            case .unavailable(let reason): return "Apple Intelligence unavailable: \(String(describing: reason))."
            @unknown default: return "Apple Intelligence unavailable."
            }
        }
        return "Needs macOS 26 (Tahoe) or later."
        #else
        return "Built without Apple Intelligence support. Rebuild on macOS 26 or later to enable it."
        #endif
    }

    static func guess(path url: URL) async -> AIGuessResult? {
        #if canImport(FoundationModels) && arch(arm64)
        guard #available(macOS 26.0, *), isAvailable else { return nil }
        let comps = url.pathComponents.suffix(3).joined(separator: "/")
        let instructions = """
        You identify movies and TV episodes from messy video file paths. Ignore website names, words like \
        Watch, Download, Free, quality and codec tags, and release group names. Use the folder names as clues. \
        Reply with exactly these lines and nothing else (leave a value empty if unknown):
        kind|movie or tv
        title|the official movie or show title
        year|four-digit year
        season|number
        episode|number
        episode_title|the episode's title if the path contains it
        """
        do {
            let session = LanguageModelSession(instructions: instructions)
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 120)
            let response = try await session.respond(to: "Path: " + comps, options: options)
            return parse(response.content)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    static func parse(_ reply: String) -> AIGuessResult? {
        var g = AIGuessResult()
        for line in reply.components(separatedBy: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'` "))
            switch parts[0].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-*• ")) {
            case "kind": g.isTV = v.lowercased().hasPrefix("tv") ? true : (v.lowercased().hasPrefix("movie") ? false : nil)
            case "title": g.title = v
            case "year": g.year = Int(v.prefix(4))
            case "season": g.season = Int(v.filter(\.isNumber))
            case "episode": g.episode = Int(v.filter(\.isNumber))
            case "episode_title": g.episodeTitle = v
            default: break
            }
        }
        return g.title.isEmpty ? nil : g
    }
}
