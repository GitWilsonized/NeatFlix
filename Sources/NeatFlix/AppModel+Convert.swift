import Foundation
import AppKit

// Convert and Transcode: the queue (two at once where it helps), one file's convert with all its checks,
// ffmpeg progress (per file and for the whole queue) and Stop. Split out of AppModel.swift to keep it manageable.

extension AppModel {
    // MARK: Remux / clean

    func convert() {
        guard ffmpegFound else { status = "ffmpeg not found. Install it with: brew install ffmpeg"; return }
        let ids = targets.filter { id in items.first { $0.id == id }?.info != nil }
        guard !ids.isEmpty else { status = "No files with track info to remux."; return }
        busy = true
        cancelRequested = false
        let all = targets
        beginUndo("Remux")
        Task {
            defer { endUndo() }
            await approveSubtitleDownloads(ids, includeMissing: false)
            await convertItems(ids)
            if moveOutOfFolder && !cancelRequested {
                let r = moveUpItems(all)
                if r.moved > 0 { status += " Moved \(r.moved) up out of their folders." }
            }
            busy = false
        }
    }

    /// With MP4 output, files that are already MP4/M4V are skipped (use "Same as source" to re-tag or clean them).
    nonisolated static let mp4Extensions: Set<String> = ["mp4", "m4v"]

    func convertItems(_ ids: [UUID]) async {
        let tc = effectiveTranscode
        if tc.video || tc.audio { await ensureFFmpegCaps() }
        var ok = 0, failed = 0, alreadyMP4 = 0
        var queue: [UUID] = []
        let ownsResume = resumeKind == nil
        resumeBegin("convert", ids)
        defer { if ownsResume { resumeEnd() } }
        // Resumed Run All: files converted before the interruption aren't converted again
        let alreadyConverted = resumeSkipConvert
        resumeSkipConvert = []
        for id in ids {
            if alreadyConverted.contains(id) { continue }
            if remux.container == "mp4", let item = items.first(where: { $0.id == id }),
               AppModel.mp4Extensions.contains(item.ext.lowercased()),
               !item.externalSubs.contains(where: \.include),      // MP4s with subtitle files to embed still get done
               !hasSupWork(item, container: remux.container),       // or .sup files beside them to read or drop
               !transcodeJob(for: item).isActive,                  // and MP4s that get re-encoded
               untaggedAudioLanguage(item) == nil {                // or whose audio needs a language tag
                alreadyMP4 += 1
                // Nothing ticked to embed: subtitle files beside it weren't carried over, so they go
                // (otherwise Move to Library takes them along)
                if trashEmbeddedSubs && embedSidecarSubs && !item.externalSubs.isEmpty {
                    for e in item.externalSubs { tryTrashRecorded(URL(fileURLWithPath: e.path)) }
                    AppLog.write("Trashed subtitle files not carried over (none ticked) for \(item.fileName): "
                                 + item.externalSubs.map(\.name).joined(separator: ", "))
                    update(id) { $0.externalSubs = [] }
                }
                continue
            }
            queue.append(id)
        }
        // Two at once only when they're on different drives; two on one drive just fight over it
        // Re-encodes are limited by the Mac's video encoders, not the drive: two at once only on chips with two
        // (Settings > General). Copy-only converts run two at once when they're on different drives.
        let slots = tc.video ? (parallelTranscodes && AppModel.hasTwoMediaEngines ? 2 : 1) : (parallelJobs ? 2 : 1)
        func volume(_ id: UUID) -> String {
            guard let u = items.first(where: { $0.id == id })?.url else { return "" }
            if let v = (try? u.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier { return "\(v)" }
            return u.pathComponents.prefix(3).joined(separator: "/")
        }
        for id in queue { update(id) { $0.status = .working("Waiting…") } }
        if ownsResume { resumeIDs = queue; resumeSave() }
        batchMedia = Dictionary(uniqueKeysWithValues: queue.map { id in (id, items.first { $0.id == id }?.info?.duration ?? 0) })
        batchProgress = [:]; batchSpeed = [:]; batchETA = ""
        defer { batchMedia = [:]; batchProgress = [:]; batchSpeed = [:]; batchETA = "" }
        await withTaskGroup(of: (UUID, Bool).self) { group in
            var running: [UUID: String] = [:]
            while true {
                while running.count < slots, !cancelRequested,
                      let i = queue.firstIndex(where: { id in tc.video || !running.values.contains(volume(id)) }) {
                    let id = queue.remove(at: i)
                    running[id] = volume(id)
                    group.addTask { @MainActor in (id, await self.convertOne(id)) }
                }
                guard let finished = await group.next() else { break }
                let (id, success) = finished
                running[id] = nil
                batchMedia[id] = nil; batchProgress[id] = nil; batchSpeed[id] = nil
                resumeFinished(id, converted: success)
                updateBatchETA()
                if success { ok += 1 } else { failed += 1 }
                let stopped = cancelRequested
                update(id) { if success { $0.convertAttempts = 0 } else if !stopped { $0.convertAttempts += 1 } }
            }
        }
        for id in queue { update(id) { $0.status = .new } }      // left over after Stop
        recomputeNames()
        var msg = "\(effectiveTranscode.video || effectiveTranscode.audio ? "Done" : "Remuxed"): \(ok) file\(ok == 1 ? "" : "s")"
        if failed > 0 { msg += ", \(failed) failed (Retry is in the Issues column or the right-click menu)" }
        if alreadyMP4 > 0 { msg += ", \(alreadyMP4) already MP4 (skipped)" }
        status = cancelRequested ? "Stopped." : msg + "."
    }

    /// Time left for the whole Convert queue: film still to go divided by how fast the running jobs move
    func updateBatchETA() {
        guard batchMedia.count > 1 || (batchMedia.count == 1 && batchProgress.isEmpty == false && batchSpeed.isEmpty == false) else {
            if !batchETA.isEmpty { batchETA = "" }
            return
        }
        let throughput = batchSpeed.values.reduce(0, +)
        guard throughput > 0 else { return }
        let left = batchMedia.reduce(0.0) { $0 + max(0, $1.value - (batchProgress[$1.key] ?? 0)) }
        let secs = Int(left / throughput)
        let files = batchMedia.count
        let text = "\(files) file\(files == 1 ? "" : "s") left · about \(formatDuration(secs)) to go"
        if text != batchETA { batchETA = text }
    }

    func cancel() {
        cancelRequested = true
        runningProcesses.forEach { $0.terminate() }
    }

    private func convertOne(_ id: UUID) async -> Bool {
        guard let item = items.first(where: { $0.id == id }), let info = item.info else { return false }
        var sel = trackSelection(for: item)
        var options = remux
        options.defaultAudioLang = defaultAudioLang
        if let o = item.containerOverride { options.container = o }
        var extras = RemuxExtras()
        let tc = effectiveTranscode
        if tc.video || tc.audio {
            await ensureFFmpegCaps()
            if tc.video && tc.cropBars && item.crop == nil { await detectCrop(id) }
            let fresh = items.first(where: { $0.id == id }) ?? item
            extras.transcode = transcodeJob(for: fresh)
            for n in extras.transcode.notes { AppLog.write("Transcode \(item.fileName): \(n)") }
        }
        let transcoding = extras.transcode.isActive
        let stepName = transcoding ? "Transcode" : "Remux"
        if options.embedDescription { extras.description = item.summary }
        extras.untaggedAudioLang = untaggedAudioLanguage(item)
        if let path = item.posterPath, options.embedPoster || setFinderIcon {
            extras.poster = try? await Artwork.image(path)
        }
        let posterForIcon = extras.poster
        if !options.embedPoster { extras.poster = nil }
        // ffmpeg needs UTF-8 subtitle files; older ones get a temporary converted copy
        var planItem = item
        for i in planItem.externalSubs.indices where planItem.externalSubs[i].include {
            let original = planItem.externalSubs[i]
            let fixed = Sidecars.utf8Copy(of: original.path, language: threeLetter(original.language))
            if fixed != original.path {
                planItem.externalSubs[i] = ExternalSub(path: fixed, language: original.language, include: true,
                                                       forced: original.forced, sdh: original.sdh, label: original.label)
                AppLog.write("Re-encoded \(original.name) to UTF-8 for embedding")
            }
            // Order matters: re-time first, then strip ads (which renumbers cues), then embed
            if let synced = await syncedSubtitleCopy(planItem.externalSubs[i].path, item: item, id: id) {
                planItem.externalSubs[i] = ExternalSub(path: synced, language: original.language, include: true,
                                                       forced: original.forced, sdh: original.sdh, label: original.label)
            }
            if cleanSubAds, let cleaned = cleanedSubtitleCopy(planItem.externalSubs[i].path, duration: info.duration) {
                planItem.externalSubs[i] = ExternalSub(path: cleaned, language: original.language, include: true,
                                                       forced: original.forced, sdh: original.sdh, label: original.label)
            }
        }
        // Text first: use a text subtitle (in the file, beside it, or downloaded) instead of reading pictures (OCR)
        if Remuxer.outputExtension(for: item.url, container: options.container) != "mkv" {
            await replaceImageSubs(item, info: info, sel: &sel, planItem: &planItem, id: id,
                                   codecs: ["hdmv_pgs_subtitle", "dvd_subtitle"], allowDownload: true)
            if cancelRequested { update(id) { $0.status = .error("Cancelled") }; return false }
        }
        // PGS picture subtitles read to text so they go inside the MP4 (no .sup beside it, original no longer needed)
        if ocrImageSubs && Remuxer.outputExtension(for: item.url, container: options.container) != "mkv" {
            let pgs = info.streams.filter { $0.type == "subtitle" && $0.codec == "hdmv_pgs_subtitle" && sel.contains($0.index) }
            if !pgs.isEmpty {
                let srts = await ocrImageSubtitles(item, streams: pgs, id: id)
                if cancelRequested {
                    update(id) { $0.status = .error("Cancelled") }
                    for path in srts.values { try? FileManager.default.removeItem(atPath: path) }
                    return false
                }
                for s in pgs {
                    guard let path = srts[s.index] else { continue }
                    var e = ExternalSub(path: path, language: s.language, include: true, forced: s.isForced, sdh: s.isHearingImpaired)
                    if cleanSubAds, let cleaned = cleanedSubtitleCopy(path, duration: info.duration) {
                        e = ExternalSub(path: cleaned, language: s.language, include: true, forced: s.isForced, sdh: s.isHearingImpaired)
                    }
                    planItem.externalSubs.append(e)
                    sel.remove(s.index)
                }
            }
        }
        // VobSub (DVD) pictures can't go in MP4: use a text subtitle in the same language instead (on hand or downloaded)
        if Remuxer.outputExtension(for: item.url, container: options.container) != "mkv" {
            await replaceImageSubs(item, info: info, sel: &sel, planItem: &planItem, id: id,
                                   codecs: ["dvd_subtitle"], allowDownload: false)
            if cancelRequested { update(id) { $0.status = .error("Cancelled") }; return false }
            // Picture subtitles still left have no text version anywhere. Rather than keep the whole original
            // for them, leave them out (unless they're being saved as .sup)
            if dropUnreadableImageSubs {
                let left = info.streams.filter { $0.type == "subtitle" && !$0.isTextSubtitle && sel.contains($0.index)
                    && !(options.extractImageSubs && $0.codec == "hdmv_pgs_subtitle") }
                if !left.isEmpty {
                    for s in left { sel.remove(s.index) }
                    AppLog.write("Left out picture subtitles with no text version in \(item.fileName): "
                                 + left.map { "#\($0.index) \(threeLetter($0.language))\($0.isForced ? " forced" : "") \($0.codec == "dvd_subtitle" ? "VobSub" : "PGS")" }.joined(separator: ", ")
                                 + ", so the original can go")
                }
            }
        }
        // Loose .sup files beside the video: read to text and embedded, or dropped (SupSidecars.swift)
        var supTrash: [URL] = []
        if Remuxer.outputExtension(for: item.url, container: options.container) != "mkv" {
            var textLangs = Set(info.streams.filter { $0.type == "subtitle" && $0.isTextSubtitle && !$0.isForced && sel.contains($0.index) }
                .map { threeLetter($0.language) })
            textLangs.formUnion(planItem.externalSubs.filter { $0.include && !$0.forced }.map { threeLetter($0.language) })
            let sup = await absorbSupSidecars(for: item.url, textLangs: textLangs, duration: info.duration, id: id)
            if cancelRequested { update(id) { $0.status = .error("Cancelled") }; return false }
            planItem.externalSubs += sup.subs
            supTrash = sup.trash
        }
        var plan = Remuxer.plan(item: planItem, info: info, selection: sel, options: options, extras: extras, dropIncompatible: false)
        // Read-only (NTFS) or full drive: say so before ffmpeg runs for minutes and fails
        let outDir = plan.tempOutput.deletingLastPathComponent()
        if let why = Safety.writeProblem(outDir) ?? Safety.spaceProblem(need: Int64(Double(info.size) * 1.05), at: outDir) {
            let f = Failure(step: stepName, summary: why, advice: "Free up space or pick another drive, then try again.", detail: outDir.path, fix: .showInFinder)
            AppLog.write("\(stepName) skipped \(item.fileName): \(why)")
            update(id) { $0.status = .error(why); $0.failure = f }
            return false
        }
        Safety.trackTemp(plan.tempOutput.path)
        defer { Safety.untrackTemp(plan.tempOutput.path) }

        let verb = extras.transcode.videoArgs.isEmpty ? "Remuxing (copying tracks)" : "Transcoding"
        update(id) { $0.status = .working("\(verb)…"); $0.failure = nil }
        AppLog.write("\(stepName) \(item.url.path) -> \(plan.output.lastPathComponent)\n    ffmpeg \(plan.args.joined(separator: " "))")
        var (code, errText) = await runFFmpeg(plan.args, duration: info.duration, id: id, label: verb)
        if code != 0 && !cancelRequested && extras.transcode.usesGPU {
            // The all-on-GPU path can refuse some files; try once more decoding and scaling the ordinary way
            AppLog.write("Transcode \(item.fileName): media-engine pipeline failed, retrying without it\n" + errText.suffix(800))
            extras.transcode = transcodeJob(for: items.first(where: { $0.id == id }) ?? item, allowGPU: false)
            plan = Remuxer.plan(item: planItem, info: info, selection: sel, options: options, extras: extras, dropIncompatible: false)
            (code, errText) = await runFFmpeg(plan.args, duration: info.duration, id: id, label: verb)
        }
        if code != 0 && !cancelRequested && Remuxer.outputExtension(for: item.url, container: options.container) != "mkv" {
            // Some audio formats can't be stored in MP4 at all; retry keeping only the compatible copy
            plan = Remuxer.plan(item: planItem, info: info, selection: sel, options: options, extras: extras, dropIncompatible: true)
            if plan.droppedIncompatible {
                (code, errText) = await runFFmpeg(plan.args, duration: info.duration, id: id, label: verb)
            }
        }
        let fm = FileManager.default
        var keptForSubs = false
        if code != 0 {
            try? fm.removeItem(at: plan.tempOutput)
            let tail = errText.split(whereSeparator: \.isNewline).suffix(25).joined(separator: "\n")
            let (summary, advice) = Explain.ffmpeg(cancelRequested ? "cancelled" : errText, item: item, container: options.container)
            let f = Failure(step: stepName, summary: summary, advice: advice, detail: tail, fix: Explain.fix(errText))
            AppLog.write("\(stepName) FAILED \(item.fileName): \(summary)\n" + tail)
            update(id) {
                $0.status = cancelRequested ? .error("Cancelled") : .error(summary)
                $0.failure = f
            }
            return false
        }

        // Check the result before touching the original
        update(id) { $0.status = .working("Checking the new file…") }
        let outInfo = await Probe.run(ffprobe: ffprobePath, url: plan.tempOutput)
        var lengthMismatch = false
        if let a = info.duration, let b = outInfo?.duration, abs(a - b) > 2 {
            // MKV's overall length is its longest track. A dropped audio or subtitle
            // track can run past the picture, so check the original's video track too.
            if let v = await videoTrackDuration(item.url, near: a), abs(v - b) <= 2 {
                AppLog.write(String(format: "Length check %@: container %.1f s, video track %.1f s, new file %.1f s (a dropped track ran longer), OK", item.fileName, a, v, b))
            } else {
                lengthMismatch = true
            }
        }
        if lengthMismatch, let a = info.duration, let b = outInfo?.duration {
            try? fm.removeItem(at: plan.tempOutput)
            let f = Failure(step: stepName,
                            summary: "The new file came out a different length from the original, so \(appName) threw it away and kept the original.",
                            advice: "This usually means the original is damaged near the end. Check it plays all the way through.",
                            detail: String(format: "Original %.1f s, new file %.1f s", a, b), fix: .redownload)
            AppLog.write("\(stepName) FAILED \(item.fileName): length mismatch \(a) vs \(b)")
            update(id) { $0.status = .error("Output length didn't match; original kept"); $0.failure = f }
            return false
        }

        // A re-encode that came out bigger than the original isn't worth keeping
        if !extras.transcode.videoArgs.isEmpty, let newSize = (try? plan.tempOutput.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           info.size > 0, Int64(newSize) >= info.size {
            try? fm.removeItem(at: plan.tempOutput)
            let f = Failure(step: stepName,
                            summary: "Re-encoding made the file bigger (\(formatBytes(Int64(newSize))) vs \(formatBytes(info.size))), so \(appName) threw it away and kept the original.",
                            advice: "Lower the target size or quality in Transcode, or pick a smaller resolution. Already well-compressed files don't shrink much.",
                            detail: "", fix: .report)
            AppLog.write("Transcode discarded \(item.fileName): output \(newSize) bytes >= original \(info.size)")
            update(id) { $0.status = .error("Re-encode came out bigger; original kept"); $0.failure = f }
            return false
        }

        for job in plan.sidecarJobs {
            let existed = job.last.map { fm.fileExists(atPath: $0) } ?? true
            _ = await Shell.run(ffmpegPath, job)
            if !existed, let out = job.last, fm.fileExists(atPath: out) { record(.created(URL(fileURLWithPath: out))) }
        }

        var originalGone = false
        do {
            let replacing = plan.output.path == item.url.path
            let isMKV = item.url.pathExtension.lowercased() == "mkv"
            // Picture subtitles (PGS/VobSub) that MP4 can't hold and that weren't saved as .sup only exist in the
            // original, so it's kept rather than trashed
            let lostImageSubs = !replacing && Remuxer.outputExtension(for: item.url, container: options.container) != "mkv"
                && !options.extractImageSubs
                && info.streams.contains { $0.type == "subtitle" && !$0.isTextSubtitle && sel.contains($0.index) }
            let trashIt = trashesOriginal(isMKV: isMKV, transcoded: transcoding, options: options)
            if lostImageSubs && trashIt {
                keptForSubs = true
                AppLog.write("Kept original \(item.fileName): it has picture subtitles the MP4 can't hold and .sup saving is off")
            } else if replacing && transcoding && !trashIt {
                // Re-encoded to the same name with "Keep": the original steps aside as "Name (original).ext"
                let aside = AppModel.uniqueURL(item.url.deletingLastPathComponent()
                    .appendingPathComponent(item.url.deletingPathExtension().lastPathComponent + " (original)")
                    .appendingPathExtension(item.url.pathExtension))
                try fm.moveItem(at: item.url, to: aside)
                record(.moved(from: item.url, to: aside))
                AppLog.write("Kept original \(item.fileName) as \(aside.lastPathComponent) (transcoded originals are kept)")
            } else if replacing || trashIt {
                try trashRecorded(item.url)
                originalGone = true
            }
            try fm.moveItem(at: plan.tempOutput, to: plan.output)
            record(.created(plan.output))
        } catch {
            let f = Failure(step: stepName,
                            summary: "The new file was made, but couldn't be moved into place.",
                            advice: "Check the folder is writable and that no other app has the file open. The new copy is the hidden .marquee-tmp file in the same folder.",
                            detail: error.localizedDescription, fix: .showInFinder)
            AppLog.write("\(stepName) FAILED \(item.fileName): placing output: \(error.localizedDescription)")
            update(id) { $0.status = .error("Done, but couldn't place the new file"); $0.failure = f }
            return false
        }

        if originalGone, info.size > 0, let newSize = (try? plan.output.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            noteSpaceSaved(info.size - Int64(newSize))
        }
        if setFinderIcon, let poster = posterForIcon, let img = NSImage(contentsOf: poster) {
            _ = setIconRecorded(Artwork.squareIcon(from: img), for: plan.output)
        }
        update(id) { $0.iconVersion += 1 }

        // Subtitle files now inside the video: Trash them, or untick them so a later convert doesn't add them twice
        // Includes subtitles downloaded during this convert (to replace picture ones); temp copies (OCR, synced,
        // cleaned) live in the temp folder and are skipped
        let tempDir = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let embedded = Set(item.externalSubs.filter(\.include).map(\.path))
            .union(planItem.externalSubs.filter { $0.include && !URL(fileURLWithPath: $0.path).standardizedFileURL.path.hasPrefix(tempDir)
                && !$0.path.hasPrefix("/var/folders/") && !$0.path.hasPrefix("/private/var/folders/") }.map(\.path))
        // Subtitle files left unticked (another language, a duplicate of an embedded one) weren't carried over:
        // with "Trash subtitle files once they're embedded" on they go too, so nothing is left beside the MP4
        let notCarried = trashEmbeddedSubs && embedSidecarSubs
            ? Set(item.externalSubs.filter { !$0.include }.map(\.path)).subtracting(embedded) : []
        if !notCarried.isEmpty {
            AppLog.write("Trashed subtitle files not carried over into \(plan.output.lastPathComponent): "
                         + notCarried.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: ", "))
        }
        if trashEmbeddedSubs && !supTrash.isEmpty {
            for u in supTrash { tryTrashRecorded(u) }
            AppLog.write("Trashed picture subtitle files now inside \(plan.output.lastPathComponent) or not needed: "
                         + supTrash.map(\.lastPathComponent).joined(separator: ", "))
        }
        if trashEmbeddedSubs {
            var subFolders = Set<URL>()
            for p in embedded.union(notCarried) {
                let u = URL(fileURLWithPath: p)
                tryTrashRecorded(u)
                if u.deletingLastPathComponent() != plan.output.deletingLastPathComponent() {
                    subFolders.insert(u.deletingLastPathComponent())
                }
            }
            // An emptied Subs folder (or Subs/<episode> folder) goes too
            for folder in subFolders.sorted(by: { $0.path.count > $1.path.count }) {
                for dir in [folder, folder.deletingLastPathComponent()] where Sidecars.subFolderNames.contains(dir.lastPathComponent.lowercased()) || dir == folder {
                    let left = (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { !$0.hasPrefix(".") } ?? ["?"]
                    if left.isEmpty { tryTrashRecorded(dir) }
                }
            }
        }
        AppLog.write("\(stepName) OK \(plan.output.lastPathComponent)" + (embedded.isEmpty ? "" : ", embedded \(embedded.count) subtitle file(s)"))
        var note = plan.droppedIncompatible ? "Done (original audio dropped, compatible copy kept)" : "Done"
        if keptForSubs { note += "; original kept, it has picture subtitles MP4 can't hold (turn on Save PGS as .sup to keep them)" }
        let finalURL = plan.output
        update(id) {
            $0.url = finalURL
            $0.info = outInfo
            $0.trackSelection = nil
            $0.externalSubs = AppModel.refreshedSidecars(old: item.externalSubs, for: finalURL, forceOff: embedded)
            $0.status = .done(embedded.isEmpty ? note : note + ", \(embedded.count) subtitle file(s) embedded")
        }
        return true
    }

    /// Actions > Move Up Out of Folder: works on any file in the list, converted or not
    func moveUp(_ only: [UUID]? = nil) {
        let ids = only ?? targets
        guard !ids.isEmpty else { return }
        beginUndo("Move Up Out of Folder")
        let r = moveUpItems(ids)
        endUndo()
        var msg = "Moved \(r.moved) file\(r.moved == 1 ? "" : "s") up out of their folders."
        if let first = r.skipped.first {
            msg += r.skipped.count == 1 ? " Skipped \(first.0): \(first.1)." : " \(r.skipped.count) skipped (see Log for reasons)."
        }
        status = msg
    }

    /// Moves each file (with its companions) up a level when it sits alone in its own folder.
    @discardableResult
    func moveUpItems(_ ids: [UUID]) -> (moved: Int, skipped: [(String, String)]) {
        var moved = 0
        var skipped: [(String, String)] = []
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            guard FileManager.default.fileExists(atPath: item.url.path) else {
                skipped.append((item.url.lastPathComponent, "file not found")); continue
            }
            switch moveUpOutOfOwnFolder(item.url) {
            case .moved(let u):
                moved += 1
                update(id) {
                    $0.url = u
                    $0.externalSubs = AppModel.refreshedSidecars(old: $0.externalSubs, for: u)
                    switch $0.status {
                    case .done(let note): $0.status = .done(note + ", moved up out of its folder")
                    case .error: break
                    default: $0.status = .done("Moved up out of its folder")
                    }
                    $0.iconVersion += 1
                }
            case .skipped(let why):
                skipped.append((item.url.lastPathComponent, why))
                AppLog.write("Move up skipped for \(item.url.lastPathComponent): \(why)")
            }
        }
        recomputeNames()
        return (moved, skipped)
    }

    enum MoveUpResult {
        case moved(URL)
        case skipped(String)
    }

    /// "Movies/Dune (2021)/Dune (2021).mp4" -> "Movies/Dune (2021).mp4", but only when that folder holds
    /// this one video. Its own subtitle, poster and .nfo files move with it; the folder goes to the Trash
    /// once nothing but hidden files or junk is left. Never touches Downloads, Desktop, drive roots and the like.
    func moveUpOutOfOwnFolder(_ video: URL) -> MoveUpResult {
        let fm = FileManager.default
        let folder = video.deletingLastPathComponent()
        let parent = folder.deletingLastPathComponent()
        if let reason = Cleanup.protectedReason(folder) { return .skipped("its folder is a \(reason)") }
        if Cleanup.protectedReason(parent) == "drive root" && parent.path == "/" { return .skipped("parent is the disk root") }
        guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return .skipped("couldn't read the folder") }
        let videos = entries.filter { videoExtensions.contains($0.pathExtension.lowercased()) && !AppModel.isSample($0) }
        guard videos.count == 1, videos[0].standardizedFileURL == video.standardizedFileURL else {
            return .skipped("the folder holds other videos")
        }
        let base = video.deletingPathExtension().lastPathComponent
        // The video plus files that belong to it (Name.en.srt, Name.jpg, Name-poster.jpg, Name.nfo, Name.en.sup)
        let companions = entries.filter { e in
            let n = e.lastPathComponent
            return e != video && (n.hasPrefix(base + ".") || n.hasPrefix(base + "-"))
        }
        let toMove = [video] + companions
        if let clash = toMove.first(where: { fm.fileExists(atPath: parent.appendingPathComponent($0.lastPathComponent).path) }) {
            return .skipped("\(clash.lastPathComponent) already exists one level up")
        }
        for u in toMove {
            let dest = parent.appendingPathComponent(u.lastPathComponent)
            do {
                try fm.moveItem(at: u, to: dest)
                record(.moved(from: u, to: dest))
            } catch { if u == video { return .skipped(error.localizedDescription) } }
        }
        // Trash the folder if it's now empty or only holds junk the cleanup rules would remove anyway
        let left = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let junkOnly = left.allSatisfy { u in
            let ext = u.pathExtension.lowercased()
            return Cleanup.junkExtensions.contains(ext) || Cleanup.imageExtensions.contains(ext)
        }
        if junkOnly { tryTrashRecorded(folder) }
        // Extras left behind in the old folder: a .nomedia file there makes Kodi skip it, so Extras/Trailer.mkv
        // isn't scanned as a movie called "Trailer" (Kodi only shows extras for films kept in their own folder)
        var extrasNote = ""
        if !junkOnly, !Extras.carried(in: folder).isEmpty {
            switch flatExtras {
            case "trash":
                // Only when nothing but extras and junk is left in the folder
                let other = left.contains { u in
                    let ext = u.pathExtension.lowercased()
                    let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    if isDir { return Extras.folderCategories[u.lastPathComponent.lowercased()] == nil }
                    return !(Cleanup.junkExtensions.contains(ext) || Cleanup.imageExtensions.contains(ext) || Extras.isExtra(u))
                }
                if !other && tryTrashRecorded(folder) { extrasNote = "; its extras went to the Trash with the folder" }
            case "hide":
                let marker = folder.appendingPathComponent(".nomedia")
                if fm.fileExists(atPath: marker.path) || fm.createFile(atPath: marker.path, contents: Data()) {
                    extrasNote = "; its extras stay in \(folder.lastPathComponent) with a .nomedia file so Kodi skips them"
                }
            default:
                break
            }
        }
        AppLog.write("Moved \(video.lastPathComponent) up to \(parent.path)" + (junkOnly ? " and trashed the empty folder" : "") + extrasNote)
        return .moved(parent.appendingPathComponent(video.lastPathComponent))
    }

    func runFFmpeg(_ args: [String], duration: Double?, id: UUID, label: String = "Remuxing") async -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpegPath)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let errBuf = TextBuffer()
        let progress = TextBuffer()
        out.fileHandleForReading.readabilityHandler = { h in progress.append(h.availableData) }
        err.fileHandleForReading.readabilityHandler = { h in errBuf.append(h.availableData) }
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        runningProcesses.append(p)
        Children.add(p)

        // MP4 with +faststart: once every track is copied, ffmpeg rewrites the whole file once more to move the
        // index to the front (so players and Plex can start streaming at once). That second pass prints no
        // progress, which is what looked like a hang at 97–99 %. The bar now covers both passes: the rewrite
        // is estimated from how long the copy took (remux) or from the file size (re-encode).
        let fastStart = args.contains("+faststart")
        let started = Date()
        var copyDone: Date?
        var copyDuration: Double = 0
        var finishEstimate: Double = 0
        var lastUs: Double = 0
        // Bytes ffmpeg has written to disk, from the kernel (no file-system call, so safe on the main thread).
        // The rewrite writes the whole file once more, so (written since the copy ended) / (written by the copy)
        // is real progress for the Optimizing MP4 pass instead of a guess.
        let pid = p.processIdentifier
        func bytesWritten() -> UInt64? {
            var info = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            return ok == 0 ? info.ri_diskio_byteswritten : nil
        }
        var writtenAtCopyEnd: UInt64?
        while p.isRunning {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let d = duration, d > 0,
               let line = progress.string.components(separatedBy: "\n").last(where: { $0.hasPrefix("out_time_us=") }),
               let us = Double(line.dropFirst("out_time_us=".count)) {
                let frac = min(1, max(0, us / 1_000_000 / d))
                let elapsed = Date().timeIntervalSince(started)
                // Copy pass over: out_time reached the end, or it stopped moving near the end
                if copyDone == nil && (frac >= 0.995 || (frac >= 0.95 && us == lastUs && elapsed > 5)) {
                    copyDone = Date()
                    copyDuration = elapsed
                    writtenAtCopyEnd = bytesWritten()
                }
                lastUs = us
                var pct: Int
                var phase = ""
                if fastStart {
                    // No file-system calls here: this loop runs on the main thread, and asking a busy USB drive
                    // for the file size while ffmpeg rewrites it stalled the whole app (spinning beach ball)
                    if label == "Transcoding" {
                        // The rewrite runs at disk speed, so it's tiny next to an encode
                        finishEstimate = (frac > 0.02 ? elapsed / frac : 0) * 0.03
                    } else {
                        // A remux is disk-bound too, so the rewrite takes about as long as the copy did
                        finishEstimate = (copyDone == nil ? (frac > 0.02 ? elapsed / frac : 0) : copyDuration) * 0.8
                    }
                    if let done = copyDone {
                        let copyShare = copyDuration / max(1, copyDuration + finishEstimate)
                        if let w0 = writtenAtCopyEnd, w0 > 10_000_000, let w = bytesWritten(), w >= w0 {
                            let rewrite = min(1, Double(w - w0) / Double(w0))
                            pct = Int((copyShare + (1 - copyShare) * rewrite) * 100)
                        } else {
                            let t = Date().timeIntervalSince(done)
                            pct = Int((copyDuration + t) / max(1, copyDuration + finishEstimate) * 100)
                        }
                        phase = "optimize"
                    } else {
                        let copyTotal = frac > 0.02 ? elapsed / frac : 0
                        pct = copyTotal > 0 ? Int(frac * copyTotal / (copyTotal + finishEstimate) * 100) : Int(frac * 100)
                    }
                } else {
                    pct = Int(frac * 100)
                    if copyDone != nil { phase = " · finishing" }
                }
                pct = min(99, max(0, pct))
                if batchMedia[id] != nil {
                    batchProgress[id] = us / 1_000_000
                    if let sp = progress.string.components(separatedBy: "\n").last(where: { $0.hasPrefix("speed=") }),
                       let x = Double(sp.dropFirst("speed=".count).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "x", with: "")), x > 0 {
                        batchSpeed[id] = x
                    }
                    updateBatchETA()
                }
                // Re-encodes are slow, so show speed and time left too ("speed=2.3x")
                var detail = ""
                if label == "Transcoding", let fl = progress.string.components(separatedBy: "\n").last(where: { $0.hasPrefix("fps=") }),
                   let fps = Double(fl.dropFirst("fps=".count).trimmingCharacters(in: .whitespaces)), fps > 0 {
                    detail += String(format: " · %.0f fps", fps)
                }
                if label == "Transcoding", let sp = progress.string.components(separatedBy: "\n").last(where: { $0.hasPrefix("speed=") }),
                   let x = Double(sp.dropFirst("speed=".count).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "x", with: "")), x > 0 {
                    let left = Int((d - us / 1_000_000) / x)
                    detail += String(format: " · %.1fx, about %@ left", x, left >= 3600 ? "\(left / 3600) h \(left % 3600 / 60) min" : "\(max(1, left / 60)) min")
                }
                // The label itself says which pass is running: "Remuxing (copying tracks)" → "Remuxing (optimizing MP4)"
                var shown = label
                if phase == "optimize" {
                    shown = label.contains("(") ? label.replacingOccurrences(of: #"\(.*\)"#, with: "(optimizing MP4)", options: .regularExpression)
                                                : label + " (optimizing MP4)"
                    phase = ""
                }
                update(id) { $0.status = .working("\(shown) \(pct)%\(copyDone == nil ? detail : "")\(phase)") }
            }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        runningProcesses.removeAll { $0 === p }
        Children.remove(p)
        return (p.terminationStatus, errBuf.string)
    }

    /// Whether the original goes to the Trash after a good convert. Re-encodes can have their own rule.
    /// The film's original language (TMDB) for a file whose only audio track has no language tag; nil otherwise.
    /// With one track there's no guessing which one is the original; dubs and multi-track files are left alone.
    func untaggedAudioLanguage(_ item: MediaItem) -> String? {
        guard let info = item.info, let original = item.match?.originalLanguage,
              !original.isEmpty, original != "xx" else { return nil }
        let audio = info.streams.filter { $0.type == "audio" && !$0.isCommentary }
        guard audio.count == 1, let track = audio.first, track.language == "und" || track.language.isEmpty else { return nil }
        let code = threeLetter(original)
        guard code != "und", Languages.entry(code) != nil else { return nil }
        return code
    }

    func trashesOriginal(isMKV: Bool, transcoded: Bool, options: RemuxOptions? = nil) -> Bool {
        let o = options ?? remux
        if transcoded && transcodeOriginal != "same" { return transcodeOriginal == "all" }
        return o.trashOriginal || (o.trashMKV && isMKV)
    }

    /// "Name (original) 2.mkv" when "Name (original).mkv" is taken
    nonisolated static func uniqueURL(_ u: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: u.path) else { return u }
        let base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension, dir = u.deletingLastPathComponent()
        var n = 2
        while true {
            let c = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            if !fm.fileExists(atPath: c.path) { return c }
            n += 1
        }
    }
}
