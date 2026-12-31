import SwiftUI
import AppKit

// MARK: Settings

/// Re-encoding (transcoding) settings. With both boxes unticked, Convert works exactly as before: tracks are copied.
/// The boxes start unticked every launch; only a saved preset turns them on.
struct TranscodeSettings: Codable, Equatable {
    var video = false
    var audio = false
    // Video
    var mode = "size"            // "size" = aim for a file size, "quality" = constant quality
    var targetGB = 8.0
    var quality = 60.0           // 1–100 (VideoToolbox -q:v; mapped to CRF for x265)
    var resolution = "keep"      // keep, 2160, 1080, 720 (only ever scales down)
    var codec = "hevc"           // hevc (10-bit), h264
    var encoder = "hardware"     // hardware (Apple VideoToolbox), software (x265 / x264)
    var hdr = "keep"             // keep (HDR10/HLG kept), sdr (tone-mapped)
    var includeDV = false        // re-encode Dolby Vision files too (Dolby Vision layer is lost, HDR10 kept)
    var onlyIfLarger = true      // size mode: skip files already at or under the target
    var hwPipeline = true        // decode and scale on the media engine too (VideoToolbox), not just encode
    var fasterEncode = false     // VideoToolbox prio_speed / x265 "medium": quicker, slightly lower quality
    var cropBars = false         // remove black bars baked into the picture (detected, never cuts picture)
    // Audio
    var audioCodec = "eac3"      // eac3 (5.1, 640 kbps), aac (stereo, 256 kbps)
    var audioOnlyLossless = true // only TrueHD, DTS, PCM, FLAC (lossy AC3/E-AC3/AAC are already small)
    var keepAtmos = false        // leave Dolby Atmos tracks alone (ffmpeg can't write Atmos)

    init() {}
    /// Older saved settings lack newer fields; missing ones keep their defaults
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TranscodeSettings()
        video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? d.video
        audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? d.audio
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? d.mode
        targetGB = try c.decodeIfPresent(Double.self, forKey: .targetGB) ?? d.targetGB
        quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? d.quality
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution) ?? d.resolution
        codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? d.codec
        encoder = try c.decodeIfPresent(String.self, forKey: .encoder) ?? d.encoder
        hdr = try c.decodeIfPresent(String.self, forKey: .hdr) ?? d.hdr
        includeDV = try c.decodeIfPresent(Bool.self, forKey: .includeDV) ?? d.includeDV
        onlyIfLarger = try c.decodeIfPresent(Bool.self, forKey: .onlyIfLarger) ?? d.onlyIfLarger
        hwPipeline = try c.decodeIfPresent(Bool.self, forKey: .hwPipeline) ?? d.hwPipeline
        fasterEncode = try c.decodeIfPresent(Bool.self, forKey: .fasterEncode) ?? d.fasterEncode
        cropBars = try c.decodeIfPresent(Bool.self, forKey: .cropBars) ?? d.cropBars
        audioCodec = try c.decodeIfPresent(String.self, forKey: .audioCodec) ?? d.audioCodec
        audioOnlyLossless = try c.decodeIfPresent(Bool.self, forKey: .audioOnlyLossless) ?? d.audioOnlyLossless
        keepAtmos = try c.decodeIfPresent(Bool.self, forKey: .keepAtmos) ?? d.keepAtmos
    }

    /// Bitrate-targeted encodes land close to the target but not exactly on it
    static let sizeMargin = 0.05
    /// The finished file's size to aim for: video, audio and container together
    func targetBytes(duration: Double, width: Int) -> Int64 { Int64(targetGB * 1_000_000_000) }
    /// The likely range of the finished file, e.g. "7.6–8.4 GB"
    var sizeRange: String {
        String(format: "%.1f–%.1f GB", targetGB * (1 - Self.sizeMargin), targetGB * (1 + Self.sizeMargin))
    }
    /// Short description of the size setting, for alerts and the Run All preview
    var sizeSummary: String { String(format: "%.1f GB finished file (%@)", targetGB, sizeRange) }
}

/// What Convert will do to one file's video and audio
struct TranscodeJob {
    var inputArgs: [String] = []     // before -i: hardware decoding
    var usesGPU = false              // frames stay on the media engine (decode → scale_vt → encode)
    var crop = ""                    // "w:h:x:y" when black bars are removed
    var videoArgs: [String] = []     // per-stream options for the main video; "%o" = its output index
    var reencodeAudio = false
    var audioCodec = "eac3"
    var audioOnlyLossless = true
    var keepAtmos = false
    var notes: [String] = []         // why something was skipped, for the log and the preview
    var outWidth = 0, outHeight = 0
    var videoKbps = 0
    var targetBytes: Int64 = 0
    var isActive: Bool { !videoArgs.isEmpty || reencodeAudio }
}

extension StreamInfo {
    var isLosslessOrHugeAudio: Bool {
        ["truehd", "mlp", "dts", "flac", "alac"].contains(codec) || codec.hasPrefix("pcm_")
    }
    var isAtmos: Bool { profile.lowercased().contains("atmos") || title.lowercased().contains("atmos") }
    var isDolbyVision: Bool { hdr.contains("DV") }
    var isHDR: Bool { !hdr.isEmpty || colorPrimaries.lowercased().contains("bt2020") }
}

// MARK: Planning

extension AppModel {
    /// Encoders and filters this ffmpeg has (hevc_videotoolbox, libx265, zscale…), read once
    func ensureFFmpegCaps() async {
        guard ffmpegCaps.isEmpty, ffmpegFound else { return }
        var caps = Set<String>()
        for flag in ["-encoders", "-filters"] {
            let r = await Shell.run(ffmpegPath, ["-hide_banner", flag])
            for line in String(decoding: r.stdout, as: UTF8.self).split(separator: "\n") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2 { caps.insert(String(parts[1])) }
            }
        }
        ffmpegCaps = caps.isEmpty ? ["?"] : caps
    }

    var canHardwareHEVC: Bool { ffmpegCaps.contains("hevc_videotoolbox") }
    var canX265: Bool { ffmpegCaps.contains("libx265") }
    var canX264: Bool { ffmpegCaps.contains("libx264") }
    var canToneMap: Bool { ffmpegCaps.contains("zscale") && ffmpegCaps.contains("tonemap") }

    /// Rough bitrate for a kept audio track when ffprobe didn't report one, in kbps
    func audioKbps(_ s: StreamInfo) -> Int {
        if s.bitRate > 0 { return s.bitRate / 1000 }
        switch s.codec {
        case "truehd", "mlp": return 4000
        case "dts": return s.profile.contains("MA") ? 3500 : 1509
        case "flac", "alac": return 2000
        case "eac3", "ac3": return 640
        case "aac": return 256
        default: return s.codec.hasPrefix("pcm_") ? 4600 : 640
        }
    }

    func audioGetsReencoded(_ s: StreamInfo, _ t: TranscodeSettings) -> Bool {
        guard t.audio else { return false }
        if t.keepAtmos && s.isAtmos { return false }
        return t.audioOnlyLossless ? s.isLosslessOrHugeAudio : !(s.codec == t.audioCodec)
    }

    /// The re-encode settings for one file, or notes saying why its video is left alone
    /// What Convert re-encodes right now: the Transcode tab, or the Transcode / Crop Black Bars action's settings
    var effectiveTranscode: TranscodeSettings { transcodeOverride ?? transcode }

    func transcodeJob(for it: MediaItem, settings t: TranscodeSettings? = nil, allowGPU: Bool = true) -> TranscodeJob {
        let t = t ?? effectiveTranscode
        var job = TranscodeJob()
        guard t.video || t.audio, let info = it.info else { return job }
        // Audio counts only if a kept track would actually change
        if t.audio {
            let sel = trackSelection(for: it)
            job.reencodeAudio = info.streams.contains { $0.type == "audio" && sel.contains($0.index) && audioGetsReencoded($0, t) }
        }
        job.audioCodec = t.audioCodec
        job.audioOnlyLossless = t.audioOnlyLossless
        job.keepAtmos = t.keepAtmos
        guard t.video, let v = info.mainVideo, v.width > 0 else { return job }
        let duration = info.duration ?? 0

        if v.isDolbyVision && !t.includeDV {
            job.notes.append("Dolby Vision video left as it is (re-encoding would lose Dolby Vision; turn on “Re-encode Dolby Vision files too” in Transcode)")
            return job
        }
        let hdrSource = v.isHDR
        let toSDR = hdrSource && (t.hdr == "sdr" || t.codec == "h264")
        if toSDR && !canToneMap {
            job.notes.append("Video left as it is: turning HDR into SDR needs an ffmpeg with the zscale filter (Homebrew's has it)")
            return job
        }
        let software = t.encoder == "software"
        let encoder: String
        switch (t.codec, software) {
        case ("h264", false): encoder = "h264_videotoolbox"
        case ("h264", true): encoder = canX264 ? "libx264" : "h264_videotoolbox"
        case (_, true): encoder = canX265 ? "libx265" : "hevc_videotoolbox"
        default: encoder = "hevc_videotoolbox"
        }
        if software && !encoder.hasPrefix("lib") {
            job.notes.append("This ffmpeg has no \(t.codec == "h264" ? "x264" : "x265"), so Apple's hardware encoder is used")
        }
        let tenBit = t.codec == "hevc"

        // Black bars baked into the picture (detected beforehand; "none" = no bars)
        var srcW = v.width, srcH = v.height
        if t.cropBars, let c = it.crop, c != "none" {
            let n = c.split(separator: ":").compactMap { Int($0) }
            if n.count == 4 { job.crop = c; srcW = n[0]; srcH = n[1] }
        }
        // Size: a fixed width per setting, height follows the picture's own shape (never squeezed, never padded,
        // never upscaled). Narrow films (4:3, IMAX) come out taller than the label, which keeps the whole picture.
        var outW = srcW, outH = srcH
        let targetW = ["2160": 3840, "1080": 1920, "720": 1280][t.resolution] ?? 0
        let scaling = targetW > 0 && srcW > targetW
        if scaling {
            outW = targetW
            outH = Int((Double(srcH) * Double(targetW) / Double(srcW) / 2).rounded()) * 2
        }
        job.outWidth = outW
        job.outHeight = outH
        let targetBytes = t.targetBytes(duration: duration, width: outW)
        if t.mode == "size" && t.onlyIfLarger && info.size > 0 && info.size <= Int64(Double(targetBytes) * 1.05) {
            job.notes.append("Video left as it is: the file is already \(formatBytes(info.size)), at or under its \(formatBytes(targetBytes)) target")
            job.outWidth = 0; job.outHeight = 0
            return job
        }

        // Fastest path: decode, scale and encode all on the media engine. Needs a VideoToolbox encoder, a source
        // the Mac decodes in hardware, and nothing that has to run on the CPU (crop, HDR → SDR).
        let hwDecodable = ["hevc", "h264"].contains(v.codec)
        let sourceTenBit = v.bitDepth >= 10 || v.pixelFormat.contains("10")
        job.usesGPU = allowGPU && t.hwPipeline && encoder.hasSuffix("videotoolbox") && hwDecodable && !toSDR
            && job.crop.isEmpty && (!scaling || ffmpegCaps.contains("scale_vt"))
        var filters: [String] = []
        if job.usesGPU {
            job.inputArgs = ["-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld"]
            if scaling { filters.append("scale_vt=w=\(outW):h=\(outH)") }
        } else {
            // Hardware decode into normal memory (falls back to software for formats the Mac can't decode)
            if allowGPU && t.hwPipeline && hwDecodable { job.inputArgs = ["-hwaccel", "videotoolbox"] }
            if !job.crop.isEmpty { filters.append("crop=\(job.crop)") }
            if scaling { filters.append("scale=\(outW):\(outH):flags=\(software ? "lanczos" : "bicubic")") }
            if toSDR {
                filters.append("zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv")
            }
            filters.append("format=\(tenBit ? (encoder == "libx265" ? "yuv420p10le" : "p010le") : "yuv420p")")
        }

        var a = ["-c:%o", encoder]
        if !filters.isEmpty { a += ["-filter:%o", filters.joined(separator: ",")] }
        if encoder.hasSuffix("videotoolbox") {
            a += ["-allow_sw:%o", "1"]
            if t.fasterEncode { a += ["-prio_speed:%o", "1"] }
        }
        if t.codec == "hevc" {
            a += ["-tag:%o", "hvc1"]
            // On the GPU path frames keep the source's bit depth, so 8-bit sources stay Main
            if encoder == "hevc_videotoolbox" { a += ["-profile:%o", (job.usesGPU && !sourceTenBit) ? "main" : "main10"] }
        } else {
            a += ["-profile:%o", "high"]
        }
        if encoder == "libx265" || encoder == "libx264" { a += ["-preset:%o", t.fasterEncode ? "medium" : "slow"] }

        // Rate
        if t.mode == "size" && duration > 0 {
            let sel = trackSelection(for: it)
            let mp4 = Remuxer.outputExtension(for: it.url, container: it.containerOverride ?? remux.container) != "mkv"
            var audio = 0
            for s in info.streams where s.type == "audio" && sel.contains(s.index) {
                if audioGetsReencoded(s, t) {
                    audio += (t.audioCodec == "aac" || s.channels <= 2) ? 256 : 640
                } else {
                    audio += audioKbps(s)
                    if mp4 && remux.addCompatAudio && Remuxer.incompatibleAudio.contains(s.codec) { audio += s.channels > 2 ? 640 : 256 }
                }
            }
            let totalKbps = Double(targetBytes) * 8 / duration / 1000 * 0.985      // ~1.5% container overhead
            let kbps = max(800, Int(totalKbps) - audio)
            job.videoKbps = kbps
            job.targetBytes = targetBytes
            a += ["-b:%o", "\(kbps)k", "-maxrate:%o", "\(kbps * 3 / 2)k", "-bufsize:%o", "\(kbps * 2)k"]
        } else {
            if encoder.hasPrefix("lib") {
                let crf = Int((34 - t.quality * 0.16).rounded())          // 60 -> 24, 80 -> 21
                a += ["-crf:%o", "\(crf)"]
            } else {
                a += ["-q:%o", "\(Int(t.quality))"]
            }
        }

        // Colour: keep HDR10/HLG signalling, or mark the tone-mapped result as plain SDR
        if hdrSource && !toSDR {
            let trc = v.hdr.contains("HLG") ? "arib-std-b67" : "smpte2084"
            a += ["-color_primaries:%o", "bt2020", "-color_trc:%o", trc, "-colorspace:%o", "bt2020nc"]
            if encoder == "libx265" {
                a += ["-x265-params:%o", "hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=\(trc):colormatrix=bt2020nc"]
            }
        } else if toSDR {
            a += ["-color_primaries:%o", "bt709", "-color_trc:%o", "bt709", "-colorspace:%o", "bt709"]
        }
        if v.isDolbyVision { job.notes.append("Dolby Vision is dropped by re-encoding; the picture stays HDR10") }
        job.videoArgs = a
        return job
    }

    /// Bits per pixel per frame: how starved the encoder is. Thresholds tuned per codec and encoder.
    func qualityRating(_ job: TranscodeJob, fps: Double) -> (label: String, color: Color, hint: String)? {
        guard job.videoKbps > 0, job.outWidth > 0 else { return nil }
        let bpp = Double(job.videoKbps * 1000) / (Double(job.outWidth * job.outHeight) * max(fps, 23.976))
        var scale = transcode.codec == "h264" ? 1.6 : 1.0
        if transcode.encoder == "software" { scale *= 0.75 }
        switch bpp / scale {
        case 0.07...: return ("Excellent", .green, "Close to the original.")
        case 0.045..<0.07: return ("Good", .green, "Hard to tell from the original on a TV.")
        case 0.028..<0.045: return ("Fair", .yellow, "Fine for most films; grainy or dark scenes may look soft.")
        default:
            let hint = job.outWidth > 1920 ? "Too few bits for 4K. Pick 1080p, or raise the target size." : "Raise the target size."
            return ("Low", .orange, hint)
        }
    }

    // MARK: Sample

    /// Encodes 30 seconds from 40% into the film with the current settings and opens it, so quality can be checked
    /// before spending an hour. The estimate scales the sample's size to the whole film.
    func encodeSample(_ id: UUID) {
        guard let it = items.first(where: { $0.id == id }), let info = it.info, let d = info.duration, d > 60 else { return }
        Task {
            await ensureFFmpegCaps()
            var t = transcode
            t.video = true
            t.onlyIfLarger = false          // the sample always runs, even for files already under the target
            let check = transcodeJob(for: it, settings: t)
            guard !check.videoArgs.isEmpty else {
                transcodeSampleNote = check.notes.first ?? "This file's video wouldn't be re-encoded."
                return
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(appName) Samples", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = dir.appendingPathComponent(it.url.deletingPathExtension().lastPathComponent + " - sample.mp4")
            if t.cropBars && it.crop == nil { await detectCrop(it.id) }
            let fresh = items.first(where: { $0.id == id }) ?? it
            let job = transcodeJob(for: fresh, settings: t)
            var args = ["-hide_banner", "-nostdin", "-y"] + job.inputArgs + ["-ss", String(format: "%.0f", d * 0.4), "-t", "30", "-i", it.url.path,
                        "-map", "0:v:0", "-map", "0:a:0?", "-c:a", "aac", "-b:a", "256k", "-ac", "2"]
            args += job.videoArgs.map { $0.replacingOccurrences(of: "%o", with: "v:0") }
            args += ["-movflags", "+faststart", "-progress", "pipe:1", "-nostats", out.path]
            transcodeSampleNote = "Encoding a 30-second sample…"
            transcodeSampleProgress = 0
            let r = await runSampleFFmpeg(args)
            transcodeSampleProgress = nil
            sampleProcess = nil
            if r.stopped { transcodeSampleNote = "Sample stopped."; return }
            guard r.status == 0, let size = (try? out.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                transcodeSampleNote = "The sample couldn't be made: " + (r.stderr.split(separator: "\n").last.map(String.init) ?? "ffmpeg error")
                AppLog.write("Transcode sample failed \(it.fileName):\n" + r.stderr.suffix(1500))
                return
            }
            // Video share only: subtract the sample's stereo AAC (256 kbps)
            let videoBytes = max(0, Double(size) - 256_000 / 8 * 30)
            let estimate = Int64(videoBytes / 30 * d)
            transcodeSampleNote = "Sample opened. At this setting the video alone comes to about \(formatBytes(estimate)) for the whole film (plus audio)."
            NSWorkspace.shared.open(out)
        }
    }
}

extension AppModel {
    /// Runs the sample's ffmpeg and turns its -progress output (out_time_us) into transcodeSampleProgress
    func runSampleFFmpeg(_ args: [String]) async -> (status: Int32, stderr: String, stopped: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpegPath)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let progress = TextBuffer(), errBuf = TextBuffer()
        out.fileHandleForReading.readabilityHandler = { h in progress.append(h.availableData) }
        err.fileHandleForReading.readabilityHandler = { h in errBuf.append(h.availableData) }
        do { try p.run() } catch { return (-1, error.localizedDescription, false) }
        sampleProcess = p
        Children.add(p)
        defer {
            Children.remove(p)
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
        }
        let started = Date()
        while p.isRunning {
            try? await Task.sleep(nanoseconds: 400_000_000)
            // Only the tail is needed: the latest out_time_us line
            let tail = String(progress.string.suffix(600))
            if let line = tail.components(separatedBy: "\n").last(where: { $0.hasPrefix("out_time_us=") }),
               let us = Double(line.dropFirst("out_time_us=".count)) {
                let frac = min(1, max(0, us / 1_000_000 / 30))
                transcodeSampleProgress = frac
                let elapsed = Date().timeIntervalSince(started)
                if frac > 0.03 {
                    let left = max(0, Int(elapsed / frac - elapsed))
                    transcodeSampleNote = "Encoding a 30-second sample… \(Int(frac * 100))%" + (left > 0 ? ", about \(left) s left" : "")
                }
            }
        }
        let stopped = p.terminationReason == .uncaughtSignal
        return (p.terminationStatus, errBuf.string, stopped)
    }

    func stopSample() {
        if let p = sampleProcess, p.isRunning { p.terminate() }
    }
}

// MARK: Black bars, actions

extension AppModel {
    /// Finds black bars baked into the picture by sampling 5 points of the film. The kept area is the union of every
    /// sample's picture, so a dark scene can never make it cut into the image. Saves "w:h:x:y", or "none".
    @discardableResult
    func detectCrop(_ id: UUID) async -> String {
        guard let it = items.first(where: { $0.id == id }), let info = it.info, let v = info.mainVideo,
              let d = info.duration, d > 60, ffmpegFound else { return "none" }
        if let c = it.crop { return c }
        update(id) { $0.status = .working("Looking for black bars…") }
        var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
        for p in [0.15, 0.35, 0.5, 0.65, 0.85] {
            let r = await Shell.run(ffmpegPath, ["-hide_banner", "-nostdin", "-ss", String(format: "%.0f", d * p), "-i", it.url.path,
                                                 "-map", "0:v:0", "-t", "4", "-vf", "cropdetect=limit=0.1:round=2:reset=0", "-f", "null", "-"])
            guard let line = r.stderr.components(separatedBy: "\n").last(where: { $0.contains("crop=") }),
                  let range = line.range(of: "crop=") else { continue }
            let n = line[range.upperBound...].split(whereSeparator: { !$0.isNumber && $0 != ":" && $0 != "-" }).first?
                .split(separator: ":").compactMap { Int($0) } ?? []
            guard n.count == 4, n[0] > 0, n[1] > 0 else { continue }       // an all-black moment reports nonsense
            x0 = min(x0, n[2]); y0 = min(y0, n[3]); x1 = max(x1, n[2] + n[0]); y1 = max(y1, n[3] + n[1])
        }
        var result = "none"
        if x1 > 0, y1 > 0 {
            var w = x1 - x0, h = y1 - y0
            w -= w % 2; h -= h % 2
            // Worth it only for real bars (more than ~1% of the frame), and never a suspiciously small picture
            let removes = (v.width - w) > v.width / 100 || (v.height - h) > v.height / 100
            if removes && w >= v.width / 2 && h >= v.height / 3 { result = "\(w):\(h):\(x0):\(y0)" }
        }
        let found = result
        update(id) { $0.crop = found; $0.status = .new }
        AppLog.write("Black bars \(it.fileName): " + (found == "none" ? "none found" : "crop to \(found) (from \(v.width)x\(v.height))"))
        return found
    }

    /// Actions > Transcode (Ctrl+Cmd+T) and the toolbar: re-encode the video with the Transcode tab's settings,
    /// even when its box is unticked. Audio follows its own box.
    func transcodeSelected() {
        var t = transcode
        t.video = true
        startConvert(targets, override: t, what: "Transcode")
    }

    /// Actions > Crop Black Bars (Ctrl+Cmd+B): finds bars first, then re-encodes only the files that have them
    func cropBlackBars() {
        guard ffmpegFound, !busy else { return }
        let alert = NSAlert()
        alert.messageText = "Crop black bars?"
        alert.informativeText = "Removing bars means re-encoding the video with your Transcode settings (\(transcode.codec == "hevc" ? "HEVC" : "H.264"), \(transcode.mode == "size" ? transcode.sizeSummary : "quality \(Int(transcode.quality))")). Only bars are removed, never picture, and files without bars are left alone."
        alert.addButton(withTitle: "Find Bars and Crop")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let ids = targets
        busy = true
        Task {
            var withBars: [UUID] = []
            for id in ids where !cancelRequested {
                if await detectCrop(id) != "none" { withBars.append(id) }
            }
            busy = false
            guard !withBars.isEmpty else { status = "No black bars found in \(ids.count == 1 ? "this file" : "these files")."; return }
            var t = transcode
            t.video = true
            t.cropBars = true
            t.onlyIfLarger = false
            startConvert(withBars, override: t, what: "Crop")
        }
    }

    /// Convert with temporary re-encode settings (the tab's own settings are left as they are)
    func startConvert(_ ids: [UUID], override: TranscodeSettings, what: String) {
        guard ffmpegFound else { status = "ffmpeg not found. Set it up in Help > Setup Assistant."; return }
        guard !busy else { return }
        let ids = ids.filter { id in items.first { $0.id == id }?.info != nil }
        guard !ids.isEmpty else { status = "No files with track info."; return }
        busy = true
        cancelRequested = false
        beginUndo(what)
        transcodeOverride = override
        Task {
            await approveSubtitleDownloads(ids, includeMissing: false)
            await convertItems(ids)
            transcodeOverride = nil
            endUndo()
            busy = false
        }
    }

    /// Apple M-series Max and Ultra chips have two or more video encoders. Pro chips (M1–M4 Pro) have one, like
    /// the plain chips: two re-encodes there just share it (measured on an M1 Pro: 69 fps alone, 2 × 34 fps together).
    static var hasTwoMediaEngines: Bool {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let name = String(cString: buf)
        return name.contains("Max") || name.contains("Ultra")
    }
}

// MARK: Tab

struct TranscodeView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("Transcode").font(.headline)
                    ModeBadge(reencodes: true)
                }
                Text("Re-encodes the picture (and maybe the sound) to make files smaller. Slower, and some detail is lost for good. Leave both boxes unticked to only remux.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("The boxes start unticked every time \(appName) opens; a saved preset can turn them on. When ticked, Remux and Run All re-encode one file at a time. Extras are only remuxed.")

                WrapToggle("Re-encode video", isOn: $m.transcode.video)
                if m.transcode.video { videoSection.padding(.leading, 20) }
                WrapToggle("Re-encode audio", isOn: $m.transcode.audio)
                if m.transcode.audio { audioSection.padding(.leading, 20) }

                if m.transcode.video || m.transcode.audio {
                    Divider()
                    estimateSection
                }
                if !m.ffmpegFound {
                    Label("ffmpeg not found. Settings > Tools installs it in one click.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(16)
        }
        .task { await m.ensureFFmpegCaps() }
    }

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Aim for", selection: $m.transcode.mode) {
                Text("Target size").tag("size")
                Text("Constant quality").tag("quality")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if m.transcode.mode == "size" {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Finished file size")
                        Spacer()
                        Text(String(format: "%.1f GB", m.transcode.targetGB)).monospacedDigit().font(.callout.weight(.semibold))
                    }
                    Slider(value: $m.transcode.targetGB, in: 1...40, step: 0.5)
                    Text("Expect \(m.transcode.sizeRange) (within ±\(Int(TranscodeSettings.sizeMargin * 100))%)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                WrapToggle("Skip files already at or under this size (the 30-second sample still runs)", isOn: $m.transcode.onlyIfLarger)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Quality")
                        Spacer()
                        Text("\(Int(m.transcode.quality))").monospacedDigit().font(.callout.weight(.semibold))
                    }
                    Slider(value: $m.transcode.quality, in: 30...90, step: 1)
                    Text("Higher is better and bigger. 55–65 suits most films. File size varies with the film; use a sample to check.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            labeled("Resolution") {
                Picker("Resolution", selection: $m.transcode.resolution) {
                    Text("Same as source").tag("keep")
                    Text("4K").tag("2160")
                    Text("1080p").tag("1080")
                    Text("720p").tag("720")
                }
                .pickerStyle(.segmented).labelsHidden()
                .help("4K = 3840, 1080p = 1920, 720p = 1280 pixels wide. The height follows the film's own shape, so nothing is squeezed, padded or cut.")
            }
            labeled("Codec") {
                Picker("Codec", selection: $m.transcode.codec) {
                    Text("HEVC 10-bit (recommended)").tag("hevc")
                    Text("H.264 (oldest devices)").tag("h264")
                }
                .labelsHidden()
            }
            labeled("HDR") {
                Picker("HDR", selection: $m.transcode.hdr) {
                    Text("Keep HDR10 / HLG").tag("keep")
                    Text("Convert to SDR").tag("sdr")
                }
                .pickerStyle(.segmented).labelsHidden()
                .disabled(m.transcode.codec == "h264")
                if m.transcode.codec == "h264" {
                    note("H.264 is 8-bit, so HDR films are converted to SDR.", .secondary)
                }
                if (m.transcode.hdr == "sdr" || m.transcode.codec == "h264") && !m.ffmpegCaps.isEmpty && !m.canToneMap {
                    note("This ffmpeg can't convert HDR to SDR (no zscale filter), so HDR files are left as they are. Homebrew's ffmpeg can.", .orange)
                }
            }
            Text("Encoder, hardware decoding and faster encoding are in Settings > General > Performance.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            WrapToggle("Crop black bars baked into the picture", isOn: $m.transcode.cropBars)
                .help("Some releases have black bars encoded into the picture. They're found by sampling the film and removed, so no bits are spent on black. Only bars go, never picture, and the shape of the image is unchanged. Also Actions > Crop Black Bars (Ctrl+Cmd+B).")
            WrapToggle("Re-encode Dolby Vision files too (Dolby Vision is lost; the picture stays HDR10)", isOn: $m.transcode.includeDV)
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Audio", selection: $m.transcode.audioCodec) {
                Text("E-AC3 5.1, 640 kbps").tag("eac3")
                Text("AAC stereo, 256 kbps").tag("aac")
            }
            .labelsHidden()
            WrapToggle("Only re-encode lossless and DTS tracks (TrueHD, DTS, PCM, FLAC)", isOn: $m.transcode.audioOnlyLossless)
            WrapToggle("Leave Dolby Atmos tracks alone", isOn: $m.transcode.keepAtmos)
            note("A TrueHD Atmos track is often 4–6 GB on its own. Re-encoding keeps 5.1 surround but drops Atmos height channels; tick “Leave Dolby Atmos tracks alone” to keep them. Re-encoded tracks play everywhere, so no extra compatibility copy is added for them.", .secondary)
        }
    }

    @ViewBuilder private var estimateSection: some View {
        if let it = m.selectedItem, let info = it.info {
            let job = m.transcodeJob(for: it)
            VStack(alignment: .leading, spacing: 6) {
                Text("Selected file").font(.callout.weight(.semibold))
                Text("\(formatBytes(info.size)) now, \(info.resolution), \(info.mainVideo?.codec.uppercased() ?? "?")\(info.mainVideo?.hdr.isEmpty == false ? " \(info.mainVideo!.hdr)" : "")")
                    .font(.caption).foregroundStyle(.secondary)
                if job.videoKbps > 0 {
                    Text("Video at about \(String(format: "%.1f", Double(job.videoKbps) / 1000)) Mbps, \(job.outWidth)×\(job.outHeight) → about \(formatBytes(job.targetBytes))")
                        .font(.caption)
                    if let q = m.qualityRating(job, fps: info.mainVideo?.frameRate ?? 24) {
                        HStack(spacing: 6) {
                            Circle().fill(q.color).frame(width: 8, height: 8)
                            Text("Expected quality: \(q.label)").font(.caption.weight(.semibold))
                            Text(q.hint).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if !job.videoArgs.isEmpty {
                    Text("Constant quality: the size depends on the film. Make a sample to see an estimate.").font(.caption)
                }
                ForEach(job.notes, id: \.self) { n in note(n, .orange) }
                if m.transcode.video {
                    Button("Encode 30-Second Sample") { m.encodeSample(it.id) }
                        .disabled(m.busy || !m.ffmpegFound || m.transcodeSampleProgress != nil)
                    if !m.transcodeSampleNote.isEmpty { note(m.transcodeSampleNote, .secondary) }
                    if let p = m.transcodeSampleProgress {
                        HStack(spacing: 8) {
                            ProgressView(value: p)
                                .progressViewStyle(.linear)
                            Button("Stop") { m.stopSample() }
                                .controlSize(.small)
                        }
                    }
                }
            }
        } else {
            note("Select one file to see its estimated size and quality, and to make a 30-second sample.", .secondary)
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            content()
        }
    }

    private func note(_ s: String, _ color: Color) -> some View {
        Text(s).font(.caption).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

func formatBytes(_ b: Int64) -> String { formatBytes(UInt64(max(0, b))) }
