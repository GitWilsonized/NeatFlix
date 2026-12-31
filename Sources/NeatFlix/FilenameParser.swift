import Foundation

/// Pulls title, year, season/episode and release tags out of typical movie and TV file names.
enum FilenameParser {
    static let tagPattern = "\\b(2160p|1080p|1080i|720p|576p|480p|4K|UHD|Blu-?Ray|BDRip|BRRip|BDRemux|WEB-?DL|WEB-?Rip|WEB|HDTV|DVDRip|DVD|REMUX|x264|x265|H ?264|H ?265|HEVC|AVC|AV1|10 ?bit|HDR10\\+?|HDR|DV|DoVi|Dolby Vision|DTS(?:-HD)?|TrueHD|Atmos|DDP?\\+?(?:\\d\\.\\d)?|E-?AC-?3|AAC(?:\\d\\.\\d)?|AC3|PROPER|REPACK|EXTENDED|UNRATED|IMAX|REMASTERED|Directors? Cut|Director's Cut|Theatrical|CRITERION|COMPLETE|MULTi|SUBBED|DUBBED)\\b"

    static func parse(_ url: URL) -> ParsedName {
        var p = parse(name: url.deletingPathExtension().lastPathComponent)

        // Fall back to folder names for files like "S01E03.mkv" or "Season 2/05.mkv"
        let parent = url.deletingLastPathComponent()
        let parentName = parent.lastPathComponent
        let folderSeason = firstMatch("^(?:Season|Series|S)\\s*(\\d{1,2})$", parentName).flatMap { Int($0[1]) }

        // "Season 2/Show E04.mp4": the folder gives the season the name left out
        if p.seasonAssumed, let fs = folderSeason { p.season = fs }

        if !p.isEpisode, let fs = folderSeason,
           let m = firstMatch("^(?:E|Ep|Episode)?\\s?(\\d{1,3})\\b", normalize(url.deletingPathExtension().lastPathComponent)),
           let ep = Int(m[1]) {
            p.season = fs
            p.episodes = [ep]
            p.title = ""
        }

        if p.title.isEmpty {
            let showFolder = folderSeason != nil ? parent.deletingLastPathComponent().lastPathComponent : parentName
            let f = parse(name: showFolder)
            p.title = f.title
            if p.year == nil { p.year = f.year }
        }
        return p
    }

    static func parse(name raw: String) -> ParsedName {
        var p = ParsedName()
        var s = normalize(raw)
        // Leading [Group] tags, and "(auto)"-style labels ("(500) Days of Summer" keeps its number)
        s = s.replacingOccurrences(of: "^((\\[[^\\]]*\\]|\\([A-Za-z][^)]*\\))\\s*)+", with: "", options: .regularExpression)

        var cut = s.count
        var episodeStart: Int?
        var episodeEnd: Int?

        if let m = firstMatchWithRange("\\bS(\\d{1,2})\\s?E(\\d{1,3})((?:-?E\\d{1,3}|-\\d{1,3}\\b)*)", s) {
            p.season = Int(m.groups[1])
            var eps = [Int(m.groups[2]) ?? 0]
            let extra = allMatches("\\d{1,3}", m.groups[3]).compactMap { Int($0) }
            if let last = extra.last, last > eps[0], last - eps[0] < 10 {
                eps = Array(eps[0]...last)
            }
            p.episodes = eps
            episodeStart = m.location
            episodeEnd = m.location + m.groups[0].count
        } else if let m = firstMatchWithRange("\\b(\\d{1,2})x(\\d{2,3})(?:-(?:\\d{1,2}x)?(\\d{2,3}))?\\b", s) {
            p.season = Int(m.groups[1])
            let first = Int(m.groups[2]) ?? 0
            if let last = Int(m.groups[3]), last > first, last - first < 10 {
                p.episodes = Array(first...last)
            } else {
                p.episodes = [first]
            }
            episodeStart = m.location
            episodeEnd = m.location + m.groups[0].count
        } else if let m = firstMatchWithRange("\\bSeason\\s?(\\d{1,2}).{0,4}?Episode\\s?(\\d{1,3})", s) {
            p.season = Int(m.groups[1])
            p.episodes = [Int(m.groups[2]) ?? 0]
            episodeStart = m.location
            episodeEnd = m.location + m.groups[0].count
        } else if let m = firstMatchWithRange("\\s-\\s(\\d{2,3})(?=\\s|$)", s) {
            // Absolute numbering, common for anime: "Show - 01 [1080p]"
            p.season = 1
            p.episodes = [Int(m.groups[1]) ?? 0]
            episodeStart = m.location
            episodeEnd = m.location + m.groups[0].count
        } else if let m = firstMatchWithRange("\\b(?:E(\\d{2,3})|(?:Ep|Episode)\\.?\\s?(\\d{1,3}))\\b", s), m.location > 0,
                  firstMatch("\\b(?:19|20)\\d{2}\\b", String(s.dropFirst(m.location))) == nil {   // "Star Wars Episode 1 1999" is a film
            // Episode number with no season: "Planet Earth E04", "Show Ep 3", "Show Episode 12". Season 1 unless a
            // Season N folder says otherwise (see parse(_ url:))
            p.season = 1
            p.seasonAssumed = true
            p.episodes = [Int(m.groups[1]) ?? Int(m.groups[2]) ?? 0]
            episodeStart = m.location
            episodeEnd = m.location + m.groups[0].count
        }
        if let e = episodeStart { cut = min(cut, e) }
        // Air dates: the title ends before one, and episodes can be found by it
        let datePatterns = ["\\b((?:19|20)\\d{2})[.\\-/ ](\\d{1,2})[.\\-/ ](\\d{1,2})\\b",
                            "\\b(\\d{1,2})[.\\-/ ](\\d{1,2})[.\\-/ ]((?:19|20)\\d{2})\\b"]
        func ymd(_ y: Int, _ m: Int, _ d: Int) -> String? {
            (1...12).contains(m) && (1...31).contains(d) ? String(format: "%04d-%02d-%02d", y, m, d) : nil
        }
        if let d = firstMatchWithRange(datePatterns[0], s), let y = Int(d.groups[1]), let a = Int(d.groups[2]), let b = Int(d.groups[3]) {
            p.airDates = [ymd(y, a, b)].compactMap { $0 }
            if !p.airDates.isEmpty { if d.location > 0 { cut = min(cut, d.location) }; p.year = p.year ?? y }
        } else if let d = firstMatchWithRange(datePatterns[1], s), let a = Int(d.groups[1]), let b = Int(d.groups[2]), let y = Int(d.groups[3]) {
            p.airDates = Array(Set([ymd(y, a, b), ymd(y, b, a)].compactMap { $0 })).sorted()   // US or European order
            if !p.airDates.isEmpty { if d.location > 0 { cut = min(cut, d.location) }; p.year = p.year ?? y }
        }
        if let end = episodeEnd {
            var rest = String(s.dropFirst(end))
            for dp in datePatterns { rest = rest.replacingOccurrences(of: dp, with: " ", options: [.regularExpression, .caseInsensitive]) }
            if let t = firstMatchWithRange(tagPattern + "|\\b(?:19|20)\\d{2}\\b", rest) { rest = String(rest.prefix(t.location)) }
            // "[Hammond F1 challenge]" is the episode's name; a one-word "[RiVER]" is the release group
            rest = rest.replacingOccurrences(of: "\\[[^\\]\\s]*\\]", with: " ", options: .regularExpression)
            p.episodeHint = rest
                .replacingOccurrences(of: "[\\[\\]\\(\\){}]", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–:,."))
        }

        // Year: last plausible year before the episode marker, never at the very start (e.g. "1917 (2019)")
        let yearScope = String(s.prefix(episodeStart ?? s.count))
        let years = allMatchesWithRange("(?:^|[\\s(\\[])((?:19[2-9]|20[0-4])\\d)(?=$|[\\s)\\]])", yearScope)
        if let y = years.last(where: { $0.location > 0 }) {
            p.year = Int(y.groups[1])
            cut = min(cut, y.location)
        }

        if let t = firstMatchWithRange(tagPattern, s), t.location > 0 {
            cut = min(cut, t.location)
        }

        let titlePart = String(s.prefix(cut))
        p.title = titlePart
            .replacingOccurrences(of: "[\\[\\]\\(\\){}]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–:,"))

        if let src = firstMatch("\\b(Blu-?Ray|BDRip|BRRip|BDRemux|REMUX|WEB-?DL|WEB-?Rip|HDTV|DVDRip|DVD)\\b", s) {
            p.source = normalizeSource(src[1])
        }
        if let ed = firstMatch("\\b(EXTENDED(?: CUT| EDITION)?|UNRATED|IMAX|REMASTERED|Directors? Cut|Director's Cut|Theatrical(?: Cut)?|CRITERION|Ultimate Cut|Final Cut|Special Edition)\\b", s) {
            p.edition = normalizeEdition(ed[1])
        }
        if let r = firstMatch("\\b(2160p|1080p|1080i|720p|576p|480p|4K|UHD)\\b", s) {
            let v = r[1].uppercased()
            p.resolutionTag = (v == "4K" || v == "UHD") ? "2160p" : r[1].lowercased()
        }
        return p
    }

    /// Dots and underscores become spaces, except inside numbers like 5.1 or H.264
    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "(?<!\\d)(\\d)\\.(\\d)(?!\\d)", with: "$1\u{1F}$2", options: .regularExpression)
            .replacingOccurrences(of: "([Hh])\\.(26[45])", with: "$1\u{1F}$2", options: .regularExpression)
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "\u{1F}", with: ".")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func normalizeSource(_ s: String) -> String {
        let u = s.uppercased().replacingOccurrences(of: "-", with: "")
        switch u {
        case "BLURAY", "BDRIP", "BRRIP": return "BluRay"
        case "BDREMUX", "REMUX": return "Remux"
        case "WEBDL": return "WEB-DL"
        case "WEBRIP": return "WEBRip"
        case "HDTV": return "HDTV"
        default: return "DVD"
        }
    }

    static func normalizeEdition(_ s: String) -> String {
        let u = s.uppercased()
        if u.hasPrefix("EXTENDED") { return "Extended" }
        if u.hasPrefix("DIRECTOR") { return "Director's Cut" }
        if u.hasPrefix("THEATRICAL") { return "Theatrical" }
        if u == "UNRATED" { return "Unrated" }
        if u == "IMAX" { return "IMAX" }
        if u == "REMASTERED" { return "Remastered" }
        if u == "CRITERION" { return "Criterion" }
        return s.capitalized
    }

    // MARK: Regex helpers

    struct RegexMatch {
        let location: Int        // character offset of the whole match
        let groups: [String]     // [0] = whole match
    }

    static func firstMatch(_ pattern: String, _ s: String) -> [String]? {
        firstMatchWithRange(pattern, s)?.groups
    }

    static func firstMatchWithRange(_ pattern: String, _ s: String) -> RegexMatch? {
        allMatchesWithRange(pattern, s).first
    }

    static func allMatches(_ pattern: String, _ s: String) -> [String] {
        allMatchesWithRange(pattern, s).map { $0.groups[0] }
    }

    static func allMatchesWithRange(_ pattern: String, _ s: String) -> [RegexMatch] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            // Convert UTF-16 offset to a character offset
            let loc = String(ns.substring(to: m.range.location)).count
            return RegexMatch(location: loc, groups: groups)
        }
    }
}
