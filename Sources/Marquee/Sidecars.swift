import Foundation
import NaturalLanguage

/// Finds subtitle files that belong to a video, wherever releases tend to put them:
///   Movie (2024).en.srt / Movie (2024).srt       beside the video
///   Subs/English.srt, Subs/2_Eng.srt              Subs folder of a single-movie release
///   Subs/Show.S01E02.Name/English.srt             per-episode Subs folders (TV packs)
/// and works out the language, forced and SDH flags from names like "Canadian.fre.srt" or "SDH.eng.HI.srt".
enum Sidecars {
    static let subExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]
    static let subFolderNames: Set<String> = ["subs", "sub", "subtitles", "subtitle", "srt"]

    /// Language names and regional variants -> ISO 639-2 code, plus a label kept as the track title
    static let languageNames: [String: (code: String, label: String?)] = [
        "english": ("eng", nil), "french": ("fre", nil), "canadian": ("fre", "Canadian"), "quebec": ("fre", "Canadian"),
        "spanish": ("spa", nil), "castilian": ("spa", "Castilian"), "latin": ("spa", "Latin American"), "latino": ("spa", "Latin American"),
        "portuguese": ("por", nil), "brazilian": ("por", "Brazilian"), "german": ("ger", nil), "italian": ("ita", nil),
        "dutch": ("dut", nil), "flemish": ("dut", "Flemish"), "romanian": ("rum", nil), "russian": ("rus", nil),
        "ukrainian": ("ukr", nil), "polish": ("pol", nil), "czech": ("cze", nil), "slovak": ("slo", nil),
        "hungarian": ("hun", nil), "swedish": ("swe", nil), "norwegian": ("nor", nil), "danish": ("dan", nil),
        "finnish": ("fin", nil), "icelandic": ("ice", nil), "greek": ("gre", nil), "turkish": ("tur", nil),
        "arabic": ("ara", nil), "hebrew": ("heb", nil), "persian": ("per", nil), "farsi": ("per", nil),
        "hindi": ("hin", nil), "japanese": ("jpn", nil), "korean": ("kor", nil), "chinese": ("chi", nil),
        "mandarin": ("chi", "Mandarin"), "cantonese": ("chi", "Cantonese"), "simplified": ("chi", "Simplified"),
        "traditional": ("chi", "Traditional"), "thai": ("tha", nil), "vietnamese": ("vie", nil),
        "indonesian": ("ind", nil), "malay": ("may", nil), "croatian": ("hrv", nil), "serbian": ("srp", nil),
        "bulgarian": ("bul", nil), "slovenian": ("slv", nil), "estonian": ("est", nil), "latvian": ("lav", nil),
        "lithuanian": ("lit", nil), "catalan": ("cat", nil), "basque": ("baq", nil), "galician": ("glg", nil),
        "filipino": ("fil", nil), "tagalog": ("tgl", nil), "bengali": ("ben", nil), "tamil": ("tam", nil),
        "telugu": ("tel", nil), "malayalam": ("mal", nil)
    ]
    /// Every 3-letter code we know, so "rum.srt" or "spa" is recognised
    static let knownCodes: Set<String> = Set(Languages.all.flatMap { [$0.code] + [$0.alt].compactMap { $0 } })

    /// "Show.S01E02.Name" / "Show - s1e2 - Name" -> "s01e02"
    static func episodeCode(_ name: String) -> String? {
        guard let r = name.range(of: #"(?i)s(\d{1,2})[ ._-]?e(\d{1,3})"#, options: .regularExpression) else { return nil }
        let m = name[r].lowercased()
        let nums = m.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard nums.count == 2 else { return nil }
        return String(format: "s%02de%02d", nums[0], nums[1])
    }

    static func find(for video: URL) -> [ExternalSub] {
        let fm = FileManager.default
        let dir = video.deletingLastPathComponent()
        let base = video.deletingPathExtension().lastPathComponent
        let baseLower = base.lowercased()
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        let videosHere = entries.filter { videoExtensions.contains($0.pathExtension.lowercased()) && !AppModel.isSample($0) }
        let onlyVideo = videosHere.count == 1

        var found: [URL] = []
        for e in entries where subExtensions.contains(e.pathExtension.lowercased()) {
            let n = e.deletingPathExtension().lastPathComponent.lowercased()
            if n == baseLower || n.hasPrefix(baseLower + ".") || n.hasPrefix(baseLower + "_") || onlyVideo {
                found.append(e)
            }
        }
        // Subs folders
        for e in entries where subFolderNames.contains(e.lastPathComponent.lowercased()) {
            guard let inner = try? fm.contentsOfDirectory(at: e, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for f in inner {
                let isDir = (try? f.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    // Subs/<episode name>/English.srt
                    // (matched by name, or by its S01E02 code once the video has been renamed or the pack's
                    // episodes were renamed apart from their Subs folders, e.g. "x265-GROUP" vs "x265")
                    let folderName = f.lastPathComponent.lowercased()
                    let sameEpisode = episodeCode(base).map { $0 == episodeCode(folderName) } ?? false
                    if folderName == baseLower || sameEpisode,
                       let files = try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        found += files.filter { subExtensions.contains($0.pathExtension.lowercased()) }
                    }
                } else if subExtensions.contains(f.pathExtension.lowercased()) {
                    let n = f.deletingPathExtension().lastPathComponent.lowercased()
                    if onlyVideo || n.hasPrefix(baseLower) { found.append(f) }
                }
            }
        }

        let auto = UserDefaults.standard.object(forKey: "embedSidecarSubs") as? Bool ?? true
        var seen = Set<String>()
        let subs = found.compactMap { url -> ExternalSub? in
            guard seen.insert(url.path).inserted else { return nil }
            var name = url.deletingPathExtension().lastPathComponent
            if name.lowercased().hasPrefix(baseLower) { name = String(name.dropFirst(base.count)) }
            let info = describe(name)
            var sub = ExternalSub(path: url.path, language: info.code, include: auto,
                                  forced: info.forced, sdh: info.sdh, label: info.label)
            // No language in the name: read the text and let macOS tell
            if info.code == "und", let detected = detectLanguage(url) {
                sub.language = detected
                sub.detected = true
            }
            return sub
        }
        .sorted { ($0.language == "eng" ? 0 : 1, $0.name) < ($1.language == "eng" ? 0 : 1, $1.name) }
        return onePerLanguage(subs)
    }

    /// With "Keep one subtitle per language" on, only the best file per language (forced counted apart) is ticked:
    /// plain over SDH, a language in the name over a detected one, then the bigger file (fuller translation)
    static func onePerLanguage(_ subs: [ExternalSub]) -> [ExternalSub] {
        guard UserDefaults.standard.object(forKey: "onePerLanguageSubs") as? Bool ?? true else { return subs }
        func score(_ e: ExternalSub) -> Int {
            var n = 0
            if !e.sdh { n += 4 }
            if !e.detected { n += 2 }
            return n
        }
        func size(_ e: ExternalSub) -> Int { (try? FileManager.default.attributesOfItem(atPath: e.path)[.size] as? Int) ?? 0 }
        var out = subs
        let groups = Dictionary(grouping: out.indices.filter { out[$0].include && out[$0].language != "und" }) {
            "\(out[$0].language)|\(out[$0].forced)"
        }
        for (_, idx) in groups where idx.count > 1 {
            let best = idx.max { a, b in
                (score(out[a]), size(out[a])) < (score(out[b]), size(out[b]))
            }!
            for i in idx where i != best { out[i].include = false }
        }
        return out
    }

    /// "Canadian.fre" -> fre/Canadian, "SDH.eng.HI" -> eng + SDH, "2_English" -> eng, "rum" -> rum
    static func describe(_ name: String) -> (code: String, label: String?, forced: Bool, sdh: Bool) {
        let tokens = name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
        var code: String?
        var label: String?
        var forced = false, sdh = false
        for t in tokens {
            switch t {
            case "forced", "foreign": forced = true
            case "sdh", "hi", "cc", "hoh", "deaf": sdh = true
            default:
                if let named = languageNames[t] {
                    if code == nil || named.label != nil { code = named.code }
                    if let l = named.label { label = l }
                } else if code == nil, t.count == 3, knownCodes.contains(t) {
                    code = t
                } else if code == nil, t.count == 2, let c = languageCodes[t] {
                    code = c
                }
            }
        }
        return (code ?? "und", label, forced, sdh)
    }

    private static var detectCache: [String: String] = [:]     // "path|mtime" -> code ("und" = couldn't tell)
    private static let detectLock = NSLock()

    /// Language of a subtitle file from its first 100 lines of dialogue (Apple's on-device NaturalLanguage).
    /// Returns a 3-letter code, or nil when it isn't at least 80% sure.
    static func detectLanguage(_ url: URL) -> String? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(mtime)"
        detectLock.lock()
        let cached = detectCache[key]
        detectLock.unlock()
        if let cached { return cached == "und" ? nil : cached }

        var result = "und"
        if let h = try? FileHandle(forReadingFrom: url) {
            let data = h.readData(ofLength: 200_000)
            try? h.close()
            // Not UTF-8: try the common legacy code pages and keep whichever reads most confidently
            let texts: [String] = String(data: data, encoding: .utf8).map { [$0] }
                ?? [String.Encoding.windowsCP1251, .windowsCP1250, .windowsCP1252, .windowsCP1253, .windowsCP1254]
                    .compactMap { String(data: data, encoding: $0) }
            var best: (NLLanguage, Double)?
            for text in texts {
                var lines: [String] = []
                for raw in text.components(separatedBy: .newlines) {
                    var l = raw.trimmingCharacters(in: .whitespaces)
                    if l.isEmpty || l.contains("-->") || l.allSatisfy(\.isNumber) { continue }
                    if l.hasPrefix("Dialogue:") {
                        // .ass: the text is everything after the 9th comma
                        let parts = l.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                        guard parts.count == 10 else { continue }
                        l = String(parts[9]).replacingOccurrences(of: "\\N", with: " ")
                    } else if l.contains(":") && (l.hasPrefix("Format") || l.hasPrefix("Style") || l.hasPrefix("[")) || l.hasPrefix("[") && l.hasSuffix("]") {
                        continue   // .ass headers and section names
                    }
                    let clean = l.replacingOccurrences(of: #"<[^>]*>|\{[^}]*\}"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespaces)
                    if clean.isEmpty || clean.lowercased().contains("opensubtitles") || clean.lowercased().contains("yts") { continue }
                    lines.append(clean)
                    if lines.count >= 100 { break }
                }
                guard lines.count >= 5 else { continue }
                let r = NLLanguageRecognizer()
                r.processString(lines.joined(separator: "\n"))
                if let top = r.languageHypotheses(withMaximum: 1).first, top.value > (best?.1 ?? 0) { best = (top.key, top.value) }
            }
            if let b = best, b.1 >= 0.8 {
                let two = b.0.rawValue.split(separator: "-").first.map(String.init) ?? b.0.rawValue
                let code = threeLetter(two)
                if code != "und" { result = code }
            }
        }
        detectLock.lock()
        detectCache[key] = result
        detectLock.unlock()
        return result == "und" ? nil : result
    }

    /// ffmpeg rejects subtitle files that aren't UTF-8 ("Invalid UTF-8"). Older .srt files are often
    /// Windows-1252 / 1250 / Cyrillic, so convert those to a temporary UTF-8 copy first.
    static func utf8Copy(of path: String, language: String) -> String {
        guard let data = FileManager.default.contents(atPath: path) else { return path }
        if String(data: data, encoding: .utf8) != nil { return path }
        let centralEuropean: Set<String> = ["rum", "ron", "cze", "ces", "pol", "hun", "hrv", "slo", "slk", "slv", "srp", "bos"]
        let cyrillic: Set<String> = ["rus", "ukr", "bul", "mac"]
        var encodings: [String.Encoding] = [.windowsCP1252, .isoLatin1]
        if centralEuropean.contains(language) { encodings.insert(.windowsCP1250, at: 0) }
        if cyrillic.contains(language) { encodings.insert(.windowsCP1251, at: 0) }
        if language == "gre" || language == "ell" { encodings.insert(.windowsCP1253, at: 0) }
        if language == "tur" { encodings.insert(.windowsCP1254, at: 0) }
        for enc in encodings {
            if let text = String(data: data, encoding: enc) {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("marquee-sub-\(UUID().uuidString)")
                    .appendingPathExtension((path as NSString).pathExtension)
                if (try? text.write(to: tmp, atomically: true, encoding: .utf8)) != nil { return tmp.path }
            }
        }
        return path
    }
}
