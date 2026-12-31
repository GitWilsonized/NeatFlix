import Foundation
import CryptoKit

// Checks a download against its checksum manifest: the manifest holds a SHA-1 fingerprint for every piece,
// so if every piece of the video matches, the download is complete and intact. Used by the watch folder before a
// file is picked up. Files with no matching manifest fall back to the other checks.

struct PieceManifest {
    struct Entry { let path: [String]; let length: Int64; let offset: Int64 }
    let name: String
    let pieceLength: Int64
    let pieces: Data          // 20 bytes per piece
    let files: [Entry]        // one entry for single-file manifests
    var pieceCount: Int { pieces.count / 20 }
}

enum PieceCheck {
    enum Result: Equatable {
        case verified
        case incomplete(bad: Int, checked: Int)
        case noManifest
        case unreadable
    }

    // MARK: Matching a video to its manifest

    private static let lock = NSLock()
    nonisolated(unsafe) private static var parsed: [String: (Date, PieceManifest?)] = [:]

    /// The manifest (in `folder`, one level of subfolders too) that lists a file with this name and size
    static func find(for video: URL, in folder: String) -> (PieceManifest, PieceManifest.Entry)? {
        guard !folder.isEmpty else { return nil }
        let fm = FileManager.default
        let size = Int64((try? video.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let name = video.lastPathComponent
        guard size > 0, let e = fm.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.contentModificationDateKey],
                                              options: [.skipsHiddenFiles]) else { return nil }
        // Same name and size first. A file renamed since (by you or by an earlier run) is still found by its exact
        // size, as long as only one file in all the manifests has that size (true for any real video).
        var bySize: [(PieceManifest, PieceManifest.Entry)] = []
        while let u = e.nextObject() as? URL {
            if e.level > 2 { e.skipDescendants(); continue }
            guard u.pathExtension.lowercased() == "torrent" else { continue }
            guard let t = load(u) else { continue }
            if let entry = t.files.first(where: { $0.length == size && $0.path.last == name }) { return (t, entry) }
            for entry in t.files where entry.length == size { bySize.append((t, entry)) }
        }
        return bySize.count == 1 ? bySize[0] : nil
    }

    private static func load(_ u: URL) -> PieceManifest? {
        let mod = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        lock.lock()
        if let c = parsed[u.path], c.0 == mod { lock.unlock(); return c.1 }
        lock.unlock()
        let t = (try? Data(contentsOf: u)).flatMap(parse)
        lock.lock(); parsed[u.path] = (mod, t); lock.unlock()
        return t
    }

    // MARK: Checking the pieces

    /// Hashes every piece that lies wholly inside the video (a piece shared with a neighbouring file in a
    /// multi-file manifest is skipped; at most two). Reads the whole file, so run it off the main thread.
    static func verify(_ video: URL, manifest t: PieceManifest, entry: PieceManifest.Entry, cancelled: () -> Bool = { false },
                       progress: @Sendable (Double) -> Void = { _ in }) -> Result {
        guard let fh = try? FileHandle(forReadingFrom: video) else { return .unreadable }
        defer { try? fh.close() }
        let pl = t.pieceLength
        guard pl > 0, t.pieceCount > 0 else { return .unreadable }
        let first = Int((entry.offset + pl - 1) / pl)                       // first piece starting inside the file
        let end = entry.offset + entry.length
        let isLastFile = end == (t.files.last.map { $0.offset + $0.length } ?? end)
        // Last piece wholly inside: the manifest's final (short) piece counts when this is the last file
        let lastFull = isLastFile ? t.pieceCount - 1 : Int(end / pl) - 1
        guard first <= lastFull else { return .verified }                     // tiny file, nothing to check alone
        var bad = 0, checked = 0
        let total = Double(lastFull - first + 1)
        var lastPercent = -1
        for i in first...lastFull {
            if cancelled() { break }
            let percent = Int(Double(i - first) / total * 100)
            if percent != lastPercent { lastPercent = percent; progress(Double(percent) / 100) }
            let start = Int64(i) * pl - entry.offset
            let len = min(pl, end - Int64(i) * pl)
            guard (try? fh.seek(toOffset: UInt64(start))) != nil,
                  let data = try? fh.read(upToCount: Int(len)), data.count == Int(len) else { bad += 1; checked += 1; continue }
            let digest = Data(Insecure.SHA1.hash(data: data))
            if digest != t.pieces.subdata(in: (i * 20)..<(i * 20 + 20)) { bad += 1 }
            checked += 1
        }
        return bad == 0 ? .verified : .incomplete(bad: bad, checked: checked)
    }

    // MARK: Bencode

    static func parse(_ data: Data) -> PieceManifest? {
        var i = data.startIndex
        guard case .dict(let root)? = decode(data, &i), case .dict(let info)? = root["info"] else { return nil }
        guard case .bytes(let pieces)? = info["pieces"], case .int(let pl)? = info["piece length"] else { return nil }
        let name: String = { if case .bytes(let b)? = info["name.utf-8"] ?? info["name"] { return String(decoding: b, as: UTF8.self) }; return "" }()
        var files: [PieceManifest.Entry] = []
        if case .int(let len)? = info["length"] {
            files = [.init(path: [name], length: len, offset: 0)]
        } else if case .list(let list)? = info["files"] {
            var off: Int64 = 0
            for f in list {
                guard case .dict(let d) = f, case .int(let len)? = d["length"] else { continue }
                var path: [String] = [name]
                if case .list(let parts)? = d["path.utf-8"] ?? d["path"] {
                    for p in parts { if case .bytes(let b) = p { path.append(String(decoding: b, as: UTF8.self)) } }
                }
                files.append(.init(path: path, length: len, offset: off))
                off += len
            }
        }
        guard !files.isEmpty else { return nil }
        return PieceManifest(name: name, pieceLength: pl, pieces: pieces, files: files)
    }

    private indirect enum Value { case int(Int64), bytes(Data), list([Value]), dict([String: Value]) }

    private static func decode(_ d: Data, _ i: inout Data.Index) -> Value? {
        guard i < d.endIndex else { return nil }
        switch d[i] {
        case UInt8(ascii: "i"):
            i += 1
            guard let e = d[i...].firstIndex(of: UInt8(ascii: "e")), let n = Int64(String(decoding: d[i..<e], as: UTF8.self)) else { return nil }
            i = e + 1
            return .int(n)
        case UInt8(ascii: "l"):
            i += 1
            var out: [Value] = []
            while i < d.endIndex && d[i] != UInt8(ascii: "e") {
                guard let v = decode(d, &i) else { return nil }
                out.append(v)
            }
            i += 1
            return .list(out)
        case UInt8(ascii: "d"):
            i += 1
            var out: [String: Value] = [:]
            while i < d.endIndex && d[i] != UInt8(ascii: "e") {
                guard case .bytes(let k)? = decode(d, &i), let v = decode(d, &i) else { return nil }
                out[String(decoding: k, as: UTF8.self)] = v
            }
            i += 1
            return .dict(out)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            guard let colon = d[i...].firstIndex(of: UInt8(ascii: ":")), let n = Int(String(decoding: d[i..<colon], as: UTF8.self)),
                  n >= 0, colon + 1 + n <= d.endIndex else { return nil }
            let b = d.subdata(in: (colon + 1)..<(colon + 1 + n))
            i = colon + 1 + n
            return .bytes(b)
        default:
            return nil
        }
    }
}
