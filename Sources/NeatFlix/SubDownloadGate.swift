import AppKit

/// OpenSubtitles downloads are limited per day, so the app never spends them on its own unless you said it may.
/// Your subtitle languages say which subtitles to keep, not which to download. Before Convert, Run All or a retry,
/// the app works out which files would need a download (a picture subtitle with no text version, or, with
/// "Find subtitles during Run All", a file with no subtitle in your languages) and asks once for the whole batch.
extension AppModel {
    private func downloadKey(_ id: UUID, _ lang: String) -> String { "\(id.uuidString)|\(lang)" }

    /// Whether this run may download a subtitle for this file and language ("*" = any of your languages)
    func subDownloadApproved(_ id: UUID, _ lang: String) -> Bool {
        approvedSubDownloads.contains(downloadKey(id, lang))
    }

    /// Downloads the batch would need, per file and language
    func plannedSubtitleDownloads(_ ids: [UUID], includeMissing: Bool) -> [(id: UUID, lang: String)] {
        guard !osKey.isEmpty, keepSubLangs.lowercased() != "none" else { return [] }
        let wanted = Set(list(keepSubLangs))
        // Languages to Fetch decide what may be downloaded, for picture-subtitle swaps too: a kept language that
        // isn't in that list falls back to OCR / leaving it out instead of asking for a download
        let fetch = Set(searchLanguages.split(separator: ",").map { threeLetter(String($0).trimmingCharacters(in: .whitespaces)) })
        var out: [(id: UUID, lang: String)] = []
        for id in ids {
            guard let it = items.first(where: { $0.id == id }), let info = it.info else { continue }
            var langs = Set<String>()
            let container = it.containerOverride ?? remux.container
            // Picture subtitles going into an MP4 with no text version in the file or beside it
            if preferTextSubs && Remuxer.outputExtension(for: it.url, container: container) != "mkv" {
                let sel = trackSelection(for: it)
                let covered = textSubtitleLanguages(it, info: info, selection: sel, includeUnticked: true, countOCR: false)
                for s in info.streams where s.type == "subtitle" && !s.isTextSubtitle && !s.isForced && sel.contains(s.index) {
                    let l = threeLetter(s.language)
                    guard l != "und", !covered.contains(l), wanted.isEmpty || wanted.contains(l), fetch.contains(l) else { continue }
                    langs.insert(l)
                }
            }
            if includeMissing && missingSubtitles(it) { langs.insert("*") }
            for l in langs.sorted() { out.append((id, l)) }
        }
        return out
    }

    /// Decides, once per batch, which downloads may happen: by your setting, or by asking
    func approveSubtitleDownloads(_ ids: [UUID], includeMissing: Bool) async {
        approvedSubDownloads = []
        let plan = plannedSubtitleDownloads(ids, includeMissing: includeMissing)
        guard !plan.isEmpty else { return }
        let keys = Set(plan.map { downloadKey($0.id, $0.lang) })
        switch subDownloadMode {
        case "auto":
            approvedSubDownloads = keys
            return
        case "never":
            AppLog.write("Subtitle downloads off: skipped \(plan.count) possible download(s)")
            return
        default:
            break
        }
        if unattendedRun {
            AppLog.write("Watch folder: \(plan.count) subtitle download(s) skipped (set to ask first, and nobody was asked)")
            return
        }
        await configureSubs()
        let left = await subs.remaining
        subsRemaining = left

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = plan.count == 1 ? "Download 1 subtitle from OpenSubtitles?"
                                            : "Download \(plan.count) subtitles from OpenSubtitles?"
        let names = plan.prefix(12).map { p -> String in
            let file = items.first { $0.id == p.id }?.fileName ?? "?"
            let what = p.lang == "*" ? "no subtitle in your languages yet"
                : "\(languageDisplayName(p.lang)) is only a picture subtitle; get a text version"
            return "• \(file): \(what)"
        }
        var text = "These files need a subtitle they don't have yet:\n" + names.joined(separator: "\n")
        if plan.count > 12 { text += "\n…and \(plan.count - 12) more" }
        text += "\n\nEach uses 1 of your daily downloads" + (left.map { " (\($0) left today)" } ?? "") + "."
        text += " If you skip, picture subtitles are read with OCR where possible, and the rest are left out (or the original is kept, depending on your settings)."
        if let l = left, l - 2 < plan.count { text += "\n\nOnly about \(max(0, l - 2)) can be downloaded today (2 are kept in reserve)." }
        alert.informativeText = text
        alert.addButton(withTitle: plan.count == 1 ? "Download" : "Download \(plan.count)")
        alert.addButton(withTitle: "Skip Downloads")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Remember my choice (change it under Subtitles > Languages to Fetch)"
        let download = alert.runModal() == .alertFirstButtonReturn
        if alert.suppressionButton?.state == .on { subDownloadMode = download ? "auto" : "never"; subsInRunAll = download }
        if download { approvedSubDownloads = keys }
        AppLog.write("Subtitle downloads: \(download ? "approved" : "skipped") \(plan.count) for this run")
    }
}
