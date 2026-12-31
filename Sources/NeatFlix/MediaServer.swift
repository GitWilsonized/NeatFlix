import Foundation

enum MediaServerKind: String, CaseIterable, Identifiable {
    case none = "None"
    case plex = "Plex"
    case jellyfin = "Jellyfin"
    var id: String { rawValue }
    var defaultURL: String {
        switch self {
        case .none: return ""
        case .plex: return "http://localhost:32400"
        case .jellyfin: return "http://localhost:8096"
        }
    }
}

/// Tells Plex or Jellyfin to scan the folders Move to Library just filled, so new titles appear in seconds.
enum MediaServer {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func base(_ url: String) throws -> URL {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), u.scheme != nil, u.host != nil else { throw Failure(message: "The server address isn't valid. Example: http://192.168.1.10:32400") }
        return u
    }

    private static func send(_ req: URLRequest) async throws -> Data {
        var req = req
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Failure(message: "The server refused the token (HTTP \(code)). Check it in Settings > Library.") }
        guard (200..<300).contains(code) else { throw Failure(message: "The server answered HTTP \(code).") }
        return data
    }

    // MARK: Test

    /// "Connected to Plex: 3 libraries" style line for the Test button
    static func test(_ kind: MediaServerKind, url: String, token: String) async -> String {
        do {
            switch kind {
            case .none: return ""
            case .plex:
                let sections = try await plexSections(url: url, token: token)
                return "Connected to Plex: \(sections.count) librar\(sections.count == 1 ? "y" : "ies") (\(sections.map(\.title).joined(separator: ", ")))."
            case .jellyfin:
                var req = URLRequest(url: try base(url).appendingPathComponent("System/Info"))
                req.setValue(jellyfinAuth(token), forHTTPHeaderField: "Authorization")
                let data = try await send(req)
                let name = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ServerName"] as? String ?? "server"
                return "Connected to Jellyfin: \(name)."
            }
        } catch {
            return "Couldn't connect: \(error.localizedDescription)"
        }
    }

    // MARK: Refresh

    /// Scans just the changed folders when the server sees the same paths (same Mac); otherwise scans the
    /// matching Movies / TV libraries, since a NAS sees the files under its own paths.
    static func refresh(_ kind: MediaServerKind, url: String, token: String, folders: [URL], hasMovies: Bool, hasShows: Bool) async -> String {
        do {
            switch kind {
            case .none: return ""
            case .plex:
                let sections = try await plexSections(url: url, token: token)
                var refreshed = Set<String>()
                var unmatched = false
                for f in folders {
                    if let s = sections.first(where: { s in s.locations.contains { f.path.hasPrefix($0) } }) {
                        var c = URLComponents(url: try base(url).appendingPathComponent("library/sections/\(s.key)/refresh"), resolvingAgainstBaseURL: false)!
                        c.queryItems = [URLQueryItem(name: "path", value: f.path), URLQueryItem(name: "X-Plex-Token", value: token)]
                        _ = try await send(URLRequest(url: c.url!))
                        refreshed.insert(s.title)
                    } else {
                        unmatched = true
                    }
                }
                if unmatched {
                    for s in sections where (s.type == "movie" && hasMovies) || (s.type == "show" && hasShows) {
                        var c = URLComponents(url: try base(url).appendingPathComponent("library/sections/\(s.key)/refresh"), resolvingAgainstBaseURL: false)!
                        c.queryItems = [URLQueryItem(name: "X-Plex-Token", value: token)]
                        _ = try await send(URLRequest(url: c.url!))
                        refreshed.insert(s.title)
                    }
                }
                return refreshed.isEmpty ? "Plex: no matching library found to scan." : "Plex is scanning \(refreshed.sorted().joined(separator: ", "))."
            case .jellyfin:
                let b = try base(url)
                var req = URLRequest(url: b.appendingPathComponent("Library/Media/Updated"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(jellyfinAuth(token), forHTTPHeaderField: "Authorization")
                let updates = folders.map { ["Path": $0.path, "UpdateType": "Created"] }
                req.httpBody = try JSONSerialization.data(withJSONObject: ["Updates": updates])
                _ = try await send(req)
                if !isLocal(b) {
                    // A remote server may know these files under other paths, so also ask for a full scan
                    var full = URLRequest(url: b.appendingPathComponent("Library/Refresh"))
                    full.httpMethod = "POST"
                    full.setValue(jellyfinAuth(token), forHTTPHeaderField: "Authorization")
                    _ = try await send(full)
                }
                return "Jellyfin is scanning the new files."
            }
        } catch {
            return "Couldn't ask \(kind.rawValue) to scan: \(error.localizedDescription)"
        }
    }

    // MARK: Plex

    struct PlexSection {
        let key: String
        let title: String
        let type: String          // movie, show, artist, photo
        let locations: [String]
    }

    private static func plexSections(url: String, token: String) async throws -> [PlexSection] {
        var c = URLComponents(url: try base(url).appendingPathComponent("library/sections"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "X-Plex-Token", value: token)]
        var req = URLRequest(url: c.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await send(req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any] else { throw Failure(message: "Unexpected answer from Plex.") }
        let dirs = container["Directory"] as? [[String: Any]] ?? []
        return dirs.map { d in
            PlexSection(key: "\(d["key"] ?? "")",
                        title: d["title"] as? String ?? "?",
                        type: d["type"] as? String ?? "",
                        locations: (d["Location"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String })
        }
    }

    // MARK: Helpers

    private static func jellyfinAuth(_ token: String) -> String {
        "MediaBrowser Client=\"\(appName)\", Device=\"Mac\", DeviceId=\"marquee-mac\", Version=\"\(appVersion)\", Token=\"\(token)\""
    }

    private static func isLocal(_ u: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(u.host ?? "")
    }
}
