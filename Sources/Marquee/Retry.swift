import AppKit

/// Retry for failed remuxes and transcodes. The first retry just runs it again (many failures are one-offs: a drive asleep,
/// a file still being written). If it fails a second time, the app says why in plain words and offers the fix
/// that matches the cause, the same way the Issues column explains warnings.
extension AppModel {
    func convertFailed(_ it: MediaItem) -> Bool { ["Convert", "Remux", "Transcode"].contains(it.failure?.step ?? "") }

    func retryConvert(_ ids: [UUID]) {
        guard ffmpegFound else { status = "ffmpeg not found. Set it up in Help > Setup Assistant."; return }
        guard !busy else { status = "Wait for the current task to finish, then retry."; return }
        let ids = ids.filter { id in items.first { $0.id == id }?.info != nil }
        guard !ids.isEmpty else { return }
        busy = true
        cancelRequested = false
        beginUndo("Retry")
        status = ids.count == 1 ? "Retrying…" : "Retrying \(ids.count) files…"
        Task {
            await approveSubtitleDownloads(ids, includeMissing: false)
            await convertItems(ids)
            endUndo()
            busy = false
            guard !cancelRequested else { return }
            let again = ids.compactMap { id in items.first { $0.id == id } }
                .filter { convertFailed($0) && $0.convertAttempts >= 2 }
            if let first = again.first { explainRepeatFailure(first, others: again.count - 1) }
        }
    }

    /// Second failure in a row: why it failed, what to try, and a button that does it
    func explainRepeatFailure(_ it: MediaItem, others: Int = 0) {
        guard let f = it.failure else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(f.step) failed again: \(it.fileName)"
        var text = "Why: " + f.summary + "\n\nWhat to try: " + f.advice
        if others > 0 { text += "\n\n\(others) other file\(others == 1 ? "" : "s") also failed twice; select one and choose Retry to see its reason." }
        alert.informativeText = text
        alert.addButton(withTitle: f.fix.label)
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: "Technical Details…")
        switch alert.runModal() {
        case .alertFirstButtonReturn: applyConvertFix(f.fix, id: it.id)
        case .alertThirdButtonReturn: Explain.show(f, file: it.fileName)
        default: break
        }
    }

    func applyConvertFix(_ fix: Failure.Fix, id: UUID) {
        guard let it = items.first(where: { $0.id == id }) else { return }
        switch fix {
        case .useMKV:
            update(id) { $0.containerOverride = "mkv" }
            AppLog.write("Fix: converting \(it.fileName) to MKV")
        case .dropImageSubs:
            guard let info = it.info else { return }
            var sel = trackSelection(for: it)
            for s in info.streams where s.type == "subtitle" && !s.isTextSubtitle { sel.remove(s.index) }
            update(id) { $0.trackSelection = sel }
            AppLog.write("Fix: left out picture subtitles for \(it.fileName)")
        case .skipSubtitleFiles:
            update(id) { for j in $0.externalSubs.indices { $0.externalSubs[j].include = false } }
            if let info = it.info {
                var sel = trackSelection(for: it)
                if fix == .skipSubtitleFiles && it.externalSubs.isEmpty {
                    // mov_text case: no files to skip, so the embedded text subtitles go instead
                    for s in info.streams where s.type == "subtitle" && s.codec == "mov_text" { sel.remove(s.index) }
                    update(id) { $0.trackSelection = sel }
                }
            }
            AppLog.write("Fix: skipped subtitle files for \(it.fileName)")
        case .showInFinder, .redownload:
            NSWorkspace.shared.activateFileViewerSelecting([it.url])
        case .report:
            generateReport([id])
        }
        if fix.retries { retryConvert([id]) }
    }
}
