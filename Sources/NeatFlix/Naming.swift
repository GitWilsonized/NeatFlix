import Foundation

enum Token: String, CaseIterable, Codable, Identifiable {
    case title = "Title"
    case year = "Year"
    case yearParens = "(Year)"
    case sxxexx = "S01E01"
    case nxnn = "1x01"
    case season = "Season"
    case episode = "Episode"
    case episodeTitle = "Episode Title"
    case resolution = "Resolution"
    case videoCodec = "Video Codec"
    case hdr = "HDR"
    case audio = "Audio"
    case source = "Source"
    case edition = "Edition"
    case plexEdition = "{edition-…}"
    case tmdbID = "{tmdb-ID}"

    var id: String { rawValue }

    var help: String {
        switch self {
        case .title: return "Movie or show title from TMDB"
        case .year: return "Release year, e.g. 2019"
        case .yearParens: return "Year in brackets, e.g. (2019)"
        case .sxxexx: return "S01E01, or S01E01-E02 for multi-episode files"
        case .nxnn: return "1x01 style"
        case .season: return "Season number, two digits"
        case .episode: return "Episode number, two digits"
        case .episodeTitle: return "Episode name from TMDB"
        case .resolution: return "From the video itself, e.g. 2160p"
        case .videoCodec: return "HEVC, H.264, AV1…"
        case .hdr: return "DV, HDR10, HLG (empty for SDR)"
        case .audio: return "First audio track, e.g. TrueHD 7.1"
        case .source: return "From the old file name: BluRay, WEB-DL, Remux…"
        case .edition: return "Extended, Director's Cut… (from the old name)"
        case .plexEdition: return "Plex edition tag, e.g. {edition-Extended}"
        case .tmdbID: return "Plex/Jellyfin ID tag, e.g. {tmdb-603}"
        }
    }

    static let movieTokens: [Token] = [.title, .year, .yearParens, .resolution, .videoCodec, .hdr, .audio, .source, .edition, .plexEdition, .tmdbID]
    static let tvTokens: [Token] = [.title, .year, .yearParens, .sxxexx, .nxnn, .season, .episode, .episodeTitle, .resolution, .videoCodec, .hdr, .audio, .source, .tmdbID]
}

enum TemplatePart: Codable, Hashable, Identifiable {
    case token(Token)
    case text(String)

    var id: String {
        switch self {
        case .token(let t): return "t:" + t.rawValue
        case .text(let s): return "x:" + s
        }
    }

    var display: String {
        switch self {
        case .token(let t): return t.rawValue
        case .text(let s): return s == " " ? "␣" : s
        }
    }
}

struct NamingPreset: Identifiable {
    var id: String { name }
    let name: String
    let movie: [TemplatePart]
    let tv: [TemplatePart]
}

enum Naming {
    static let separators = [" ", " - ", ".", "(", ")", "[", "]", "_"]

    static let presets: [NamingPreset] = [
        NamingPreset(name: "Plex / Kodi",
                     movie: [.token(.title), .text(" "), .token(.yearParens)],
                     tv: [.token(.title), .text(" - "), .token(.sxxexx), .text(" - "), .token(.episodeTitle)]),
        NamingPreset(name: "Plex with TMDB ID",
                     movie: [.token(.title), .text(" "), .token(.yearParens), .text(" "), .token(.tmdbID)],
                     tv: [.token(.title), .text(" "), .token(.yearParens), .text(" - "), .token(.sxxexx), .text(" - "), .token(.episodeTitle)]),
        NamingPreset(name: "Plex with edition",
                     movie: [.token(.title), .text(" "), .token(.yearParens), .text(" "), .token(.plexEdition)],
                     tv: [.token(.title), .text(" - "), .token(.sxxexx), .text(" - "), .token(.episodeTitle)]),
        NamingPreset(name: "Detailed",
                     movie: [.token(.title), .text(" "), .token(.yearParens), .text(" ["), .token(.resolution), .text(" "), .token(.videoCodec), .text(" "), .token(.hdr), .text("]")],
                     tv: [.token(.title), .text(" - "), .token(.sxxexx), .text(" - "), .token(.episodeTitle), .text(" ["), .token(.resolution), .text("]")]),
        NamingPreset(name: "Short",
                     movie: [.token(.title), .text(" "), .token(.yearParens)],
                     tv: [.token(.title), .text(" "), .token(.sxxexx)])
    ]

    static var defaultMovie: [TemplatePart] { presets[0].movie }
    static var defaultTV: [TemplatePart] { presets[0].tv }

    static func value(_ t: Token, for item: MediaItem) -> String {
        let p = item.parsed
        let year = item.match?.year ?? p.year
        switch t {
        case .title: return item.match?.title ?? p.title
        case .year: return year.map(String.init) ?? ""
        case .yearParens: return year.map { "(\($0))" } ?? ""
        case .sxxexx:
            guard let s = p.season, let first = p.episodes.first else { return "" }
            var out = String(format: "S%02dE%02d", s, first)
            if p.episodes.count > 1, let last = p.episodes.last { out += String(format: "-E%02d", last) }
            return out
        case .nxnn:
            guard let s = p.season, let first = p.episodes.first else { return "" }
            var out = String(format: "%dx%02d", s, first)
            if p.episodes.count > 1, let last = p.episodes.last { out += String(format: "-%02d", last) }
            return out
        case .season: return p.season.map { String(format: "%02d", $0) } ?? ""
        case .episode: return p.episodes.first.map { String(format: "%02d", $0) } ?? ""
        case .episodeTitle: return item.episodeTitles.filter { !$0.isEmpty }.joined(separator: " & ")
        case .resolution: return item.info?.resolution ?? p.resolutionTag ?? ""
        case .videoCodec: return item.info?.videoCodec ?? ""
        case .hdr: return item.info?.hdr ?? ""
        case .audio: return item.info?.audio ?? ""
        case .source: return p.source ?? ""
        case .edition: return p.edition ?? ""
        case .plexEdition: return p.edition.map { "{edition-\($0)}" } ?? ""
        case .tmdbID: return item.match.map { "{tmdb-\($0.tmdbID)}" } ?? ""
        }
    }

    static func render(_ parts: [TemplatePart], for item: MediaItem, dots: Bool) -> String {
        var s = ""
        for part in parts {
            switch part {
            case .token(let t): s += sanitize(value(t, for: item))
            case .text(let x): s += x
            }
        }
        // Clean up what empty tokens leave behind
        s = s.replacingOccurrences(of: "\\(\\s*\\)|\\[\\s*\\]|\\{\\s*\\}", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[\\s+", with: "[", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+\\]", with: "]", options: .regularExpression)
        s = s.replacingOccurrences(of: "(\\s-)+\\s-\\s", with: " - ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\.{2,}", with: ".", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -._"))
        if dots {
            s = s.replacingOccurrences(of: " - ", with: ".")
                .replacingOccurrences(of: " ", with: ".")
                .replacingOccurrences(of: "\\.{2,}", with: ".", options: .regularExpression)
        }
        return Safety.fitFileName(s)
    }

    /// Characters that macOS, Windows shares and media servers choke on
    static func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: ": ", with: " - ")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: "[?*\"<>|]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
