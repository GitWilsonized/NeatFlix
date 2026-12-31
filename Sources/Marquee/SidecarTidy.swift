import Foundation

/// Subtitle files that are kept (not embedded, or embedded but not trashed) get the name players look for, beside
/// the video: "Title (Year).en.srt", ".en.sdh.srt", ".en.forced.srt". Files in a Subs/ folder or with a generic
/// name ("English.srt") would otherwise be left behind by Move to Library, and Plex/Jellyfin ignore them anyway.
extension AppModel {
    /// Kept sidecars are tidied when embedding is off or embedded files aren't trashed
    var keepsSidecars: Bool { !embedSidecarSubs || !trashEmbeddedSubs }

    /// Returns the number of files moved/renamed. Records each move for Undo.
    @discardableResult
    func tidySidecars(_ id: UUID) -> Int {
        guard renameSidecars, keepsSidecars, let item = items.first(where: { $0.id == id }) else { return 0 }
        let fm = FileManager.default
        let video = item.url
        let dir = video.deletingLastPathComponent()
        let base = video.deletingPathExtension().lastPathComponent
        var moved = 0
        var moves: [(from: String, to: String)] = []
        var emptied = Set<URL>()
        for e in item.externalSubs {
            let src = URL(fileURLWithPath: e.path)
            guard fm.fileExists(atPath: src.path) else { continue }
            let ext = src.pathExtension.lowercased()
            let lang = threeLetter(e.language)
            var tags: [String] = []
            if lang != "und" { tags.append(twoLetter(lang) ?? lang) }
            if e.sdh { tags.append("sdh") }
            if e.forced { tags.append("forced") }
            let stem = ([base] + tags).joined(separator: ".")
            let wanted = dir.appendingPathComponent(stem + "." + ext)
            // Already right (same folder, our naming, possibly with a number from a clash)
            if src.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL
                && src.deletingPathExtension().lastPathComponent.hasPrefix(stem) { continue }
            var dest = wanted
            var k = 2
            while fm.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent(stem + ".\(k)." + ext)
                k += 1
            }
            do {
                try AppModel.move(src, to: dest)
                record(.moved(from: src, to: dest))
                moves.append((from: src.path, to: dest.path))
                moved += 1
                if src.deletingLastPathComponent().standardizedFileURL != dir.standardizedFileURL {
                    emptied.insert(src.deletingLastPathComponent())
                }
            } catch {
                AppLog.write("Tidy subtitles: couldn't move \(src.path): \(error.localizedDescription)")
            }
        }
        // An emptied Subs/ (or Subs/<name>/) folder goes too
        for folder in emptied.sorted(by: { $0.path.count > $1.path.count }) {
            for d in [folder, folder.deletingLastPathComponent()] where d.standardizedFileURL != dir.standardizedFileURL {
                let left = (try? fm.contentsOfDirectory(atPath: d.path))?.filter { !$0.hasPrefix(".") } ?? ["?"]
                if left.isEmpty { tryTrashRecorded(d) }
            }
        }
        if moved > 0 {
            update(id) { $0.externalSubs = AppModel.refreshedSidecars(old: item.externalSubs, for: video, moves: moves) }
            AppLog.write("Tidy subtitles: \(moved) file(s) renamed to sit beside \(video.lastPathComponent)")
        }
        return moved
    }
}
