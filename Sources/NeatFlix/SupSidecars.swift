import Foundation

// Loose .sup files beside a video (Blu-ray picture subtitles: left by an older "Save PGS as .sup", or shipped
// with the release). MP4 can't hold pictures, so for MP4 output each one is either read to text (OCR) and
// embedded, or dropped when a text subtitle in that language is already going in, it's a language you don't keep,
// or it can't be read and "Leave out picture subtitles with no text version" is on. Dropped and read ones go to
// the Trash with the other embedded subtitle files, so nothing is left beside the MP4.

extension AppModel {
    /// Name.sup, Name.eng.sup, Name.eng.forced.sup… for this video
    nonisolated static func supSidecars(for video: URL) -> [URL] {
        let base = video.deletingPathExtension().lastPathComponent
        let entries = (try? FileManager.default.contentsOfDirectory(at: video.deletingLastPathComponent(), includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])) ?? []
        return entries.filter {
            $0.pathExtension.lowercased() == "sup"
                && ($0.deletingPathExtension().lastPathComponent == base || $0.lastPathComponent.hasPrefix(base + "."))
        }
    }

    /// Language and flags from the name: "Name.eng.forced.sup" -> ("eng", forced)
    nonisolated static func supTags(_ u: URL, base: String) -> (lang: String, forced: Bool, sdh: Bool) {
        let middle = u.deletingPathExtension().lastPathComponent.dropFirst(base.count)
            .split(separator: ".").map { $0.lowercased() }
        var lang = "und"
        for t in middle where Languages.entry(t) != nil { lang = Languages.canonical(t); break }
        return (lang, middle.contains("forced"), middle.contains("sdh") || middle.contains("cc") || middle.contains("hi"))
    }

    /// Whether a convert to MP4 has work to do on this video's .sup files (so an MP4 isn't skipped)
    func hasSupWork(_ item: MediaItem, container: String) -> Bool {
        !remux.extractImageSubs && Remuxer.outputExtension(for: item.url, container: container) != "mkv"
            && !AppModel.supSidecars(for: item.url).isEmpty
    }

    /// Reads or drops the video's .sup files. `textLangs` = languages that already get a text subtitle.
    /// Returns subtitles to embed (temporary SRTs) and the .sup files to trash once the new file is in place.
    func absorbSupSidecars(for video: URL, textLangs: Set<String>, duration: Double?, id: UUID) async -> (subs: [ExternalSub], trash: [URL]) {
        let sups = AppModel.supSidecars(for: video)
        guard !sups.isEmpty, !remux.extractImageSubs else { return ([], []) }
        let base = video.deletingPathExtension().lastPathComponent
        var have = textLangs
        var subs: [ExternalSub] = []
        var trash: [URL] = []
        for u in sups {
            if cancelRequested { break }
            let tag = AppModel.supTags(u, base: base)
            if !keepsSubLanguage(tag.lang) {
                AppLog.write("\(u.lastPathComponent): \(languageDisplayName(tag.lang)) isn't a kept subtitle language, so it goes")
                trash.append(u)
                continue
            }
            if !tag.forced && have.contains(tag.lang) {
                AppLog.write("\(u.lastPathComponent): a text \(languageDisplayName(tag.lang)) subtitle is already going in, so the picture version goes")
                trash.append(u)
                continue
            }
            // Read it to text
            let ocrLang = tag.lang == "und" ? "eng" : tag.lang
            if ocrImageSubs, let v = PGS.visionLanguages(for: ocrLang), let data = FileManager.default.contents(atPath: u.path), !data.isEmpty {
                let progress = OCRProgress()
                let langs = v.langs, correct = v.correct
                let started = Date()
                let work = Task.detached(priority: .userInitiated) { PGS.ocr(data, languages: langs, correct: correct, progress: progress) }
                while true {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if cancelRequested { progress.cancelled = true }
                    let pct = Int(progress.value * 100)
                    update(id) { $0.status = .working("Reading \(u.lastPathComponent) (OCR) \(pct)%") }
                    if progress.value >= 1 || progress.cancelled { break }
                }
                let cues = await work.value
                if !cues.isEmpty && !cancelRequested {
                    let srt = FileManager.default.temporaryDirectory
                        .appendingPathComponent("marquee-ocr-\(UUID().uuidString).\(ocrLang).srt")
                    do {
                        try PGS.srt(cues).write(to: srt, atomically: true, encoding: .utf8)
                        var path = srt.path
                        if cleanSubAds, let cleaned = cleanedSubtitleCopy(path, duration: duration) { path = cleaned }
                        subs.append(ExternalSub(path: path, language: ocrLang, include: true, forced: tag.forced, sdh: tag.sdh))
                        if !tag.forced { have.insert(tag.lang) }
                        trash.append(u)
                        AppLog.write("OCR \(u.lastPathComponent): \(cues.count) lines in \(Int(Date().timeIntervalSince(started))) s, embedded as text")
                        continue
                    } catch {
                        AppLog.write("OCR FAILED writing SRT for \(u.lastPathComponent): \(error.localizedDescription)")
                    }
                } else if !cancelRequested {
                    AppLog.write("OCR found no text in \(u.lastPathComponent)")
                }
            }
            if cancelRequested { break }
            // Couldn't be read: same rule as picture subtitles inside the file
            if dropUnreadableImageSubs {
                AppLog.write("\(u.lastPathComponent): couldn't be read to text, left out (Leave out picture subtitles with no text version is on)")
                trash.append(u)
            } else {
                AppLog.write("\(u.lastPathComponent): couldn't be read to text, left beside the video")
            }
        }
        return (subs, trash)
    }
}
