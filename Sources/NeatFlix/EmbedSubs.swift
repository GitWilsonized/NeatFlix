import Foundation
import AppKit

extension AppModel {
    /// Actions > Embed Subtitles: puts the ticked subtitle files into the video as tracks and changes nothing else
    /// (same container, every existing track copied as-is). The old file and the subtitle files go to the Trash, so Cmd+Z restores them.
    func embedSubtitles(_ only: [UUID]? = nil) {
        guard ffmpegFound else { status = "ffmpeg not found. Install it with: brew install ffmpeg"; return }
        let ids = (only ?? targets).filter { id in
            guard let it = items.first(where: { $0.id == id }) else { return false }
            return it.info != nil && (it.externalSubs.contains(where: \.include) || hasSupWork(it, container: "same"))
        }
        guard !ids.isEmpty, !busy else {
            status = "No subtitle files to embed. Tick them under Subtitles > Carry Over, or use Find Subtitles first."
            return
        }
        busy = true
        cancelRequested = false
        beginUndo("Embed Subtitles")
        Task {
            defer { endUndo(); busy = false }
            let r = await embedItems(ids)
            var msg = "Embedded \(r.subs) subtitle file\(r.subs == 1 ? "" : "s") into \(r.ok) video\(r.ok == 1 ? "" : "s")"
            if r.failed > 0 { msg += ", \(r.failed) failed (see Why Did It Fail?)" }
            status = cancelRequested ? "Stopped." : msg + "."
        }
    }

    /// The embedding itself, for Embed Subtitles and for subtitles downloaded by hand (the caller handles busy and Undo)
    func embedItems(_ ids: [UUID]) async -> (ok: Int, failed: Int, subs: Int) {
        var ok = 0, failed = 0, subs = 0
        for id in ids {
            if cancelRequested { break }
            if let n = await embedOne(id) { ok += 1; subs += n } else { failed += 1 }
        }
        return (ok, failed, subs)
    }

    /// "Embed subtitle files" and "Trash subtitle files once they're embedded" are both on: a subtitle downloaded
    /// by hand (Search, Find Subtitles) goes straight into the video too, so no .srt is left beside it or carried
    /// into the library. Run All doesn't need this, its Remux step embeds them.
    var embedsDownloads: Bool { ffmpegFound && embedSidecarSubs && trashEmbeddedSubs }

    /// Videos among ids with ticked subtitle files waiting to go in
    func idsWithSubsToEmbed(_ ids: [UUID]) -> [UUID] {
        ids.filter { id in items.first(where: { $0.id == id }).map { $0.info != nil && $0.externalSubs.contains(where: \.include) } ?? false }
    }

    private func embedOne(_ id: UUID) async -> Int? {
        guard let item = items.first(where: { $0.id == id }), let info = item.info else { return nil }
        let fm = FileManager.default
        let src = item.url
        let ext = src.pathExtension.lowercased()
        let mp4 = ext != "mkv" && ext != "webm"
        let outExt = ext == "webm" ? "mkv" : (mp4 ? (ext == "m4v" ? "m4v" : "mp4") : "mkv")
        let output = src.deletingPathExtension().appendingPathExtension(outExt)
        let temp = src.deletingLastPathComponent().appendingPathComponent(".\(src.deletingPathExtension().lastPathComponent).marquee-tmp.\(outExt)")

        // Same clean-up as Convert: UTF-8 copies, ads removed
        var subsIn: [ExternalSub] = []
        for s in item.externalSubs where s.include && fm.fileExists(atPath: s.path) {
            var path = Sidecars.utf8Copy(of: s.path, language: threeLetter(s.language))
            if let synced = await syncedSubtitleCopy(path, item: item, id: id) { path = synced }
            if cleanSubAds, let cleaned = cleanedSubtitleCopy(path, duration: info.duration) { path = cleaned }
            subsIn.append(ExternalSub(path: path, language: s.language, include: true, forced: s.forced, sdh: s.sdh, label: s.label))
        }
        // .sup picture subtitles beside an MP4: read to text and embedded, or dropped (SupSidecars.swift)
        var supTrash: [URL] = []
        if mp4 {
            var textLangs = Set(info.streams.filter { $0.type == "subtitle" && $0.isTextSubtitle && !$0.isForced }.map { threeLetter($0.language) })
            textLangs.formUnion(subsIn.filter { !$0.forced }.map { threeLetter($0.language) })
            let sup = await absorbSupSidecars(for: src, textLangs: textLangs, duration: info.duration, id: id)
            if cancelRequested { update(id) { $0.status = .error("Cancelled") }; return nil }
            subsIn += sup.subs
            supTrash = sup.trash
        }
        if subsIn.isEmpty {
            // Nothing to add, but .sup files that aren't needed still go
            if trashEmbeddedSubs && !supTrash.isEmpty {
                for u in supTrash { tryTrashRecorded(u) }
                AppLog.write("Trashed picture subtitle files not needed: " + supTrash.map(\.lastPathComponent).joined(separator: ", "))
                update(id) { $0.status = .done("Removed \(supTrash.count) unneeded .sup file\(supTrash.count == 1 ? "" : "s")") }
            }
            return 0
        }

        // Every existing track copied in order; data tracks (timecode etc.) are left out since MP4 can't always rewrite them.
        // With one subtitle per language, a track in the same language (and forced or not) is replaced by the new
        // file: a subtitle downloaded or added by hand is there because the old one was wrong.
        let incoming = Set(subsIn.map { "\(threeLetter($0.language))|\($0.forced)" })
        let keep = info.streams.filter { s in
            guard ["video", "audio", "subtitle", "attachment"].contains(s.type) else { return false }
            if onePerLanguageSubs && s.type == "subtitle" && incoming.contains("\(threeLetter(s.language))|\(s.isForced)") { return false }
            return true
        }
        var a = ["-hide_banner", "-nostdin", "-y", "-i", src.path]
        for s in subsIn { a += ["-i", s.path] }
        for s in keep { a += ["-map", "0:\(s.index)"] }
        for i in subsIn.indices { a += ["-map", "\(i + 1):0"] }
        a += ["-c", "copy"]
        // MKV's existing mov_text can't stay mov_text
        for (n, s) in keep.enumerated() where !mp4 && (s.codec == "mov_text" || s.codec == "tx3g") { a += ["-c:\(n)", "srt"] }
        // A forced track that was never flagged (guessed from its name or how few lines it has) gets the flag now
        for (n, s) in keep.enumerated() where s.type == "subtitle" && s.forcedGuessed {
            a += ["-disposition:\(n)", "forced", "-metadata:s:\(n)", "title=Forced"]
            if mp4 { a += ["-metadata:s:\(n)", "handler_name=Forced"] }
        }
        for (i, s) in subsIn.enumerated() {
            let n = keep.count + i
            let isASS = s.path.lowercased().hasSuffix(".ass") || s.path.lowercased().hasSuffix(".ssa")
            a += ["-c:\(n)", mp4 ? "mov_text" : (isASS ? "copy" : "srt")]
            a += ["-metadata:s:\(n)", "language=\(threeLetter(s.language))"]
            let title = [s.label, s.forced ? "Forced" : nil, s.sdh ? "SDH" : nil].compactMap { $0 }.joined(separator: " ")
            if !title.isEmpty {
                a += ["-metadata:s:\(n)", "title=\(title)"]
                if mp4 { a += ["-metadata:s:\(n)", "handler_name=\(title)"] }
            }
            a += ["-disposition:\(n)", s.forced ? "forced" : (s.sdh ? "hearing_impaired" : "0")]
        }
        a += ["-map_metadata", "0", "-map_chapters", "0"]
        if mp4 { a += ["-movflags", "+faststart"] }
        a += ["-progress", "pipe:1", "-nostats", temp.path]

        update(id) { $0.status = .working("Embedding subtitles…"); $0.failure = nil }
        AppLog.write("Embed subtitles \(src.path)\n    ffmpeg \(a.joined(separator: " "))")
        let (code, errText) = await runFFmpeg(a, duration: info.duration, id: id)
        guard code == 0 else {
            try? fm.removeItem(at: temp)
            let tail = errText.split(whereSeparator: \.isNewline).suffix(20).joined(separator: "\n")
            AppLog.write("Embed FAILED \(item.fileName)\n" + tail)
            update(id) {
                $0.status = .error(cancelRequested ? "Cancelled" : "Couldn't embed the subtitles")
                $0.failure = Failure(step: "Embed Subtitles", summary: "ffmpeg couldn't add the subtitle files to this video.",
                                     advice: "Check the subtitle file opens in a text editor and isn't empty. The details are below and in the Log.", detail: tail)
            }
            return nil
        }
        let outInfo = await Probe.run(ffprobe: ffprobePath, url: temp)
        if let x = info.duration, let y = outInfo?.duration, abs(x - y) > 2 {
            try? fm.removeItem(at: temp)
            update(id) { $0.status = .error("Output length didn't match; original kept") }
            return nil
        }
        do {
            try trashRecorded(src)
            try fm.moveItem(at: temp, to: output)
            record(.created(output))
        } catch {
            AppLog.write("Embed FAILED placing \(item.fileName): \(error.localizedDescription)")
            update(id) { $0.status = .error("Embedded, but couldn't place the file") }
            return nil
        }
        // Keep the poster icon the original had
        if setFinderIcon, let path = item.posterPath, let url = try? await Artwork.image(path), let img = NSImage(contentsOf: url) {
            _ = setIconRecorded(Artwork.squareIcon(from: img), for: output)
        }

        let embedded = item.externalSubs.filter(\.include).map(\.path)
        if trashEmbeddedSubs && !supTrash.isEmpty {
            for u in supTrash { tryTrashRecorded(u) }
            AppLog.write("Trashed picture subtitle files now inside \(output.lastPathComponent) or not needed: " + supTrash.map(\.lastPathComponent).joined(separator: ", "))
        }
        if trashEmbeddedSubs {
            var folders = Set<URL>()
            for p in embedded {
                let u = URL(fileURLWithPath: p)
                tryTrashRecorded(u)
                if u.deletingLastPathComponent() != output.deletingLastPathComponent() { folders.insert(u.deletingLastPathComponent()) }
            }
            for f in folders where ((try? fm.contentsOfDirectory(atPath: f.path))?.filter { !$0.hasPrefix(".") } ?? ["?"]).isEmpty {
                tryTrashRecorded(f)
            }
        }
        AppLog.write("Embed OK \(output.lastPathComponent): \(subsIn.count) subtitle file(s)")
        let n = subsIn.count
        update(id) {
            $0.url = output
            $0.info = outInfo
            $0.trackSelection = nil
            $0.externalSubs = AppModel.refreshedSidecars(old: $0.externalSubs, for: output, forceOff: Set(embedded))
            $0.status = .done("Embedded \(n) subtitle\(n == 1 ? "" : "s")")
            $0.iconVersion += 1
        }
        return n
    }
}
