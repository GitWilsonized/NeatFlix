import SwiftUI
import AppKit

struct TracksView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                optionsSection
                Divider()
                if let item = m.selectedItem {
                    trackList(item)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Default track rules").font(.headline)
                        Text("Used for every file you haven't adjusted by hand. Select one file to pick its tracks.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    /// Your audio languages first, then common ones, plus whatever the default is set to
    private var audioLangChoices: [String] {
        var out: [String] = []
        let mine = m.keepAudioLangs.split(whereSeparator: { $0 == "," || $0 == " " }).map { threeLetter(String($0)) }
        for c in mine + ["eng", "spa", "fre", "ger", "ita", "por", "jpn", "kor", "chi", "rus", "hin"] + [m.defaultAudioLang]
            where c != "auto" && c != "und" && !out.contains(c) { out.append(c) }
        return out
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Remux").font(.headline)
                ModeBadge(reencodes: false)
            }
            Text("Copies the tracks you keep into a clean new MP4 or MKV, like moving a film into a new box. Picture and sound stay bit-for-bit the same, and it takes minutes, not hours.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if m.effectiveTranscode.video || m.effectiveTranscode.audio {
                Label("Re-encode is ticked in the Transcode tab, so Remux and Run All will re-encode too.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Output").font(.callout)
            Picker("Output", selection: $m.remux.container) {
                Text("MP4").tag("mp4")
                Text("MKV").tag("mkv")
                Text("Same as source").tag("same")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let note = m.containerTargetNote {
                VStack(alignment: .leading, spacing: 6) {
                    Label(note.text, systemImage: "info.circle.fill")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(note.suggestedLabel) { m.remux.container = note.suggested }
                        Button(note.keepLabel) { m.keepContainerChoice(note) }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
            WrapToggle("Add a compatible audio copy for Apple TV (DTS, TrueHD, PCM)", isOn: $m.remux.addCompatAudio)
                .disabled(m.remux.container == "mkv")
                .help("Apple TV, iPhone and most TVs can't play DTS, TrueHD or PCM in MP4. This adds an E-AC3 5.1 (or AAC) copy next to the original track, which is kept. The only part of a remux that gets encoded.")
            Text("Keep audio languages").font(.callout)
            LanguageField(text: $m.keepAudioLangs, emptyMeaning: "Empty = keep every audio language")
                .help("Type a name or code (English, en or eng) and pick from the list. Audio with no language tag is always kept. Files you've adjusted by hand keep their own ticks. Subtitle languages are in the Subtitles tab.")
            Text("Default audio").font(.callout)
            Picker("Default audio", selection: $m.defaultAudioLang) {
                Text("The file's default track").tag("auto")
                Divider()
                ForEach(audioLangChoices, id: \.self) { Text(languageDisplayName($0)).tag($0) }
            }
            .labelsHidden()
            .help("This track goes first and is marked default, so Apple TV, Plex and Infuse start with it. Commentary never becomes the default.")
            WrapToggle("Leave out commentary tracks (audio and subtitles)", isOn: $m.dropCommentary)
                .help("Tracks named Commentary are unticked by default. Tick one by hand to keep it; it keeps the name Commentary.")
            WrapToggle("Remove release tags and junk metadata", isOn: $m.remux.cleanMetadata)
                .help("Clears the file and track titles, encoder and release-group tags and attachments that players may show instead of the real title. The new poster and description are added back.")
            WrapToggle("Keep chapters", isOn: $m.remux.keepChapters)
            Text(m.remux.container == "mkv"
                 ? "Writes an MKV with only the checked tracks and clean metadata. If the source is already MKV, the original goes to the Trash once the new file checks out."
                 : "Video and audio are copied, not re-encoded. Only the compatible audio copy is encoded. MP4 can't hold picture subtitles (PGS/VobSub). \"Same as source\" just rewrites tracks, tags and art without changing the format.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !m.ffmpegFound {
                Label("ffmpeg not found. Settings > Tools installs it in one click.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func trackList(_ item: MediaItem) -> some View {
        let selected = m.trackSelection(for: item)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tracks").font(.headline)
                Spacer()
                if item.trackSelection != nil {
                    Button("Reset to Rules") { m.resetTracks(for: item.id) }
                }
            }
            if let info = item.info {
                ForEach(["video", "audio", "attachment"], id: \.self) { type in
                    let streams = info.streams.filter { $0.type == type && !$0.isCoverArt }
                    if !streams.isEmpty {
                        Text(typeName(type)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(streams) { s in
                            trackRow(s, item: item, checked: selected.contains(s.index))
                        }
                    }
                }
            } else {
                Text("No track info. Is ffprobe installed?").foregroundStyle(.secondary)
            }

            subtitleSummary(item, selected: selected)
        }
    }

    @ViewBuilder
    private func trackRow(_ s: StreamInfo, item: MediaItem, checked: Bool) -> some View {
        let mp4 = Remuxer.outputExtension(for: item.url, container: m.remux.container) != "mkv"
        let isAttachment = s.type == "attachment"
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if isAttachment {
                Image(systemName: s.isFontAttachment ? "textformat" : "paperclip").foregroundStyle(.secondary).frame(width: 16)
            } else {
                Toggle("", isOn: Binding(get: { checked }, set: { _ in m.toggleTrack(s.index, for: item.id) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(s.summary)
                    Text(s.language).foregroundStyle(.secondary)
                    if s.isDefault { badge("Default") }
                    if s.isForced { badge("Forced") }
                    if s.isHearingImpaired { badge("SDH") }
                    if s.isCommentary { badge("Commentary") }
                }
                if !s.title.isEmpty || !s.filename.isEmpty {
                    Text(s.title.isEmpty ? s.filename : "“\(s.title)”")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let note = note(for: s, mp4: mp4, checked: checked) {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    /// One line in place of the subtitle list (which lives in the Subtitles tab only)
    @ViewBuilder
    private func subtitleSummary(_ item: MediaItem, selected: Set<Int>) -> some View {
        let mp4 = Remuxer.outputExtension(for: item.url, container: m.remux.container) != "mkv"
        let subs = (item.info?.streams ?? []).filter { $0.type == "subtitle" && selected.contains($0.index) }
        let files = item.externalSubs.filter(\.include).count
        let ocr = mp4 && m.ocrImageSubs ? subs.filter { $0.codec == "hdmv_pgs_subtitle" }.count : 0
        let swapped = mp4 ? subs.filter { m.vobSubReplaced($0, item: item) }.count : 0
        let total = subs.count + files
        VStack(alignment: .leading, spacing: 4) {
            Text("Subtitles").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(total == 0 ? "None kept" : {
                    var parts: [String] = []
                    if ocr > 0 { parts.append("\(ocr) read to text") }
                    if swapped > 0 { parts.append("\(swapped) swapped for text") }
                    if files > 0 { parts.append("\(files) from files") }
                    return "\(total) kept" + (parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")")
                }())
                Spacer()
                Button("Edit in Subtitles →") { m.inspectorTab = .subtitles }
                    .buttonStyle(.link)
            }
        }
    }

    private func note(for s: StreamInfo, mp4: Bool, checked: Bool) -> String? {
        if s.type == "attachment" {
            if !m.remux.cleanMetadata { return nil }
            return s.isFontAttachment ? "Kept only when ASS subtitles are kept in MKV" : "Removed"
        }
        guard checked, mp4 else { return nil }
        if s.type == "audio" && Remuxer.incompatibleAudio.contains(s.codec) {
            return m.remux.addCompatAudio ? "Kept, plus a compatible \(s.channels > 2 ? "E-AC3 5.1" : "AAC") copy" : "May not play on Apple devices in MP4"
        }
        if s.type == "subtitle" && !s.isTextSubtitle {
            if s.codec == "hdmv_pgs_subtitle" && m.ocrImageSubs { return "Read to text (OCR) and embedded" }
            return s.codec == "hdmv_pgs_subtitle" && m.remux.extractImageSubs ? "Saved as a .sup file beside the MP4" : "Can't go in MP4; skipped"
        }
        if s.type == "subtitle" && (s.codec == "ass" || s.codec == "ssa") {
            return "Styling is lost when converted to MP4 text"
        }
        return nil
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.2)))
    }

    private func typeName(_ t: String) -> String {
        switch t {
        case "video": return "Video"
        case "audio": return "Audio"
        case "subtitle": return "Subtitles"
        default: return "Attachments"
        }
    }
}

struct SubtitlesView: View {
    @EnvironmentObject var m: AppModel

    /// One picker for "fetch missing subtitles" and "before downloading" (they used to be a toggle and a picker
    /// that had to untick each other): Off = no automatic downloads at all
    private var downloadsBinding: Binding<String> {
        Binding(get: { m.subsInRunAll && m.subDownloadMode != "never" ? m.subDownloadMode : "never" }, set: { mode in
            m.subDownloadMode = mode
            m.subsInRunAll = mode != "never"
        })
    }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            // 1. What to keep
            VStack(alignment: .leading, spacing: 4) {
                Text("Languages to Keep").font(.headline)
                LanguageField(text: $m.keepSubLangs, allowNone: true, allowAll: true, restoreFromAll: m.lastKeepSubLangs,
                              emptyMeaning: "Type “all” for every language or “none” for no subtitles.")
                Text("Subtitles in these languages are kept, whether they're inside the file or beside it. Others are left out. Type “all” to keep every language; removing All brings back your list. Forced subtitles in your audio languages are always kept.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 2. What to download when it's missing
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Languages to Fetch").font(.headline)
                    Spacer()
                    if m.hasOSKey, let left = m.subsRemaining {
                        Label("\(left) downloads left today", systemImage: "captions.bubble")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill((left <= 2 ? Color.orange : Theme.accent).opacity(0.16)))
                            .foregroundStyle(left <= 2 ? .orange : Theme.accent)
                            .help("OpenSubtitles' daily limit. Downloads stop at 2 left so you can still grab one by hand. Signing in (Settings > Accounts) raises it. Click to refresh.")
                            .contentShape(Capsule())
                            .onTapGesture { Task { await m.refreshSubsQuota() } }
                    }
                }
                Text("Fetch missing subtitles").font(.callout)
                Picker("Fetch missing subtitles", selection: downloadsBinding) {
                    Text("Off").tag("never")
                    Text("Ask me first (once per batch)").tag("ask")
                    Text("Download without asking").tag("auto")
                }
                .labelsHidden()
                .fixedSize()
                .disabled(m.osKey.isEmpty)
                .help("During Run All, a file with no subtitle in these languages (inside it or beside it) gets one from OpenSubtitles, and so does a picture subtitle that needs a text version for MP4. Subtitles you already have are never replaced or downloaded again. Off means nothing is ever downloaded automatically.")
                Text("Each download uses 1 of your daily OpenSubtitles downloads. The watch folder only downloads when this is set to Download without asking.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                WrapToggle("Same as Languages to Keep", isOn: $m.searchSameAsKeep)
                    .help("Fetch and Search use the languages you keep. If you keep every language (or none), the list below is used instead.")
                if !m.searchSameAsKeep || m.searchFallsBack {
                    LanguageField(text: $m.subLanguages, style: .openSubtitles,
                                  emptyMeaning: "Pick at least one language to fetch.")
                    if m.searchSameAsKeep {
                        Text("Languages to Keep is set to every language (or none), which can't be fetched, so this list is used.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Fetching: " + m.searchLanguages.split(separator: ",").map { languageDisplayName(threeLetter(String($0))) }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !m.osAccountReady {
                    HStack(spacing: 8) {
                        Label("OpenSubtitles isn't set up yet.", systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open Settings…") { openAppSettings() }
                            .controlSize(.small)
                    }
                }
            }

            Divider()

            // 3. Subtitle files
            VStack(alignment: .leading, spacing: 6) {
                Text("Subtitle Files").font(.headline)
                WrapToggle("Embed subtitle files found beside the video, then trash them (.srt, .ass, .vtt)", isOn: $m.embedSidecarSubs)
                    .help("Adds them as subtitle tracks on Remux, Run All, Embed Subtitles and downloads, including MP4s that are otherwise skipped, then sends the files (unticked ones too) to the Trash so only the video goes into the library. Off: subtitle files are left as they are.")
                Text("Timing fixes, ad removal, one subtitle per language and picture subtitles are in Settings > Subtitles.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            SubtitleCarryOverSection()

            if let item = m.selectedItem {
                HStack {
                    Text(item.matchLabel.isEmpty ? item.fileName : item.matchLabel)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Search") { m.searchSubtitles(for: item.id) }
                        .disabled(m.subSearching)
                }
                if !m.subMessage.isEmpty && (m.subResultsFor == nil || m.subResultsFor == item.id) {
                    Text(m.subMessage).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !m.subResults.isEmpty {
                List(m.subResults) { r in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(r.language.uppercased()).font(.caption.weight(.bold))
                                if r.hashMatch { tag("Exact file match", .green) }
                                if r.hearingImpaired { tag("SDH", .secondary) }
                                if r.forced { tag("Forced", .secondary) }
                            }
                            Text(r.release.isEmpty ? r.fileName : r.release)
                                .font(.callout)
                                .lineLimit(2)
                            Text("\(r.downloads) downloads").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Download") { m.downloadSubtitle(r, for: item.id) }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 220, maxHeight: 380)
                }
                Text(m.embedsDownloads
                     ? "A download is embedded into the video right away and the .srt is trashed. If the file already has that language, the new one replaces it."
                     : "Saved as Name.en.srt beside the video, which Plex and Kodi pick up automatically. To embed it, tick it under Carry Over above and remux.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Select one file to search and pick subtitles yourself, or use Find Subtitles in the toolbar to grab the best match for every selected file.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
        .padding(16)
        }
    }

    private func tag(_ s: String, _ color: Color) -> some View {
        Text(s)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.25)))
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            Form {
                Section {
                    TMDBKeyFields()
                    TMDBLanguagePicker(code: $m.tmdbLanguage)
                } header: { Text("TMDB") } footer: {
                    Text("Apple Intelligence matching is in the Naming tab.").font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    OpenSubtitlesKeyFields()
                } header: { Text("OpenSubtitles") } footer: {
                    Text("Signing in raises the daily download limit. Keys and password are stored in your Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Accounts", systemImage: "key") }

            Form {
                Section {
                    TextField("ffmpeg", text: $m.ffmpegPath).font(.body.monospaced())
                    ToolStatusLine(name: "ffmpeg", path: m.ffmpegPath)
                    TextField("ffprobe", text: $m.ffprobePath).font(.body.monospaced())
                    ToolStatusLine(name: "ffprobe", path: m.ffprobePath)
                    Button("Find Automatically") {
                        m.ffmpegPath = Shell.find("ffmpeg")
                        m.ffprobePath = Shell.find("ffprobe")
                    }
                } header: { Text("Tools") } footer: {
                    Text("Paths are found automatically (Homebrew or \(appName)'s own copy).").font(.caption).foregroundStyle(.secondary)
                }
                if !m.ffmpegFound {
                    Section { FFmpegSetupCard() } header: { Text("Install ffmpeg") }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }

            Form {
                Section {
                    OpenSubtitlesAccountCard()
                } header: { Text("OpenSubtitles account") }
                Section {
                    WrapToggle("Keep one subtitle per language", isOn: $m.onePerLanguageSubs)
                        .help("Blu-ray remuxes often carry the same language several times (plain, SDH, picture and text copies). \(appName) picks the best one per language: text first, then the default track, then non-SDH. Forced subtitles count separately. Files you've ticked by hand keep your choice.")
                    WrapToggle("Fix subtitle timing automatically", isOn: $m.autoSyncSubs)
                        .help("Listens to the film's dialogue and lines the subtitles up: fixes a constant delay and frame-rate drift (25 vs 23.976 fps). Runs on downloads, Embed and Remux, and Actions > Sync Subtitles (Ctrl+Cmd+S).")
                    WrapToggle("Remove ads and site credits from subtitles", isOn: $m.cleanSubAds)
                        .help("Runs before subtitles are embedded and on downloads. Also Actions > Remove Subtitle Ads (Shift+Cmd+T).")
                } header: { Text("Handling") }
                Section {
                    WrapToggle("1. Use a text subtitle in the same language instead (fetched if allowed)", isOn: $m.preferTextSubs)
                        .help("When the file or a file beside it has a text subtitle in the same language, that one is used and the picture track is dropped. With downloads allowed in the Subtitles tab, a missing text version is fetched.")
                    WrapToggle("2. Otherwise, read Blu-ray (PGS) subtitles to text with OCR", isOn: $m.ocrImageSubs)
                        .help("Uses Apple's text recognition on this Mac. Slower, and can misread now and then. DVD (VobSub) subtitles can't be read.")
                    WrapToggle("3. Leave out any that still can't be converted", isOn: $m.dropUnreadableImageSubs)
                        .help("With this on, the original can go to the Trash as usual. With it off, the whole original is kept just for that subtitle.")
                    WrapToggle("Save Blu-ray (PGS) subtitles as .sup files beside the MP4 instead", isOn: $m.remux.extractImageSubs)
                        .help("Keeps them as pictures in a separate file. Turns off step 3, since the subtitle isn't left out.")
                } header: { Text("Picture subtitles (Blu-ray and DVD)") } footer: {
                    Text(m.remux.container != "mkv"
                         ? "MP4 can only hold text subtitles, so picture ones are handled in this order."
                         : "Your output is MKV, which holds picture subtitles as they are. These only apply to MP4.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(m.remux.container == "mkv")
                Section {
                    WrapToggle("When there's no exact match, try up to 3 subtitles and keep the best-timed one", isOn: $m.tryThreeSubtitles)
                        .disabled(!m.autoSyncSubs)
                    Text(m.autoSyncSubs
                         ? "Each extra try uses one of your daily OpenSubtitles downloads, so one file can use up to 3. Only when the file has no exact (hash) match."
                         : "Needs \"Fix subtitle timing automatically\" above.")
                        .font(.caption).foregroundStyle(m.autoSyncSubs ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: { Text("Downloads") }
                Section {
                    WrapToggle("Only check the first minute and the last 3 minutes", isOn: $m.subAdEdgesOnly)
                    Text("Ads almost always sit at the start or end, so dialogue in the middle is never touched. Turn off to check every line.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Subtitle ads") }
                .disabled(!m.cleanSubAds)
                Section {
                    TextEditor(text: $m.subAdPatterns)
                        .font(.body.monospaced())
                        .frame(minHeight: 110)
                } header: { Text("Your own patterns") } footer: {
                    Text("One per line. Plain text matches anywhere in a line, ignoring case (e.g. Synced by MrX). Put a regular expression between slashes: /resync(ed)? by \\w+/")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("\(SubCleaner.builtInPatterns.count) built-in patterns catch common subtitle-site and release-group credits, \"synced by\" lines, and links. They're always on while ad removal is on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Log to See What Was Removed") { AppLog.openFolder() }
                } header: { Text("Built-in patterns") }
            }
            .formStyle(.grouped)
            .tabItem { Label("Subtitles", systemImage: "captions.bubble") }

            Form {
                Section {
                    LibraryFolderRow(title: "Movies", path: $m.moviesLibraryPath)
                    LibraryFolderRow(title: "TV Shows", path: $m.tvLibraryPath)
                } header: { Text("Library folders") } footer: {
                    Text("Move to Library (Shift+Cmd+M) puts movies in Movies/Title (Year)/ and episodes in TV Shows/Show (Year)/Season NN/. Folders on other drives work too; big files are copied across and can be undone.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    WrapToggle("Keep both versions of a movie, named Title (Year) - 2160p / - 1080p", isOn: $m.multiVersionNaming)
                } header: { Text("Multiple versions") } footer: {
                    Text("When Move to Library finds the same movie at a different quality, both stay in its folder with the quality added to their names, instead of asking. Plex and Jellyfin then show one movie with a version picker (for Jellyfin the names also get the [tmdbid-…] tag, which it needs). Kodi 21 asks during its library scan whether to add the second file as a version; Kodi 22 can do it automatically.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    LibraryFolderRow(title: "Watch", path: $m.watchFolderPath)
                    WrapToggle("Automatically process new downloads in this folder", isOn: $m.watchEnabled)
                        .disabled(m.watchFolderPath.isEmpty)
                    Text("When a download finishes").font(.callout)
                    Picker("When a download finishes", selection: $m.watchAction) {
                        Text("Run All on it (no preview)").tag("runAll")
                        Text("Only add it to the list").tag("add")
                    }
                    .labelsHidden()
                    HStack {
                        Button("Check Now") { m.checkWatchFolderNow() }
                            .disabled(m.watchFolderPath.isEmpty || m.busy)
                            .help("Look for finished downloads right away instead of waiting for the next check (Actions > Check Watch Folder Now, Ctrl+Cmd+W).")
                        Button("Forget Processed Downloads") { m.forgetWatchProcessed() }
                            .help("Files already handled are remembered so they aren't processed twice. This clears that list.")
                    }
                } header: { Text("Watch folder") } footer: {
                    Text("Works while \(appName) is open. Click the eye on the header chip to pause and resume.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Text("Check every").font(.callout)
                    Picker("Check every", selection: $m.watchInterval) {
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                        Text("1 minute").tag(60)
                        Text("2 minutes").tag(120)
                        Text("5 minutes").tag(300)
                    }
                    .labelsHidden()
                    Text("Finished once nothing has changed for").font(.callout)
                    Picker("Finished once nothing has changed for", selection: $m.watchSettle) {
                        Text("30 seconds").tag(30)
                        Text("1 minute").tag(60)
                        Text("2 minutes").tag(120)
                        Text("5 minutes").tag(300)
                        Text("10 minutes").tag(600)
                    }
                    .labelsHidden()
                    Text("Ignore videos smaller than").font(.callout)
                    Picker("Ignore videos smaller than", selection: $m.watchMinSizeMB) {
                        Text("No minimum").tag(0)
                        Text("50 MB").tag(50)
                        Text("200 MB").tag(200)
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1000)
                    }
                    .labelsHidden()
                    WrapToggle("Wait while another app still has the file open for writing", isOn: $m.watchCheckOpen)
                    WrapToggle("Verify against the release's .sfv checksum when there is one", isOn: $m.watchVerifySFV)
                    WrapToggle("Make sure the end of the video plays (catches cut-off downloads)", isOn: $m.watchVerifyEnd)
                    WrapToggle("Check downloads against their checksum files", isOn: $m.watchVerifyPieces)
                        .help(ChecksumFolderRow.hover)
                    ChecksumFolderRow()
                        .disabled(!m.watchVerifyPieces)
                    WrapToggle("Only pick up downloads that have a checksum file", isOn: $m.watchRequireManifest)
                        .disabled(!m.watchVerifyPieces || m.manifestFolderPath.isEmpty)
                        .help("A video with no matching checksum (tracker) file is never processed automatically, so nothing half-downloaded slips through. Add other files by hand.")
                } header: { Text("How finished downloads are spotted") } footer: {
                    Text("A file is only picked up when all of these agree: its size stopped growing, neither it nor anything in its folder changed for the time above, there are no partial files (.part, .crdownload) beside it, and the end isn't empty space reserved by a download app. The optional checks run once per file. A file that fails one is skipped (and logged) until it changes, for example after a repair. Long checksums run in the background.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    WrapToggle("Trash a release folder once only leftovers are in it (unused subtitles, junk, empty placeholder files)", isOn: $m.sweepLeftovers)
                        .help("Checked after each Move to Library, and in the watch folder for folders untouched for an hour (empty placeholders a download app recreated count once they're 6 hours old). Folders holding a real video, an extra or a failed file are left alone.")
                    WrapToggle("Trash a broken earlier download when it finishes again in a \"Name-1\" folder", isOn: $m.trashBrokenTwins)
                        .help("Only once the new copy matches its checksum (tracker) file, and only when the old folder holds nothing but copies of that download's files and leftovers.")
                } header: { Text("Leftovers") } footer: {
                    Text("Clears out release folders once their videos are in the library. Trashed folders come back with Undo or Finder's Put Back.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                MediaServerSection()
            }
            .formStyle(.grouped)
            .tabItem { Label("Library", systemImage: "books.vertical") }

            PresetsSettingsView()
                .tabItem { Label("Presets", systemImage: "square.stack.3d.up") }
        }
        // Resizable: long tabs scroll instead of being squeezed into a fixed box
        .frame(minWidth: 560, idealWidth: 660, maxWidth: .infinity, minHeight: 460, idealHeight: 640, maxHeight: .infinity)
    }
}


/// One "Choose…" row in Settings > Library
struct LibraryFolderRow: View {
    let title: String
    @Binding var path: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(path.isEmpty ? "Not set" : path)
                    .font(.caption.monospaced())
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !path.isEmpty && !Transfer.keepsFinderIcons(URL(fileURLWithPath: path)) {
                    Text("\(Transfer.volumeFormat(URL(fileURLWithPath: path))) drive: Finder poster icons aren't kept here. Plex, Kodi and Jellyfin still use the embedded poster and image files.")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if !path.isEmpty {
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Clear") { path = "" }
            }
            Button("Choose…") {
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                p.canCreateDirectories = true
                p.allowsMultipleSelection = false
                p.prompt = "Use as \(title) Library"
                if !path.isEmpty { p.directoryURL = URL(fileURLWithPath: path) }
                if p.runModal() == .OK, let u = p.url { path = u.path }
            }
        }
    }
}


/// Settings > Library: which server to rescan after Move to Library
struct MediaServerSection: View {
    @EnvironmentObject var m: AppModel
    @State private var result = ""
    @State private var testing = false

    var body: some View {
        Section {
            Picker("Scan after moving into the library", selection: $m.serverKind) {
                ForEach(MediaServerKind.allCases) { Text($0.rawValue).tag($0) }
            }
            if m.serverKind != .none {
                TextField("Server address", text: $m.serverURL, prompt: Text(m.serverKind.defaultURL))
                    .font(.body.monospaced())
                SecureField(m.serverKind == .plex ? "Plex token" : "Jellyfin API key", text: $m.serverToken)
                HStack {
                    Button(testing ? "Testing…" : "Test Connection") {
                        testing = true
                        result = ""
                        Task {
                            result = await MediaServer.test(m.serverKind, url: m.serverURL, token: m.serverToken)
                            testing = false
                        }
                    }
                    .disabled(testing || m.serverURL.isEmpty || m.serverToken.isEmpty)
                    if m.serverKind == .plex {
                        Link("How to find your Plex token", destination: URL(string: "https://support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/")!)
                    } else {
                        Text("Jellyfin: Dashboard > API Keys > +").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !result.isEmpty {
                    Text(result).font(.caption)
                        .foregroundStyle(result.hasPrefix("Connected") ? .green : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: { Text("Media server") } footer: {
            Text("After Move to Library, \(appName) asks the server to scan just the new folders, so titles appear in seconds. If the server runs on another computer or NAS, it scans the whole Movies or TV library instead. The token is stored in your Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}


/// A toggle whose label wraps onto more lines instead of being cut off in narrow panes
struct WrapToggle: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Settings > Library > How finished downloads are spotted: where the checksum files are
struct ChecksumFolderRow: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(m.manifestFolderPath.isEmpty ? "No checksum folder chosen" : m.manifestFolderPath)
                    .font(.callout)
                    .foregroundStyle(m.manifestFolderPath.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(m.manifestFolderPath.isEmpty ? Self.hover : m.manifestFolderPath)
                Spacer()
                Button("Choose…") { choose() }
                    .help(Self.hover)
                if !m.manifestFolderPath.isEmpty {
                    Button("Clear") { m.manifestFolderPath = "" }
                }
            }
            Text("A checksum file holds a fingerprint for every piece of a download. A video whose pieces all match is finished for certain, so the end-of-file check is skipped; one that doesn't match waits. Matched by file name and size; subfolders are searched too. Checking reads the whole file once (about a minute per 5 GB on a USB drive). Files without one use the checks above.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help(Self.hover)
        }
    }

    static let hover = "The folder where your download app keeps its tracker files (the small per-download files it saves when a download starts)."

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.prompt = "Use Folder"
        p.message = "Choose the folder that holds your checksum files"
        if !m.manifestFolderPath.isEmpty { p.directoryURL = URL(fileURLWithPath: m.manifestFolderPath) }
        if p.runModal() == .OK, let u = p.url { m.manifestFolderPath = u.path }
    }
}

/// Opens the Settings window (Cmd+,) from a button inside the main window
@MainActor func openAppSettings() {
    NSApp.activate(ignoringOtherApps: true)
    if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
}
