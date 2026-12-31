import Foundation

/// Actions > Organize into Folders: the layout Plex, Kodi and Jellyfin all expect.
///   Movies:   <library>/Dune (2021)/Dune (2021).mp4
///   Episodes: <library>/Show (Year)/Season 01/Show (Year) - S01E01 - Title.mp4
/// A movie already alone in a release-named folder gets that folder renamed; loose files get a new folder.
/// Episodes in a release folder (e.g. Show.S01.1080p) are sorted into Show/Season NN next to it, and the
/// emptied release folder goes to the Trash. Every step can be undone.
extension AppModel {
    typealias FileResult = (moved: Int, skipped: [(String, String)])

    /// Runs a file action on the targets as one undo step. Files that aren't matched yet are identified first,
    /// since folder names come from TMDB.
    private func fileAction(_ name: String, _ only: [UUID]?, verb: String,
                            _ body: @escaping @MainActor ([UUID]) async -> FileResult) {
        let all = only ?? targets
        guard !all.isEmpty, !busy else { return }
        busy = true
        cancelRequested = false
        beginUndo(name)
        Task {
            defer { endUndo(); busy = false }
            let unmatched = all.filter { id in items.first { $0.id == id }?.match == nil }
            if !unmatched.isEmpty {
                status = "Identifying \(unmatched.count) unmatched file(s) first…"
                guard await identifyItems(unmatched) else { return }
            }
            let r = await body(all)
            var msg = "\(verb) \(r.moved) of \(all.count) file\(all.count == 1 ? "" : "s")."
            if let first = r.skipped.first {
                msg += r.skipped.count == 1 ? " Skipped \(first.0): \(first.1)." : " \(r.skipped.count) skipped, e.g. \(first.0): \(first.1)."
            }
            if let note = pendingNote { msg += " " + note; pendingNote = nil }
            status = cancelRequested ? "Stopped." : msg
        }
    }

    func organize(_ only: [UUID]? = nil) {
        fileAction("Organize into Folders", only, verb: "Organized") { [unowned self] ids in self.organizeItems(ids) }
    }

    func renameFolders(_ only: [UUID]? = nil) {
        fileAction("Rename Folder", only, verb: "Renamed folders for") { [unowned self] ids in self.renameFolderItems(ids) }
    }

    func moveToLibrary(_ only: [UUID]? = nil) {
        fileAction("Move to Library", only, verb: "Moved into the library") { [unowned self] ids in await self.moveToLibraryItems(ids) }
    }

    @discardableResult
    func organizeItems(_ ids: [UUID]) -> FileResult {
        var r: FileResult = (0, [])
        for id in ids { apply(id, "Organize", note: "organized", &r) { item, m in
            item.isEpisode ? self.organizeEpisode(item, m) : self.organizeMovie(item, m) } }
        recomputeNames()
        return r
    }

    /// Renames the folder a file sits in to match it: "Dune.2021.2160p.WEBRip-GalaxyRG" -> "Dune (2021)",
    /// "Show.S01.1080p.WEB" -> "Show (Year)". Only when that folder belongs to the file (no other titles in it).
    @discardableResult
    func renameFolderItems(_ ids: [UUID]) -> FileResult {
        var r: FileResult = (0, [])
        var done = Set<String>()     // a season pack folder is renamed once, by its first episode
        for id in ids {
            // A season pack is renamed once, by its first episode; the others just follow the new path
            if let u = items.first(where: { $0.id == id })?.url.deletingLastPathComponent().path, done.contains(u) { continue }
            apply(id, "Rename folder", note: "folder renamed", &r) { item, m in
                let res = self.renameOwnFolder(item, m)
                if case .moved(let u) = res { done.insert(u.deletingLastPathComponent().path) }
                return res
            }
        }
        recomputeNames()
        return r
    }

    /// Moves each file into the Movies or TV Shows library folder chosen in Settings:
    /// Movies/Title (Year)/ and TV Shows/Show (Year)/Season NN/. Works across drives.
    func moveToLibraryItems(_ ids: [UUID]) async -> FileResult {
        var r: FileResult = (0, [])
        conflictPolicy = nil
        duplicatePolicy = nil
        var landed: [(URL, Bool)] = []      // folder, is TV
        for id in ids {
            if cancelRequested { break }
            guard let item = items.first(where: { $0.id == id }) else { continue }
            let name = item.url.lastPathComponent
            guard let m = item.match else { r.skipped.append((name, "not identified")); continue }
            update(id) { $0.status = .working("Moving to library…") }
            let res = await shelve(item, m)
            if case .moved(let u) = res { landed.append((u.deletingLastPathComponent(), item.isEpisode)) }
            finish(id, item, res, step: "Move to library", note: "moved into the library", &r)
        }
        recomputeNames()
        if !landed.isEmpty && serverKind != .none && !serverURL.isEmpty {
            let note = await MediaServer.refresh(serverKind, url: serverURL, token: serverToken,
                                                 folders: Array(Set(landed.map(\.0))),
                                                 hasMovies: landed.contains { !$0.1 }, hasShows: landed.contains { $0.1 })
            AppLog.write(note)
            pendingNote = note
        }
        return r
    }

    private func apply(_ id: UUID, _ step: String, note: String, _ r: inout FileResult,
                       _ body: (MediaItem, Match) -> MoveUpResult) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let name = item.url.lastPathComponent
        guard let match = item.match else { r.skipped.append((name, "not identified")); AppLog.write("\(step) skipped for \(name): not identified"); return }
        guard FileManager.default.fileExists(atPath: item.url.path) else { r.skipped.append((name, "file not found")); return }
        finish(id, item, body(item, match), step: step, note: note, &r)
    }

    private func finish(_ id: UUID, _ item: MediaItem, _ res: MoveUpResult, step: String, note: String, _ r: inout FileResult) {
        let name = item.url.lastPathComponent
        switch res {
        case .moved(let u):
            r.moved += 1
            // Other list items that lived in a renamed/moved folder follow it
            let oldFolder = item.url.deletingLastPathComponent()
            let newFolder = u.deletingLastPathComponent()
            update(id) {
                $0.url = u
                $0.externalSubs = AppModel.refreshedSidecars(old: $0.externalSubs, for: u)
                switch $0.status {
                case .done(let n): $0.status = .done(n + ", " + note)
                case .error: break
                default: $0.status = .done(note.prefix(1).uppercased() + note.dropFirst())
                }
                $0.iconVersion += 1
            }
            if !FileManager.default.fileExists(atPath: oldFolder.path), oldFolder != newFolder {
                for i in items.indices where items[i].id != id && items[i].url.deletingLastPathComponent() == oldFolder {
                    let moved = newFolder.appendingPathComponent(items[i].url.lastPathComponent)
                    if FileManager.default.fileExists(atPath: moved.path) { items[i].url = moved }
                }
            }
            AppLog.write("\(step): \(item.url.path) -> \(u.path)")
        case .skipped(let why):
            if let cur = items.first(where: { $0.id == id }), case .working = cur.status { update(id) { $0.status = item.status } }
            r.skipped.append((name, why))
            AppLog.write("\(step) skipped for \(name): \(why)")
        }
    }

    // MARK: Folder names

    func movieFolderName(_ item: MediaItem, _ m: Match) -> String {
        let year = m.year ?? item.parsed.year
        return Naming.sanitize(m.title) + (year.map { " (\($0))" } ?? "") + libraryTarget.folderTag(m)
    }

    func showFolderName(_ m: Match) -> String {
        Naming.sanitize(m.title) + (m.year.map { " (\($0))" } ?? "") + libraryTarget.folderTag(m)
    }

    // MARK: Movies

    private func organizeMovie(_ item: MediaItem, _ m: Match) -> MoveUpResult {
        let fm = FileManager.default
        let video = item.url
        let folder = video.deletingLastPathComponent()
        let parent = folder.deletingLastPathComponent()
        let wanted = movieFolderName(item, m)
        if folder.lastPathComponent.lowercased() == wanted.lowercased() { return .skipped("already in its own folder") }

        // Alone in a release-named folder: rename the folder itself, keeping everything in it together
        if otherVideos(in: folder, besides: video).isEmpty, ownsFolder(video, title: m.title) {
            let dest = parent.appendingPathComponent(wanted)
            if !fm.fileExists(atPath: dest.path) {
                do { try fm.moveItem(at: folder, to: dest) } catch { return .skipped(error.localizedDescription) }
                record(.moved(from: folder, to: dest))
                return .moved(dest.appendingPathComponent(video.lastPathComponent))
            }
            // A folder with that name already exists: move the file into it instead (below)
            return moveWithCompanions(video, into: dest, cleanUp: true)
        }
        // Loose in a shared folder (Downloads, Movies…): make its own folder beside it
        return moveWithCompanions(video, into: folder.appendingPathComponent(wanted), cleanUp: false)
    }

    // MARK: Episodes

    private func organizeEpisode(_ item: MediaItem, _ m: Match) -> MoveUpResult {
        let video = item.url
        let folder = video.deletingLastPathComponent()
        let season = item.parsed.season ?? 1
        let seasonName = String(format: "Season %02d", season)
        let show = showFolderName(m)
        if folder.lastPathComponent == seasonName && folder.deletingLastPathComponent().lastPathComponent == show {
            return .skipped("already in \(show)/\(seasonName)")
        }

        // Where Show/Season NN goes:
        //  • in a "Season 1" / "S01" folder: next to the show folder that holds it
        //  • in a release folder holding only this show's episodes: next to that release folder
        //  • otherwise (a shared folder): inside the current folder
        let root: URL
        if isSeasonFolderName(folder.lastPathComponent) {
            root = folder.deletingLastPathComponent().deletingLastPathComponent()
        } else if Cleanup.protectedReason(folder) == nil, folderLooksLike(folder, m.title),
                  folderHoldsOnlyShow(folder, tmdbID: m.tmdbID, besides: video) {
            root = folder.deletingLastPathComponent()
        } else {
            root = folder
        }
        if Cleanup.protectedReason(root) == "drive root" && root.path == "/" { return .skipped("would land in the disk root") }
        let dest = root.appendingPathComponent(show).appendingPathComponent(seasonName)
        return moveWithCompanions(video, into: dest, cleanUp: root != folder)
    }

    /// "Dune.2021.2160p.WEBRip-GalaxyRG" looks like a release of "Dune"; "Incoming" or "Downloads" doesn't,
    /// so a download folder that happens to hold one movie is never renamed.
    private func folderLooksLike(_ folder: URL, _ title: String) -> Bool {
        func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let t = squash(title)
        return !t.isEmpty && squash(folder.lastPathComponent).contains(t)
    }

    private func isSeasonFolderName(_ name: String) -> Bool {
        name.range(of: #"^(season|series|staffel|saison)[ ._-]*\d{1,3}$|^s\d{1,3}$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// True when every other video in the folder is an episode of the same show in the list (a season pack folder)
    private func folderHoldsOnlyShow(_ folder: URL, tmdbID: Int, besides video: URL) -> Bool {
        for other in otherVideos(in: folder, besides: video) {
            guard let it = items.first(where: { $0.url.standardizedFileURL == other.standardizedFileURL }),
                  it.match?.tmdbID == tmdbID, it.isEpisode else { return false }
        }
        return true
    }

    // MARK: Rename folder

    private func renameOwnFolder(_ item: MediaItem, _ m: Match) -> MoveUpResult {
        let video = item.url
        let folder = video.deletingLastPathComponent()
        if let reason = Cleanup.protectedReason(folder) { return .skipped("its folder is a \(reason)") }
        let wanted: String
        if item.isEpisode {
            if isSeasonFolderName(folder.lastPathComponent) { return .skipped("it's already in a season folder") }
            guard folderHoldsOnlyShow(folder, tmdbID: m.tmdbID, besides: video) else { return .skipped("the folder holds other titles") }
            wanted = showFolderName(m)
        } else {
            guard otherVideos(in: folder, besides: video).isEmpty else { return .skipped("the folder holds other videos") }
            wanted = movieFolderName(item, m)
        }
        guard ownsFolder(video, title: m.title) else {
            return .skipped("\(folder.lastPathComponent) looks like a general folder, not this title's own")
        }
        if folder.lastPathComponent == wanted { return .skipped("the folder already has the right name") }
        let dest = folder.deletingLastPathComponent().appendingPathComponent(wanted)
        do { try AppModel.move(folder, to: dest) } catch { return .skipped(error.localizedDescription) }
        record(.moved(from: folder, to: dest))
        return .moved(dest.appendingPathComponent(video.lastPathComponent))
    }

    /// The folder is this title's own: its name contains the title, or everything in it is the video's own files,
    /// subtitles, artwork or release junk. Keeps "Downloads/Incoming" with one movie in it from being renamed.
    func ownsFolder(_ video: URL, title: String) -> Bool {
        let folder = video.deletingLastPathComponent()
        if Cleanup.protectedReason(folder) != nil { return false }
        if folderLooksLike(folder, title) { return true }
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        let ownExt: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "nfo"]
        let ownDirs: Set<String> = ["subs", "sub", "subtitles", "sample", "samples", "screens", "extras", "featurettes", "proof"]
        return entries.allSatisfy { e in
            let isDir = (try? e.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir { return ownDirs.contains(e.lastPathComponent.lowercased()) }
            let ext = e.pathExtension.lowercased()
            return videoExtensions.contains(ext) || ownExt.contains(ext) || Cleanup.junkExtensions.contains(ext)
                || Cleanup.imageExtensions.contains(ext)
        }
    }

    // MARK: Library

    private func shelve(_ item0: MediaItem, _ m: Match) async -> MoveUpResult {
        let fm = FileManager.default
        // Kept subtitle files get the player-friendly name beside the video first, so they travel with it
        tidySidecars(item0.id)
        let item = items.first(where: { $0.id == item0.id }) ?? item0
        let video = item.url
        let kind = item.isEpisode ? "TV Shows" : "Movies"
        let rootPath = item.isEpisode ? tvLibraryPath : moviesLibraryPath
        guard !rootPath.isEmpty else { return .skipped("no \(kind) library folder chosen in Settings > Library") }
        let libraryRoot = URL(fileURLWithPath: rootPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: libraryRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return .skipped("the \(kind) library folder isn't available (is the drive connected?)")
        }
        guard fm.fileExists(atPath: video.path) else { return .skipped("file not found") }
        let folder = video.deletingLastPathComponent()
        let ownFolder = otherVideos(in: folder, besides: video).isEmpty && ownsFolder(video, title: m.title)
        let toMove = [video] + companions(of: video)

        // "Choose Another Folder…" in the conflict dialog changes where it goes and checks again
        var dest = item.isEpisode
            ? libraryRoot.appendingPathComponent(showFolderName(m)).appendingPathComponent(String(format: "Season %02d", item.parsed.season ?? 1))
            : libraryRoot.appendingPathComponent(movieFolderName(item, m))
        if folder.standardizedFileURL.path == dest.standardizedFileURL.path { return .skipped("already in the library") }

        // Another copy of the same movie or episode already in the library: compare quality first
        var newBase: String?      // "Keep Both" with an identical name gets "Name - 2160p"
        let copies = existingCopies(in: dest, for: item).filter { $0.standardizedFileURL != video.standardizedFileURL }
        if let existing = copies.first {
            let incomingQ = QualitySummary(item.info, url: video)
            let existingQ = QualitySummary(await Probe.run(ffprobe: ffprobePath, url: existing), url: existing)
            func versionTag(_ q: QualitySummary) -> String {
                (q.resolutionClass > 0 ? "\(q.resolutionClass)p" : "SD") + (q.hdr.isEmpty ? "" : " HDR")
            }
            if multiVersionNaming && !item.isEpisode && versionTag(incomingQ) != versionTag(existingQ) {
                // Multi-version: both stay, named "Title (Year) - 2160p" / "- 1080p" so Plex shows one movie with a version picker
                let exBase = existing.deletingPathExtension().lastPathComponent
                let exTag = versionTag(existingQ)
                // Jellyfin only groups versions whose file names start with the folder's name, [tmdbid-…] included
                let jellyfinBase: String? = libraryTarget == .jellyfin ? movieFolderName(item, m) : nil
                if !exBase.hasSuffix(" - " + exTag) {
                    for c in [existing] + companions(of: existing) {
                        let renamed = c.deletingLastPathComponent().appendingPathComponent((jellyfinBase ?? exBase) + " - " + exTag + String(c.lastPathComponent.dropFirst(exBase.count)))
                        if !fm.fileExists(atPath: renamed.path), (try? fm.moveItem(at: c, to: renamed)) != nil {
                            record(.moved(from: c, to: renamed))
                        }
                    }
                }
                newBase = (jellyfinBase ?? video.deletingPathExtension().lastPathComponent) + " - " + versionTag(incomingQ)
                AppLog.write("Library: kept both versions of \(m.title): \(exTag) and \(versionTag(incomingQ))")
            } else {
            switch resolveDuplicate(item, incoming: incomingQ, existing: existing, existingQuality: existingQ) {
            case .skip:
                return .skipped("a copy is already in the library (skipped)")
            case .stop:
                cancelRequested = true
                return .skipped("stopped at a duplicate")
            case .keepBetter:
                guard incomingQ.isBetter(than: existingQ) else {
                    return .skipped("the library's copy is as good or better (\(existingQ.label))")
                }
                for c in [existing] + companions(of: existing) where !tryTrashRecorded(c) {
                    return .skipped("couldn't move the library's copy of \(c.lastPathComponent) to the Trash")
                }
                AppLog.write("Library: replaced \(existing.path) (\(existingQ.label)) with better copy (\(incomingQ.label))")
            case .keepBoth:
                if copies.contains(where: { $0.lastPathComponent == video.lastPathComponent }) {
                    let tag = incomingQ.resolutionClass > 0 ? "\(incomingQ.resolutionClass)p" : "copy 2"
                    newBase = video.deletingPathExtension().lastPathComponent + " - " + tag
                }
            }
            }
        }
        let oldBase = video.deletingPathExtension().lastPathComponent
        func targetName(_ u: URL) -> String {
            guard let newBase else { return u.lastPathComponent }
            return newBase + String(u.lastPathComponent.dropFirst(oldBase.count))
        }

        while true {
            if folder.standardizedFileURL.path == dest.standardizedFileURL.path { return .skipped("already in the library") }
            // A movie in its own folder moves as a whole folder (subtitles, extras and art included)
            if !item.isEpisode, ownFolder, !fm.fileExists(atPath: dest.path) {
                if let err = makeFolders(dest.deletingLastPathComponent()) { return .skipped(err) }
                if let err = await transfer(folder, dest, id: item.id) { return .skipped(err) }
                record(.moved(from: folder, to: dest))
                return .moved(dest.appendingPathComponent(video.lastPathComponent))
            }
            let clashes = toMove.map { dest.appendingPathComponent(targetName($0)) }.filter { fm.fileExists(atPath: $0.path) }
            if clashes.isEmpty { break }
            switch resolveConflict(clashes, in: dest, incoming: toMove) {
            case .skip:
                return .skipped("already in the library (skipped)")
            case .stop:
                cancelRequested = true
                return .skipped("stopped at a conflict")
            case .replace:
                for c in clashes where !tryTrashRecorded(c) {
                    return .skipped("couldn't move the library's copy of \(c.lastPathComponent) to the Trash")
                }
            case .redirect(let u):
                dest = u.appendingPathComponent(item.isEpisode ? String(format: "Season %02d", item.parsed.season ?? 1) : movieFolderName(item, m))
                if item.isEpisode, u.lastPathComponent.lowercased().hasPrefix("season") { dest = u }
                continue
            }
        }

        // The video and its own files, then the old folder goes if only junk is left
        if let err = makeFolders(dest) { return .skipped(err) }
        for u in toMove {
            let target = dest.appendingPathComponent(targetName(u))
            if let err = await transfer(u, target, id: item.id) {
                if u == video { return .skipped(err) }
                continue
            }
            record(.moved(from: u, to: target))
        }
        // Extras come along when this is the folder's only film (a kept original with the same name doesn't count)
        var carriedExtras = false
        if !item.isEpisode, !multiVersionSibling(video, in: folder), Cleanup.protectedReason(folder) == nil {
            for x in Extras.carried(in: folder) {
                if await carryExtra(x, into: dest, id: item.id) { carriedExtras = true }
            }
            if carriedExtras { AppLog.write("Move to library: extras from \(folder.lastPathComponent) moved with the film") }
        }
        if ownFolder || carriedExtras || (item.isEpisode && folderLooksLike(folder, m.title)) { trashIfOnlyJunk(folder) }
        // Whatever's left once every video has gone (unused subtitles, junk, art) goes too
        sweepReleaseFolder(folder, movedItem: item.id)
        return .moved(dest.appendingPathComponent(targetName(video)))
    }

    /// Another main film in the folder (not the same film's kept original, not an extra or sample)
    private func multiVersionSibling(_ video: URL, in folder: URL) -> Bool {
        let base = video.deletingPathExtension().lastPathComponent
        return otherVideos(in: folder, besides: video).contains {
            $0.deletingPathExtension().lastPathComponent != base && !Extras.isExtra($0)
        }
    }

    /// Moves an Extras/… folder (or a "-featurette" file) into the film's library folder, merging into a folder
    /// of the same name that's already there
    private func carryExtra(_ x: URL, into dest: URL, id: UUID) async -> Bool {
        let fm = FileManager.default
        let target = dest.appendingPathComponent(x.lastPathComponent)
        if !fm.fileExists(atPath: target.path) {
            if let err = await transfer(x, target, id: id) {
                AppLog.write("Move to library: couldn't move \(x.path): \(err)")
                return false
            }
            record(.moved(from: x, to: target))
            return true
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: x.path, isDirectory: &isDir), isDir.boolValue else { return false }
        var any = false
        let files = (try? fm.contentsOfDirectory(at: x, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for f in files {
            var to = target.appendingPathComponent(f.lastPathComponent)
            var k = 2
            while fm.fileExists(atPath: to.path) {
                to = target.appendingPathComponent(f.deletingPathExtension().lastPathComponent + " \(k)").appendingPathExtension(f.pathExtension)
                k += 1
            }
            if await transfer(f, to, id: id) == nil { record(.moved(from: f, to: to)); any = true }
        }
        if any, ((try? fm.contentsOfDirectory(atPath: x.path))?.filter { !$0.hasPrefix(".") } ?? ["?"]).isEmpty { tryTrashRecorded(x) }
        return any
    }

    // MARK: Shared helpers

    private func otherVideos(in folder: URL, besides video: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])) ?? []
        return entries.filter {
            videoExtensions.contains($0.pathExtension.lowercased()) && !AppModel.isSample($0)
                && $0.standardizedFileURL != video.standardizedFileURL
        }
    }

    /// Moves the video and its own files (Name.en.srt, Name.jpg, Name-poster.jpg, Name.nfo) into `dest`,
    /// creating folders as needed. With cleanUp, the old folder goes to the Trash once only junk is left.
    func companions(of video: URL) -> [URL] {
        let folder = video.deletingLastPathComponent()
        let base = video.deletingPathExtension().lastPathComponent
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])) ?? []
        return entries.filter { e in
            let n = e.lastPathComponent
            // Another video with the same name (a kept original MKV beside the new MP4) isn't a companion:
            // it stays where it is instead of ending up in the library as a second copy
            return e.standardizedFileURL != video.standardizedFileURL && (n.hasPrefix(base + ".") || n.hasPrefix(base + "-"))
                && !videoExtensions.contains(e.pathExtension.lowercased())
        }
    }

    /// Creates missing folders top-down, recording each so Undo removes only what Marquee made
    private func makeFolders(_ dest: URL) -> String? {
        let fm = FileManager.default
        var missing: [URL] = []
        var d = dest
        while !fm.fileExists(atPath: d.path) && d.path != "/" {
            missing.insert(d, at: 0)
            d = d.deletingLastPathComponent()
        }
        for dir in missing {
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: false) } catch { return error.localizedDescription }
            record(.created(dir))
        }
        return nil
    }

    private func trashIfOnlyJunk(_ folder: URL) {
        guard Cleanup.protectedReason(folder) == nil else { return }
        let left = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let junkOnly = left.allSatisfy { u in
            let ext = u.pathExtension.lowercased()
            return Cleanup.junkExtensions.contains(ext) || Cleanup.imageExtensions.contains(ext)
        }
        if junkOnly { tryTrashRecorded(folder) }
    }

    /// Moves the video and its own files (Name.en.srt, Name.jpg, Name-poster.jpg, Name.nfo) into `dest`.
    /// With cleanUp, the old folder goes to the Trash once only junk is left.
    private func moveWithCompanions(_ video: URL, into dest: URL, cleanUp: Bool) -> MoveUpResult {
        let fm = FileManager.default
        let folder = video.deletingLastPathComponent()
        let toMove = [video] + companions(of: video)
        if let clash = toMove.first(where: { fm.fileExists(atPath: dest.appendingPathComponent($0.lastPathComponent).path) }) {
            return .skipped("\(clash.lastPathComponent) already exists in \(dest.lastPathComponent)")
        }
        if let err = makeFolders(dest) { return .skipped(err) }
        for u in toMove {
            let target = dest.appendingPathComponent(u.lastPathComponent)
            do {
                try fm.moveItem(at: u, to: target)
                record(.moved(from: u, to: target))
            } catch {
                if u == video { return .skipped(error.localizedDescription) }
            }
        }
        if cleanUp { trashIfOnlyJunk(folder) }
        return .moved(dest.appendingPathComponent(video.lastPathComponent))
    }
}
