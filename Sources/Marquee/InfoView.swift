import SwiftUI

struct InfoView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let item = m.selectedItem {
                    IssuesCard(item: item)
                    details(item)
                    Divider()
                } else {
                    Text("Select one file to see its poster and description.")
                        .foregroundStyle(.secondary)
                }
                options
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func details(_ item: MediaItem) -> some View {
        if let match = item.match {
            HStack(alignment: .top, spacing: 14) {
                poster(item.posterPath)
                VStack(alignment: .leading, spacing: 6) {
                    Text(match.title + (match.year.map { " (\($0))" } ?? ""))
                        .font(.title3.bold())
                    if match.kind == .tv {
                        let ep = Naming.value(.sxxexx, for: item)
                        let title = item.episodeTitles.filter { !$0.isEmpty }.joined(separator: " & ")
                        Text([ep, title].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    if let info = item.info {
                        Text([info.resolution, info.videoCodec, info.hdr, info.audio].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Link("View on TMDB", destination: URL(string: "https://www.themoviedb.org/\(match.kind == .tv ? "tv" : "movie")/\(match.tmdbID)")!)
                        .font(.caption)
                }
            }
            Text(item.summary.isEmpty ? "No description on TMDB." : item.summary)
                .textSelection(.enabled)
                .foregroundStyle(item.summary.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Artwork") { m.applyArtwork([item.id]) }
                Button("Choose Poster…") { m.choosePoster(for: item.id) }
                Button("Remove Custom Icon") { m.removeIcons([item.id]) }
                Spacer()
            }
        } else {
            Text("Not identified yet. Click Identify, or double-click the file to pick a match.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func poster(_ path: String?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Group {
            if let path, let url = TMDB.imageURL(path, size: "w342") {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        shape.fill(Color.secondary.opacity(0.15)).overlay(ProgressView().controlSize(.small))
                    }
                }
            } else {
                shape.fill(Color.secondary.opacity(0.15))
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .frame(width: 120, height: 180)
        .clipShape(shape)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Artwork").font(.headline)
            Toggle("Set poster as the file's Finder icon", isOn: $m.setFinderIcon)
            Picker("Save image file", selection: $m.posterFile) {
                ForEach(PosterFileStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Write .nfo file (Kodi, Jellyfin, Emby)", isOn: $m.writeNFO)
            Toggle("Add artwork automatically after renaming", isOn: $m.artAfterRename)
            Text("Inside the file (Remux)").font(.headline).padding(.top, 6)
            WrapToggle("Embed poster as cover art", isOn: $m.remux.embedPoster)
            WrapToggle("Embed TMDB description", isOn: $m.remux.embedDescription)
            WrapToggle("Write title, show, season and episode tags from TMDB", isOn: $m.remux.writeTags)
            Text("Movies use their poster; episodes use the season poster for the icon and the episode still for image files. Finder icons only show on Macs. Plex and Kodi read the image file, the .nfo, or art embedded by Remux.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if m.writeNFO {
                Text("Kodi treats an .nfo as the main source of info, so it may skip downloading extra art. Leave this off if Kodi's scraper already works for you.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}
