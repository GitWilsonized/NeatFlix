import Foundation
import Accelerate
import AppKit

// MARK: - SRT

struct SRTCue { var start: Double; var end: Double; var text: String }

enum SRT {
    static func parse(_ s: String) -> [SRTCue] {
        let norm = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [SRTCue] = []
        for block in norm.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let a = time(parts[0]), let b = time(parts[1]) else { continue }
            let text = lines[(ti + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { cues.append(SRTCue(start: a, end: b, text: text)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// "01:02:03,456" (or with a dot); extra cue settings after the time are ignored
    static func time(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let p = t.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let s = Double(p[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }

    static func write(_ cues: [SRTCue]) -> String {
        func ts(_ t: Double) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        return cues.enumerated().map { n, c in "\(n + 1)\n\(ts(c.start)) --> \(ts(c.end))\n\(c.text)\n" }.joined(separator: "\n")
    }
}

// MARK: - Alignment

struct SyncResult {
    var offset: Double = 0        // seconds added after scaling
    var scale: Double = 1         // frame-rate correction
    var confidence: Double = 0    // peak strength (z-score); under SubSync.minConfidence = can't tell
    var identityConfidence: Double = 0
    var method = "audio"          // "audio", "framerate" (B, no audio match) or "none"
    /// A weaker peak (under minConfidence) that the first and second half of the subtitles each found on their own
    var confirmed = false

    var reliable: Bool { confidence >= SubSync.minConfidence || confirmed }
    var changes: Bool { method != "none" && (abs(offset) >= 0.15 || abs(scale - 1) > 0.0005) }

    var note: String {
        guard changes else { return reliable ? "in sync" : "sync not verified" }
        var parts: [String] = []
        if abs(scale - 1) > 0.0005 { parts.append("frame rate fixed") }
        if abs(offset) >= 0.15 { parts.append(String(format: "shifted %+.1f s", offset)) }
        return "synced: " + parts.joined(separator: ", ")
    }

    func apply(_ cues: [SRTCue]) -> [SRTCue] {
        cues.map { SRTCue(start: max(0, $0.start * scale + offset), end: max(0, $0.end * scale + offset), text: $0.text) }
    }
}

enum SubSync {
    static let frame = 0.02            // 20 ms steps
    static let maxShift = 300.0        // never move subtitles more than 5 minutes
    static let minConfidence = 7.0
    /// Peaks from here up get a second opinion: both halves of the subtitles have to land on the same shift
    static let secondOpinionFrom = 4.0
    /// Common frame-rate mix-ups: subtitles timed for 25 fps PAL on a 23.976 film and the like
    static let scales: [Double] = [1, 25 / 23.976, 23.976 / 25, 24 / 23.976, 23.976 / 24, 25 / 24, 24 / 25, 30 / 29.97, 29.97 / 30]

    /// Speech-likeness per 20 ms of the film from 8 kHz mono PCM (dialogue band, centre channel when there is one)
    static func speechSignal(fromPCM data: Data) -> [Float] {
        let perFrame = Int(8000 * frame)
        let count = data.count / 2 / perFrame
        guard count > 100 else { return [] }
        var energy = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for f in 0..<count {
                var e: Float = 0
                let base = f * perFrame
                for i in 0..<perFrame { let v = Float(s[base + i]); e += v * v }
                energy[f] = log10(e / Float(perFrame) + 1)
            }
        }
        // Robust z-score so loud and quiet films behave the same
        let sorted = energy.sorted()
        let median = sorted[sorted.count / 2]
        let mad = energy.map { abs($0 - median) }.sorted()[count / 2]
        let scale = max(1.4826 * mad, 0.05)
        let out = energy.map { min(3, max(-3, ($0 - median) / scale)) }
        return vDSP.add(-vDSP.mean(out), out)
    }

    static func cueSignal(_ cues: [SRTCue], scale: Double, length: Int) -> [Float] {
        var s = [Float](repeating: 0, count: length)
        for c in cues {
            let a = max(0, Int(c.start * scale / frame)), b = min(length, Int(c.end * scale / frame))
            if a < b { for i in a..<b { s[i] = 1 } }
        }
        return vDSP.add(-vDSP.mean(s), s)
    }

    /// Finds the shift (and frame-rate fix) that lines the subtitles up with the speech in the film
    static func align(_ cues: [SRTCue], speech: [Float], duration: Double?) -> SyncResult {
        var best = SyncResult(method: "none")
        guard cues.count >= 20, speech.count > 1000 else { return best }
        let maxLag = Int(maxShift / frame)
        var identity = 0.0
        for scale in scales {
            let subs = cueSignal(cues, scale: scale, length: speech.count)
            let corr = crossCorrelate(speech, subs)
            guard !corr.isEmpty else { continue }
            let n = corr.count
            // Lags within ±5 min: index k for "speech comes later", n-k for "speech comes earlier"
            var values: [Float] = []
            values.reserveCapacity(2 * maxLag + 1)
            for lag in -maxLag...maxLag { values.append(corr[lag >= 0 ? lag : n + lag]) }
            var mean: Float = 0, sd: Float = 0
            vDSP_normalize(values, 1, nil, 1, &mean, &sd, vDSP_Length(values.count))
            guard sd > 0 else { continue }
            var peak: Float = 0
            var at: vDSP_Length = 0
            vDSP_maxvi(values, 1, &peak, &at, vDSP_Length(values.count))
            let z = Double((peak - mean) / sd)
            if scale == 1 { identity = Double((values[maxLag] - mean) / sd) }
            // A frame-rate change has to beat "no change" clearly before it's trusted
            let bar = scale == 1 ? best.confidence : best.confidence * 1.15
            if z > bar {
                best = SyncResult(offset: Double(Int(at) - maxLag) * frame, scale: scale, confidence: z, method: "audio")
            }
        }
        best.identityConfidence = identity
        // Second opinion for a weaker peak (e.g. sparse dialogue, loud score): split the lines in two by time and line
        // each half up on its own. Two independent halves landing within 0.3 s of the same shift doesn't happen by chance.
        if !best.reliable, best.method == "audio", best.confidence >= secondOpinionFrom, best.confidence > identity + 1.5 {
            let mid = cues.count / 2
            let halves = [Array(cues[..<mid]), Array(cues[mid...])]
            let found = halves.compactMap { h -> (offset: Double, z: Double)? in
                h.count >= 20 ? peak(h, speech: speech, scale: best.scale, maxLag: maxLag) : nil
            }
            if found.count == 2, found.allSatisfy({ abs($0.offset - best.offset) <= 0.3 && $0.z >= 3 }) {
                best.confirmed = true
            }
        }
        if !best.reliable {
            // B: no clear match in the audio, but the last line falls well after the end at the PAL/film ratio
            if let d = duration, let last = cues.last?.end, last > d + 30 {
                let ratio = last / d
                if abs(ratio - 25 / 23.976) < 0.01 || abs(ratio - 25 / 24) < 0.01 {
                    return SyncResult(offset: 0, scale: 1 / ratio, confidence: best.confidence, identityConfidence: identity, method: "framerate")
                }
            }
            best.method = "none"
        }
        return best
    }

    /// Best shift and its strength for one frame-rate scale
    static func peak(_ cues: [SRTCue], speech: [Float], scale: Double, maxLag: Int) -> (offset: Double, z: Double)? {
        let corr = crossCorrelate(speech, cueSignal(cues, scale: scale, length: speech.count))
        guard !corr.isEmpty else { return nil }
        let n = corr.count
        var values: [Float] = []
        values.reserveCapacity(2 * maxLag + 1)
        for lag in -maxLag...maxLag { values.append(corr[lag >= 0 ? lag : n + lag]) }
        var mean: Float = 0, sd: Float = 0
        vDSP_normalize(values, 1, nil, 1, &mean, &sd, vDSP_Length(values.count))
        guard sd > 0 else { return nil }
        var top: Float = 0
        var at: vDSP_Length = 0
        vDSP_maxvi(values, 1, &top, &at, vDSP_Length(values.count))
        return (Double(Int(at) - maxLag) * frame, Double((top - mean) / sd))
    }

    /// corr[k] = Σ a[t + k] · b[t], zero-padded (no wrap-around), via FFT
    static func crossCorrelate(_ a: [Float], _ b: [Float]) -> [Float] {
        let need = a.count + b.count
        var log2n: vDSP_Length = 1
        while (1 << log2n) < need { log2n += 1 }
        let size = 1 << Int(log2n)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var ar = [Float](repeating: 0, count: size), ai = [Float](repeating: 0, count: size)
        var br = [Float](repeating: 0, count: size), bi = [Float](repeating: 0, count: size)
        ar.replaceSubrange(0..<a.count, with: a)
        br.replaceSubrange(0..<b.count, with: b)
        ar.withUnsafeMutableBufferPointer { arp in
            ai.withUnsafeMutableBufferPointer { aip in
                br.withUnsafeMutableBufferPointer { brp in
                    bi.withUnsafeMutableBufferPointer { bip in
                        var A = DSPSplitComplex(realp: arp.baseAddress!, imagp: aip.baseAddress!)
                        var B = DSPSplitComplex(realp: brp.baseAddress!, imagp: bip.baseAddress!)
                        vDSP_fft_zip(setup, &A, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_fft_zip(setup, &B, 1, log2n, FFTDirection(FFT_FORWARD))
                        for k in 0..<size {     // A · conj(B)
                            let re = arp[k] * brp[k] + aip[k] * bip[k]
                            let im = aip[k] * brp[k] - arp[k] * bip[k]
                            arp[k] = re
                            aip[k] = im
                        }
                        vDSP_fft_zip(setup, &A, 1, log2n, FFTDirection(FFT_INVERSE))
                    }
                }
            }
        }
        return ar
    }

    // MARK: A: candidate ranking

    private static let editionWords = ["extended", "directors", "director's", "final cut", "theatrical", "unrated", "uncut", "remastered", "imax", "special edition"]
    private static let sourceWords = ["bluray", "blu-ray", "bdrip", "brrip", "remux", "uhd", "web-dl", "webdl", "webrip", "web", "hdtv", "dvdrip", "hdrip", "amzn", "nf", "dsnp", "hmax", "atvp"]

    static func tokens(_ s: String) -> Set<String> {
        Set(s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init).filter { $0.count > 1 })
    }

    /// How well a subtitle's release name fits this file (file name plus the release folder it came in)
    static func score(release: String, for item: MediaItem) -> Double {
        let mine = (item.url.deletingPathExtension().lastPathComponent + " " + item.url.deletingLastPathComponent().lastPathComponent).lowercased()
        let theirs = release.lowercased()
        let titleWords = tokens(item.match?.title ?? item.parsed.title)
        let a = tokens(mine).subtracting(titleWords), b = tokens(theirs).subtracting(titleWords)
        var s = Double(a.intersection(b).count) * 2
        for w in sourceWords where mine.contains(w) && theirs.contains(w) { s += 2 }
        for r in ["2160p", "1080p", "720p", "480p"] where mine.contains(r) && theirs.contains(r) { s += 1 }
        // A different cut has different timing, which no shift can fix
        for e in editionWords where mine.contains(e) != theirs.contains(e) { s -= 4 }
        return s
    }

    static func rank(_ results: [SubtitleResult], for item: MediaItem) -> [SubtitleResult] {
        results.sorted {
            if $0.hashMatch != $1.hashMatch { return $0.hashMatch }
            let a = score(release: $0.release + " " + $0.fileName, for: item) + log10(Double($0.downloads) + 1)
            let b = score(release: $1.release + " " + $1.fileName, for: item) + log10(Double($1.downloads) + 1)
            return a > b
        }
    }
}

/// Speech signals of recent films, so several subtitles for one film decode its audio once
@MainActor final class SpeechCache {
    static let shared = SpeechCache()
    private var store: [(key: String, value: [Float])] = []
    func get(_ k: String) -> [Float]? { store.first { $0.key == k }?.value }
    func put(_ k: String, _ v: [Float]) {
        store.removeAll { $0.key == k }
        store.append((k, v))
        if store.count > 3 { store.removeFirst() }
    }
}

extension AppModel {
    /// Decodes the dialogue band of the film's main audio and turns it into a speech signal (cached)
    func speechSignal(for item: MediaItem, id: UUID) async -> [Float]? {
        guard let info = item.info, ffmpegFound else { return nil }
        let key = item.url.path + "|\(info.size)"
        if let s = SpeechCache.shared.get(key) { return s }
        let audio = info.streams.filter { $0.type == "audio" && !$0.isCommentary }
        guard let a = audio.first(where: \.isDefault) ?? audio.first ?? info.streams.first(where: { $0.type == "audio" }) else { return nil }
        update(id) { $0.status = .working("Checking subtitle timing (listening for dialogue)…") }
        let filter = (a.channels > 2 ? "pan=mono|c0=FC," : "") + "highpass=f=200,lowpass=f=3500"
        var args = ["-hide_banner", "-nostdin", "-v", "error", "-i", item.url.path, "-map", "0:\(a.index)", "-vn", "-sn", "-dn", "-af", filter]
        if a.channels <= 2 { args += ["-ac", "1"] }
        args += ["-ar", "8000", "-f", "s16le", "-"]
        let r = await Shell.run(ffmpegPath, args)
        guard r.status == 0, !r.stdout.isEmpty else {
            AppLog.write("Sync check: couldn't decode audio of \(item.fileName): \(r.stderr.prefix(300))")
            return nil
        }
        let pcm = r.stdout
        let signal = await Task.detached(priority: .userInitiated) { SubSync.speechSignal(fromPCM: pcm) }.value
        guard !signal.isEmpty else { return nil }
        SpeechCache.shared.put(key, signal)
        return signal
    }

    /// Lines subtitle text up with the film. Returns the corrected SRT text (nil when nothing needs changing) and what happened.
    func syncSubtitleText(_ text: String, item: MediaItem, id: UUID) async -> (text: String?, result: SyncResult) {
        let cues = SRT.parse(text)
        guard cues.count >= 20, let speech = await speechSignal(for: item, id: id) else { return (nil, SyncResult(method: "none")) }
        let duration = item.info?.duration
        let result = await Task.detached(priority: .userInitiated) { SubSync.align(cues, speech: speech, duration: duration) }.value
        return (result.changes ? SRT.write(result.apply(cues)) : nil, result)
    }

    /// Fixes a subtitle file beside the video in place (the old one goes to the Trash, so Cmd+Z restores it)
    @discardableResult
    func syncSubtitleFile(_ url: URL, item: MediaItem, id: UUID, recordUndo: Bool = true) async -> SyncResult? {
        guard url.pathExtension.lowercased() == "srt", let text = SubCleaner.read(url) else { return nil }
        let (fixed, result) = await syncSubtitleText(text, item: item, id: id)
        AppLog.write(String(format: "Sync %@: %@ (offset %+.2f s, scale %.5f, confidence %.1f, unchanged %.1f%@)",
                            url.lastPathComponent, result.note, result.offset, result.scale, result.confidence, result.identityConfidence,
                            result.confirmed ? ", confirmed by both halves" : ""))
        markSync(url.path, result)
        guard let fixed else { return result }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".marquee-sync-\(UUID().uuidString).srt")
        guard (try? fixed.write(to: tmp, atomically: true, encoding: .utf8)) != nil else { return result }
        if recordUndo {
            guard (try? trashRecorded(url)) != nil else { try? FileManager.default.removeItem(at: tmp); return result }
            try? FileManager.default.moveItem(at: tmp, to: url)
            record(.created(url))
        } else {
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
        }
        return result
    }

    /// Remembers which subtitle files couldn't be verified, for the Needs attention filter
    func markSync(_ path: String, _ r: SyncResult) {
        if r.reliable || r.changes { unverifiedSubs.remove(path) } else { unverifiedSubs.insert(path) }
    }

    /// Synced temporary copy for embedding, or nil if the timing is already right (or can't be checked)
    func syncedSubtitleCopy(_ path: String, item: MediaItem, id: UUID) async -> String? {
        guard autoSyncSubs, path.lowercased().hasSuffix(".srt"), let text = SubCleaner.read(URL(fileURLWithPath: path)) else { return nil }
        let (fixed, result) = await syncSubtitleText(text, item: item, id: id)
        AppLog.write(String(format: "Sync before embedding %@: %@ (offset %+.2f s, scale %.5f, confidence %.1f%@)",
                            (path as NSString).lastPathComponent, result.note, result.offset, result.scale, result.confidence,
                            result.confirmed ? ", confirmed by both halves" : ""))
        guard let fixed else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("marquee-sync-\(UUID().uuidString).srt")
        return (try? fixed.write(to: tmp, atomically: true, encoding: .utf8)) != nil ? tmp.path : nil
    }

    /// Actions > Sync Subtitles: checks every subtitle file beside the selected videos against their audio
    func syncSubtitles(_ only: [UUID]? = nil) {
        let ids = (only ?? targets).filter { id in items.first { $0.id == id }?.info != nil }
        guard !ids.isEmpty, !busy else { return }
        busy = true
        cancelRequested = false
        beginUndo("Sync Subtitles")
        Task {
            defer { endUndo(); busy = false }
            var fixed = 0, checked = 0, unsure = 0
            for id in ids {
                if cancelRequested { break }
                guard let item = items.first(where: { $0.id == id }) else { continue }
                var notes: [String] = []
                for sub in Sidecars.find(for: item.url) where sub.path.lowercased().hasSuffix(".srt") {
                    if cancelRequested { break }
                    guard let r = await syncSubtitleFile(URL(fileURLWithPath: sub.path), item: item, id: id) else { continue }
                    checked += 1
                    if r.changes { fixed += 1 } else if !r.reliable { unsure += 1 }
                    notes.append(r.note)
                }
                // Subtitle tracks already inside the video (text ones): checked the same way, re-embedded if they were off
                if !cancelRequested, ffmpegFound, let current = items.first(where: { $0.id == id }) {
                    for r in await syncEmbeddedSubs(current, id: id) {
                        checked += 1
                        if r.changes { fixed += 1 } else if !r.reliable { unsure += 1 }
                        notes.append(r.note)
                    }
                }
                update(id) {
                    $0.status = notes.isEmpty ? .done("No text subtitles to sync") : .done("Subtitles " + Array(Set(notes)).sorted().joined(separator: "; "))
                    $0.externalSubs = AppModel.refreshedSidecars(old: $0.externalSubs, for: $0.url)
                }
            }
            status = cancelRequested ? "Stopped." :
                "Checked \(checked) subtitle file\(checked == 1 ? "" : "s"): \(fixed) re-timed" + (unsure > 0 ? ", \(unsure) couldn't be lined up with the dialogue (check one line in a player; if it's right, the timing is fine)" : "") + "."
        }
    }

    /// Text subtitle tracks inside the video that Sync can re-time (styled ASS/SSA is left alone so its styling survives)
    static let syncableEmbeddedCodecs: Set<String> = ["subrip", "srt", "mov_text", "tx3g", "webvtt", "text"]

    /// Sync Subtitles for tracks already embedded: each full (not forced) text track is read out to SRT, lined up with
    /// the dialogue, and any that were off are put back in place of the old track in one pass (same container, same
    /// position, language, title and flags; every other track copied as-is). The old video goes to the Trash, so Cmd+Z restores it.
    func syncEmbeddedSubs(_ item: MediaItem, id: UUID) async -> [SyncResult] {
        guard let info = item.info else { return [] }
        let tracks = info.streams.filter {
            $0.type == "subtitle" && AppModel.syncableEmbeddedCodecs.contains($0.codec) && !$0.isForced && !$0.forcedGuessed
        }
        guard !tracks.isEmpty else { return [] }
        let fm = FileManager.default
        let src = item.url
        var results: [SyncResult] = []
        var fixes: [Int: (path: String, stream: StreamInfo)] = [:]     // stream index → re-timed SRT
        for t in tracks {
            if cancelRequested { break }
            update(id) { $0.status = .working("Reading embedded subtitle track \(t.index)…") }
            let r = await Shell.run(ffmpegPath, ["-hide_banner", "-nostdin", "-v", "error", "-i", src.path,
                                                 "-map", "0:\(t.index)", "-c:s", "srt", "-f", "srt", "-"])
            guard r.status == 0, !r.stdout.isEmpty else {
                AppLog.write("Sync embedded track \(t.index) of \(item.fileName): couldn't read it: \(r.stderr.prefix(300))")
                continue
            }
            let text = String(decoding: r.stdout, as: UTF8.self)
            let (fixed, result) = await syncSubtitleText(text, item: item, id: id)
            let label = [t.language, t.title].filter { !$0.isEmpty }.joined(separator: " ")
            AppLog.write(String(format: "Sync embedded track %d (%@) of %@: %@ (offset %+.2f s, scale %.5f, confidence %.1f, unchanged %.1f%@)",
                                t.index, label, item.fileName, result.note, result.offset, result.scale, result.confidence,
                                result.identityConfidence, result.confirmed ? ", confirmed by both halves" : ""))
            if result.method == "none" && SRT.parse(text).count < 20 { continue }    // too few lines to check: not counted
            results.append(result)
            guard let fixed else { continue }
            let tmp = fm.temporaryDirectory.appendingPathComponent("marquee-sync-\(UUID().uuidString).srt")
            guard (try? fixed.write(to: tmp, atomically: true, encoding: .utf8)) != nil else { continue }
            fixes[t.index] = (tmp.path, t)
        }
        defer { for f in fixes.values { try? fm.removeItem(atPath: f.path) } }
        guard !fixes.isEmpty, !cancelRequested else { return results }

        // Put the re-timed tracks back where the old ones were
        let ext = src.pathExtension.lowercased()
        let mp4 = ext != "mkv" && ext != "webm"
        let temp = src.deletingLastPathComponent().appendingPathComponent(".\(src.deletingPathExtension().lastPathComponent).marquee-tmp.\(src.pathExtension)")
        let keep = info.streams.filter { ["video", "audio", "subtitle", "attachment"].contains($0.type) }
        let order = fixes.keys.sorted()
        var a = ["-hide_banner", "-nostdin", "-y", "-i", src.path]
        for k in order { a += ["-i", fixes[k]!.path] }
        for s in keep {
            if let n = order.firstIndex(of: s.index) { a += ["-map", "\(n + 1):0"] } else { a += ["-map", "0:\(s.index)"] }
        }
        a += ["-c", "copy"]
        for (n, s) in keep.enumerated() {
            if let f = fixes[s.index] {
                a += ["-c:\(n)", mp4 ? "mov_text" : "srt", "-metadata:s:\(n)", "language=\(f.stream.language)"]
                if !f.stream.title.isEmpty {
                    a += ["-metadata:s:\(n)", "title=\(f.stream.title)"]
                    if mp4 { a += ["-metadata:s:\(n)", "handler_name=\(f.stream.title)"] }
                }
                let flags = [f.stream.isDefault ? "default" : nil, f.stream.isHearingImpaired ? "hearing_impaired" : nil].compactMap { $0 }
                a += ["-disposition:\(n)", flags.isEmpty ? "0" : flags.joined(separator: "+")]
            } else if !mp4 && (s.codec == "mov_text" || s.codec == "tx3g") {
                a += ["-c:\(n)", "srt"]     // MKV can't hold mov_text
            }
        }
        a += ["-map_metadata", "0", "-map_chapters", "0"]
        if mp4 { a += ["-movflags", "+faststart"] }
        a += ["-progress", "pipe:1", "-nostats", temp.path]

        update(id) { $0.status = .working("Putting the re-timed subtitles back…"); $0.failure = nil }
        AppLog.write("Re-embed synced subtitles \(src.path)\n    ffmpeg \(a.joined(separator: " "))")
        let (code, errText) = await runFFmpeg(a, duration: info.duration, id: id, label: "Re-embedding")
        guard code == 0 else {
            try? fm.removeItem(at: temp)
            let tail = errText.split(whereSeparator: \.isNewline).suffix(20).joined(separator: "\n")
            AppLog.write("Re-embed FAILED \(item.fileName)\n" + tail)
            update(id) {
                $0.failure = Failure(step: "Sync Subtitles", summary: "ffmpeg couldn't put the re-timed subtitles back into this video.",
                                     advice: "The original is untouched. The details are below and in the Log.", detail: tail)
            }
            return results.map { var r = $0; r.method = "none"; return r }
        }
        let outInfo = await Probe.run(ffprobe: ffprobePath, url: temp)
        if let x = info.duration, let y = outInfo?.duration, abs(x - y) > 2 {
            try? fm.removeItem(at: temp)
            AppLog.write("Re-embed FAILED \(item.fileName): output length didn't match; original kept")
            return results.map { var r = $0; r.method = "none"; return r }
        }
        do {
            try trashRecorded(src)
            try fm.moveItem(at: temp, to: src)
            record(.created(src))
        } catch {
            AppLog.write("Re-embed FAILED placing \(item.fileName): \(error.localizedDescription)")
            return results.map { var r = $0; r.method = "none"; return r }
        }
        if setFinderIcon, let path = item.posterPath, let url = try? await Artwork.image(path), let img = NSImage(contentsOf: url) {
            _ = setIconRecorded(Artwork.squareIcon(from: img), for: src)
        }
        AppLog.write("Re-embed OK \(item.fileName): \(fixes.count) subtitle track(s) re-timed")
        update(id) {
            $0.info = outInfo
            $0.trackSelection = nil
            $0.iconVersion += 1
        }
        return results
    }
}
