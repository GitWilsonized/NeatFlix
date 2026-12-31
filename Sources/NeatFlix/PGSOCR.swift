import Foundation
import CoreGraphics
import Vision

/// Shared between the OCR worker and the main actor: progress out, stop request in
final class OCRProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var fraction = 0.0
    private var stop = false
    var value: Double {
        get { lock.lock(); defer { lock.unlock() }; return fraction }
        set { lock.lock(); fraction = newValue; lock.unlock() }
    }
    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stop }
        set { lock.lock(); stop = newValue; lock.unlock() }
    }
}

/// Reads Blu-ray PGS (.sup) picture subtitles and turns them into SRT text with Apple's Vision OCR, on device.
enum PGS {

    struct Cue { var start: Double; var end: Double; var text: String }

    /// Vision language for a track's ISO 639-2 code, nil when Vision can't read that script.
    /// Latin-script languages Vision doesn't list fall back to English recognition without language correction.
    static func visionLanguages(for code: String) -> (langs: [String], correct: Bool)? {
        let map: [String: String] = [
            "eng": "en-US", "fre": "fr-FR", "fra": "fr-FR", "ger": "de-DE", "deu": "de-DE", "spa": "es-ES",
            "ita": "it-IT", "por": "pt-BR", "rus": "ru-RU", "ukr": "uk-UA", "chi": "zh-Hans", "zho": "zh-Hans",
            "jpn": "ja-JP", "kor": "ko-KR", "tha": "th-TH", "vie": "vi-VN", "ara": "ar-SA", "dut": "nl-NL",
            "nld": "nl-NL", "swe": "sv-SE", "nor": "nb-NO", "nob": "nb-NO", "dan": "da-DK", "pol": "pl-PL",
            "cze": "cs-CZ", "ces": "cs-CZ", "tur": "tr-TR", "ind": "id-ID", "may": "ms-MY", "msa": "ms-MY",
            "rum": "ro-RO", "ron": "ro-RO"
        ]
        let latin: Set<String> = ["eng", "fre", "fra", "ger", "deu", "spa", "ita", "por", "dut", "nld", "swe", "nor",
                                  "nob", "dan", "fin", "pol", "cze", "ces", "slo", "slk", "slv", "hrv", "hun", "rum",
                                  "ron", "tur", "ind", "may", "msa", "est", "lav", "lit", "cat", "glg", "baq", "eus",
                                  "ice", "isl", "und", ""]
        let c = code.lowercased()
        let supported: [String] = {
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            return (try? r.supportedRecognitionLanguages()) ?? ["en-US"]
        }()
        if let v = map[c] {
            if let hit = supported.first(where: { $0 == v || $0.hasPrefix(String(v.prefix(2)) + "-") }) {
                return ([hit], true)
            }
        }
        if latin.contains(c) { return (["en-US"], c == "eng" || c == "und" || c.isEmpty) }
        return nil
    }

    // MARK: - Parse + OCR

    private struct Placement { let object: Int; let x: Int; let y: Int; let crop: (x: Int, y: Int, w: Int, h: Int)? }
    private struct Object { var width = 0; var height = 0; var rle: [UInt8] = [] }

    /// Walks the .sup once, OCRing each new picture as it's shown. Returns timed cues (empty if nothing readable).
    static func ocr(_ data: Data, languages: [String], correct: Bool, progress: OCRProgress) -> [Cue] {
        let b = [UInt8](data)
        func u16(_ p: Int) -> Int { Int(b[p]) << 8 | Int(b[p + 1]) }
        func u32(_ p: Int) -> UInt32 { UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(b[p + 2]) << 8 | UInt32(b[p + 3]) }

        var palettes: [Int: [(y: UInt8, a: UInt8)]] = [:]
        var objects: [Int: Object] = [:]
        var events: [(pts: Double, text: String)] = []   // empty text = screen cleared

        // The display set being read
        var pcsPTS = 0.0
        var pcsPalette = 0
        var pcsPaletteOnly = false
        var placements: [Placement] = []
        var havePCS = false
        var lastText = ""

        var i = 0
        while i + 13 <= b.count {
            if progress.cancelled { return [] }
            guard b[i] == 0x50, b[i + 1] == 0x47 else { i += 1; continue }   // "PG"; resync on junk
            let pts = Double(u32(i + 2)) / 90000
            let type = b[i + 10]
            let size = u16(i + 11)
            let p = i + 13
            guard p + size <= b.count else { break }

            switch type {
            case 0x16 where size >= 11:   // Presentation composition
                let state = b[p + 7]
                if state & 0x80 != 0 { objects.removeAll(); palettes.removeAll() }   // epoch start
                pcsPTS = pts
                pcsPaletteOnly = b[p + 8] & 0x80 != 0
                pcsPalette = Int(b[p + 9])
                let count = Int(b[p + 10])
                placements = []
                var q = p + 11
                for _ in 0..<count {
                    guard q + 8 <= p + size else { break }
                    let cropped = b[q + 3] & 0x40 != 0
                    var crop: (x: Int, y: Int, w: Int, h: Int)?
                    if cropped, q + 16 <= p + size { crop = (u16(q + 8), u16(q + 10), u16(q + 12), u16(q + 14)) }
                    placements.append(Placement(object: u16(q), x: u16(q + 4), y: u16(q + 6), crop: crop))
                    q += cropped ? 16 : 8
                }
                havePCS = true

            case 0x14 where size >= 2:    // Palette
                let id = Int(b[p])
                var pal = palettes[id] ?? Array(repeating: (y: UInt8(0), a: UInt8(0)), count: 256)
                var q = p + 2
                while q + 5 <= p + size {
                    pal[Int(b[q])] = (y: b[q + 1], a: b[q + 4])
                    q += 5
                }
                palettes[id] = pal

            case 0x15 where size >= 4:    // Object (bitmap), may span several segments
                let id = u16(p)
                let seq = b[p + 3]
                if seq & 0x80 != 0, size >= 11 {
                    objects[id] = Object(width: u16(p + 7), height: u16(p + 9), rle: Array(b[(p + 11)..<(p + size)]))
                } else if var o = objects[id] {
                    o.rle.append(contentsOf: b[(p + 4)..<(p + size)])
                    objects[id] = o
                }

            case 0x80:                    // End of display set
                if havePCS {
                    if placements.isEmpty {
                        events.append((pcsPTS, ""))
                        lastText = ""
                    } else if pcsPaletteOnly && !lastText.isEmpty {
                        // Fade step: same picture, new colours
                    } else if let img = render(placements, objects: objects, palette: palettes[pcsPalette]) {
                        let text = recognize(img, languages: languages, correct: correct)
                        events.append((pcsPTS, text))
                        lastText = text
                    }
                    havePCS = false
                }

            default: break
            }
            i = p + size
            if b.count > 0 {
                let f = Double(i) / Double(b.count)
                if f - progress.value >= 0.01 { progress.value = f }
            }
        }

        // Events -> cues: each picture lasts until the next event; identical neighbours merge
        var cues: [Cue] = []
        for (n, e) in events.enumerated() where !e.text.isEmpty {
            let end = n + 1 < events.count ? events[n + 1].pts : e.pts + 4
            guard end > e.pts else { continue }
            if var last = cues.last, last.text == e.text, abs(last.end - e.pts) < 0.1 {
                last.end = end
                cues[cues.count - 1] = last
            } else {
                cues.append(Cue(start: e.pts, end: min(end, e.pts + 15), text: e.text))
            }
        }
        progress.value = 1
        return cues
    }

    /// Draws the shown objects as dark text on white (bright subtitle fill becomes black, dark outlines vanish)
    private static func render(_ placements: [Placement], objects: [Int: Object], palette: [(y: UInt8, a: UInt8)]?) -> CGImage? {
        guard let palette else { return nil }
        let shown = placements.compactMap { pl -> (Placement, Object)? in
            guard let o = objects[pl.object], o.width > 0, o.height > 0 else { return nil }
            return (pl, o)
        }
        guard !shown.isEmpty else { return nil }
        let pad = 16
        let minX = shown.map { $0.0.x }.min()!, minY = shown.map { $0.0.y }.min()!
        let maxX = shown.map { $0.0.x + ($0.0.crop?.w ?? $0.1.width) }.max()!
        let maxY = shown.map { $0.0.y + ($0.0.crop?.h ?? $0.1.height) }.max()!
        let w = maxX - minX + pad * 2, h = maxY - minY + pad * 2
        guard w > 0, h > 0, w < 8000, h < 8000 else { return nil }
        var canvas = [UInt8](repeating: 255, count: w * h)
        var inked = false

        for (pl, o) in shown {
            let px = decodeRLE(o.rle, width: o.width, height: o.height)
            let cx = pl.crop?.x ?? 0, cy = pl.crop?.y ?? 0
            let cw = pl.crop?.w ?? o.width, ch = pl.crop?.h ?? o.height
            for y in 0..<ch {
                let sy = y + cy
                guard sy >= 0, sy < o.height else { continue }
                let dy = pl.y - minY + pad + y
                for x in 0..<cw {
                    let sx = x + cx
                    guard sx >= 0, sx < o.width else { continue }
                    let e = palette[Int(px[sy * o.width + sx])]
                    guard e.a > 0 else { continue }
                    // Luma 16-235 weighted by opacity; bright fill -> dark ink
                    let ink = Int(e.y) * Int(e.a) / 255
                    let v = 255 - min(255, ink)
                    let dx = pl.x - minX + pad + x
                    if v < canvas[dy * w + dx] { canvas[dy * w + dx] = UInt8(v); if v < 128 { inked = true } }
                }
            }
        }
        guard inked else { return nil }

        // Small (DVD-size) pictures read better at 2x
        var outW = w, outH = h, pixels = canvas
        if h < 80 {
            outW = w * 2; outH = h * 2
            pixels = [UInt8](repeating: 255, count: outW * outH)
            for y in 0..<outH { for x in 0..<outW { pixels[y * outW + x] = canvas[(y / 2) * w + x / 2] } }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: outW, height: outH, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: outW,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// PGS run-length decoding into palette indices
    private static func decodeRLE(_ d: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h)
        var x = 0, y = 0, i = 0
        while i < d.count && y < h {
            let c = d[i]; i += 1
            if c != 0 {
                if x < w { px[y * w + x] = c }
                x += 1
                continue
            }
            guard i < d.count else { break }
            let f = d[i]; i += 1
            if f == 0 { x = 0; y += 1; continue }            // end of line
            var len = Int(f & 0x3F)
            var color: UInt8 = 0
            switch f >> 6 {
            case 0: break                                    // short run of colour 0
            case 1:                                          // long run of colour 0
                guard i < d.count else { return px }
                len = len << 8 | Int(d[i]); i += 1
            case 2:                                          // short run of a colour
                guard i < d.count else { return px }
                color = d[i]; i += 1
            default:                                         // long run of a colour
                guard i + 1 < d.count else { return px }
                len = len << 8 | Int(d[i]); color = d[i + 1]; i += 2
            }
            if color != 0 {
                let end = min(x + len, w)
                if x < end { for k in x..<end { px[y * w + k] = color } }
            }
            x += len
        }
        return px
    }

    /// Vision OCR, lines top to bottom; pieces on the same line joined left to right
    private static func recognize(_ img: CGImage, languages: [String], correct: Bool) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = correct
        req.recognitionLanguages = languages
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        do { try handler.perform([req]) } catch { return "" }
        let found: [(box: CGRect, text: String)] = (req.results ?? []).compactMap { o -> (box: CGRect, text: String)? in
            guard let c = o.topCandidates(1).first, c.confidence > 0.3 else { return nil }
            let t = c.string.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : (o.boundingBox, t)
        }
        // Vision's y goes up from the bottom
        let sorted = found.sorted { $0.box.midY > $1.box.midY }
        var lines: [[(box: CGRect, text: String)]] = []
        for f in sorted {
            if let last = lines.last?.first, abs(last.box.midY - f.box.midY) < min(last.box.height, f.box.height) * 0.5 {
                lines[lines.count - 1].append(f)
            } else {
                lines.append([f])
            }
        }
        return lines.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
            .map(cleanLine)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Common OCR slips in subtitles
    private static func cleanLine(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "|", with: "I")
        t = t.replacingOccurrences(of: "  ", with: " ")
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func srt(_ cues: [Cue]) -> String {
        func ts(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        return cues.enumerated().map { n, c in "\(n + 1)\n\(ts(c.start)) --> \(ts(c.end))\n\(c.text)\n" }
            .joined(separator: "\n")
    }
}

extension AppModel {
    /// Turns the selected PGS tracks of a file into temporary SRT files. Returns stream index -> SRT path
    /// for the tracks that worked; the rest keep the old behaviour (.sup or original kept).
    func ocrImageSubtitles(_ item: MediaItem, streams: [StreamInfo], id: UUID) async -> [Int: String] {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        var todo: [(StreamInfo, [String], Bool, String)] = []   // stream, languages, correction, sup path
        for s in streams {
            guard let v = PGS.visionLanguages(for: s.language) else {
                AppLog.write("OCR skipped \(item.fileName) track \(s.index): Vision can't read \(languageDisplayName(s.language))")
                continue
            }
            todo.append((s, v.langs, v.correct, tmp.appendingPathComponent("marquee-ocr-\(UUID().uuidString).sup").path))
        }
        guard !todo.isEmpty else { return [:] }

        // One pass over the file pulls out every track
        update(id) { $0.status = .working("Pulling out picture subtitles for OCR…") }
        var args = ["-hide_banner", "-nostdin", "-y", "-i", item.url.path]
        for t in todo { args += ["-map", "0:\(t.0.index)", "-c", "copy", t.3] }
        let r = await Shell.run(ffmpegPath, args)
        defer { for t in todo { try? fm.removeItem(atPath: t.3) } }
        guard r.status == 0 else {
            AppLog.write("OCR FAILED \(item.fileName): couldn't extract PGS\n" + r.stderr.split(whereSeparator: \.isNewline).suffix(8).joined(separator: "\n"))
            return [:]
        }

        var out: [Int: String] = [:]
        for (n, t) in todo.enumerated() {
            if cancelRequested { break }
            guard let data = fm.contents(atPath: t.3), !data.isEmpty else { continue }
            let progress = OCRProgress()
            let name = languageDisplayName(t.0.language) + (t.0.isForced ? " forced" : "")
            let started = Date()
            let langs = t.1, correct = t.2
            let work = Task.detached(priority: .userInitiated) { PGS.ocr(data, languages: langs, correct: correct, progress: progress) }
            while true {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if cancelRequested { progress.cancelled = true }
                let pct = Int(progress.value * 100)
                let label = todo.count > 1 ? " \(n + 1)/\(todo.count)" : ""
                update(id) { $0.status = .working("Reading \(name) subtitles (OCR\(label)) \(pct)%") }
                if progress.value >= 1 || progress.cancelled { break }
            }
            let cues = await work.value
            let secs = Int(Date().timeIntervalSince(started))
            guard !cues.isEmpty else {
                if !cancelRequested { AppLog.write("OCR found no text in \(item.fileName) track \(t.0.index) (\(name))") }
                continue
            }
            let srt = tmp.appendingPathComponent("marquee-ocr-\(UUID().uuidString).\(threeLetter(t.0.language)).srt")
            do {
                try PGS.srt(cues).write(to: srt, atomically: true, encoding: .utf8)
                out[t.0.index] = srt.path
                AppLog.write("OCR \(item.fileName) track \(t.0.index) (\(name)): \(cues.count) lines in \(secs) s")
            } catch {
                AppLog.write("OCR FAILED writing SRT for \(item.fileName): \(error.localizedDescription)")
            }
        }
        return out
    }
}
