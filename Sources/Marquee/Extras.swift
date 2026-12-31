import Foundation

/// Bonus material (featurettes, deleted scenes, trailers…) that comes with a movie. It isn't added to the list
/// as a movie of its own, and Sort Extras files it into the folder names Plex, Jellyfin and Emby read
/// (Kodi: one Extras/ folder) inside the movie's folder.
enum Extras {
    /// Folder name -> Plex category
    static let folderCategories: [String: String] = [
        "extras": "Featurettes", "extra": "Featurettes", "featurettes": "Featurettes", "featurette": "Featurettes",
        "bonus": "Featurettes", "bonus features": "Featurettes", "special features": "Featurettes", "bonus material": "Featurettes",
        "behind the scenes": "Behind The Scenes", "making of": "Behind The Scenes",
        "deleted scenes": "Deleted Scenes", "deleted": "Deleted Scenes",
        "interviews": "Interviews", "interview": "Interviews",
        "scenes": "Scenes", "shorts": "Shorts",
        "trailers": "Trailers", "trailer": "Trailers", "teasers": "Trailers",
        "other": "Other", "others": "Other"
    ]
    /// Plex-style file name endings ("Dune-featurette.mkv")
    static let suffixCategories: [String: String] = [
        "-featurette": "Featurettes", "-behindthescenes": "Behind The Scenes", "-deleted": "Deleted Scenes",
        "-interview": "Interviews", "-scene": "Scenes", "-short": "Shorts", "-trailer": "Trailers", "-other": "Other"
    ]

    /// Generic bonus folders whose files are sorted by their own names
    static let genericFolders: Set<String> = ["extras", "extra", "featurettes", "featurette", "bonus", "bonus features",
                                               "special features", "bonus material", "other", "others"]
    /// Words in an extra's file name -> category (only used for files already in a bonus folder)
    static let nameKeywords: [(String, String)] = [
        ("deleted", "Deleted Scenes"), ("alternate ending", "Deleted Scenes"), ("extended scene", "Deleted Scenes"),
        ("making of", "Behind The Scenes"), ("making-of", "Behind The Scenes"), ("the making", "Behind The Scenes"),
        ("behind the scenes", "Behind The Scenes"), ("documentary", "Behind The Scenes"), ("on set", "Behind The Scenes"),
        ("interview", "Interviews"), ("q&a", "Interviews"), ("press conference", "Interviews"),
        ("trailer", "Trailers"), ("teaser", "Trailers"), ("tv spot", "Trailers"),
        ("music video", "Shorts"), ("short film", "Shorts")
    ]

    static func category(of u: URL) -> String? {
        let base = u.deletingPathExtension().lastPathComponent.lowercased()
        for (suffix, cat) in suffixCategories where base.hasSuffix(suffix) { return cat }
        // The folder it sits in, e.g. Movie/Extras/x.mkv or Movie/Deleted Scenes/x.mkv
        let parent = u.deletingLastPathComponent().lastPathComponent.lowercased()
        guard let cat = folderCategories[parent] else { return nil }
        // A catch-all Extras/ folder: sort by the file's own name ("The Making of…" -> Behind The Scenes)
        if genericFolders.contains(parent) {
            for (word, c) in nameKeywords where base.contains(word) { return c }
        }
        return cat
    }

    /// Bonus-material subfolders and Plex-suffix extras that belong with a movie in `folder`
    static func carried(in folder: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        return entries.filter { e in
            let isDir = (try? e.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                // A category folder with no videos in it (e.g. "Other" holding only release .txt files) isn't extras
                guard folderCategories[e.lastPathComponent.lowercased()] != nil else { return false }
                let inside = FileManager.default.enumerator(at: e, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects ?? []
                return inside.contains { ($0 as? URL).map { videoExtensions.contains($0.pathExtension.lowercased()) } ?? false }
            }
            let base = e.deletingPathExtension().lastPathComponent.lowercased()
            return videoExtensions.contains(e.pathExtension.lowercased()) && suffixCategories.keys.contains { base.hasSuffix($0) }
        }
    }

    static func isExtra(_ u: URL) -> Bool { category(of: u) != nil }
}

extension AppModel {
    /// Actions > Sort Extras
    func sortExtras(_ only: [UUID]? = nil) {
        let ids = only ?? targets
        guard !ids.isEmpty, !busy else { return }
        beginUndo("Sort Extras")
        let n = sortExtrasItems(ids)
        endUndo()
        status = n == 0 ? "No extras to sort (only movies in their own folder are checked)." : "Sorted \(n) extra\(n == 1 ? "" : "s") into folders."
    }

    /// Moves each movie's extras into Featurettes/, Behind The Scenes/… (or Extras/ for Kodi) inside its own folder
    @discardableResult
    func sortExtrasItems(_ ids: [UUID]) -> Int {
        let fm = FileManager.default
        var moved = 0
        var done = Set<String>()
        var before = 0
        for id in ids {
            guard let item = items.first(where: { $0.id == id }), !item.isEpisode else { continue }
            let folder = item.url.deletingLastPathComponent()
            guard !done.contains(folder.path) else { continue }
            done.insert(folder.path)
            // Only a folder that belongs to this one movie
            let topVideos = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .filter { videoExtensions.contains($0.pathExtension.lowercased()) && !Extras.isExtra($0) && !AppModel.isSample($0) }
            guard topVideos.count == 1, Cleanup.protectedReason(folder) == nil else { continue }

            var emptied = Set<URL>()
            before = moved
            for u in AppModel.videos(in: folder) where u.standardizedFileURL != item.url.standardizedFileURL {
                guard let cat = Extras.category(of: u) else { continue }
                let dir = folder.appendingPathComponent(libraryTarget == .kodi ? "Extras" : cat)
                if u.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL { continue }
                if !fm.fileExists(atPath: dir.path) {
                    guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { continue }
                    record(.created(dir))
                }
                var dest = dir.appendingPathComponent(u.lastPathComponent)
                var k = 2
                while fm.fileExists(atPath: dest.path) {
                    dest = dir.appendingPathComponent(u.deletingPathExtension().lastPathComponent + " \(k)").appendingPathExtension(u.pathExtension)
                    k += 1
                }
                do {
                    try fm.moveItem(at: u, to: dest)
                    record(.moved(from: u, to: dest))
                    moved += 1
                    if u.deletingLastPathComponent() != folder { emptied.insert(u.deletingLastPathComponent()) }
                } catch {
                    AppLog.write("Sort Extras: couldn't move \(u.path): \(error.localizedDescription)")
                }
            }
            // Old extras folders left empty go to the Trash
            for d in emptied.sorted(by: { $0.path.count > $1.path.count })
            where ((try? fm.contentsOfDirectory(atPath: d.path))?.filter { !$0.hasPrefix(".") } ?? ["?"]).isEmpty {
                tryTrashRecorded(d)
            }
            if moved > before { AppLog.write("Sort Extras: \(folder.lastPathComponent) now has its extras in category folders") }
        }
        return moved
    }
}

extension AppModel {
    /// Run All: featurettes, deleted scenes and other extras beside each film are remuxed to MP4 too (tracks copied,
    /// no poster or tags), checked, and the originals go to the Trash. A failed one is left as it was.
    func convertExtras(_ ids: [UUID]) async -> Int {
        let fm = FileManager.default
        var done = 0
        var seen = Set<String>()
        for id in ids {
            guard !cancelRequested, let item = items.first(where: { $0.id == id }), !item.isEpisode else { continue }
            let folder = item.url.deletingLastPathComponent()
            guard seen.insert(folder.path).inserted, Cleanup.protectedReason(folder) == nil else { continue }
            var files: [URL] = []
            for x in Extras.carried(in: folder) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: x.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    let all = fm.enumerator(at: x, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects ?? []
                    for case let f as URL in all where videoExtensions.contains(f.pathExtension.lowercased()) {
                        files.append(f)
                    }
                } else {
                    files.append(x)
                }
            }
            files = files.filter { !["mp4", "m4v"].contains($0.pathExtension.lowercased()) }
            let before = item.status
            for (k, f) in files.enumerated() where !cancelRequested {
                update(id) { $0.status = .working("Remuxing extras \(k + 1) of \(files.count)…") }
                if await convertExtra(f, statusID: id) { done += 1 }
            }
            if !files.isEmpty {
                update(id) { $0.status = before }
            }
        }
        return done
    }

    private func convertExtra(_ f: URL, statusID id: UUID) async -> Bool {
        let fm = FileManager.default
        guard let info = await Probe.run(ffprobe: ffprobePath, url: f) else {
            AppLog.write("Extras: couldn't read \(f.path), left as it was")
            return false
        }
        var o = remux
        o.container = "mp4"
        o.embedPoster = false
        o.embedDescription = false
        o.writeTags = false
        o.extractImageSubs = false
        o.trashOriginal = false
        o.trashMKV = false
        let extra = MediaItem(url: f, parsed: FilenameParser.parse(f))
        var sel = Remuxer.defaultSelection(info, audioLangs: list(keepAudioLangs), subLangs: list(keepSubLangs), dropCommentary: false,
                                           onePerLanguage: onePerLanguageSubs, preferText: preferTextSubs, keepUnknown: keepUnknownSubs)
        // Picture subtitles can't go in MP4; an extra isn't worth keeping the original for
        for s in info.streams where s.type == "subtitle" && !s.isTextSubtitle { sel.remove(s.index) }
        var plan = Remuxer.plan(item: extra, info: info, selection: sel, options: o, extras: RemuxExtras(), dropIncompatible: false)
        if let why = Safety.writeProblem(f.deletingLastPathComponent()) {
            AppLog.write("Extras: skipped \(f.lastPathComponent): \(why)")
            return false
        }
        Safety.trackTemp(plan.tempOutput.path)
        defer { Safety.untrackTemp(plan.tempOutput.path) }
        var (code, _) = await runFFmpeg(plan.args, duration: info.duration, id: id)
        if code != 0 && !cancelRequested {
            plan = Remuxer.plan(item: extra, info: info, selection: sel, options: o, extras: RemuxExtras(), dropIncompatible: true)
            if plan.droppedIncompatible { (code, _) = await runFFmpeg(plan.args, duration: info.duration, id: id) }
        }
        guard code == 0 else {
            try? fm.removeItem(at: plan.tempOutput)
            AppLog.write("Extras: convert failed for \(f.lastPathComponent), left as it was")
            return false
        }
        let out = await Probe.run(ffprobe: ffprobePath, url: plan.tempOutput)
        if let a = info.duration, let b = out?.duration, abs(a - b) > max(2, a * 0.01) {
            try? fm.removeItem(at: plan.tempOutput)
            AppLog.write(String(format: "Extras: %@ came out a different length (%.1f vs %.1f s), left as it was", f.lastPathComponent, a, b))
            return false
        }
        do {
            try trashRecorded(f)
            try fm.moveItem(at: plan.tempOutput, to: plan.output)
            record(.created(plan.output))
            AppLog.write("Extras: converted \(f.lastPathComponent) -> \(plan.output.lastPathComponent)")
            return true
        } catch {
            AppLog.write("Extras: couldn't place \(plan.output.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }
}
