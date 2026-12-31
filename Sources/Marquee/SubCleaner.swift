import Foundation

/// Removes release-group and subtitle-site ads ("Movie released by <site>", "Support us and become VIP member…")
/// from SRT files. Ad lines are dropped; a cue left with no text is dropped; the rest are renumbered.
enum SubCleaner {
    /// Case-insensitive patterns checked against each line (with <i>/{\an8} styling removed)
    static let builtInPatterns: [String] = [
        #"\b(yts|yify)(\.[a-z]{2,3})?\b"#,
        #"released by"#,
        #"support us and become vip"#,
        #"become (a )?vip member"#,
        #"advertise your (product|brand)"#,
        #"open-?subtitles|addic7ed|subscene|podnapisi|subdl|osdb\.link"#,
        #"subtitles? (were |was )?(downloaded|ripped|provided|brought|created|made|edited)"#,
        #"\b(sync(ed)?|re-?sync(ed)?|correct(ed|ions?)|ripped|encoded|subtitled|subtitles?)\s*(&|and)?\s*(correct(ed|ions?)\s*)?by\b"#,
        #"downloaded from|torrent|rarbg|eztv|1337x|ettv|galaxyrg|tgx"#,
        #"www\.|https?://|\b[a-z0-9-]+\.(com|org|net|to|cc|io|me|mx|am|ag|lt|link|xyz)\b"#,
        #"api\.opensubtitles"#,
    ]

    struct Result {
        var text: String
        var removed: [String]
    }

    /// `edgesOnly` limits removal to cues in the first 60 s and the last 3 minutes (by `duration`, or the last 5 cues
    /// when the length isn't known), so dialogue in the middle of the film is never touched.
    static func clean(_ srt: String, custom: [String], edgesOnly: Bool, duration: Double?) -> Result {
        let regexes = (builtInPatterns + custom.map(customPattern)).compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
        let normalized = srt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        let lastStart = blocks.compactMap { startSeconds($0) }.max() ?? 0
        let end = duration ?? lastStart
        var out: [String] = []
        var removed: [String] = []
        for (n, block) in blocks.enumerated() {
            var lines = block.components(separatedBy: "\n")
            guard let timeIdx = lines.firstIndex(where: { $0.contains("-->") }) else { out.append(block); continue }
            let start = startSeconds(block) ?? 0
            let atEdge = start < 60 || start > end - 180 || (duration == nil && n >= blocks.count - 5)
            if edgesOnly && !atEdge {
                out.append(lines[timeIdx...].joined(separator: "\n"))
                continue
            }
            let text = Array(lines[(timeIdx + 1)...])
            let kept = text.filter { line in
                let plain = strip(line)
                let hit = regexes.contains { $0.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)) != nil }
                if hit { removed.append(plain) }
                return !hit
            }
            if kept.allSatisfy({ strip($0).trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            lines = [lines[timeIdx]] + kept
            out.append(lines.joined(separator: "\n"))
        }
        // Renumber from 1
        let renumbered = out.enumerated().map { "\($0.offset + 1)\n\($0.element)" }.joined(separator: "\n\n") + "\n"
        return Result(text: renumbered, removed: removed)
    }

    /// Plain text stays literal; /like this/ is a regular expression
    private static func customPattern(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count > 2, t.hasPrefix("/"), t.hasSuffix("/") { return String(t.dropFirst().dropLast()) }
        return NSRegularExpression.escapedPattern(for: t)
    }

    private static func strip(_ line: String) -> String {
        line.replacingOccurrences(of: #"<[^>]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
    }

    private static func startSeconds(_ block: String) -> Double? {
        guard let line = block.components(separatedBy: "\n").first(where: { $0.contains("-->") }) else { return nil }
        let start = line.components(separatedBy: "-->")[0].trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = start.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    /// Reads an SRT in UTF-8 or a common older encoding
    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        for enc: String.Encoding in [.utf8, .windowsCP1252, .isoLatin1] {
            if var s = String(data: data, encoding: enc) {
                if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
                return s
            }
        }
        return nil
    }
}

extension AppModel {
    var customAdPatterns: [String] {
        subAdPatterns.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Cleans a file in place (used right after a download). Returns how many lines were removed.
    @discardableResult
    func cleanSubtitleInPlace(_ url: URL, duration: Double?) -> Int {
        guard url.pathExtension.lowercased() == "srt", let text = SubCleaner.read(url) else { return 0 }
        let r = SubCleaner.clean(text, custom: customAdPatterns, edgesOnly: subAdEdgesOnly, duration: duration)
        guard !r.removed.isEmpty, (try? r.text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return 0 }
        AppLog.write("Removed \(r.removed.count) ad line(s) from \(url.lastPathComponent): " + r.removed.joined(separator: " | "))
        return r.removed.count
    }

    /// Cleaned temporary copy for embedding, or nil if there was nothing to remove
    func cleanedSubtitleCopy(_ path: String, duration: Double?) -> String? {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.lowercased() == "srt", let text = SubCleaner.read(url) else { return nil }
        let r = SubCleaner.clean(text, custom: customAdPatterns, edgesOnly: subAdEdgesOnly, duration: duration)
        guard !r.removed.isEmpty else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("marquee-sub-\(UUID().uuidString).srt")
        guard (try? r.text.write(to: tmp, atomically: true, encoding: .utf8)) != nil else { return nil }
        AppLog.write("Removed \(r.removed.count) ad line(s) from \(url.lastPathComponent) before embedding: " + r.removed.joined(separator: " | "))
        return tmp.path
    }

    /// Actions > Remove Subtitle Ads: cleans the SRT files beside the targets. The original goes to the Trash
    /// and the cleaned file takes its place, so Undo restores it.
    func cleanSubtitles(_ only: [UUID]? = nil) {
        let ids = only ?? targets
        guard !ids.isEmpty, !busy else { return }
        beginUndo("Remove Subtitle Ads")
        let (files, lines) = cleanSubtitleItems(ids)
        endUndo()
        status = lines == 0 ? "No subtitle ads found." : "Removed \(lines) ad line\(lines == 1 ? "" : "s") from \(files) subtitle file\(files == 1 ? "" : "s"). The removed lines are in the Log."
    }

    @discardableResult
    func cleanSubtitleItems(_ ids: [UUID]) -> (files: Int, lines: Int) {
        var files = 0, lines = 0
        var seen = Set<String>()
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            for sub in Sidecars.find(for: item.url) where sub.path.lowercased().hasSuffix(".srt") && !seen.contains(sub.path) {
                seen.insert(sub.path)
                let url = URL(fileURLWithPath: sub.path)
                guard let text = SubCleaner.read(url) else { continue }
                let r = SubCleaner.clean(text, custom: customAdPatterns, edgesOnly: subAdEdgesOnly, duration: item.info?.duration)
                guard !r.removed.isEmpty else { continue }
                // Write the cleaned copy first, then swap it in, so a failure never leaves the subtitle missing
                let tmp = url.deletingLastPathComponent().appendingPathComponent(".marquee-clean-\(UUID().uuidString).srt")
                guard (try? r.text.write(to: tmp, atomically: true, encoding: .utf8)) != nil else { continue }
                guard (try? trashRecorded(url)) != nil else { try? FileManager.default.removeItem(at: tmp); continue }
                do {
                    try FileManager.default.moveItem(at: tmp, to: url)
                    record(.created(url))
                    files += 1
                    lines += r.removed.count
                    AppLog.write("Removed \(r.removed.count) ad line(s) from \(url.lastPathComponent): " + r.removed.joined(separator: " | "))
                } catch {
                    AppLog.write("Couldn't put the cleaned \(url.lastPathComponent) in place: \(error.localizedDescription)")
                }
            }
        }
        return (files, lines)
    }
}
