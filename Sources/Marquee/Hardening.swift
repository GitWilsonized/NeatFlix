import Foundation
import AppKit

/// Safety checks for other people's Macs and drives: no-Trash network shares, full or read-only drives,
/// iCloud placeholders, leftovers after a crash or an unplugged drive, and sleep during long jobs.
enum Safety {
    // MARK: Leftover temp files

    private static let tempKey = "pendingTempFiles"
    private static let lock = NSLock()

    /// Remember a file Marquee is writing (convert temp, cross-drive copy) so a crash can't leave it behind
    static func trackTemp(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        var s = Set(UserDefaults.standard.stringArray(forKey: tempKey) ?? [])
        s.insert(path)
        UserDefaults.standard.set(Array(s), forKey: tempKey)
    }

    static func untrackTemp(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        var s = Set(UserDefaults.standard.stringArray(forKey: tempKey) ?? [])
        s.remove(path)
        UserDefaults.standard.set(Array(s), forKey: tempKey)
    }

    /// At launch: half-written files from a crash, sleep or unplugged drive go to the Trash
    static func cleanLeftovers() {
        lock.lock()
        let list = UserDefaults.standard.stringArray(forKey: tempKey) ?? []
        UserDefaults.standard.set([String](), forKey: tempKey)
        lock.unlock()
        for p in list where FileManager.default.fileExists(atPath: p) {
            let u = URL(fileURLWithPath: p)
            if (try? FileManager.default.trashItem(at: u, resultingItemURL: nil)) == nil { try? FileManager.default.removeItem(at: u) }
            AppLog.write("Removed an unfinished file left by an interrupted job: \(p)")
        }
    }

    // MARK: Drive checks

    static func volumeName(_ u: URL) -> String {
        (try? u.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "this drive"
    }

    static func freeBytes(_ dir: URL) -> Int64? {
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return v?.volumeAvailableCapacity.map { Int64($0) }
    }

    /// nil when there's room for `need` bytes plus a 500 MB margin, else a sentence for the user
    static func spaceProblem(need: Int64, at dir: URL) -> String? {
        guard let free = freeBytes(dir), free < need + 500_000_000 else { return nil }
        let f = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
        let n = ByteCountFormatter.string(fromByteCount: need, countStyle: .file)
        return "Not enough free space on \(volumeName(dir)): this needs about \(n), and \(f) is free."
    }

    /// nil when Marquee can write in `dir`
    static func writeProblem(_ dir: URL) -> String? {
        let v = try? dir.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        if v?.volumeIsReadOnly == true {
            let fmt = Transfer.volumeFormat(dir)
            return "\(volumeName(dir)) is read-only on this Mac" + (fmt.contains("ntfs") ? " (macOS can't write to NTFS drives without extra software)." : ".")
        }
        if !FileManager.default.isWritableFile(atPath: dir.path) {
            return "The app isn't allowed to change files in \(dir.lastPathComponent). Check the folder's permissions (Get Info > Sharing & Permissions)."
        }
        return nil
    }

    /// iCloud Drive file that's only in the cloud ("Optimize Mac Storage")
    static func isCloudOnly(_ u: URL) -> Bool {
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return false }
        return v.ubiquitousItemDownloadingStatus != .current
    }

    /// Longest file name most drives allow is 255 bytes; leave room for ".en.forced.srt" style suffixes
    static func fitFileName(_ base: String, maxBytes: Int = 220) -> String {
        guard base.utf8.count > maxBytes else { return base }
        var out = ""
        for ch in base {
            if (out + String(ch)).utf8.count > maxBytes { break }
            out.append(ch)
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: " -._"))
    }

    // MARK: Trash on drives without one

    /// Moves to the Trash; on network shares and drives with no Trash, into "_NeatFlix Trash" (the app's name) at the top of
    /// that drive instead (Undo still works, and you empty it yourself). Returns where it went.
    static func trashOrSetAside(_ u: URL) throws -> URL {
        let fm = FileManager.default
        var out: NSURL?
        do {
            try fm.trashItem(at: u, resultingItemURL: &out)
            if let t = out as URL? { return t }
            return u
        } catch {
            let root = (try? u.resourceValues(forKeys: [.volumeURLKey]).volume) ?? u.deletingLastPathComponent()
            let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
            let dir = root.appendingPathComponent(trashFolderName, isDirectory: true).appendingPathComponent(day, isDirectory: true)
            guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { throw error }
            var dest = dir.appendingPathComponent(u.lastPathComponent)
            var k = 2
            while fm.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent(u.deletingPathExtension().lastPathComponent + " \(k)").appendingPathExtension(u.pathExtension)
                k += 1
            }
            try fm.moveItem(at: u, to: dest)
            AppLog.write("No Trash on \(volumeName(u)); set aside in \(dest.path)")
            return dest
        }
    }

    static let trashFolderName = "_\(appName) Trash"
    /// Set-aside folders from this and earlier names of the app, skipped when scanning for videos
    static let trashFolderNames: Set<String> = [trashFolderName, "_Marquee Trash"]

    // MARK: Report privacy

    /// "/Volumes/Media/Movies/Secret Film (2020)/Secret Film (2020).mkv" -> "…/[folder]/[file].mkv"
    static func anonymize(_ text: String, paths: [URL]) -> String {
        var t = text
        var n = 0
        for u in paths.sorted(by: { $0.path.count > $1.path.count }) {
            n += 1
            let folder = u.deletingLastPathComponent().path
            t = t.replacingOccurrences(of: u.path, with: "[file \(n)].\(u.pathExtension)")
            t = t.replacingOccurrences(of: u.deletingPathExtension().lastPathComponent, with: "[file \(n)]")
            t = t.replacingOccurrences(of: folder, with: "[folder \(n)]")
        }
        t = t.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return t
    }
}

extension AppModel {
    /// Keeps the Mac from idle-sleeping while a job runs (the screen may still turn off)
    func updateKeepAwake() {
        if busy, sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                  reason: "\(appName) is remuxing, transcoding or moving files")
        } else if !busy, let a = sleepActivity {
            ProcessInfo.processInfo.endActivity(a)
            sleepActivity = nil
        }
    }

    /// Things in a file name that often mean the match needs a second look
    func matchWarnings(_ item: MediaItem) -> [String] {
        var w: [String] = []
        let name = item.url.deletingPathExtension().lastPathComponent
        if !item.matchNote.isEmpty { w.append("Matched indirectly (\(item.matchNote)); check it's the right one") }
        if let py = item.parsed.year, let my = item.match?.year, abs(py - my) > 1, !item.isEpisode {
            w.append("File says \(py) but the match is from \(my); could be a remake")
        }
        if item.isEpisode {
            if item.parsed.season == 0 { w.append("Season 0 = specials, which TMDB numbers differently from many releases") }
            if item.parsed.episodes.count > 1 { w.append("Multi-episode file (\(item.parsed.episodes.map { "E\($0)" }.joined(separator: "-"))); check the name covers all of them") }
        }
        if name.range(of: #"(19|20)\d{2}[.\- ](0[1-9]|1[0-2])[.\- ](0[1-9]|[12]\d|3[01])"#, options: .regularExpression) != nil {
            w.append("Date-based episode name (daily show); episode numbers may not line up")
        }
        if !item.isEpisode, name.range(of: #"(?i)\b(ep?|episode)?\s?-?\s?\d{3,4}\b(?!p)"#, options: .regularExpression) != nil,
           item.parsed.year == nil {
            w.append("Looks like an episode number without a season (anime absolute numbering?); matched as a movie")
        }
        return w
    }
}
