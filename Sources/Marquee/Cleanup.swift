import Foundation

/// Finds release junk (branding images, .txt/.nfo files, links, checksums, sample clips) in the folders
/// that hold the videos. Only "release-style" folders are touched: a folder is skipped completely if it
/// is a general folder (Downloads, Desktop, a drive's root…) or holds any file type Marquee doesn't
/// recognise, so documents and other personal files are never swept up. Everything goes to the Trash.
enum Cleanup {
    struct Plan {
        var trash: [URL] = []
        /// Folders left alone, with the reason
        var skipped: [(folder: URL, reason: String)] = []
    }

    /// Always kept: the content and anything that belongs with it
    static let keepExtensions: Set<String> = videoExtensions.union([
        "srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi",   // subtitles
        "mka", "ac3", "eac3", "dts", "flac", "aac", "m4a",        // separate audio tracks
        "edl", "chapters"
    ])
    /// Trashed unless they're artwork/metadata in the Plex/Kodi format (see below)
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "bmp", "webp", "tbn"]
    /// Always junk in a release folder
    static let junkExtensions: Set<String> = [
        "txt", "nfo", "url", "webloc", "website", "lnk", "exe", "bat", "cmd", "com", "scr",
        "sfv", "md5", "sha1", "sha256", "par2", "torrent", "html", "htm", "rtf", "log", "db", "ini", "diz"
    ]
    /// Subfolders that only ever hold junk
    static let junkFolders: Set<String> = ["sample", "samples", "screens", "screenshots", "screenshot", "proof", "proofs"]
    /// Subfolders that hold content and are left alone
    static let contentFolderWords = ["sub", "season", "special", "extra", "featurette", "behind the scenes",
                                     "deleted", "interview", "scene", "short", "trailer", "other", "bonus"]
    /// Plex/Kodi artwork names that are kept even if they're images
    static let artworkNames: Set<String> = ["poster", "folder", "fanart", "banner", "landscape", "clearlogo",
                                           "logo", "backdrop", "season", "show", "discart"]

    static func plan(for videos: [URL]) -> Plan {
        var plan = Plan()
        let fm = FileManager.default
        let folders = Set(videos.map { $0.deletingLastPathComponent().standardizedFileURL })
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            if let reason = protectedReason(folder) {
                plan.skipped.append((folder, reason))
                continue
            }
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles]) else { continue }
            let videoBases = entries.filter { videoExtensions.contains($0.pathExtension.lowercased()) }
                .map { $0.deletingPathExtension().lastPathComponent.lowercased() }
            var junk: [URL] = []
            var unknown: String?
            for e in entries {
                let isDir = (try? e.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                let name = e.lastPathComponent.lowercased()
                if isDir {
                    // Checksum folders (the one set for the watch folder, or named Trackers/Checksums) stay
                    if isManifestFolder(e) { continue }
                    // Any subfolder holding nothing but release junk (.txt/.url/.nfo… no videos, subtitles or
                    // images), even one named like an extras folder ("Other" holding a "Downloaded from.txt" note)
                    if folderIsOnlyJunkFiles(e) { junk.append(e); continue }
                    if junkFolders.contains(name) {
                        if folderIsAllJunk(e) { junk.append(e) } else { unknown = "\"\(e.lastPathComponent)\" has other files" }
                    } else if !contentFolderWords.contains(where: { name.contains($0) }) && !isSeasonCode(name) {
                        // e.g. "Downloaded From" holding only .txt/.url/.jpg promo files
                        if folderIsAllJunk(e, allowVideos: false) { junk.append(e) }
                        else { unknown = "has the subfolder \"\(e.lastPathComponent)\"" }
                    }
                    continue
                }
                let ext = e.pathExtension.lowercased()
                if videoExtensions.contains(ext) {
                    if AppModel.isSample(e) { junk.append(e) }
                } else if keepExtensions.contains(ext) {
                    continue
                } else if imageExtensions.contains(ext) {
                    if !isArtwork(e, videoBases: videoBases) { junk.append(e) }
                } else if ext == "nfo" {
                    if !isKodiNFO(e) { junk.append(e) }
                } else if junkExtensions.contains(ext) {
                    junk.append(e)
                } else {
                    unknown = "has a .\(ext.isEmpty ? "(no extension)" : ext) file"
                }
                if unknown != nil { break }
            }
            if let unknown {
                plan.skipped.append((folder, unknown))
            } else {
                plan.trash += junk
            }
        }
        return plan
    }

    /// The watch folder's checksum folder, or any folder called Trackers/Checksums: never trashed
    static func isManifestFolder(_ u: URL) -> Bool {
        let name = u.lastPathComponent.lowercased()
        if ["trackers", "checksums"].contains(name) { return true }
        let t = UserDefaults.standard.string(forKey: "manifestFolderPath") ?? ""
        return !t.isEmpty && URL(fileURLWithPath: t).standardizedFileURL.path == u.standardizedFileURL.path
    }

    /// General folders are never cleaned, even if a video sits in them
    static func protectedReason(_ folder: URL) -> String? {
        let fm = FileManager.default
        // The watch folder itself holds everyone's downloads in progress: only release folders inside it are tidied
        let watch = UserDefaults.standard.string(forKey: "watchFolderPath") ?? ""
        if !watch.isEmpty && URL(fileURLWithPath: watch).standardizedFileURL.path == folder.standardizedFileURL.path {
            return "the watch folder itself"
        }
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        var general: [URL] = [home]
        for d: FileManager.SearchPathDirectory in [.downloadsDirectory, .desktopDirectory, .documentDirectory,
                                                   .moviesDirectory, .picturesDirectory, .musicDirectory, .sharedPublicDirectory] {
            general += fm.urls(for: d, in: .userDomainMask).map(\.standardizedFileURL)
        }
        if general.contains(where: { $0.path == folder.path }) { return "general folder" }
        let parts = folder.pathComponents
        if folder.path == "/" || (parts.count <= 3 && parts.dropFirst().first == "Volumes") { return "drive root" }
        return nil
    }

    private static func isSeasonCode(_ name: String) -> Bool {
        name.range(of: #"^s\d{1,2}$"#, options: .regularExpression) != nil
    }

    /// Name.jpg, Name-poster.jpg, Name-thumb.jpg, poster.jpg, season01-poster.jpg… are Plex/Kodi art and stay
    private static func isArtwork(_ url: URL, videoBases: [String]) -> Bool {
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
        if videoBases.contains(base) { return true }
        for v in videoBases where base.hasPrefix(v + "-") { return true }
        let stem = base.split(separator: "-").first.map(String.init) ?? base
        if artworkNames.contains(base) || artworkNames.contains(stem) { return true }
        if base.range(of: #"^season\d{1,2}(-poster|-banner|-fanart)?$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// Kodi .nfo files are XML; release .nfo files are text/ASCII art
    private static func isKodiNFO(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = String(decoding: h.readData(ofLength: 4096), as: UTF8.self).lowercased()
        return ["<movie", "<episodedetails", "<tvshow", "<musicvideo"].contains { head.contains($0) }
    }

    /// True when every file inside (at any depth) has a junk extension: no videos, subtitles or images.
    /// An empty folder doesn't count (it may be a placeholder someone made).
    private static func folderIsOnlyJunkFiles(_ folder: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles]) else { return false }
        var any = false
        while let u = e.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            let ext = u.pathExtension.lowercased()
            if ext == "nfo" && isKodiNFO(u) { return false }
            guard junkExtensions.contains(ext) || ext == "nfo" else { return false }
            any = true
        }
        return any
    }

    /// A Sample/Screens/Proof folder is only trashed if everything inside is junk, images or sample clips
    private static func folderIsAllJunk(_ folder: URL, allowVideos: Bool = true) -> Bool {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles]) else { return false }
        while let u = e.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            let ext = u.pathExtension.lowercased()
            if junkExtensions.contains(ext) || imageExtensions.contains(ext) { continue }
            if !allowVideos { return false }
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if videoExtensions.contains(ext) && size < 400_000_000 { continue }   // sample clips
            return false
        }
        return true
    }
}
