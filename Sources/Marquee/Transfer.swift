import Foundation
import AppKit
import Darwin

/// Bytes copied so far, shared between the copy thread and the progress readout
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var finished: Int64 = 0
    private var current: Int64 = 0
    private var stop = false

    func setCurrent(_ v: Int64) { lock.lock(); current = v; lock.unlock() }
    func fileDone(_ size: Int64) { lock.lock(); finished += size; current = 0; lock.unlock() }
    var copied: Int64 { lock.lock(); defer { lock.unlock() }; return finished + current }
    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stop }
        set { lock.lock(); stop = newValue; lock.unlock() }
    }
}

// copyfile(3) constants (plain values, since the header macros don't all import into Swift)
private let kCopyAll: copyfile_flags_t = 0b1111              // ACL | STAT | XATTR | DATA (keeps Finder icons and tags)
private let kCopyRecursive: copyfile_flags_t = 1 << 15
private let kStateStatusCB: UInt32 = 6
private let kStateStatusCtx: UInt32 = 7
private let kStateCopied: UInt32 = 8
private let kWhatRecurseFile: Int32 = 1
private let kWhatCopyData: Int32 = 4
private let kStageFinish: Int32 = 2
private let kStageProgress: Int32 = 4
private let kContinue: Int32 = 0
private let kQuit: Int32 = 2

private let copyStatus: copyfile_callback_t = { what, stage, state, src, _, ctx in
    guard let ctx else { return kContinue }
    let p = Unmanaged<TransferProgress>.fromOpaque(ctx).takeUnretainedValue()
    if p.cancelled { return kQuit }
    if what == kWhatCopyData && stage == kStageProgress {
        var copied: off_t = 0
        if copyfile_state_get(state, kStateCopied, &copied) == 0 { p.setCurrent(Int64(copied)) }
    } else if what == kWhatRecurseFile && stage == kStageFinish, let src {
        var st = stat()
        if stat(src, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG { p.fileDone(Int64(st.st_size)) }
    }
    return kContinue
}

enum Transfer {
    /// True when both paths are on the same volume, so a move is an instant rename
    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        var existing = b
        while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
            existing = existing.deletingLastPathComponent()
        }
        let va = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let vb = try? existing.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let va, let vb else { return false }
        return va.isEqual(vb)
    }

    /// Lower-case file system name of the drive holding `u` (or its nearest existing folder): apfs, hfs, exfat, msdos, smbfs…
    static func volumeFormat(_ u: URL) -> String {
        var existing = u
        while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
            existing = existing.deletingLastPathComponent()
        }
        // statfs works on every macOS version (the URL resource key needs 13.3+)
        var fs = statfs()
        guard statfs(existing.path, &fs) == 0 else { return "" }
        let name = withUnsafeBytes(of: fs.f_fstypename) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return name.lowercased()
    }

    /// exFAT/FAT/NTFS/NFS/WebDAV can't hold Finder icons natively; macOS fakes it with "._" clutter files.
    /// SMB is left alone since most NAS boxes (Synology, QNAP, macOS sharing) store them properly.
    static func keepsFinderIcons(_ u: URL) -> Bool {
        !["exfat", "msdos", "ntfs", "nfs", "webdav", "fusefs", "ufsd_ntfs", "tuxera_ntfs"].contains(volumeFormat(u))
    }

    static func totalSize(_ u: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        let e = fm.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let f = e?.nextObject() as? URL {
            if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
        return total
    }

    /// Copies a file or folder to another drive with progress, then removes the original.
    /// Returns nil on success or a reason. A partial copy is removed if anything goes wrong.
    static func moveAcrossVolumes(_ from: URL, _ to: URL, progress: TransferProgress) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: from.path, isDirectory: &isDir) else { return "\(from.lastPathComponent) is gone" }
        guard !fm.fileExists(atPath: to.path) else { return "\(to.lastPathComponent) already exists there" }
        if let why = Safety.writeProblem(to.deletingLastPathComponent()) ?? Safety.spaceProblem(need: totalSize(from), at: to.deletingLastPathComponent()) {
            return why
        }
        // If the Mac sleeps, crashes or the drive is unplugged mid-copy, the partial copy is cleaned up next launch
        Safety.trackTemp(to.path)
        guard let state = copyfile_state_alloc() else { return "couldn't start the copy" }
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, kStateStatusCB, unsafeBitCast(copyStatus, to: UnsafeRawPointer.self))
        copyfile_state_set(state, kStateStatusCtx, Unmanaged.passUnretained(progress).toOpaque())
        // On drives that can't hold Finder icons/tags, copy just data + dates so no "._" files appear
        let what: copyfile_flags_t = keepsFinderIcons(to) ? kCopyAll : 0b1010     // STAT | DATA
        let flags = what | (isDir.boolValue ? kCopyRecursive : 0)
        let rc = copyfile(from.path, to.path, state, flags)
        if rc != 0 {
            let reason = progress.cancelled ? "stopped" : String(cString: strerror(errno))
            try? fm.removeItem(at: to)
            Safety.untrackTemp(to.path)
            return reason
        }
        // Only remove the original once the copy has the same size
        if totalSize(to) < totalSize(from) {
            try? fm.removeItem(at: to)
            Safety.untrackTemp(to.path)
            return "the copy came out smaller than the original, so the original was kept"
        }
        // The copy is complete: stop treating it as a leftover before the original goes
        Safety.untrackTemp(to.path)
        do { try fm.removeItem(at: from) }
        catch { AppLog.write("Copied \(from.path) to \(to.path), but couldn't remove the original: \(error.localizedDescription)") }
        return nil
    }
}

enum LibraryConflict {
    case replace, skip, stop
    case redirect(URL)
}

extension AppModel {
    /// Moves within a drive are instant; across drives the file is copied with a live % and MB/s readout.
    func transfer(_ from: URL, _ to: URL, id: UUID) async -> String? {
        if Transfer.sameVolume(from, to) {
            return await Task.detached {
                do { try FileManager.default.moveItem(at: from, to: to); return nil }
                catch { return error.localizedDescription }
            }.value
        }
        let total = await Task.detached { Transfer.totalSize(from) }.value
        let progress = TransferProgress()
        let name = from.lastPathComponent
        let ticker = Task { @MainActor [weak self] in
            var lastBytes: Int64 = 0
            var lastTime = Date()
            var speed = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                // A tick that wakes after the move finished must not overwrite the "done" status
                guard !Task.isCancelled, let self else { return }
                if self.cancelRequested { progress.cancelled = true }
                let now = Date(), bytes = progress.copied
                let instant = Double(bytes - lastBytes) / max(now.timeIntervalSince(lastTime), 0.05) / 1_000_000
                speed = speed == 0 ? instant : speed * 0.6 + instant * 0.4      // smoothed so the number doesn't jump around
                lastBytes = bytes; lastTime = now
                let pct = total > 0 ? min(100, Int(Double(bytes) / Double(total) * 100)) : 0
                let text = String(format: "Moving to library… %d%% · %.0f MB/s", pct, max(speed, 0))
                self.update(id) { $0.status = .working(text) }
                self.status = "Moving \(name) (\(formatBytes(UInt64(max(bytes, 0)))) of \(formatBytes(UInt64(total)))) · " + String(format: "%.0f MB/s", max(speed, 0))
            }
        }
        let err = await Task.detached { Transfer.moveAcrossVolumes(from, to, progress: progress) }.value
        ticker.cancel()
        await ticker.value
        return err
    }

    /// Asks what to do when a file is already in the library. "Do the same for the rest" remembers the choice
    /// for this run (except Choose Another Folder, which is asked each time).
    func resolveConflict(_ clashes: [URL], in dest: URL, incoming: [URL]) -> LibraryConflict {
        if let remembered = conflictPolicy { return remembered }
        func info(_ u: URL) -> String {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = formatBytes(UInt64(v?.fileSize ?? 0))
            let date = v?.contentModificationDate.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "?"
            return "\(size), modified \(date)"
        }
        let first = clashes[0]
        let alert = NSAlert()
        alert.messageText = "“\(first.lastPathComponent)” is already in your library"
        var text = "In: \(dest.path)\n\nIn the library: \(info(first))"
        if let mine = incoming.first(where: { $0.lastPathComponent == first.lastPathComponent }) {
            text += "\nThis one: \(info(mine))"
        }
        if clashes.count > 1 { text += "\n\n\(clashes.count - 1) more of its files (subtitles, art) also clash." }
        text += "\n\nReplace sends the library's copy to the Trash, so it can be undone."
        alert.informativeText = text
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Choose Another Folder…")
        alert.addButton(withTitle: "Stop")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do the same for the rest"
        let choice: LibraryConflict
        switch alert.runModal() {
        case .alertFirstButtonReturn: choice = .replace
        case .alertSecondButtonReturn: choice = .skip
        case .alertThirdButtonReturn:
            let p = NSOpenPanel()
            p.canChooseFiles = false
            p.canChooseDirectories = true
            p.canCreateDirectories = true
            p.prompt = "Put It Here"
            p.message = "Choose a folder to put \(first.deletingPathExtension().lastPathComponent) in instead"
            p.directoryURL = dest.deletingLastPathComponent()
            guard p.runModal() == .OK, let u = p.url else { return .skip }
            return .redirect(u)
        default: choice = .stop
        }
        if alert.suppressionButton?.state == .on { conflictPolicy = choice }
        return choice
    }
}
