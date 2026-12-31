import Foundation

final class TextBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
    var string: String { String(decoding: value, as: UTF8.self) }
}

enum Shell {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: String
    }

    /// Runs a program to completion off the main thread. With a timeout, a program still running after that many
    /// seconds is stopped and the result has status -2 ("timed out").
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval? = nil) async -> Result {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    cont.resume(returning: Result(status: -1, stdout: Data(), stderr: error.localizedDescription))
                    return
                }
                Children.add(p)
                defer { Children.remove(p) }
                let timedOut = TextBuffer()
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak p] in
                        guard let p, p.isRunning else { return }
                        timedOut.append(Data([1]))
                        p.terminate()
                    }
                }
                let errBuf = TextBuffer()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errBuf.append(err.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                if !timedOut.value.isEmpty {
                    cont.resume(returning: Result(status: -2, stdout: outData, stderr: "timed out after \(Int(timeout ?? 0)) s"))
                    return
                }
                cont.resume(returning: Result(status: p.terminationStatus, stdout: outData, stderr: errBuf.string))
            }
        }
    }

    static func find(_ name: String) -> String {
        // The copy built into the app (all-in-one disk image), Homebrew (Apple Silicon, Intel), system,
        // then the copy Marquee's one-click installer downloads
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path
        let own = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marquee/bin/\(name)").path
        let candidates = [bundled, "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)", own]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? ""
    }
}

/// Every ffmpeg/ffprobe the app starts. They are stopped when the app quits, and their process IDs are kept in a
/// file so that after a crash or force quit the next launch can stop any that are still running on their own
/// (they keep going after the app is gone, using the CPU for nothing).
enum Children {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: [Int32: Process] = [:]
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marquee/running-tools.txt")
    }

    static func add(_ p: Process) {
        lock.lock(); live[p.processIdentifier] = p; let ids = Array(live.keys); lock.unlock()
        save(ids)
    }
    static func remove(_ p: Process) {
        lock.lock(); live[p.processIdentifier] = nil; let ids = Array(live.keys); lock.unlock()
        save(ids)
    }
    private static func save(_ ids: [Int32]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? ids.map(String.init).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// App quitting: stop everything it started
    static func stopAll() {
        lock.lock(); let ps = Array(live.values); lock.unlock()
        ps.forEach { if $0.isRunning { $0.terminate() } }
        save([])
    }

    /// Launch: stop tools a previous run left behind. Only IDs from our own list, and only if that process is
    /// still an ffmpeg/ffprobe with no parent app (parent ID 1), so an unrelated program that reused the ID is safe.
    static func stopLeftovers() {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        var stopped = 0
        for pid in text.split(separator: "\n").compactMap({ Int32($0) }) where pid > 1 {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ppid == 1 else { continue }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard name == "ffmpeg" || name == "ffprobe" else { continue }
            if kill(pid, SIGTERM) == 0 { stopped += 1 }
        }
        lock.lock(); let ids = Array(live.keys); lock.unlock()
        save(ids)
        if stopped > 0 { AppLog.write("Stopped \(stopped) ffmpeg job(s) left running by the last session") }
    }
}

enum Probe {
    static func run(ffprobe: String, url: URL) async -> MediaInfo? {
        guard !ffprobe.isEmpty else { return nil }
        let r = await Shell.run(ffprobe, ["-v", "quiet", "-print_format", "json", "-show_streams", "-show_format", "-show_chapters", url.path])
        guard r.status == 0,
              let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else { return nil }

        var info = MediaInfo()
        if let format = json["format"] as? [String: Any] {
            if let d = format["duration"] as? String { info.duration = Double(d) }
            info.formatName = format["format_long_name"] as? String ?? ""
            info.size = Int64(format["size"] as? String ?? "") ?? 0
            info.bitRate = Int(format["bit_rate"] as? String ?? "") ?? 0
            let ftags = format["tags"] as? [String: Any] ?? [:]
            info.containerTitle = (ftags["title"] as? String) ?? (ftags["TITLE"] as? String) ?? ""
            info.encoder = (ftags["encoder"] as? String) ?? (ftags["ENCODER"] as? String) ?? ""
        }
        info.chapters = (json["chapters"] as? [[String: Any]])?.count ?? 0
        for s in json["streams"] as? [[String: Any]] ?? [] {
            let tags = s["tags"] as? [String: Any] ?? [:]
            let disp = s["disposition"] as? [String: Any] ?? [:]
            func tag(_ k: String) -> String {
                (tags[k] as? String) ?? (tags[k.uppercased()] as? String) ?? ""
            }
            func flag(_ k: String) -> Bool { (disp[k] as? Int ?? 0) == 1 }

            let codecType = s["codec_type"] as? String ?? ""
            var hdr = ""
            if codecType == "video" {
                let sides = s["side_data_list"] as? [[String: Any]] ?? []
                let hasDV = sides.contains { ($0["side_data_type"] as? String ?? "").contains("DOVI") }
                let transfer = s["color_transfer"] as? String ?? ""
                var parts: [String] = []
                if hasDV { parts.append("DV") }
                if transfer == "smpte2084" { parts.append("HDR10") }
                if transfer == "arib-std-b67" { parts.append("HLG") }
                hdr = parts.joined(separator: " ")
            }
            let lang = tag("language")
            // Matroska keeps per-track bitrate in a BPS tag instead of bit_rate
            let bps = Int(s["bit_rate"] as? String ?? "") ?? Int(tag("BPS")) ?? Int(tag("BPS-eng")) ?? 0
            var fps = 0.0
            let rate = (s["avg_frame_rate"] as? String).flatMap { $0 == "0/0" ? nil : $0 } ?? (s["r_frame_rate"] as? String ?? "")
            let fr = rate.split(separator: "/").compactMap { Double($0) }
            if fr.count == 2, fr[1] > 0 { fps = fr[0] / fr[1] }
            let field = s["field_order"] as? String ?? ""
            let pix = s["pix_fmt"] as? String ?? ""
            var depth = Int(s["bits_per_raw_sample"] as? String ?? "") ?? 0
            if depth == 0, codecType == "video" { depth = pix.contains("10") ? 10 : (pix.contains("12") ? 12 : (pix.isEmpty ? 0 : 8)) }
            var dar = s["display_aspect_ratio"] as? String ?? ""
            let w = s["width"] as? Int ?? 0, h = s["height"] as? Int ?? 0
            if codecType == "video", w > 0, h > 0 {
                // Show "2.39:1" style ratios; fall back to the pixel ratio when no DAR is set
                let parts = dar.split(separator: ":").compactMap { Double($0) }
                let ratio = parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : Double(w) / Double(h)
                dar = String(format: "%.2f:1", ratio)
            }
            // Forced subtitles that weren't flagged: "Forced" in the title, or far too few lines for the runtime
            // (a full subtitle has 5–10 lines a minute, a forced one well under 1). MP4 and mkvmerge files say
            // how many lines a track has without reading the whole file.
            var guessForced = false
            if codecType == "subtitle" && !flag("forced") {
                let cues = Int(s["nb_frames"] as? String ?? "") ?? Int(tag("NUMBER_OF_FRAMES")) ?? Int(tag("NUMBER_OF_FRAMES-eng"))
                if tag("title").lowercased().contains("forced") { guessForced = true }
                else if let cues, let d = info.duration, d >= 1200, Double(cues) / (d / 60) < 1.5 { guessForced = true }
            }
            var stream = StreamInfo(
                index: s["index"] as? Int ?? 0,
                type: codecType,
                codec: s["codec_name"] as? String ?? "",
                language: lang.isEmpty ? "und" : threeLetter(lang),
                title: tag("title"),
                channels: s["channels"] as? Int ?? 0,
                width: s["width"] as? Int ?? 0,
                height: s["height"] as? Int ?? 0,
                isDefault: flag("default"),
                isForced: flag("forced") || guessForced,
                isHearingImpaired: flag("hearing_impaired"),
                isCoverArt: flag("attached_pic"),
                filename: tag("filename"),
                mimetype: tag("mimetype"),
                hdr: hdr,
                profile: s["profile"] as? String ?? "",
                bitRate: bps,
                frameRate: fps,
                pixelFormat: pix,
                bitDepth: depth,
                aspect: codecType == "video" ? dar : "",
                scanType: codecType != "video" ? "" : (field.isEmpty || field == "progressive" || field == "unknown" ? "Progressive" : "Interlaced"),
                channelLayout: s["channel_layout"] as? String ?? "",
                sampleRate: Int(s["sample_rate"] as? String ?? "") ?? 0,
                colorPrimaries: s["color_primaries"] as? String ?? ""
            )
            stream.forcedGuessed = guessForced
            info.streams.append(stream)
        }
        return info
    }
}
