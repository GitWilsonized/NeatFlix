import Foundation

/// Watches a downloads folder and runs Run All on new videos once they've finished downloading.
/// "Finished" = the file's size hasn't changed between two looks, nothing in its folder changed for the settle time
/// (Settings > Library), it isn't a partial download (.part, .crdownload…), no app has it open for writing,
/// and (optionally) its .sfv checksum and last seconds check out.
extension AppModel {
    static let partialExtensions: Set<String> = ["part", "!qb", "!ut", "crdownload", "download", "tmp", "az!", "partial"]

    /// Download clients' work folders (incomplete/, _UNPACK_…, _FAILED_…)
    nonisolated static func inUnfinishedFolder(_ u: URL) -> Bool {
        u.pathComponents.contains { c in
            let l = c.lowercased()
            return l == "incomplete" || l == ".incomplete" || l == "temp" || l.hasPrefix("_unpack_") || l.hasPrefix("_failed_")
        }
    }

    /// True when the last 1 MB is all zeros: a pre-allocated file that's still downloading
    nonisolated static func endsInZeros(_ u: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: u) else { return true }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 2_000_000 else { return false }
        try? fh.seek(toOffset: size - 1_048_576)
        guard let tail = try? fh.read(upToCount: 1_048_576), !tail.isEmpty else { return true }
        return !tail.contains { $0 != 0 }
    }

    func restartWatcher() {
        watcherTask?.cancel()
        watcherTask = nil
        guard watchEnabled, !watchFolderPath.isEmpty else { watchNote = ""; return }
        let folder = URL(fileURLWithPath: watchFolderPath)
        let interval = UInt64(max(10, watchInterval))
        AppLog.write("Watching \(folder.path) for finished downloads (every \(interval) s)")
        watcherTask = Task { [weak self] in
            var sizes: [String: Int64] = [:]
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.watchTick(folder, sizes: &sizes)
            }
        }
    }

    private var watchProcessed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "watchProcessed") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(800)), forKey: "watchProcessed") }
    }

    /// Settings > Library > Forget Processed Downloads: lets files already handled be picked up again
    func forgetWatchProcessed() {
        UserDefaults.standard.removeObject(forKey: "watchProcessed")
        watchVerifyCache = [:]
        status = "Watch folder: processed-file history cleared."
    }

    /// Eye on the header chip
    func toggleWatching() {
        guard !watchFolderPath.isEmpty else { return }
        watchEnabled.toggle()
        status = watchEnabled ? "Watching \(URL(fileURLWithPath: watchFolderPath).lastPathComponent) again."
                              : "Watch folder paused. New downloads won't be processed until you turn it back on."
    }

    /// Actions > Check Watch Folder Now (Ctrl+Cmd+W) and the ⟳ in the header: look right away instead of waiting
    /// for the next check. Every "still downloading" safety check still applies; the size is sampled twice a few
    /// seconds apart instead of across two scheduled checks.
    func checkWatchFolderNow() {
        guard !watchFolderPath.isEmpty else {
            status = "No watch folder chosen. Pick one in Settings > Library."
            return
        }
        guard !busy, runPlan == nil else {
            status = "Busy right now; the watch folder is checked again when this finishes."
            return
        }
        let folder = URL(fileURLWithPath: watchFolderPath)
        status = "Checking \(folder.lastPathComponent) for finished downloads…"
        // Checks that failed before aren't re-run unless the file changed (a repair changes its size or date)
        Task {
            var sizes: [String: Int64] = [:]
            let found = await watchTick(folder, sizes: &sizes, now: true)
            if !found { status = "Watch folder: " + (watchNote.isEmpty ? "nothing new in \(folder.lastPathComponent)." : watchNote + ". Hover the watch chip for each file's reason.") }
            if !watchDetails.isEmpty { AppLog.write("Watch folder check: " + watchDetails.joined(separator: "; ")) }
        }
    }

    /// Why a file isn't ready yet, for the summary
    private enum Wait: String { case downloading = "still downloading", settling = "waiting to settle", open = "open in another app", damaged = "failed a check" }

    @discardableResult
    private func watchTick(_ folder: URL, sizes: inout [String: Int64], now checkNow: Bool = false) async -> Bool {
        guard !busy, runPlan == nil else { return false }       // never interrupt a running job or an open preview
        // A scheduled check and Check Now landing together would both pick up the same files
        guard !watchTickRunning else { return false }
        watchTickRunning = true
        defer { watchTickRunning = false }
        await sweepWatchFolderLeftovers(folder)
        let fm = FileManager.default
        let listed = Set(items.map(\.url.path))
        let done = watchProcessed
        let minSize = Int64(max(0, watchMinSizeMB)) * 1_000_000
        let settle = TimeInterval(max(10, watchSettle))
        let candidates = AppModel.videos(in: folder).filter {
            !listed.contains($0.path) && !done.contains($0.path) && !AppModel.isSample($0) && !Extras.isExtra($0)
                && !AppModel.inUnfinishedFolder($0)
        }
        func sizeOf(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        // Check Now: take the "before" sample here and wait a moment, instead of relying on the last scheduled check
        if checkNow && !candidates.isEmpty {
            for u in candidates { sizes[u.path] = sizeOf(u) }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
        var ready: [URL] = []
        var waiting: [Wait: Int] = [:]
        var details: [String] = []
        func wait(_ u: URL, _ w: Wait, _ why: String) {
            waiting[w, default: 0] += 1
            details.append("\(u.lastPathComponent): \(why)")
        }
        let clock = Date()
        let root = folder.standardizedFileURL.path
        for u in candidates {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(v?.fileSize ?? 0)
            let before = sizes[u.path]
            sizes[u.path] = size
            guard size >= minSize else { continue }
            // Growing since the last look, or written to recently = still downloading
            if before == nil { wait(u, .downloading, "first look, size checked again next time"); continue }
            if before != size { wait(u, .downloading, "still growing (+\(formatBytes(size - (before ?? 0))) since the last look, now \(formatBytes(size)))"); continue }
            if let mod = v?.contentModificationDate, clock.timeIntervalSince(mod) < settle {
                wait(u, .settling, "written \(Int(clock.timeIntervalSince(mod))) s ago, waiting for \(Int(settle)) s of quiet")
                continue
            }
            // Download apps keep writing other files (and partials) of the same release until all of it is done.
            // Only for files inside their own release folder: loose files in the watch folder itself would otherwise
            // wait on every unrelated download next to them. Sub-folders don't count (their date changes with anything inside).
            let parent = u.deletingLastPathComponent()
            if parent.standardizedFileURL.path != root {
                let siblings = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                           options: [.skipsHiddenFiles])) ?? []
                let busySibling = siblings.first { s in
                    guard s != u, (try? s.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
                    return AppModel.partialExtensions.contains(s.pathExtension.lowercased())
                        || (((try? s.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate).map { clock.timeIntervalSince($0) < settle } ?? false)
                }
                if let s = busySibling { wait(u, .downloading, "\(s.lastPathComponent) in the same folder is still being written"); continue }
            }
            // Apps that reserve the full size up front leave zeros at the end until done
            if AppModel.endsInZeros(u) { wait(u, .downloading, "the end of the file is still empty (space reserved, not downloaded yet)"); continue }
            ready.append(u)
        }
        // Another app still writing to it (browsers, Usenet clients, copies in progress)
        if watchCheckOpen && !ready.isEmpty {
            let open = await AppModel.openForWriting(ready)
            if !open.isEmpty {
                for u in ready where open.contains(u.path) { wait(u, .open, "open for writing in another app") }
                ready.removeAll { open.contains($0.path) }
            }
        }
        // Optional integrity checks, cached per size + date so they run once per finished file
        if (watchVerifySFV || watchVerifyEnd) && !ready.isEmpty {
            var passed: [URL] = []
            // Files that already failed and haven't changed since are skipped without a re-check (verifyDownload's
            // cache). The first file that passes is processed straight away; the rest are checked next time, so a
            // finished film never waits behind slow checks of broken ones.
            for u in ready {
                if !passed.isEmpty { break }
                if await verifyDownload(u) { passed.append(u) } else { wait(u, .damaged, watchVerifyWhy[u.path] ?? "failed a check") }
            }
            ready = passed
        }
        watchDetails = details
        watchNote = waiting.isEmpty ? "" : [Wait.downloading, .settling, .open, .damaged]
            .compactMap { w in waiting[w].map { "\($0) \(w.rawValue)" } }.joined(separator: ", ")
        guard !ready.isEmpty else { return false }

        AppLog.write("Watch folder: \(ready.count) finished download(s): " + ready.map(\.lastPathComponent).joined(separator: ", "))
        var processed = watchProcessed
        processed.formUnion(ready.map(\.path))
        watchProcessed = processed
        add(ready)
        let ids = items.filter { u in ready.contains { $0.path == u.url.path } }.map(\.id)
        guard watchAction == "runAll" else {
            status = "Watch folder: added \(ready.count) finished download\(ready.count == 1 ? "" : "s") to the list."
            return true
        }
        // Wait for track info (add() reads it in the background)
        for _ in 0..<120 where items.contains(where: { ids.contains($0.id) && $0.info == nil }) {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard !ids.isEmpty, !busy else { return true }
        status = "Watch folder: new download finished. Running Run All…"
        unattendedRun = true
        startRunAll(ids)
        // Remember where the files ended up, so renamed/converted results aren't picked up again as "new"
        while busy { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        unattendedRun = false
        processed = watchProcessed
        processed.formUnion(items.filter { ids.contains($0.id) }.map(\.url.path))
        watchProcessed = processed
        return true
    }

    // MARK: Checks

    /// Paths that some process has open with write access (lsof "w"; "u" is left out because some download apps keep
    /// finished files open read/write afterwards, and the size/date/zero checks already cover those)
    nonisolated static func openForWriting(_ urls: [URL]) async -> Set<String> {
        let r = await Shell.run("/usr/sbin/lsof", ["-F", "an", "--"] + urls.map(\.path))
        var out = Set<String>()
        var mode = ""
        for line in String(decoding: r.stdout, as: UTF8.self).split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            if tag == "a" { mode = value }
            else if tag == "n" && mode == "w" { out.insert(value) }
            else if tag == "p" { mode = "" }
        }
        return out
    }

    /// .sfv checksum (when the release has one) and a decode of the last 15 seconds. Results are cached per file
    /// size + date, so a file that fails is tried again only once it changes (e.g. after a repair).
    private func verifyDownload(_ u: URL) async -> Bool {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = "\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        if let c = watchVerifyCache[u.path], c.hasPrefix(key + "|") { return c.hasSuffix("|ok") }
        var ok = true
        var why = ""
        if watchVerifySFV, let expected = AppModel.sfvChecksum(for: u) {
            status = "Watch folder: checking \(u.lastPathComponent) against its .sfv…"
            let actual = await Task.detached(priority: .utility) { AppModel.crc32(of: u) }.value
            if actual != expected {
                ok = false
                why = String(format: "checksum mismatch (expected %08X, got %08X)", expected, actual ?? 0)
            }
        }
        // Checksum manifest: every piece's fingerprint is in it, so a full match is proof the download is done
        var piecesVerified = false
        if ok && watchVerifyPieces && !manifestFolderPath.isEmpty {
            let folder = manifestFolderPath
            if let found = await Task.detached(priority: .utility, operation: { PieceCheck.find(for: u, in: folder) }).value {
                let (t, entry) = found
                status = "Watch folder: checking \(u.lastPathComponent) against its checksum file…"
                // Reads the whole file (a 4K film over USB takes a minute or two), so the status shows how far it is
                let name = u.lastPathComponent
                let model = self
                let r = await Task.detached(priority: .utility) {
                    PieceCheck.verify(u, manifest: t, entry: entry, progress: { p in
                        Task { @MainActor in model.status = "Watch folder: checking \(name) against its checksum file… \(Int(p * 100))%" }
                    })
                }.value
                switch r {
                case .verified:
                    piecesVerified = true
                    AppLog.write("Watch folder: \(u.lastPathComponent) matches its checksum file (\(t.pieceCount) pieces)")
                    await trashBrokenTwin(of: u, manifest: t)
                case .incomplete(let bad, let checked):
                    ok = false
                    why = "\(bad) of \(checked) pieces don't match its checksum file (still downloading or damaged)"
                case .unreadable:
                    ok = false
                    why = "couldn't be read to check it against its checksum file"
                case .noManifest:
                    break
                }
            } else if watchRequireManifest {
                ok = false
                why = "no matching checksum file in \((folder as NSString).lastPathComponent), and only downloads with one are picked up"
            }
        }
        if ok && !piecesVerified && watchVerifyEnd && ffmpegFound {
            // -t 20 caps the decode at 20 s of video: when a file can't seek near its end (no index yet, still being
            // written, or padded with zeros) -sseof starts at the beginning, and without a cap ffmpeg decoded the
            // whole film at full CPU. Two threads and a 2-minute limit keep it a light background check.
            let r = await Shell.run(Shell.find("ffmpeg"), ["-nostdin", "-v", "error", "-threads", "2", "-sseof", "-15", "-i", u.path,
                                                           "-map", "0:v:0", "-t", "20", "-f", "null", "-"], timeout: 120)
            // Timestamp complaints from the null output aren't damage: some WEB-DLs have them at every cut
            let errors = r.stderr.split(separator: "\n").filter {
                !$0.isEmpty && !$0.contains("non monotonically increasing dts") && !$0.hasPrefix("[null @")
            }
            if r.status == -2 {
                // A finished file decodes its last seconds in moments. Taking minutes means ffmpeg couldn't find the
                // end (still downloading, or the client paused), so it counts as not finished. Checked again once
                // the file changes. (Treating a timeout as a pass let half-downloaded films through on 12-23.)
                ok = false
                why = "the end-of-file check took over 2 minutes, which means the download isn't finished yet"
            } else if errors.count > 5 || (r.status != 0 && !errors.isEmpty) {
                ok = false
                why = "the end of the video doesn't play (\(errors.first.map(String.init) ?? "ffmpeg exit \(r.status)"))"
            }
        }
        watchVerifyCache[u.path] = key + (ok ? "|ok" : "|bad")
        if !ok { AppLog.write("Watch folder: skipping \(u.lastPathComponent) for now: \(why)") }
        watchVerifyWhy[u.path] = ok ? nil : why
        return ok
    }

    /// CRC from a .sfv file in the same folder that lists this file (Usenet and scene releases ship one)
    nonisolated static func sfvChecksum(for u: URL) -> UInt32? {
        let dir = u.deletingLastPathComponent()
        let sfvs = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "sfv" }
        let name = u.lastPathComponent.lowercased()
        for sfv in sfvs {
            guard let text = (try? String(contentsOf: sfv, encoding: .utf8)) ?? (try? String(contentsOf: sfv, encoding: .isoLatin1)) else { continue }
            for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix(";") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard let space = t.lastIndex(of: " ") else { continue }
                let file = t[..<space].trimmingCharacters(in: .whitespaces).lowercased()
                let hex = t[t.index(after: space)...]
                if file == name, hex.count == 8, let crc = UInt32(hex, radix: 16) { return crc }
            }
        }
        return nil
    }

    private nonisolated static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// CRC-32 of the whole file, read in 8 MB pieces
    nonisolated static func crc32(of u: URL) -> UInt32? {
        guard let fh = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? fh.close() }
        let table = crcTable
        var crc: UInt32 = 0xFFFFFFFF
        while true {
            let chunk: Data
            do { chunk = try fh.read(upToCount: 8 << 20) ?? Data() } catch { return nil }
            if chunk.isEmpty { break }
            chunk.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                for b in buf { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}
