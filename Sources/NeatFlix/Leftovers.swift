import Foundation

/// What a release folder holds once its videos are gone: subtitle files nobody used, release junk, artwork,
/// sample clips and the empty placeholder files a download app makes when it still holds a file that
/// was moved away. A folder holding only these is swept to the Trash. Real videos, extras and any file type
/// Marquee doesn't know keep the folder where it is.
enum Leftovers {
    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "smi"]
    /// Empty placeholders count as leftovers only once nobody has touched them for this long, so a download that
    /// has just been added (its files start empty) is never swept
    static let placeholderAge: TimeInterval = 6 * 3600

    /// Every file inside (any depth) is a leftover. An empty folder counts too.
    static func onlyLeftovers(_ folder: URL, now: Date = Date()) -> Bool {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                    options: [.skipsHiddenFiles]) else { return false }
        while let u = e.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            if v?.isDirectory == true {
                if Cleanup.isManifestFolder(u) { return false }
                continue
            }
            if !isLeftover(u, size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? now, now: now) { return false }
        }
        return true
    }

    static func isLeftover(_ u: URL, size: Int64, modified: Date, now: Date) -> Bool {
        let ext = u.pathExtension.lowercased()
        if subtitleExtensions.contains(ext) || Cleanup.junkExtensions.contains(ext) || Cleanup.imageExtensions.contains(ext) { return true }
        if videoExtensions.contains(ext) {
            if AppModel.isSample(u) && size < 400_000_000 { return true }
            return size == 0 && now.timeIntervalSince(modified) > placeholderAge
        }
        return false
    }

    /// Release folders directly inside the watch folder that hold only leftovers and haven't changed for a while
    /// (anything written in the last hour may be a download starting), plus empty placeholder videos left
    /// loose in the watch folder itself
    static func sweepable(in watch: URL, busyPaths: Set<String>, now: Date = Date()) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: watch, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for e in entries {
            if busyPaths.contains(where: { $0 == e.path || $0.hasPrefix(e.path + "/") }) { continue }
            let v = try? e.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            if v?.isDirectory == true {
                if Cleanup.isManifestFolder(e) || AppModel.inUnfinishedFolder(e.appendingPathComponent("x")) { continue }
                guard onlyLeftovers(e, now: now), newestChange(in: e) < now.addingTimeInterval(-3600) else { continue }
                out.append(e)
            } else if videoExtensions.contains(e.pathExtension.lowercased()), (v?.fileSize ?? 1) == 0,
                      now.timeIntervalSince(v?.contentModificationDate ?? now) > placeholderAge {
                out.append(e)
            }
        }
        return out
    }

    private static func newestChange(in folder: URL) -> Date {
        var newest = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > newest { newest = d }
        }
        return newest
    }

    /// "Movie (2019) [GROUP]-1" -> the "Movie (2019) [GROUP]" folder beside it, when that one is the same download
    /// made before (its name is the manifest's name) and every file in it is a leftover or a copy of one of
    /// the manifest's own files (same size: a broken or duplicate earlier download). Nil when anything else is there.
    static func brokenTwin(of video: URL, watch: URL, manifest t: PieceManifest) -> URL? {
        let watchPath = watch.standardizedFileURL.path
        // The release folder directly inside the watch folder
        var release = video.deletingLastPathComponent().standardizedFileURL
        while release.deletingLastPathComponent().standardizedFileURL.path != watchPath {
            let up = release.deletingLastPathComponent().standardizedFileURL
            if up.path.count <= watchPath.count { return nil }
            release = up
        }
        let name = release.lastPathComponent
        guard let r = name.range(of: #"-\d{1,2}$"#, options: .regularExpression) else { return nil }
        let twinName = String(name[..<r.lowerBound])
        guard twinName == t.name else { return nil }
        let twin = watch.appendingPathComponent(twinName)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: twin.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        let lengths = Set(t.files.map(\.length))
        let maxLength = t.files.map(\.length).max() ?? 0
        let now = Date()
        guard let e = FileManager.default.enumerator(at: twin, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return nil }
        var anyCopy = false
        while let u = e.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            if v?.isDirectory == true { continue }
            let size = Int64(v?.fileSize ?? 0)
            if isLeftover(u, size: size, modified: .distantPast, now: now) { continue }
            // A copy of one of the manifest's files: full size, or a video cut short (an unfinished first download)
            if size > 0 && (lengths.contains(size) || (videoExtensions.contains(u.pathExtension.lowercased()) && size <= maxLength)) {
                anyCopy = true; continue
            }
            return nil
        }
        return anyCopy ? twin : nil
    }
}

extension AppModel {
    /// After a film or episode leaves for the library: its old folder goes to the Trash once only leftovers are
    /// left in it (unused subtitles, junk, art), and so do the parent folders up to the watch folder.
    func sweepReleaseFolder(_ folder: URL, movedItem: UUID) {
        guard sweepLeftovers else { return }
        let watch = watchFolderPath.isEmpty ? nil : URL(fileURLWithPath: watchFolderPath).standardizedFileURL.path
        // Folders still holding a file in the list (one not done yet, or a failed one) are left alone
        let inUse = Set(items.filter { $0.id != movedItem }.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        var dir = folder.standardizedFileURL
        while Cleanup.protectedReason(dir) == nil, !inUse.contains(dir.path),
              FileManager.default.fileExists(atPath: dir.path), Leftovers.onlyLeftovers(dir) {
            let what = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                .allObjects as? [URL] ?? []).map(\.lastPathComponent)
            guard tryTrashRecorded(dir) else { break }
            AppLog.write("Trashed the leftovers of \(dir.lastPathComponent)" + (what.isEmpty ? " (empty)" : ": " + what.prefix(12).joined(separator: ", ")
                         + (what.count > 12 ? " and \(what.count - 12) more" : "")))
            // Up one level, but only inside the watch folder (a Season folder's show folder)
            let up = dir.deletingLastPathComponent().standardizedFileURL
            guard let watch, up.path.hasPrefix(watch + "/") else { break }
            dir = up
        }
    }

    /// Watch folder: release folders left holding only leftovers (e.g. placeholders a download app recreated
    /// after the film moved to the library) go to the Trash. File checks run off the main thread.
    func sweepWatchFolderLeftovers(_ watch: URL) async {
        guard sweepLeftovers else { return }
        let busyPaths = Set(items.map(\.url.path))
        let found = await Task.detached(priority: .utility) { Leftovers.sweepable(in: watch, busyPaths: busyPaths) }.value
        for u in found where tryTrashRecorded(u) {
            AppLog.write("Watch folder: trashed leftovers \(u.lastPathComponent) (only unused subtitles, junk or empty placeholder files)")
        }
    }

    /// A verified download in "Name-1": the earlier, broken copy of the same download in "Name" goes to the Trash
    func trashBrokenTwin(of video: URL, manifest t: PieceManifest) async {
        guard trashBrokenTwins, !watchFolderPath.isEmpty else { return }
        let watch = URL(fileURLWithPath: watchFolderPath)
        guard let twin = await Task.detached(priority: .utility, operation: { Leftovers.brokenTwin(of: video, watch: watch, manifest: t) }).value
        else { return }
        let busy = items.contains { item in
            guard item.url.path.hasPrefix(twin.path + "/") else { return false }
            if case .working = item.status { return true }
            return false
        }
        if !busy, tryTrashRecorded(twin) {
            items.removeAll { $0.url.path.hasPrefix(twin.standardizedFileURL.path + "/") }
            AppLog.write("Watch folder: \(video.lastPathComponent) downloaded again in full, so the earlier broken copy \(twin.lastPathComponent) went to the Trash")
        }
    }
}

extension AppModel {
    /// Old film folders in the Movies library that hold only extras (the film moved up out of them)
    nonisolated static func extrasOnlyFolders(in library: URL) -> [URL] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return dirs.filter { d in
            guard (try? d.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return false }
            let top = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            let film = top.contains { videoExtensions.contains($0.pathExtension.lowercased()) && !Extras.isExtra($0) && !AppModel.isSample($0) }
            return !film && !Extras.carried(in: d).isEmpty
        }
    }

    /// Files tab > Extras: apply the hide/show choice to film folders already in the Movies library
    func applyFlatExtrasToLibrary() async {
        guard !moviesLibraryPath.isEmpty else { status = "No Movies library folder set (Settings > Library)."; return }
        let lib = URL(fileURLWithPath: moviesLibraryPath)
        let hide = flatExtras == "hide"
        let n = await Task.detached(priority: .utility) { () -> Int in
            let fm = FileManager.default
            var n = 0
            for d in AppModel.extrasOnlyFolders(in: lib) {
                let marker = d.appendingPathComponent(".nomedia")
                let has = fm.fileExists(atPath: marker.path)
                if hide && !has && fm.createFile(atPath: marker.path, contents: Data()) { n += 1 }
                if !hide && has && (try? fm.removeItem(at: marker)) != nil { n += 1 }
            }
            return n
        }.value
        let verb = hide ? "Hid" : "Unhid"
        status = n == 0 ? "Nothing to change: the library's extras folders already match." : "\(verb) extras in \(n) film folder\(n == 1 ? "" : "s"). Run Clean library in Kodi to drop old entries."
        AppLog.write("Extras in library: \(status)")
    }
}
