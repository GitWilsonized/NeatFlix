import SwiftUI

func languageDisplayName(_ code: String) -> String {
    let c = code.lowercased()
    if c.isEmpty || c == "und" { return "Unknown language" }
    if let n = Languages.name(c) { return n }
    return Locale.current.localizedString(forLanguageCode: c) ?? c.uppercased()
}

extension AppModel {
    /// Every subtitle language in the list (embedded tracks and subtitle files), 3-letter codes, sorted by name
    var subtitleLanguagesInList: [String] {
        var set = Set<String>()
        for it in items {
            for s in it.info?.streams ?? [] where s.type == "subtitle" { set.insert(s.language.isEmpty ? "und" : s.language) }
            for e in it.externalSubs { set.insert(threeLetter(e.language)) }
        }
        return set.sorted { languageDisplayName($0) < languageDisplayName($1) }
    }

    /// Default rule: empty = every language, "none" = no subtitles, otherwise a comma list
    func keepsSubLanguage(_ code: String) -> Bool {
        let l = list(keepSubLangs)
        // A file whose language couldn't be worked out might well be yours: keep it unless subtitles are off
        if code == "und" { return !l.contains("none") && keepUnknownSubs }
        return l.isEmpty || l.contains(code)
    }

    var keepsAllSubLanguages: Bool { list(keepSubLangs).isEmpty && keepUnknownSubs }

    func setSubLanguage(_ code: String, keep: Bool) {
        // Unknown language isn't a code you can list, so it has its own switch
        if code == "und" {
            keepUnknownSubs = keep
            applySubLanguagesToFiles()
            return
        }
        let all = subtitleLanguagesInList.filter { $0 != "und" }
        var l = Set(list(keepSubLangs))
        if l.isEmpty { l = Set(all) }          // was "all"
        l.remove("none")
        if keep { l.insert(code) } else { l.remove(code) }
        if !all.isEmpty && Set(all).isSubset(of: l) { keepSubLangs = "" }
        else if l.isEmpty { keepSubLangs = "none" }
        else { keepSubLangs = l.sorted().joined(separator: ",") }
        applySubLanguagesToFiles()
    }

    func setAllSubLanguages(_ keep: Bool) {
        if keep { keepUnknownSubs = true }
        keepSubLangs = keep ? "" : lastKeepSubLangs
        applySubLanguagesToFiles()
    }

    /// Subtitle files beside the videos follow the language choice too
    private func applySubLanguagesToFiles() {
        for i in items.indices {
            for j in items[i].externalSubs.indices {
                items[i].externalSubs[j].include = keepsSubLanguage(threeLetter(items[i].externalSubs[j].language))
            }
        }
    }

    // MARK: One file

    func subtitleIndices(_ item: MediaItem) -> [Int] {
        (item.info?.streams ?? []).filter { $0.type == "subtitle" }.map(\.index)
    }

    func allSubtitlesKept(_ item: MediaItem) -> Bool {
        let sel = trackSelection(for: item)
        return subtitleIndices(item).allSatisfy { sel.contains($0) } && item.externalSubs.allSatisfy(\.include)
    }

    func setAllSubtitles(_ keep: Bool, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        var sel = trackSelection(for: item)
        for i in subtitleIndices(item) { if keep { sel.insert(i) } else { sel.remove(i) } }
        update(id) {
            $0.trackSelection = sel
            for j in $0.externalSubs.indices { $0.externalSubs[j].include = keep }
        }
    }
}

/// Subtitles tab: tick which subtitles are carried over into the new file
struct SubtitleCarryOverSection: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Carry Over").font(.headline)
            Text(m.selectedItem?.info != nil
                 ? "Subtitles in the selected file and beside it. Ticked ones are kept."
                 : "Languages found in your list. Select one file to pick its tracks one by one.")
                .font(.caption).foregroundStyle(.secondary)
            // Long lists (Blu-ray remuxes can carry 30+ tracks) scroll inside the card so the tabs and the
            // search below stay on screen
            if rowCount > 12 {
                ScrollView { rows.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10) }
                    .frame(height: 320)
            } else {
                rows
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardRaised.opacity(0.6)))
    }

    @ViewBuilder private var rows: some View {
        if let item = m.selectedItem, item.info != nil {
            fileList(item)
        } else {
            languageList
        }
    }

    private var rowCount: Int {
        if let item = m.selectedItem, let info = item.info {
            return info.streams.filter { $0.type == "subtitle" }.count + item.externalSubs.count
        }
        return m.subtitleLanguagesInList.count
    }

    // One file selected: its own tracks and subtitle files
    @ViewBuilder
    private func fileList(_ item: MediaItem) -> some View {
        let sel = m.trackSelection(for: item)
        let mp4 = Remuxer.outputExtension(for: item.url, container: m.remux.container) != "mkv"
        let embedded = (item.info?.streams ?? []).filter { $0.type == "subtitle" }
        if embedded.isEmpty && item.externalSubs.isEmpty {
            Text("This file has no subtitles. Use Search below to find some.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
          // One left-aligned column (a bare list inside the ScrollView centred each row)
          VStack(alignment: .leading, spacing: 4) {
            Toggle("All", isOn: Binding(get: { m.allSubtitlesKept(item) }, set: { m.setAllSubtitles($0, for: item.id) }))
                .fontWeight(.semibold)
            ForEach(embedded) { s in
                Toggle(isOn: Binding(get: { sel.contains(s.index) }, set: { _ in m.toggleTrack(s.index, for: item.id) })) {
                    HStack(spacing: 6) {
                        Text(languageDisplayName(s.language))
                        Text(s.codec == "hdmv_pgs_subtitle" ? "PGS" : s.codec == "dvd_subtitle" ? "VobSub" : s.codec.uppercased())
                            .font(.caption).foregroundStyle(.secondary)
                        if s.isDefault { badge("Default") }
                        if s.isForced { badge("Forced") }
                        if s.isHearingImpaired { badge("SDH") }
                        if s.isCommentary { badge("Commentary") }
                        if !s.title.isEmpty { Text("“\(s.title)”").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        if mp4 && m.vobSubReplaced(s, item: item) {
                            Text("replaced by the text subtitle").font(.caption).foregroundStyle(Theme.accent)
                        } else if mp4 && !s.isTextSubtitle && !s.isForced && m.preferTextSubs && m.subDownloadMode != "never" && !m.osKey.isEmpty {
                            Text(s.codec == "hdmv_pgs_subtitle" && m.ocrImageSubs ? "text version downloaded at Remux (OCR if none)"
                                 : "text version downloaded at Remux").font(.caption).foregroundStyle(Theme.accent)
                        } else if mp4 && s.codec == "hdmv_pgs_subtitle" && m.ocrImageSubs {
                            Text("read to text (OCR)").font(.caption).foregroundStyle(Theme.accent)
                        } else if mp4 && !s.isTextSubtitle {
                            Text(m.remux.extractImageSubs && s.codec == "hdmv_pgs_subtitle" ? "saved as .sup"
                                 : m.dropUnreadableImageSubs ? "no text version, left out" : "image, MP4 can't hold it (original kept)")
                                .font(.caption).foregroundStyle(.orange)
                        } else if mp4 && (s.codec == "ass" || s.codec == "ssa") {
                            Text("styling lost in MP4").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(item.externalSubs) { e in
                Toggle(isOn: Binding(get: { e.include }, set: { _ in m.toggleExternal(e.path, for: item.id) })) {
                    HStack(spacing: 6) {
                        Text(languageDisplayName(threeLetter(e.language)))
                        if e.detected { badge("Detected") }
                        Text("file: \(e.name)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if e.forced { badge("Forced") }
                        if e.sdh { badge("SDH") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Reset to Default Languages") {
                m.resetTracks(for: item.id)
                m.update(item.id) { it in
                    for j in it.externalSubs.indices { it.externalSubs[j].include = m.keepsSubLanguage(threeLetter(it.externalSubs[j].language)) }
                }
            }
            .controlSize(.small)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // No single file selected: languages for every file
    private var languageList: some View {
        let langs = m.subtitleLanguagesInList
        return VStack(alignment: .leading, spacing: 4) {
            Toggle("All languages", isOn: Binding(get: { m.keepsAllSubLanguages }, set: { m.setAllSubLanguages($0) }))
                .fontWeight(.semibold)
            if langs.isEmpty {
                Text("Add files to see their subtitle languages.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(langs, id: \.self) { code in
                Toggle(languageDisplayName(code) + "  (\(code))",
                       isOn: Binding(get: { m.keepsSubLanguage(code) }, set: { m.setSubLanguage(code, keep: $0) }))
            }
            Text("Files you've adjusted by hand keep their own picks. Forced subtitles in your audio languages are always kept.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func badge(_ t: String) -> some View {
        Text(t).font(.caption2.weight(.semibold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.25)))
    }
}
