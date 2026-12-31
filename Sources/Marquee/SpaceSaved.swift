import SwiftUI

// Disk space freed by Remux, Transcode and Clean Up: this session and in total (Settings > General > About), plus
// the estimate shown in the Run All preview.

extension AppModel {
    /// Adds what one step freed (negative if it used more). Kept in defaults "bytesSavedTotal".
    func noteSpaceSaved(_ bytes: Int64) {
        guard bytes != 0 else { return }
        bytesSavedSession += bytes
        bytesSavedTotal += bytes
        UserDefaults.standard.set(Double(bytesSavedTotal), forKey: "bytesSavedTotal")
    }

    func resetSpaceSaved() {
        bytesSavedSession = 0
        bytesSavedTotal = 0
        UserDefaults.standard.removeObject(forKey: "bytesSavedTotal")
    }

    /// Size of a file, or everything inside a folder
    nonisolated static func diskSize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isDirectory != true { return Int64(v.fileSize ?? 0) }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: keys))?.fileSize ?? 0) }
        }
        return total
    }

    /// Rough size of the converted file: the target size when re-encoding to a size, otherwise the original
    /// minus the tracks left out, plus any compatibility audio copy. nil when there's no way to tell.
    func estimatedOutputSize(_ item: MediaItem, job: TranscodeJob) -> Int64? {
        guard let info = item.info, info.size > 0 else { return nil }
        if job.targetBytes > 0 { return job.targetBytes }
        if !job.videoArgs.isEmpty { return nil }            // constant quality: depends on the film
        let d = info.duration ?? 0
        guard d > 0 else { return info.size }
        let sel = trackSelection(for: item)
        let mp4 = Remuxer.outputExtension(for: item.url, container: item.containerOverride ?? remux.container) != "mkv"
        var size = info.size
        for s in info.streams where s.type == "audio" || s.type == "subtitle" {
            let kept = sel.contains(s.index)
            if s.type == "audio" {
                let kbps = Int64(audioKbps(s))
                if !kept { size -= kbps * 125 * Int64(d) }
                else if job.reencodeAudio && audioGetsReencoded(s, effectiveTranscode) {
                    let newKbps: Int64 = (effectiveTranscode.audioCodec == "aac" || s.channels <= 2) ? 256 : 640
                    size -= (kbps - newKbps) * 125 * Int64(d)
                } else if mp4 && remux.addCompatAudio && Remuxer.incompatibleAudio.contains(s.codec) {
                    size += (s.channels > 2 ? 640 : 256) * 125 * Int64(d)
                }
            } else if !kept && s.bitRate > 0 {
                size -= Int64(s.bitRate / 8) * Int64(d)
            }
        }
        return max(size, info.size / 4)
    }
}

/// "45 min", "1 h 20 min"
func formatDuration(_ seconds: Int) -> String {
    seconds >= 3600 ? "\(seconds / 3600) h \(seconds % 3600 / 60) min" : "\(max(1, seconds / 60)) min"
}
