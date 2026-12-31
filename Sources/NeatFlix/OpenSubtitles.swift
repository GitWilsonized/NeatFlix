import Foundation

struct SubtitleResult: Identifiable, Hashable {
    var id: Int { fileID }
    let fileID: Int
    let language: String
    let release: String
    let downloads: Int
    let hashMatch: Bool
    let hearingImpaired: Bool
    let forced: Bool
    let fileName: String
}

actor OpenSubtitles {
    private var apiKey = ""
    private var username = ""
    private var password = ""
    private var token: String?
    private var host = "api.opensubtitles.com"
    private(set) var remaining: Int?
    /// Why the last sign-in failed (server's own message), for Test
    private(set) var lastLoginError: String?

    /// Registered consumer name stays "Marquee"; the version follows the build
    private let userAgent = appName + " v" + appVersion

    func configure(apiKey: String, username: String, password: String) {
        let changed = apiKey != self.apiKey || username != self.username || password != self.password
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = username
        self.password = password
        if changed { token = nil; host = "api.opensubtitles.com" }
    }

    /// OpenSubtitles hash: file size plus the 64-bit little-endian sums of the first and last 64 KB.
    static func hash(_ url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size >= 131_072 else { return nil }
        var h: UInt64 = size
        func addChunk(at offset: UInt64) -> Bool {
            guard (try? fh.seek(toOffset: offset)) != nil,
                  let d = try? fh.read(upToCount: 65_536), d.count == 65_536 else { return false }
            d.withUnsafeBytes { raw in
                for i in 0..<(65_536 / 8) {
                    h = h &+ raw.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self).littleEndian
                }
            }
            return true
        }
        guard addChunk(at: 0), addChunk(at: size - 65_536) else { return nil }
        return String(format: "%016llx", h)
    }

    private func request(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        guard !apiKey.isEmpty else { throw APIError.noKey("Add your OpenSubtitles API key in Settings (Cmd+,)") }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = "/api/v1" + path
        if !query.isEmpty {
            // Sorted, lower-case parameters avoid a redirect on their side
            comps.queryItems = query.keys.sorted().map { URLQueryItem(name: $0.lowercased(), value: query[$0]!.lowercased()) }
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(code), let json else {
            let msg = json?["message"] as? String ?? (json?["errors"] as? [String])?.first ?? ""
            throw APIError.http(code, msg)
        }
        return json
    }

    /// Settings / Setup Assistant "Test": checks the key, signs in if a login is set, and reads today's downloads left.
    /// Returns (signedIn, remaining).
    func test() async throws -> (Bool, Int?, String?) {
        token = nil
        _ = try await request("GET", "/infos/formats")
        await loginIfPossible()
        guard token != nil else { return (false, remaining, lastLoginError) }
        if let json = try? await request("GET", "/infos/user"), let data = json["data"] as? [String: Any] {
            if let r = data["remaining_downloads"] as? Int { remaining = r }
        }
        return (true, remaining, nil)
    }

    var hasLogin: Bool { !username.isEmpty && !password.isEmpty }

    private func loginIfPossible() async {
        guard token == nil, !username.isEmpty, !password.isEmpty else { return }
        lastLoginError = nil
        let json: [String: Any]
        do {
            json = try await request("POST", "/login", body: ["username": username, "password": password])
        } catch {
            if case APIError.http(let code, let msg) = error {
                lastLoginError = msg.isEmpty ? "HTTP \(code)" : "\(msg) (HTTP \(code))"
            } else {
                lastLoginError = error.localizedDescription
            }
            return
        }
        do {
            token = json["token"] as? String
            if let base = json["base_url"] as? String, !base.isEmpty {
                host = base.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "/api/v1", with: "")
            }
            if let user = json["user"] as? [String: Any], let allowed = user["allowed_downloads"] as? Int {
                remaining = allowed
            }
        }
    }

    func search(hash: String?, tmdbID: Int?, isEpisode: Bool, season: Int?, episode: Int?, query: String, languages: String) async throws -> [SubtitleResult] {
        await loginIfPossible()
        var q: [String: String] = ["languages": languages.replacingOccurrences(of: " ", with: "")]
        if let hash { q["moviehash"] = hash }
        if let tmdbID {
            if isEpisode {
                q["parent_tmdb_id"] = String(tmdbID)
                if let season { q["season_number"] = String(season) }
                if let episode { q["episode_number"] = String(episode) }
            } else {
                q["tmdb_id"] = String(tmdbID)
            }
        } else {
            q["query"] = query
            if isEpisode {
                if let season { q["season_number"] = String(season) }
                if let episode { q["episode_number"] = String(episode) }
            }
        }
        let json = try await request("GET", "/subtitles", query: q)
        var out: [SubtitleResult] = []
        for item in json["data"] as? [[String: Any]] ?? [] {
            guard let a = item["attributes"] as? [String: Any],
                  let file = (a["files"] as? [[String: Any]])?.first,
                  let fileID = file["file_id"] as? Int else { continue }
            out.append(SubtitleResult(
                fileID: fileID,
                language: a["language"] as? String ?? "",
                release: a["release"] as? String ?? "",
                downloads: a["download_count"] as? Int ?? 0,
                hashMatch: a["moviehash_match"] as? Bool ?? false,
                hearingImpaired: a["hearing_impaired"] as? Bool ?? false,
                forced: a["foreign_parts_only"] as? Bool ?? false,
                fileName: file["file_name"] as? String ?? ""
            ))
        }
        return out.sorted {
            if $0.hashMatch != $1.hashMatch { return $0.hashMatch }
            return $0.downloads > $1.downloads
        }
    }

    /// Downloads one subtitle as SRT. Uses up one download from the daily quota.
    func download(_ fileID: Int) async throws -> Data {
        await loginIfPossible()
        let json = try await request("POST", "/download", body: ["file_id": fileID, "sub_format": "srt"])
        if let r = json["remaining"] as? Int { remaining = r }
        guard let link = json["link"] as? String, let url = URL(string: link) else { throw APIError.badResponse }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.badResponse }
        return data
    }
}
