import Foundation

/// The app's name as shown to people (CFBundleName from build.sh), so a rename is one line there
let appName: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Marquee"
/// Tip jar (Ko-fi: no platform fee on one-off tips)
let supportURL = URL(string: "https://ko-fi.com/wilsonized")!

let appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "ts", "m2ts", "wmv", "webm", "mpg", "mpeg"]

struct ParsedName {
    var title = ""
    var year: Int?
    var season: Int?
    var episodes: [Int] = []
    var source: String?
    var edition: String?
    var resolutionTag: String?
    /// Words after the episode marker, usually the episode title ("S04E21 Court" -> "Court")
    var episodeHint = ""
    /// The name only had an episode number ("Show E04"); season 1 was assumed and a Season N folder overrides it
    var seasonAssumed = false
    /// Air date in the name ("2008.06.22", "12.02.2008") as YYYY-MM-DD; two readings when day and month could swap
    var airDates: [String] = []

    var isEpisode: Bool { season != nil && !episodes.isEmpty }
}

enum MatchKind: String, Codable {
    case movie, tv
}

struct Match: Equatable {
    let kind: MatchKind
    let tmdbID: Int
    let title: String
    let year: Int?
    let overview: String
    var posterPath: String? = nil
    var popularity: Double = 0
    /// TMDB original_language (2-letter, "en"); tags an untagged lone audio track at Remux
    var originalLanguage: String = ""
}

enum ItemStatus: Equatable {
    case new
    case working(String)
    case matched
    case notFound
    case renamed
    case done(String)
    case error(String)

    var label: String {
        switch self {
        case .new: return ""
        case .working(let s): return s
        case .matched: return "Matched"
        case .notFound: return "No match"
        case .renamed: return "Renamed"
        case .done(let s): return s
        case .error(let s): return s
        }
    }
}

struct StreamInfo: Identifiable, Hashable {
    var id: Int { index }
    let index: Int
    let type: String          // video, audio, subtitle, attachment, data
    let codec: String
    let language: String      // ISO 639-2, "und" if missing
    let title: String
    let channels: Int
    let width: Int
    let height: Int
    let isDefault: Bool
    let isForced: Bool
    let isHearingImpaired: Bool
    let isCoverArt: Bool
    let filename: String
    let mimetype: String
    let hdr: String
    // Extra detail for the Analysis pane
    var profile = ""            // "Main 10", "DTS-HD MA", "Dolby TrueHD + Dolby Atmos"…
    var bitRate = 0             // bits per second, 0 if unknown
    var frameRate = 0.0
    var pixelFormat = ""
    var bitDepth = 0
    var aspect = ""             // display aspect ratio, e.g. "2.39:1"
    var scanType = ""           // "Progressive" / "Interlaced"
    var channelLayout = ""      // "5.1(side)", "7.1"
    var sampleRate = 0
    var colorPrimaries = ""
    /// Subtitle not flagged forced but so sparse it can only be one (e.g. 58 lines in a 2-hour film: just the
    /// alien or foreign-language bits). Treated as forced, so a full subtitle in that language is still wanted.
    var forcedGuessed = false

    static let textSubtitleCodecs: Set<String> = ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text"]
    var isTextSubtitle: Bool { Self.textSubtitleCodecs.contains(codec) }
    var isFontAttachment: Bool {
        let f = filename.lowercased()
        return type == "attachment" && (mimetype.contains("font") || f.hasSuffix(".ttf") || f.hasSuffix(".otf") || f.hasSuffix(".ttc"))
    }

    var summary: String {
        switch type {
        case "video":
            return [codecName, width > 0 ? "\(width)×\(height)" : "", hdr].filter { !$0.isEmpty }.joined(separator: " · ")
        case "audio":
            return [codecName, channelName].filter { !$0.isEmpty }.joined(separator: " ")
        case "subtitle":
            return codecName + (isTextSubtitle ? "" : " (image)")
        default:
            return codecName
        }
    }

    var codecName: String {
        switch codec {
        case "hevc": return "HEVC"
        case "h264": return "H.264"
        case "av1": return "AV1"
        case "vp9": return "VP9"
        case "mpeg2video": return "MPEG-2"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "eac3": return "E-AC3"
        case "ac3": return "AC3"
        case "aac": return "AAC"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "subrip": return "SRT"
        case "ass", "ssa": return "ASS"
        case "mov_text": return "MP4 text"
        case "hdmv_pgs_subtitle": return "PGS"
        case "dvd_subtitle": return "VobSub"
        default: return codec.uppercased()
        }
    }

    var channelName: String {
        switch channels {
        case 0: return ""
        case 1: return "Mono"
        case 2: return "2.0"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }
}

struct MediaInfo {
    var duration: Double?
    var streams: [StreamInfo] = []
    var formatName = ""         // "Matroska / WebM", "QuickTime / MOV"
    var size: Int64 = 0
    var bitRate = 0
    var chapters = 0
    var containerTitle = ""     // global title tag (often release junk)
    var encoder = ""

    var mainVideo: StreamInfo? { streams.first { $0.type == "video" && !$0.isCoverArt } }
    var firstAudio: StreamInfo? { streams.first { $0.type == "audio" } }

    var resolution: String {
        guard let v = mainVideo, v.width > 0 else { return "" }
        // Width-based so letterboxed and cropped encodes land in the right class
        switch v.width {
        case 3200...: return "2160p"
        case 1800...: return "1080p"
        case 1200...: return "720p"
        case 900...: return "576p"
        default: return "480p"
        }
    }
    var videoCodec: String { mainVideo?.codecName ?? "" }
    var hdr: String { mainVideo?.hdr ?? "" }
    var audio: String {
        guard let a = firstAudio else { return "" }
        return [a.codecName, a.channelName].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct MediaItem: Identifiable {
    let id = UUID()
    var url: URL
    var parsed: ParsedName
    var info: MediaInfo?
    var match: Match?
    /// How SmartMatch found it when not by a straight search ("found by episode title"…); shown as a preview warning
    var matchNote = ""
    var episodeTitles: [String] = []
    var episodeOverview = ""
    var seasonPosterPath: String?
    var episodeStillPath: String?
    var newName = ""
    var status: ItemStatus = .new
    /// nil = use the default track rules
    var trackSelection: Set<Int>?
    /// External subtitle files (sidecars) chosen for embedding
    var externalSubs: [ExternalSub] = []
    /// Bumped whenever Marquee changes the file's Finder icon, so thumbnails re-read it
    var iconVersion = 0
    /// Why the last step failed, for the "Why Did This Fail?" menu item
    var failure: Failure?
    /// Failed converts in a row (reset on success); the second one brings up the "why + what to do" prompt
    var convertAttempts = 0
    /// Output format for this file only, set by the "Convert This File to MKV" fix
    var containerOverride: String?
    /// Black bars found by Crop Black Bars / the Transcode crop option: "w:h:x:y", "none", or nil = not checked
    var crop: String?
    /// The file's name when it was added to the list (Original Name column); renames don't change it
    var originalName = ""

    var fileName: String { url.lastPathComponent }
    /// Portrait art for icons: the season poster for episodes, else the movie/show poster
    var posterPath: String? { customPosterPath ?? seasonPosterPath ?? match?.posterPath }
    /// Picked in Choose Poster…: a TMDB path or a file:// URL of your own image; cleared when the match changes
    var customPosterPath: String?
    var summary: String { episodeOverview.isEmpty ? (match?.overview ?? "") : episodeOverview }
    var ext: String { url.pathExtension }
    var isEpisode: Bool { match?.kind == .tv || (match == nil && parsed.isEpisode) }

    var matchLabel: String {
        guard let m = match else { return "" }
        var s = m.title
        if let y = m.year { s += " (\(y))" }
        if m.kind == .tv, let season = parsed.season, let first = parsed.episodes.first {
            s += String(format: " S%02dE%02d", season, first)
            if parsed.episodes.count > 1, let last = parsed.episodes.last { s += String(format: "-E%02d", last) }
            if !episodeTitles.isEmpty { s += " · " + episodeTitles.joined(separator: " & ") }
        }
        return s
    }
}

struct ExternalSub: Identifiable, Hashable {
    var id: String { path }
    let path: String
    var language: String
    var include: Bool
    var forced = false
    var sdh = false
    /// Regional label kept as the track title, e.g. "Latin American", "Canadian"
    var label: String?
    /// Language worked out from the text (the name had none)
    var detected = false

    var name: String { (path as NSString).lastPathComponent }
}

enum PosterFileStyle: String, CaseIterable, Identifiable, Codable {
    case none = "Don't save"
    case plex = "Plex (Name.jpg)"
    case kodi = "Kodi / Jellyfin (Name-poster.jpg / -thumb.jpg)"
    case both = "Both styles (works everywhere)"
    var id: String { rawValue }
}

/// What Run All does with the folder a converted file sits in (one choice, since they pull in different directions)
enum FolderAction: String, CaseIterable, Identifiable {
    case leave = "Leave as is"
    case rename = "Rename to match"
    case organize = "Organize"
    case moveUp = "Move up"
    var id: String { rawValue }
    var help: String {
        switch self {
        case .leave: return "Folders aren't touched."
        case .rename: return "\"Dune.2021.2160p.WEBRip-GalaxyRG\" becomes \"Dune (2021)\". Only folders that belong to one title. Also Actions > Rename Folder to Match (Shift+Cmd+F)."
        case .organize: return "Movies go in Title (Year)/, episodes in Show (Year)/Season 01/. Also Actions > Organize into Folders (Shift+Cmd+O)."
        case .moveUp: return "A file alone in its own folder moves up one level and the leftover folder goes to the Trash. Also runs after a plain Remux, and Actions > Move Up Out of Folder (Shift+Cmd+U)."
        }
    }
}

/// What happens to the original after a successful convert
enum OriginalPolicy: String, CaseIterable, Identifiable {
    case keep = "Keep"
    case mkv = "Trash MKVs only"
    case all = "Trash all"
    var id: String { rawValue }
}

/// Which media server the library is for. Picking one sets the artwork, .nfo and container options
/// (they can still be changed one by one) and the ID tag that Organize adds to folder names.
enum LibraryTarget: String, CaseIterable, Identifiable {
    case universal = "Universal"
    case plex = "Plex"
    case kodi = "Kodi"
    case jellyfin = "Jellyfin"
    var id: String { rawValue }

    var posterStyle: PosterFileStyle {
        switch self {
        case .universal: return .both
        case .plex: return .plex
        case .kodi, .jellyfin: return .kodi
        }
    }
    var writesNFO: Bool { self != .plex }
    /// Kodi plays nearly anything locally, so converting is only worth it for the cleanup
    var container: String { self == .kodi ? "same" : "mp4" }

    /// Folder-name ID tag that makes the server's match exact
    func folderTag(_ m: Match) -> String {
        switch self {
        case .plex: return " {tmdb-\(m.tmdbID)}"
        case .jellyfin: return " [tmdbid-\(m.tmdbID)]"
        case .universal, .kodi: return ""
        }
    }

    var summary: String {
        switch self {
        case .universal: return "Plain Title (Year) folders and MP4. Works with Plex, Kodi, Jellyfin, Emby and Infuse. Art and .nfo follow Info & Art."
        case .plex: return "Adds {tmdb-ID} to folder names for exact matches, MP4 for direct play. Art and .nfo follow Info & Art (Plex ignores .nfo)."
        case .kodi: return "Output keeps the source format, since Kodi plays MKV, DTS and PGS directly. Kodi reads .nfo first, so consider turning it on in Info & Art."
        case .jellyfin: return "Adds [tmdbid-ID] to folder names, MP4 for direct play. Art and .nfo follow Info & Art."
        }
    }
}

func formatBytes(_ b: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: b), countStyle: .file)
}

// Language codes live in LanguageField.swift (Languages catalog, languageCodes, threeLetter)
