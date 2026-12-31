import SwiftUI

/// Files tab: everything that moves, tidies or trashes files during Run All, laid out in the order Run All does it.
/// Set-once options (library folders, watch folder, leftovers) live in Settings > Library.
struct FileManagementView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Tidy up first", "Before renaming, during Run All.") {
                    WrapToggle("Clean up junk files (release .txt/.nfo, branding images, links, Sample and Screens folders)", isOn: $m.cleanupInRunAll)
                        .help("They go to the Trash. Folders holding other kinds of files are left alone. Also Actions > Clean Up Junk Files (Shift+Cmd+K).")
                }

                section("After Remux", "Tracks copied, nothing re-encoded. Only once the new file's length checks out.") {
                    infoLabel("Original file", AppModel.convertOriginalHelp)
                    Picker("Original after remux", selection: $m.originalPolicy) {
                        ForEach(OriginalPolicy.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(m.embedSidecarSubs ? "Subtitle files are embedded, then trashed (Subtitles tab)." : "Subtitle files are left as they are (Subtitles tab).")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("After Transcode", "Re-encoded, so the original is the only full-quality copy.") {
                    infoLabel("Original file", AppModel.transcodeOriginalHelp)
                    Picker("Original after transcode", selection: $m.transcodeOriginal) {
                        Text("Same as Remux").tag("same")
                        Text("Keep").tag("keep")
                        Text("Trash all").tag("all")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text("Trashed files come back with Undo (Cmd+Z) or Finder's Put Back.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("Folders", "What happens to the folder around each file during Run All.") {
                    Picker("Folders", selection: $m.folderAction) {
                        Text("Leave folders as they are").tag(FolderAction.leave)
                        Text("Rename the folder to match (Dune (2021))").tag(FolderAction.rename)
                        Text("Organize into folders: Title (Year)/ and Show (Year)/Season 01/").tag(FolderAction.organize)
                        Text("Move the file up out of its folder").tag(FolderAction.moveUp)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .disabled(m.libraryActive)
                    Text(m.libraryActive ? "Move into the library (below) builds the folders itself, so this is skipped." : m.folderAction.help)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                section("Extras", "Featurettes, deleted scenes and other bonus videos that come with a film.") {
                    WrapToggle("Sort extras into Featurettes, Behind The Scenes… folders", isOn: $m.sortExtrasInRunAll)
                        .help("Bonus videos in a movie's folder (Extras, Bonus, Deleted Scenes…) move into the folder names Plex, Jellyfin and Emby show as extras; one Extras folder for Kodi. Also Actions > Sort Extras (Ctrl+Cmd+X).")
                    WrapToggle("Remux extras to MP4 too during Run All", isOn: $m.convertExtrasToMP4)
                        .disabled(m.remux.container == "mkv")
                        .help("Bonus videos beside the film are remuxed to MP4 (tracks copied, nothing re-encoded) and the originals go to the Trash. One that fails is left as it is.")
                    infoLabel("When a film moves up out of its folder, its extras", "Moving a film up out of its folder leaves its extras behind. Kodi only shows extras for films kept in their own folder, and scans loose ones as movies (\"Trailer\").")
                        .padding(.top, 4)
                    Picker("Extras left behind", selection: $m.flatExtras) {
                        Text("Hide them from Kodi (.nomedia file)").tag("hide")
                        Text("Leave them visible").tag("leave")
                        Text("Trash them").tag("trash")
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    HStack {
                        Button(m.flatExtras == "leave" ? "Show Extras Already in the Library" : "Hide Extras Already in the Library") {
                            Task { await m.applyFlatExtrasToLibrary() }
                        }
                        .disabled(m.moviesLibraryPath.isEmpty || m.flatExtras == "trash" || m.busy)
                        Text(m.flatExtras == "trash" ? "Trashing only applies to new moves." : "Film folders in Movies that hold only extras.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                section("Library", "The last step of Run All.") {
                    WrapToggle("Move into the library at the end of Run All", isOn: $m.libraryInRunAll)
                        .help("Also Actions > Move to Library (Shift+Cmd+M).")
                    libraryRow("Movies", m.moviesLibraryPath)
                    libraryRow("TV Shows", m.tvLibraryPath)
                    if m.libraryInRunAll && m.moviesLibraryPath.isEmpty && m.tvLibraryPath.isEmpty {
                        Text("No library folders set, so files are processed where they are.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    HStack(alignment: .top) {
                        Text("Movies go to Movies/Title (Year)/, episodes to TV Shows/Show (Year)/Season NN/. Library folders, multiple versions, the watch folder and leftovers are in Settings > Library.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Change…") { openAppSettings() }
                            .controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
    }

    private func libraryRow(_ title: String, _ path: String) -> some View {
        HStack {
            Text(title).font(.callout).frame(width: 70, alignment: .leading)
            Text(path.isEmpty ? "Not set" : path)
                .font(.caption).foregroundStyle(path.isEmpty ? .orange : .secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    /// A label with an ⓘ that explains it on hover
    private func infoLabel(_ title: String, _ help: String) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.callout)
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .help(help)
        }
        .help(help)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, _ subtitle: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}

extension AppModel {
    static let convertOriginalHelp = """
        Remux copies the tracks into a new file without re-encoding, so the new file has exactly the same picture and sound. The original adds nothing once the new file checks out, which is why trashing it is safe.

        Keep: the original stays beside the new file.
        Trash MKVs only: MKV originals go; MP4/M4V originals stay.
        Trash all: every original goes.

        A file remuxed to the same name and format always replaces its original.
        """
    static let transcodeOriginalHelp = """
        Transcoding re-encodes the video (and maybe the audio) to make it smaller, which loses some detail for good. The original is then the only full-quality copy, so you may want to keep it until you've watched the result.

        Same as Remux: follows the After Remux setting.
        Keep: the original stays. If the new file would have the same name, the original is renamed “Name (original)”.
        Trash all: every original goes.

        Whatever you pick, the original is always kept when the new file's length doesn't match, when the re-encode came out bigger (the new file is thrown away instead), or when it has picture subtitles that can't go in the MP4.
        """
}
