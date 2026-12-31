import Foundation
import AppKit

/// Why a step failed, in plain English plus the technical detail for the log
struct Failure {
    let step: String          // "Remux", "Transcode", "Artwork", "Identify", "Rename"
    let summary: String       // one plain sentence
    let advice: String        // what to try
    let detail: String        // raw error / last ffmpeg lines
    let date = Date()
    var fix: Fix = .report    // the one-click fix offered after a second failed try

    enum Fix {
        case useMKV, dropImageSubs, skipSubtitleFiles, showInFinder, redownload, report
        var label: String {
            switch self {
            case .useMKV: return "Remux This File to MKV"
            case .dropImageSubs: return "Leave Out Picture Subtitles and Retry"
            case .skipSubtitleFiles: return "Skip Subtitle Files and Retry"
            case .showInFinder, .redownload: return "Show in Finder"
            case .report: return "Generate Log Report"
            }
        }
        /// Whether the fix changes something and tries again straight away
        var retries: Bool { self == .useMKV || self == .dropImageSubs || self == .skipSubtitleFiles }
    }
}

enum Explain {
    /// Turns ffmpeg's output into something readable
    static func ffmpeg(_ stderr: String, item: MediaItem, container: String) -> (String, String) {
        let s = stderr.lowercased()
        let target = container == "same" ? item.ext.uppercased() : container.uppercased()
        if s.contains("no space left") {
            return ("The drive ran out of space while writing the new file.",
                    "Free up space on that drive (the new file needs about as much room as the original), then try again.")
        }
        if s.contains("permission denied") || s.contains("operation not permitted") {
            return ("The app wasn't allowed to write in that folder.",
                    "Check the folder isn't read-only or on a locked/network drive, and that \(appName) has access in System Settings > Privacy & Security > Files and Folders.")
        }
        if s.contains("invalid utf-8") || s.contains("invalid utf8") {
            return ("A subtitle file uses an old text encoding ffmpeg couldn't read.",
                    "Untick that subtitle file in the Remux tab, or re-save it as UTF-8, then try again.")
        }
        if s.contains("could not find tag for codec") || s.contains("not currently supported in container")
            || s.contains("codec not currently supported") {
            let codec = firstMatch(#"codec (\w+)"#, stderr) ?? "one of the tracks"
            return ("\(target) can't hold the \(codec) track in this file.",
                    "Untick that track in the Remux tab, or remux to MKV instead, which can hold almost anything.")
        }
        if s.contains("mov_text is not supported") || s.contains("mov_text not supported") {
            return ("The MP4's built-in subtitle track (mov_text) can't be copied straight into MKV.",
                    "This build converts it to SRT automatically, so try again. If it still fails, untick that subtitle track in the Remux tab.")
        }
        if s.contains("subtitle") && (s.contains("not supported") || s.contains("encoding failed") || s.contains("only text based")) {
            let why = target == "MP4" ? " Picture subtitles (PGS/VobSub) can't go into MP4." : ""
            return ("A subtitle track couldn't be converted for \(target).\(why)",
                    "Untick the picture subtitle track; with \"Save PGS as .sup\" on it's kept as a separate file.")
        }
        if s.contains("invalid data found") || s.contains("moov atom not found") || s.contains("ebml header parsing failed")
            || s.contains("error while decoding") || s.contains("truncated") {
            return ("The original file looks damaged or incomplete (for example an unfinished download).",
                    "Check it plays to the end in IINA or VLC. If it doesn't, the file needs to be downloaded again.")
        }
        if s.contains("no such file") || s.contains("does not exist") {
            return ("A file \(appName) needed was missing: it may have been moved, renamed or deleted after it was added.",
                    "Remove it from the list, add it again, and retry.")
        }
        if s.contains("videotoolbox") && (s.contains("cannot create") || s.contains("error") || s.contains("not supported")) {
            return ("Apple's hardware video encoder refused this file (it can't handle some sizes or formats, and older Intel Macs have no HEVC encoder).",
                    "Try again, or in Transcode pick 1080p or the Software encoder.")
        }
        if s.contains("cannot allocate memory") || s.contains("out of memory") {
            return ("The Mac ran out of memory while it was working.", "Close other apps and try again.")
        }
        if s.contains("cancelled") || s.contains("exiting normally, received signal") {
            return ("It was stopped before finishing.", "Run it again when you're ready.")
        }
        return ("ffmpeg stopped with an error it didn't explain clearly.",
                "Generate a log (Shift+Cmd+L) and share it so the cause can be tracked down.")
    }

    /// The one-click fix that matches the same causes as ffmpeg(_:item:container:)
    static func fix(_ stderr: String) -> Failure.Fix {
        let s = stderr.lowercased()
        if s.contains("no space left") || s.contains("permission denied") || s.contains("operation not permitted")
            || s.contains("no such file") || s.contains("does not exist") { return .showInFinder }
        if s.contains("invalid utf-8") || s.contains("invalid utf8") { return .skipSubtitleFiles }
        if s.contains("could not find tag for codec") || s.contains("not currently supported in container")
            || s.contains("codec not currently supported") { return .useMKV }
        if s.contains("mov_text") { return .skipSubtitleFiles }
        if s.contains("subtitle") && (s.contains("not supported") || s.contains("encoding failed") || s.contains("only text based")) {
            return .dropImageSubs
        }
        if s.contains("invalid data found") || s.contains("moov atom not found") || s.contains("ebml header parsing failed")
            || s.contains("error while decoding") || s.contains("truncated") { return .redownload }
        return .report
    }

    private static func firstMatch(_ pattern: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Shows the reason as a sheet-style alert with the technical detail underneath
    @MainActor
    static func show(_ f: Failure, file: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(f.step) failed: \(file)"
        alert.informativeText = f.summary + "\n\nWhat to try: " + f.advice
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        text.string = f.detail.isEmpty ? "(no technical detail)" : f.detail
        text.autoresizingMask = [.width]
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy Details")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(f.step) failed: \(file)\n\(f.summary)\n\n\(f.detail)", forType: .string)
        }
    }
}

/// Running log in ~/Library/Logs/Marquee/Marquee.log, plus on-demand reports for troubleshooting.
enum AppLog {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Marquee", isDirectory: true)
    static let file = folder.appendingPathComponent("Marquee.log")
    private static let queue = DispatchQueue(label: "marquee.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ line: String) {
        let text = "[\(stamp.string(from: Date()))] \(line)\n"
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: file) {
                h.seekToEndOfFile()
                h.write(Data(text.utf8))
                try? h.close()
            } else {
                try? Data(text.utf8).write(to: file)
            }
            trimIfNeeded()
        }
    }

    /// Keeps the running log under ~5 MB
    private static func trimIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 5_000_000,
              let data = FileManager.default.contents(atPath: file.path) else { return }
        try? data.suffix(2_000_000).write(to: file)
    }

    static func tail(_ lines: Int) -> String {
        queue.sync {}
        guard let data = FileManager.default.contents(atPath: file.path) else { return "(log is empty)" }
        return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).joined(separator: "\n")
    }

    static func openFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
