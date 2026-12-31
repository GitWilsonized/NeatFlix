import Foundation
import AppKit

enum Artwork {
    static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Marquee/art", isDirectory: true)

    /// Downloads a TMDB image once and keeps it in ~/Library/Caches/Marquee/art
    static func image(_ tmdbPath: String, size: String = "w780") async throws -> URL {
        if tmdbPath.hasPrefix("file://"), let own = URL(string: tmdbPath) {      // your own image (Choose Poster…)
            guard FileManager.default.fileExists(atPath: own.path) else { throw APIError.badResponse }
            return own
        }
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let name = size + "_" + tmdbPath.replacingOccurrences(of: "/", with: "")
        let local = cacheDir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let url = TMDB.imageURL(tmdbPath, size: size) else { throw APIError.badResponse }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw APIError.badResponse }
        try data.write(to: local)
        return local
    }

    /// Finder icons are square, so the poster is centered on a transparent square instead of being stretched.
    static func squareIcon(from image: NSImage) -> NSImage {
        let side: CGFloat = 1024
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let s = image.size
            guard s.width > 0, s.height > 0 else { return false }
            let scale = min(side / s.width, side / s.height)
            let w = s.width * scale, h = s.height * scale
            image.draw(in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h),
                       from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    @MainActor
    static func setIcon(poster: URL, for file: URL) -> Bool {
        guard let img = NSImage(contentsOf: poster) else { return false }
        let ok = NSWorkspace.shared.setIcon(squareIcon(from: img), forFile: file.path, options: [])
        if ok { NSWorkspace.shared.noteFileSystemChanged(file.path) }   // makes Finder redraw the icon right away
        return ok
    }

    /// Plex reads Name.jpg; Kodi and Jellyfin read Name-poster.jpg for movies and Name-thumb.jpg for episodes.
    static func sidecarURLs(for video: URL, style: PosterFileStyle, isEpisode: Bool) -> [URL] {
        let base = video.deletingPathExtension()
        let plex = base.appendingPathExtension("jpg")
        let kodi = base.deletingLastPathComponent()
            .appendingPathComponent(base.lastPathComponent + (isEpisode ? "-thumb.jpg" : "-poster.jpg"))
        switch style {
        case .none: return []
        case .plex: return [plex]
        case .kodi: return [kodi]
        case .both: return [plex, kodi]
        }
    }

    /// Kodi .nfo with title, year, plot and the TMDB id
    static func nfo(for item: MediaItem) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        guard let m = item.match else { return "" }
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        if m.kind == .tv {
            let epTitle = item.episodeTitles.filter { !$0.isEmpty }.joined(separator: " & ")
            x += "<episodedetails>\n"
            x += "  <title>\(esc(epTitle.isEmpty ? m.title : epTitle))</title>\n"
            x += "  <showtitle>\(esc(m.title))</showtitle>\n"
            if let s = item.parsed.season { x += "  <season>\(s)</season>\n" }
            if let e = item.parsed.episodes.first { x += "  <episode>\(e)</episode>\n" }
            x += "  <plot>\(esc(item.summary))</plot>\n"
            x += "</episodedetails>\n"
        } else {
            x += "<movie>\n"
            x += "  <title>\(esc(m.title))</title>\n"
            if let y = m.year { x += "  <year>\(y)</year>\n" }
            x += "  <plot>\(esc(item.summary))</plot>\n"
            x += "  <uniqueid type=\"tmdb\" default=\"true\">\(m.tmdbID)</uniqueid>\n"
            x += "</movie>\n"
        }
        return x
    }
}
