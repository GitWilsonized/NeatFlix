import SwiftUI
import AppKit

/// A saved snapshot of every setting and tick box (API keys and passwords stay in the Keychain and are never included)
struct SettingsPreset {
    var name: String
    var saved: Date
    var values: [String: Any]
}

/// Logos for the four media-player choices (Simple Icons, CC0; Universal is drawn)
extension LibraryTarget {
    var logoImage: NSImage? {
        let b64: String
        switch self {
        case .plex: b64 = PresetLogos.plex
        case .kodi: b64 = PresetLogos.kodi
        case .jellyfin: b64 = PresetLogos.jellyfin
        case .universal: return nil
        }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return NSImage(data: data)
    }
}

extension AppModel {
    static let presetSlots = 6

    /// Every UserDefaults key a preset captures. ffmpeg paths and pane widths are machine/layout details, so they're left out.
    static let presetKeys: [String] = [
        "movieTemplate", "tvTemplate", "useDots", "renameSidecars", "setFinderIcon", "posterFile", "writeNFO",
        "artAfterRename", "cleanupInRunAll", "embedSidecarSubs", "trashEmbeddedSubs", "moveOutOfFolder",
        "organizeInRunAll", "renameFolderInRunAll", "libraryInRunAll", "moviesLibraryPath", "tvLibraryPath",
        "serverKind", "serverURL", "previewRunAll", "cleanSubAds", "subAdEdgesOnly", "subAdPatterns", "ocrImageSubs", "preferTextSubs", "downloadForVobSub", "subDownloadMode", "tryThreeSubtitles", "onePerLanguageSubs", "dropUnreadableImageSubs", "convertExtrasToMP4", "transcodeOriginal",
        "sortKey", "sortAscending", "notifyWhenDone", "soundWhenDone", "defaultAudioLang", "dropCommentary", "autoSyncSubs", "subsInRunAll", "sortExtrasInRunAll", "parallelJobs", "parallelTranscodes", "multiVersionNaming", "menuBarProgress",
        "libraryTarget", "useAIIdentify", "tmdbLanguage", "subLanguages", "searchSameAsKeep", "keepAudioLangs", "keepSubLangs", "remux", "transcode",
        "fileViewMode", "showAnalysis"
    ]

    // MARK: Storage

    var presets: [SettingsPreset?] {
        let raw = UserDefaults.standard.array(forKey: "presets") as? [[String: Any]] ?? []
        return (0..<AppModel.presetSlots).map { i in
            guard i < raw.count, let name = raw[i]["name"] as? String,
                  let values = raw[i]["values"] as? [String: Any] else { return nil }
            return SettingsPreset(name: name, saved: raw[i]["saved"] as? Date ?? Date(), values: values)
        }
    }

    private func storePresets(_ list: [SettingsPreset?]) {
        let raw: [[String: Any]] = list.map { p in
            guard let p else { return [:] }
            return ["name": p.name, "saved": p.saved, "values": p.values]
        }
        UserDefaults.standard.set(raw, forKey: "presets")
        objectWillChange.send()
    }

    func currentSnapshot() -> [String: Any] {
        let d = UserDefaults.standard
        var out: [String: Any] = [:]
        for k in AppModel.presetKeys { if let v = d.object(forKey: k) { out[k] = v } }
        return out
    }

    // MARK: Which preset is selected

    /// The one preset last picked: "player:Kodi" or "slot:2". Only that one lights up in the toolbar, even if
    /// another holds the same settings. Kept outside presetKeys, so presets never capture it.
    var activePreset: String? {
        get { UserDefaults.standard.string(forKey: "activePreset") }
        set {
            objectWillChange.send()
            let d = UserDefaults.standard
            if let v = newValue {
                d.set(v, forKey: "activePreset")
                d.set(currentSnapshot(), forKey: "activePresetSnapshot")
            } else {
                d.removeObject(forKey: "activePreset")
                d.removeObject(forKey: "activePresetSnapshot")
            }
        }
    }

    func presetIsActive(_ slot: Int) -> Bool { activePreset == "slot:\(slot)" }
    func playerIsActive(_ t: LibraryTarget) -> Bool { activePreset == "player:\(t.rawValue)" }

    /// A setting was changed by hand since the preset was picked
    var activePresetEdited: Bool {
        guard activePreset != nil, let snap = UserDefaults.standard.dictionary(forKey: "activePresetSnapshot") else { return false }
        return !NSDictionary(dictionary: snap).isEqual(to: currentSnapshot())
    }

    /// "Kodi", "St" or nil
    var activePresetName: String? {
        guard let a = activePreset else { return nil }
        if a.hasPrefix("player:") { return String(a.dropFirst(7)) }
        if a.hasPrefix("slot:"), let i = Int(a.dropFirst(5)), i < AppModel.presetSlots { return presets[i]?.name }
        return nil
    }

    /// First launch after this change: pick the slot whose settings match exactly, if any
    func adoptMatchingPresetIfNone() {
        guard activePreset == nil else { return }
        let now = currentSnapshot()
        if let i = presets.firstIndex(where: { $0.map { NSDictionary(dictionary: $0.values).isEqual(to: now) } ?? false }) {
            activePreset = "slot:\(i)"
        }
    }

    // MARK: Actions

    func savePreset(_ slot: Int, name: String? = nil) {
        var list = presets
        let n = name ?? list[slot]?.name ?? "Preset \(slot + 1)"
        list[slot] = SettingsPreset(name: n, saved: Date(), values: currentSnapshot())
        storePresets(list)
        activePreset = "slot:\(slot)"
        status = "Saved the current settings as “\(n)” (slot \(slot + 1))."
    }

    func applyPreset(_ slot: Int) {
        guard let p = presets[slot] else { return }
        guard !busy else { status = "Wait for the current task to finish before switching presets."; return }
        let d = UserDefaults.standard
        for k in AppModel.presetKeys {
            if let v = p.values[k] { d.set(v, forKey: k) } else { d.removeObject(forKey: k) }
        }
        reloadSettings()
        activePreset = "slot:\(slot)"
        status = "Switched to “\(p.name)”."
    }

    func clearPreset(_ slot: Int) {
        var list = presets
        list[slot] = nil
        storePresets(list)
        if presetIsActive(slot) { activePreset = nil }
    }

    func renamePreset(_ slot: Int) {
        guard var p = presets[slot], let name = askName(current: p.name, title: "Rename Preset") else { return }
        p.name = name
        var list = presets
        list[slot] = p
        storePresets(list)
    }

    func saveNewPreset(_ slot: Int) {
        guard let name = askName(current: presets[slot]?.name ?? "Preset \(slot + 1)", title: "Save Current Settings to Slot \(slot + 1)") else { return }
        savePreset(slot, name: name)
    }

    private func askName(current: String, title: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Every setting and tick box is saved, except API keys and passwords."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? current : String(name.prefix(30))
    }

    /// One choice sets everything that affects how well the files play and get matched on that player.
    /// Naming templates, languages and library folders stay as they are.
    ///
    ///                       Plex            Kodi              Jellyfin           Universal
    ///   Format              MP4             same as source    MP4                MP4
    ///   Compatible audio    yes             no (plays DTS)    yes                yes
    ///   Folder ID tag       {tmdb-ID}       none              [tmdbid-ID]        none
    ///   Image file          Name.jpg        Name-poster.jpg   Name-poster.jpg    none (embedded + Finder icon)
    ///   .nfo                no              yes               yes                no
    ///   Extras folders      Featurettes/…   Extras/           Featurettes/…      Featurettes/…
    ///   Folders             one per film (Organize) unless Move to Library builds them
    func applyMediaTarget(_ t: LibraryTarget) {
        guard !busy else { status = "Wait for the current task to finish before switching."; return }
        libraryTarget = t                       // also sets the container
        var r = remux
        r.container = t.container
        r.addCompatAudio = t != .kodi           // Apple TV, Roku and most TVs can't direct-play DTS/TrueHD; Kodi can
        r.cleanMetadata = true                  // junk title tags show instead of the real title everywhere
        r.writeTags = true
        r.keepChapters = true
        r.embedPoster = true
        r.embedDescription = true
        r.extractImageSubs = false              // picture subs with no text version are left out instead (one file)
        remux = r
        switch t {
        case .plex: posterFile = .plex
        case .kodi, .jellyfin: posterFile = .kodi
        case .universal: posterFile = .none
        }
        writeNFO = t == .kodi || t == .jellyfin
        ocrImageSubs = true
        dropUnreadableImageSubs = true
        preferTextSubs = true
        onePerLanguageSubs = true
        embedSidecarSubs = true
        trashEmbeddedSubs = true
        cleanSubAds = true
        dropCommentary = true
        defaultAudioLang = "auto"
        // All four want one folder per film (Jellyfin requires it); Move to Library already builds those
        if !libraryActive { folderAction = .organize }
        activePreset = "player:\(t.rawValue)"
        status = "\(t.rawValue) settings applied. Save them to a slot to switch back quickly."
    }
}

extension LibraryTarget {
    /// Order and copy for the media-player picker (Settings and Setup Assistant)
    static var pickerOrder: [LibraryTarget] { [.plex, .kodi, .jellyfin, .universal] }

    var pickerSummary: String {
        switch self {
        case .plex:
            return "MP4 with compatible audio for direct play, {tmdb-ID} in folder names, Name.jpg poster, one folder per film. No .nfo: Plex's standard agent ignores it (turn it on in Info & Art only if the library uses the Plex NFO agent)."
        case .kodi:
            return "Keeps the source format (Kodi plays MKV, DTS, TrueHD and PGS directly), no extra audio copy, Name-poster.jpg, .nfo with the TMDB ID (Kodi reads it first), Extras/ folder, one folder per film."
        case .jellyfin:
            return "MP4 with compatible audio for direct play, [tmdbid-ID] in folder and version names, Name-poster.jpg and .nfo (Jellyfin reads both), one folder per film."
        case .universal:
            return "Plain Title (Year) names and MP4 that play anywhere (Plex, Kodi, Jellyfin, Emby, Infuse, Apple TV). Poster embedded in the file and as the Finder icon, no extra files."
        }
    }

    @ViewBuilder var logoView: some View {
        if let img = logoImage {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
        } else {
            UniversalLogo()
        }
    }
}

/// Four square tiles; the one in use has a check. Used in Settings > Presets and the Setup Assistant.
struct MediaPlayerPicker: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ForEach(LibraryTarget.pickerOrder) { t in
                    PlayerTile(name: t.rawValue, selected: m.libraryTarget == t) {
                        t.logoView
                    } action: { m.applyMediaTarget(t) }
                }
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                Text("Set up for \(m.libraryTarget.rawValue): ").bold() + Text(m.libraryTarget.pickerSummary)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Toolbar slots

struct PresetSlotsBar: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        let list = m.presets
        let edited = m.activePresetEdited
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Presets")
                    .font(.system(size: 9, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.slate)
                Text(m.activePresetName.map { $0 + (edited ? " (edited)" : "") } ?? "None")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(m.activePresetName == nil ? Theme.slate : (edited ? Color.orange : Color.white))
                    .lineLimit(1)
            }
            .frame(width: 92, alignment: .leading)
            .help(m.activePresetName == nil ? "No preset picked."
                  : edited ? "Settings were changed after picking \(m.activePresetName ?? ""). Right-click a slot and choose Save Current Settings Here to keep them."
                           : "\(m.activePresetName ?? "") is in use.")
            ForEach(LibraryTarget.pickerOrder) { t in
                let on = m.playerIsActive(t)
                Button { m.applyMediaTarget(t) } label: {
                    t.logoView
                        .frame(width: 18, height: 18)
                        .saturation(on ? 1 : 0.15)
                        .opacity(on ? 1 : 0.5)
                        .frame(width: 30, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7).fill(on ? Theme.accent.opacity(0.35) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? (edited ? Color.orange : Color.white) : Color.clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(m.busy)
                .help("Optimize for \(t.rawValue)\(on ? " (selected)" : ""): \(t.pickerSummary) Naming, languages and library folders aren't changed.")
            }
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 16).padding(.horizontal, 4)
            ForEach(0..<AppModel.presetSlots, id: \.self) { i in
                let p = list[i]
                let on = m.presetIsActive(i)
                Button {
                    if p == nil { m.saveNewPreset(i) } else { m.applyPreset(i) }
                } label: {
                    Text(p.map { initials($0.name) } ?? "\(i + 1)")
                        .font(.system(size: 11, weight: on ? .heavy : .semibold, design: .rounded))
                        .frame(width: 26, height: 24)
                        .foregroundStyle(on ? Color.white : (p == nil ? Theme.slate.opacity(0.6) : Theme.slate))
                        .background(RoundedRectangle(cornerRadius: 7).fill(on ? Theme.accent : (p == nil ? Color.clear : Color.white.opacity(0.06))))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? (edited ? Color.orange : Color.white) : (p == nil ? Theme.stroke : Color.clear),
                                                                         style: StrokeStyle(lineWidth: on ? 1.5 : 1, dash: p == nil ? [3, 2] : [])))
                }
                .buttonStyle(.plain)
                .help(p.map { "\($0.name)\(on ? " (selected)" : ""): click to switch (Ctrl+Cmd+\(i + 1)). Right-click to save over, rename or clear." }
                      ?? "Empty slot \(i + 1): click to save the current settings here")
                .contextMenu {
                    Button("Save Current Settings Here…") { m.saveNewPreset(i) }
                    if p != nil {
                        Button("Rename…") { m.renamePreset(i) }
                        Button("Clear Slot") { m.clearPreset(i) }
                    }
                    Divider()
                    ForEach(LibraryTarget.pickerOrder) { t in
                        Button("Optimize for \(t.rawValue)") { m.applyMediaTarget(t) }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        .onAppear { m.adoptMatchingPresetIfNone() }
    }

    /// "Plex 4K" -> "P4", "Kodi" -> "Ko"
    private func initials(_ name: String) -> String {
        let words = name.split(separator: " ")
        if words.count >= 2 { return String(words[0].prefix(1) + words[1].prefix(1)).uppercased() }
        return String(name.prefix(2))
    }
}

// MARK: - Settings > Presets

struct PresetsSettingsView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Form {
            Section {
                MediaPlayerPicker().padding(.vertical, 4)
            } header: { Text("What do you watch on?") } footer: {
                Text("One click sets everything for that player: folder names, format, art files, .nfo and subtitles. Your naming templates, languages and library folders stay as they are. You can still change any single option afterwards.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                let list = m.presets
                ForEach(0..<AppModel.presetSlots, id: \.self) { i in
                    HStack {
                        Text("\(i + 1)").font(.body.monospacedDigit().weight(.semibold)).frame(width: 18)
                            .foregroundStyle(m.presetIsActive(i) ? Theme.accent : .secondary)
                        if let p = list[i] {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name)
                                Text("Saved " + p.saved.formatted(date: .abbreviated, time: .shortened) + (m.presetIsActive(i) ? " · in use" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Switch") { m.applyPreset(i) }.disabled(m.presetIsActive(i))
                            Button("Save Over") { m.savePreset(i) }
                            Button("Rename…") { m.renamePreset(i) }
                            Button(role: .destructive) { m.clearPreset(i) } label: { Image(systemName: "trash") }
                                .help("Clear this slot")
                        } else {
                            Text("Empty").foregroundStyle(.secondary)
                            Spacer()
                            Button("Save Current Settings…") { m.saveNewPreset(i) }
                        }
                    }
                }
            } header: { Text("Your presets (toolbar slots 1–6)") } footer: {
                Text("A preset holds every setting and tick box: naming, art, subtitles, remux, transcode, Run All steps, library folders, server, sort and view. API keys and passwords are never included. Switch with the toolbar buttons or Ctrl+Cmd+1…6.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Plex, Kodi, Jellyfin and TMDB marks from Simple Icons (CC0), rendered in each brand's colour
enum PresetLogos {
    static let tmdb = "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"
    static let jellyfin = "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"
    static let plex = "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"
    static let kodi = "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"
}
