import Foundation
import AppKit

enum DuplicateChoice {
    case keepBetter, keepBoth, skip, stop
}

/// A short quality summary used to compare two copies of the same movie or episode
struct QualitySummary {
    var width = 0
    var hdr = ""
    var codec = ""
    var size: Int64 = 0

    init(_ info: MediaInfo?, url: URL) {
        if let v = info?.mainVideo {
            width = v.width
            hdr = v.hdr
            codec = v.codecName
        }
        size = info?.size ?? 0
        if size == 0 { size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    var resolutionClass: Int {
        switch width {
        case 3200...: return 2160
        case 1800...: return 1080
        case 1200...: return 720
        case 1...: return 480
        default: return 0
        }
    }

    var label: String {
        var parts: [String] = []
        if resolutionClass > 0 { parts.append("\(resolutionClass)p") }
        if !codec.isEmpty { parts.append(codec) }
        if !hdr.isEmpty { parts.append(hdr) }
        parts.append(formatBytes(UInt64(max(size, 0))))
        return parts.joined(separator: " · ")
    }

    /// Higher resolution wins, then HDR, then the more efficient codec, then the bigger file
    func isBetter(than o: QualitySummary) -> Bool {
        if resolutionClass != o.resolutionClass { return resolutionClass > o.resolutionClass }
        if hdr.isEmpty != o.hdr.isEmpty { return !hdr.isEmpty }
        let rank: (String) -> Int = { c in
            let l = c.lowercased()
            return l.contains("av1") ? 3 : (l.contains("hevc") || l.contains("265")) ? 2 : 1
        }
        if rank(codec) != rank(o.codec) { return rank(codec) > rank(o.codec) }
        return size > o.size
    }
}

extension AppModel {
    /// Copies of the same title already in `dest`: any video in a movie's folder, or the same SxxEyy in a season folder
    func existingCopies(in dest: URL, for item: MediaItem) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let videos = entries.filter { videoExtensions.contains($0.pathExtension.lowercased()) && !AppModel.isSample($0) }
        guard item.isEpisode else { return videos }
        guard let s = item.parsed.season, let e = item.parsed.episodes.first else { return [] }
        let code = String(format: "s%02de%02d", s, e)
        return videos.filter { $0.lastPathComponent.lowercased().contains(code) }
    }

    /// Asks Keep Better / Keep Both / Skip / Stop, showing both copies' quality. Remembers "same for the rest".
    func resolveDuplicate(_ item: MediaItem, incoming: QualitySummary, existing: URL, existingQuality: QualitySummary) -> DuplicateChoice {
        if let remembered = duplicatePolicy { return remembered }
        let title = item.match.map { m in m.title + (m.year.map { " (\($0))" } ?? "") } ?? item.fileName
        let incomingBetter = incoming.isBetter(than: existingQuality)
        let alert = NSAlert()
        alert.messageText = "\(item.isEpisode ? Naming.value(.sxxexx, for: item) + " of " : "")\(title) is already in your library"
        alert.informativeText = """
        In the library: \(existingQuality.label)
        \(existing.lastPathComponent)

        This one: \(incoming.label)
        \(item.fileName)

        \(incomingBetter ? "This one looks better." : "The library's copy looks as good or better.")
        Keep Better sends the other copy to the Trash, so it can be undone.
        """
        alert.addButton(withTitle: incomingBetter ? "Keep Better (This One)" : "Keep Better (Library's)")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Stop")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do the same for the rest"
        let choice: DuplicateChoice
        switch alert.runModal() {
        case .alertFirstButtonReturn: choice = .keepBetter
        case .alertSecondButtonReturn: choice = .keepBoth
        case .alertThirdButtonReturn: choice = .skip
        default: choice = .stop
        }
        if alert.suppressionButton?.state == .on { duplicatePolicy = choice }
        return choice
    }
}
