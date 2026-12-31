import SwiftUI
import AppKit

// Choose Poster…: every poster TMDB has for the title (and the season, for episodes), your own image, or a
// link to TMDB's poster page so a bad one can be fixed at the source (which Plex, Kodi and Jellyfin also read).
// The choice is kept per file (MediaItem.customPosterPath) and used everywhere the poster is: Finder icon,
// image files, and the art embedded at the next Remux.

struct PosterChoice: Identifiable, Hashable {
    let path: String           // TMDB file_path ("/abc.jpg")
    let language: String       // "en", "" = no text
    let votes: Int
    let rating: Double
    let fromSeason: Bool
    var id: String { path }
}

extension TMDB {
    /// Posters for a movie or show (plus the season's own for episodes), best voted first.
    /// Your TMDB language, English and text-free ones are asked for; "all" adds every other language.
    func posters(kind: MatchKind, id: Int, season: Int?, allLanguages: Bool) async throws -> [PosterChoice] {
        let lang = String(language.prefix(2))
        var params: [String: String] = [:]
        if !allLanguages { params["include_image_language"] = Set([lang, "en", "null"]).sorted().joined(separator: ",") }
        func parse(_ json: [String: Any], season: Bool) -> [PosterChoice] {
            (json["posters"] as? [[String: Any]] ?? []).compactMap { p in
                guard let path = p["file_path"] as? String else { return nil }
                return PosterChoice(path: path, language: p["iso_639_1"] as? String ?? "",
                                    votes: p["vote_count"] as? Int ?? 0,
                                    rating: (p["vote_average"] as? Double) ?? Double(p["vote_average"] as? Int ?? 0),
                                    fromSeason: season)
            }
        }
        var out: [PosterChoice] = []
        if kind == .tv, let s = season {
            out += parse((try? await get("/tv/\(id)/season/\(s)/images", params)) ?? [:], season: true)
        }
        out += parse(try await get("/\(kind == .tv ? "tv" : "movie")/\(id)/images", params), season: false)
        var seen = Set<String>()
        let unique = out.filter { seen.insert($0.path).inserted }
        // Season posters first for episodes, then the most voted
        return unique.sorted { a, b in
            if a.fromSeason != b.fromSeason { return a.fromSeason }
            if a.votes != b.votes { return a.votes > b.votes }
            return a.rating > b.rating
        }
    }
}

struct PosterTarget: Identifiable { let id: UUID }

extension AppModel {
    /// Right-click > Choose Poster…, Actions menu, Info & Art button
    func choosePoster(for id: UUID?) {
        guard let id, let item = items.first(where: { $0.id == id }) else { return }
        guard item.match != nil else {
            status = "Identify this file first (or use Change Match…), then choose its poster."
            return
        }
        posterRequest = id
    }

    /// The files a poster choice applies to: the one picked, plus other selected files of the same title
    /// (and season, for episodes), so a whole season can be changed at once
    func posterGroup(for id: UUID) -> [UUID] {
        guard let item = items.first(where: { $0.id == id }), let m = item.match else { return [id] }
        let pool = selection.contains(id) ? Array(selection) : [id]
        return items.filter { pool.contains($0.id) && $0.match?.tmdbID == m.tmdbID && $0.parsed.season == item.parsed.season }.map(\.id)
    }

    /// path: a TMDB path, a file:// URL of your own image, or nil to go back to TMDB's default
    func setPoster(_ path: String?, for ids: [UUID]) {
        for id in ids { update(id) { $0.customPosterPath = path } }
        AppLog.write("Poster changed for \(ids.count) file(s): " + (path ?? "back to TMDB's default"))
        applyArtwork(ids)
    }

    /// Copies your own image into the art cache, so it still works if the original is moved or deleted
    func importOwnPoster() -> String? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.jpeg, .png, .heic, .tiff, .webP]
        p.allowsMultipleSelection = false
        p.message = "Choose a poster image (portrait works best; it's centered on a square for the Finder icon)"
        guard p.runModal() == .OK, let src = p.url else { return nil }
        guard let img = NSImage(contentsOf: src), let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff), let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            status = "That image couldn't be read."
            return nil
        }
        let dest = Artwork.cacheDir.appendingPathComponent("own_\(UUID().uuidString).jpg")
        do {
            try FileManager.default.createDirectory(at: Artwork.cacheDir, withIntermediateDirectories: true)
            try jpg.write(to: dest)
        } catch {
            status = "Couldn't save the image: \(error.localizedDescription)"
            return nil
        }
        return dest.absoluteString
    }
}

struct PosterPickerSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID

    @State private var choices: [PosterChoice] = []
    @State private var loading = true
    @State private var error = ""
    @State private var allLanguages = false
    @State private var picked: String?

    private var item: MediaItem? { m.items.first { $0.id == itemID } }
    private var group: [UUID] { m.posterGroup(for: itemID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose Poster").font(.title2.bold())
                    if let item, let match = item.match {
                        Text(match.title + (match.year.map { " (\($0))" } ?? "")
                             + (group.count > 1 ? " · \(group.count) selected files" : ""))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("", selection: $allLanguages) {
                    Text("Your language + no text").tag(false)
                    Text("All languages").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            Group {
                if loading {
                    ProgressView("Loading posters from TMDB…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !error.isEmpty {
                    Text(error).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if choices.isEmpty {
                    Text(allLanguages ? "TMDB has no posters for this title." : "No posters in your language. Try All languages.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 12)], spacing: 12) {
                            ForEach(choices) { c in tile(c) }
                        }
                        .padding(4)
                    }
                }
            }
            .frame(minHeight: 380)

            HStack {
                Button("Use My Own Image…") {
                    if let path = m.importOwnPoster() {
                        m.setPoster(path, for: group)
                        dismiss()
                    }
                }
                if let item, let match = item.match {
                    Link("Fix It on TMDB", destination: URL(string: "https://www.themoviedb.org/\(match.kind == .tv ? "tv" : "movie")/\(match.tmdbID)/images/posters")!)
                        .help("TMDB is edited by its users: sign in (free) to upload a better poster or vote one up. Plex, Kodi and Jellyfin read the same posters.")
                }
                if item?.customPosterPath != nil {
                    Button("Back to TMDB's Default") { m.setPoster(nil, for: group); dismiss() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use This Poster") {
                    if let picked { m.setPoster(picked, for: group) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked == nil || picked == item?.posterPath)
            }
            Text("Changes the Finder icon and image files now. The poster inside the video changes at its next Remux.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 560)
        .task(id: allLanguages) { await load() }
    }

    @ViewBuilder
    private func tile(_ c: PosterChoice) -> some View {
        let current = c.path == item?.posterPath
        let isPicked = c.path == picked
        VStack(spacing: 4) {
            AsyncImage(url: TMDB.imageURL(c.path, size: "w185")) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(2 / 3, contentMode: .fill)
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.15)).overlay(ProgressView().controlSize(.small))
                }
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isPicked ? Theme.accent : (current ? Color.green : Color.clear), lineWidth: 3))
            .overlay(alignment: .topTrailing) {
                if current {
                    Text("In use").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.green, in: Capsule()).foregroundStyle(.white).padding(4)
                }
            }
            Text([c.fromSeason ? "Season" : nil, c.language.isEmpty ? "No text" : c.language.uppercased(),
                  c.votes > 0 ? "\(c.votes) votes" : nil].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { m.setPoster(c.path, for: group); dismiss() }
        .onTapGesture { picked = c.path }
    }

    private func load() async {
        guard let item, let match = item.match else { loading = false; return }
        loading = true
        error = ""
        do {
            await m.tmdb.configure(key: m.tmdbKey, language: m.tmdbLanguage)
            choices = try await m.tmdb.posters(kind: match.kind, id: match.tmdbID,
                                               season: match.kind == .tv ? item.parsed.season : nil, allLanguages: allLanguages)
        } catch {
            self.error = "Couldn't load posters: \(error.localizedDescription)"
        }
        loading = false
    }
}
