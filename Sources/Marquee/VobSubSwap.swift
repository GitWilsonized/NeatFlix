import Foundation

/// Picture subtitles (PGS from Blu-ray, VobSub from DVD) can't go in an MP4 as they are. Text wins at every chance:
/// when a text subtitle in the same language is already there (embedded track or sidecar), or can be downloaded,
/// use that and drop the picture track. PGS is only read with OCR when no text version can be found, and
/// VobSub is kept (with the original) only when there's no text at all.
extension AppModel {
    /// Languages (3-letter) already covered by text subtitles for this file: ticked text tracks + sidecar files.
    func textSubtitleLanguages(_ item: MediaItem, info: MediaInfo, selection: Set<Int>, includeUnticked: Bool,
                                countOCR: Bool = true) -> Set<String> {
        var langs = Set<String>()
        for s in info.streams where s.type == "subtitle" && s.isTextSubtitle && !s.isForced
            && (includeUnticked || selection.contains(s.index)) {
            langs.insert(threeLetter(s.language))
        }
        for e in item.externalSubs where !e.forced && e.isText && (includeUnticked || e.include) {
            langs.insert(threeLetter(e.language))
        }
        // PGS tracks that will be read to text count too
        if countOCR && ocrImageSubs {
            for s in info.streams where s.type == "subtitle" && s.codec == "hdmv_pgs_subtitle" && !s.isForced
                && (includeUnticked || selection.contains(s.index)) {
                langs.insert(threeLetter(s.language))
            }
        }
        langs.remove("und")
        return langs
    }

    /// For the preview and the Carry over list: is this picture track (VobSub or PGS) replaced by a text subtitle already on hand?
    func vobSubReplaced(_ s: StreamInfo, item: MediaItem) -> Bool {
        guard preferTextSubs, !s.isTextSubtitle, !s.isForced, let info = item.info else { return false }
        let sel = trackSelection(for: item)
        return textSubtitleLanguages(item, info: info, selection: sel, includeUnticked: true, countOCR: false)
            .contains(threeLetter(s.language))
    }

    /// Runs inside Convert (MP4 output only): before PGS OCR for both picture kinds (so OCR only runs when no text
    /// version exists), and again after OCR for VobSub without downloading.
    /// Removes covered picture tracks from `sel` and adds any text subtitle it had to tick or download to `planItem`.
    func replaceImageSubs(_ item: MediaItem, info: MediaInfo, sel: inout Set<Int>, planItem: inout MediaItem, id: UUID,
                          codecs: Set<String>, allowDownload: Bool) async {
        guard preferTextSubs else { return }
        let vob = info.streams.filter { $0.type == "subtitle" && codecs.contains($0.codec) && !$0.isForced && sel.contains($0.index) }
        guard !vob.isEmpty else { return }
        var covered = textSubtitleLanguages(planItem, info: info, selection: sel, includeUnticked: false, countOCR: false)

        for lang in Set(vob.map { threeLetter($0.language) }) where !covered.contains(lang) && lang != "und" {
            // 1. An unticked text track in that language: tick it
            if let t = info.streams.first(where: { $0.type == "subtitle" && $0.isTextSubtitle && !$0.isForced && threeLetter($0.language) == lang }) {
                sel.insert(t.index)
                covered.insert(lang)
                continue
            }
            // 2. An unticked sidecar: include it
            if let i = planItem.externalSubs.firstIndex(where: { !$0.forced && $0.isText && threeLetter($0.language) == lang }) {
                planItem.externalSubs[i].include = true
                covered.insert(lang)
                continue
            }
            // 3. Download one, only if this run was allowed to (asked first by default; keeps 2 in reserve)
            guard allowDownload, subDownloadApproved(id, lang), !osKey.isEmpty, let two = twoLetter(lang) else { continue }
            await configureSubs()
            if let left = await subs.remaining, left < 2 {
                AppLog.write("Skipped downloading a \(lang) text subtitle for \(item.fileName): daily OpenSubtitles quota nearly used up (\(left) left)")
                continue
            }
            update(id) { $0.status = .working("Finding a text \(languageDisplayName(lang)) subtitle instead of the picture one…") }
            let before = Set(items.first(where: { $0.id == id })?.externalSubs.map(\.path) ?? [])
            let hash = await Task.detached { OpenSubtitles.hash(item.url) }.value
            do {
                let r = try await subs.search(hash: hash, tmdbID: item.match?.tmdbID, isEpisode: item.isEpisode,
                                              season: item.parsed.season, episode: item.parsed.episodes.first,
                                              query: item.match?.title ?? item.parsed.title, languages: two)
                let ranked = SubSync.rank(r, for: item).filter { !$0.forced }
                if !ranked.isEmpty, (try await bestOfCandidates(ranked, for: id)) != nil,
                   let now = items.first(where: { $0.id == id }),
                   var added = now.externalSubs.first(where: { !before.contains($0.path) }) {
                    added.include = true
                    planItem.externalSubs.append(added)
                    covered.insert(lang)
                    AppLog.write("Downloaded \(URL(fileURLWithPath: added.path).lastPathComponent) to replace the \(lang) picture subtitle in \(item.fileName)")
                } else {
                    AppLog.write("No usable \(lang) text subtitle on OpenSubtitles for \(item.fileName) (\(ranked.count) result(s))")
                }
            } catch {
                AppLog.write("Text subtitle search \(item.fileName) [\(lang)]: \(error.localizedDescription)")
            }
        }

        var dropped: [String] = []
        for s in vob where covered.contains(threeLetter(s.language)) {
            sel.remove(s.index)
            dropped.append("#\(s.index) \(threeLetter(s.language)) \(s.codec == "dvd_subtitle" ? "VobSub" : "PGS")")
        }
        if !dropped.isEmpty {
            AppLog.write("Dropped picture subtitles \(dropped.joined(separator: ", ")) from \(item.fileName): a text subtitle in the same language is used instead")
        }
        let left = vob.filter { sel.contains($0.index) && $0.codec == "dvd_subtitle" }.map { threeLetter($0.language) }
        if !left.isEmpty && !allowDownload {
            AppLog.write("VobSub kept for \(Set(left).sorted().joined(separator: ", ")) in \(item.fileName): no text subtitle in that language")
        }
    }
}

extension ExternalSub {
    /// .srt/.ass/.vtt beside the video (a .sup or .idx/.sub is pictures)
    var isText: Bool { ["srt", "ass", "ssa", "vtt"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) }
}

/// 3-letter -> 2-letter for OpenSubtitles searches
func twoLetter(_ code: String) -> String? {
    let c = code.lowercased()
    if c.count == 2 { return c }
    if c == "por" { return "pt" }
    if c == "chi" { return "zh-cn" }
    return Languages.entry(threeLetter(c))?.two
}
