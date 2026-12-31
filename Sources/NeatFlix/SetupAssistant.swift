import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Key tests

/// Result of a Test button (Settings > Accounts and the Setup Assistant)
enum KeyStatus: Equatable {
    case untested, testing, ok(String), failed(String)

    var color: Color {
        switch self {
        case .ok: return .green
        case .failed: return .red
        default: return .secondary
        }
    }
    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .testing: return "hourglass"
        case .untested: return "circle.dashed"
        }
    }
    var text: String {
        switch self {
        case .untested: return "Not tested"
        case .testing: return "Testing…"
        case .ok(let s), .failed(let s): return s
        }
    }
}

extension AppModel {
    func testTMDB() async -> KeyStatus {
        guard hasTMDBKey else { return .failed("No key entered") }
        await tmdb.configure(key: tmdbKey, language: tmdbLanguage)
        do {
            try await tmdb.test()
            return .ok("Connected to TMDB")
        } catch {
            if case APIError.http(let code, _) = error, code == 401 { return .failed("TMDB rejected the key (401). Copy it again from themoviedb.org.") }
            return .failed(error.localizedDescription)
        }
    }

    func testOpenSubtitles() async -> KeyStatus {
        guard hasOSKey else { return .failed("No key entered") }
        await configureSubs()
        do {
            let (signedIn, left, loginError) = try await subs.test()
            subsRemaining = left
            let quota = left.map { ", \($0) downloads left today" } ?? ""
            if signedIn { return .ok("Key OK, signed in as \(osUser)" + quota) }
            if !osUser.isEmpty || !osPassword.isEmpty {
                var why = "Key OK, but signing in failed"
                if let loginError, !loginError.isEmpty { why += ": " + loginError }
                if osUser.contains("@") { why += ". Use your OpenSubtitles username, not your email." }
                else if osUser.isEmpty || osPassword.isEmpty { why += ". Enter both the username and the password." }
                return .failed(why)
            }
            return .ok("Key OK (not signed in: lower daily limit)" + quota)
        } catch {
            if case APIError.http(let code, _) = error, code == 401 || code == 403 { return .failed("OpenSubtitles rejected the key (\(code)).") }
            return .failed(error.localizedDescription)
        }
    }

    /// "ffmpeg version 7.1 …" -> "7.1"; nil when the path doesn't run
    nonisolated static func toolVersion(_ path: String) async -> String? {
        guard !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let r = await Shell.run(path, ["-version"])
        guard r.status == 0, let first = String(data: r.stdout, encoding: .utf8)?.split(whereSeparator: \.isNewline).first else { return nil }
        let words = first.split(separator: " ")
        if let i = words.firstIndex(of: "version"), i + 1 < words.count { return String(words[i + 1]) }
        return String(first)
    }
}

/// ✓ / ✗ line under a key field
struct KeyStatusLine: View {
    let status: KeyStatus
    var body: some View {
        HStack(spacing: 5) {
            if status == .testing { ProgressView().controlSize(.mini) } else { Image(systemName: status.symbol) }
            Text(status.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(status.color)
    }
}

/// TMDB languages offered in the picker (TMDB uses language-REGION codes)
let tmdbLanguageChoices: [(code: String, name: String)] = [
    ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("es-ES", "Español (España)"), ("es-MX", "Español (Latinoamérica)"),
    ("fr-FR", "Français"), ("fr-CA", "Français (Canada)"), ("de-DE", "Deutsch"), ("it-IT", "Italiano"),
    ("pt-PT", "Português"), ("pt-BR", "Português (Brasil)"), ("nl-NL", "Nederlands"), ("sv-SE", "Svenska"),
    ("da-DK", "Dansk"), ("nb-NO", "Norsk"), ("fi-FI", "Suomi"), ("pl-PL", "Polski"), ("ru-RU", "Русский"),
    ("uk-UA", "Українська"), ("cs-CZ", "Čeština"), ("hu-HU", "Magyar"), ("ro-RO", "Română"), ("el-GR", "Ελληνικά"),
    ("tr-TR", "Türkçe"), ("ar-SA", "العربية"), ("he-IL", "עברית"), ("hi-IN", "हिन्दी"), ("ja-JP", "日本語"),
    ("ko-KR", "한국어"), ("zh-CN", "中文 (简体)"), ("zh-TW", "中文 (繁體)"), ("th-TH", "ไทย"), ("vi-VN", "Tiếng Việt"),
    ("id-ID", "Bahasa Indonesia")
]

struct TMDBLanguagePicker: View {
    @Binding var code: String
    var body: some View {
        Picker("Language for titles and descriptions", selection: $code) {
            ForEach(tmdbLanguageChoices, id: \.code) { Text($0.name).tag($0.code) }
            // Keep a hand-typed code from older versions selectable
            if !tmdbLanguageChoices.contains(where: { $0.code == code }) { Text(code).tag(code) }
        }
    }
}

/// TMDB key field + link + Test, shared by Settings and the Setup Assistant
struct TMDBKeyFields: View {
    @EnvironmentObject var m: AppModel
    @State private var status: KeyStatus = .untested
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SecureField("API key or read access token", text: $m.tmdbKey)
                .onChange(of: m.tmdbKey) { _ in status = .untested }
            HStack {
                Link("Get a free key at themoviedb.org", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                Spacer()
                Button("Test") { status = .testing; Task { status = await m.testTMDB() } }
                    .disabled(!m.hasTMDBKey || status == .testing)
            }
            KeyStatusLine(status: m.hasTMDBKey ? status : .failed("Not set: files can't be identified, renamed or given artwork"))
        }
    }
}

struct OpenSubtitlesKeyFields: View {
    @EnvironmentObject var m: AppModel
    @State private var status: KeyStatus = .untested
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SecureField("API key", text: $m.osKey).onChange(of: m.osKey) { _ in status = .untested }
            TextField("Username, not your email (optional)", text: $m.osUser).onChange(of: m.osUser) { _ in status = .untested }
            if m.osUser.contains("@") {
                Label("That looks like an email. OpenSubtitles only signs in with your username (shown on your profile page).", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SecureField("Password (optional)", text: $m.osPassword).onChange(of: m.osPassword) { _ in status = .untested }
            HStack {
                Link("Create an API consumer at opensubtitles.com", destination: URL(string: "https://www.opensubtitles.com/en/consumers")!)
                Spacer()
                Button(m.osUser.isEmpty || m.osPassword.isEmpty ? "Test" : "Sign In") { status = .testing; Task { status = await m.testOpenSubtitles() } }
                    .disabled(!m.hasOSKey || status == .testing)
            }
            KeyStatusLine(status: m.hasOSKey ? status : .failed("Not set: no subtitle downloads (everything else still works)"))
        }
    }
}

extension AppModel {
    /// Key plus username and password entered (the full 20-a-day account)
    var osAccountReady: Bool { hasOSKey && !osUser.isEmpty && !osPassword.isEmpty }
}

/// Settings > Subtitles (and the Subtitles tab when not set up): sign in to OpenSubtitles in place
struct OpenSubtitlesAccountCard: View {
    @EnvironmentObject var m: AppModel
    var compact = false
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if m.osAccountReady && !editing {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Signed in as \(m.osUser)")
                    if let r = m.subsRemaining {
                        Text("· \(r) downloads left today").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Change…") { editing = true }
                }
            } else if compact && !editing {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.hasOSKey ? "Sign in to OpenSubtitles for 20 downloads a day" : "Set up OpenSubtitles to download subtitles")
                            .font(.callout.weight(.semibold))
                        Text(m.hasOSKey ? "With only an API key you get 5 a day." : "Free account. Without it, \(appName) can't find or download subtitles; everything else works.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(m.hasOSKey ? "Sign In…" : "Set Up…") { editing = true }
                }
            } else {
                Text("A free account gives 20 subtitle downloads a day (5 with just an API key). Sign in with your username, not your email.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                OpenSubtitlesKeyFields()
                HStack {
                    Link("Create a free account", destination: URL(string: "https://www.opensubtitles.com/en/users/sign_up")!)
                        .font(.caption)
                    Spacer()
                    if editing { Button("Done") { editing = false } }
                }
            }
        }
    }
}

/// ffmpeg / ffprobe path with ✓ version or ✗
struct ToolStatusLine: View {
    let name: String
    let path: String
    @State private var version: String?
    @State private var checked = false
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: version != nil ? "checkmark.circle.fill" : (checked ? "xmark.circle.fill" : "hourglass"))
            Text(version.map { "\(name) \($0)" } ?? (checked ? "\(name) not found at this path" : "Checking \(name)…"))
        }
        .font(.caption)
        .foregroundStyle(version != nil ? .green : (checked ? .red : .secondary))
        .task(id: path) {
            checked = false
            version = await AppModel.toolVersion(path)
            checked = true
        }
    }
}

// MARK: - Setup Assistant

struct SetupAssistantView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    private let titles = ["Welcome", "TMDB", "OpenSubtitles", "ffmpeg", "Library"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(titles.indices, id: \.self) { i in
                    Text(titles[i])
                        .font(.caption.weight(i == step ? .bold : .regular))
                        .foregroundStyle(i == step ? Theme.accent : (i < step ? .primary : .secondary))
                    if i < titles.count - 1 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                }
            }
            .padding(.top, 18).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { page }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                if step > 0 && step < titles.count - 1 { Button("Skip") { step += 1 } }
                Button(step == titles.count - 1 ? "Done" : (step == 0 ? "Get Started" : "Continue")) {
                    if step == titles.count - 1 { finish() } else { step += 1 }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 560)
    }

    private func finish() {
        // No library folders: Run All works on files where they are instead of trying to move them
        if m.moviesLibraryPath.isEmpty && m.tvLibraryPath.isEmpty { m.libraryInRunAll = false }
        UserDefaults.standard.set(true, forKey: "setupDone")
        if m.notifyWhenDone { Notify.requestPermission() }
        m.showSetup = false
        dismiss()
    }

    @ViewBuilder private var page: some View {
        switch step {
        case 0: welcome
        case 1:
            header("TMDB (The Movie Database)", "Free. Needed to recognise films and episodes, rename them, add posters and descriptions, and file them into your library.")
            TMDBKeyFields()
            TMDBLanguagePicker(code: $m.tmdbLanguage)
            VStack(alignment: .leading, spacing: 3) {
                Text("Getting a key takes about a minute:").font(.caption.bold())
                note("1. Sign up free at themoviedb.org and confirm your email.")
                note("2. Click your profile picture > Settings > API.")
                note("3. Request an API key, choose Developer, describe it as \"personal media library renaming\".")
                note("4. Copy the API Key (or the longer Read Access Token) and paste it above, then press Test.")
            }
        case 2:
            header("OpenSubtitles", "Free. Only needed to download subtitles. Signing in with a free account raises the daily download limit.")
            OpenSubtitlesKeyFields()
            note("Keys and your password are kept in your Mac's Keychain and only sent to TMDB and OpenSubtitles.")
        case 3:
            header("ffmpeg", "Free, open-source. Does the remuxing (tracks copied, never re-encoded), track cleaning, subtitle embedding and optional transcoding.")
            FFmpegSetupCard()
        default:
            header("Your library", "Optional. Where Move to Library files things, and which media player the names and art should suit.")
            LibraryFolderRow(title: "Movies", path: $m.moviesLibraryPath)
            LibraryFolderRow(title: "TV Shows", path: $m.tvLibraryPath)
            note("When you first open a folder or drive, macOS asks whether \(appName) may access it. Click Allow; it only asks once per place.")
            if m.moviesLibraryPath.isEmpty && m.tvLibraryPath.isEmpty {
                note("No library folders: files are renamed and remuxed where they are. You can add folders later in Settings > Library.")
            }
            Text("What do you watch on?").font(.headline).padding(.top, 6)
            MediaPlayerPicker()
            note("Everything here can be changed later in Settings (Cmd+,). Open this assistant again from Help > Setup Assistant.")
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading) {
                    Text("Welcome to \(appName)").font(.title.bold())
                    Text("Rename, clean up and file your movies and TV shows.").foregroundStyle(.secondary)
                }
            }
            Text("\(appName) uses two free online services and one free tool. You can skip any of them; here's what changes:")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Without").font(.caption.bold()).foregroundStyle(.secondary)
                    Text("What stops working").font(.caption.bold()).foregroundStyle(.secondary)
                }
                Divider().gridCellColumns(2)
                GridRow(alignment: .top) {
                    Text("TMDB key").bold()
                    Text("Identifying files, renaming, posters and descriptions, organizing into folders, Move to Library, Episode Gaps. Run All still cleans, remuxes and handles subtitles, and skips the naming steps.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                GridRow(alignment: .top) {
                    Text("OpenSubtitles key").bold()
                    Text("Downloading subtitles (Find Subtitles, the Run All subtitle step, replacing DVD subtitles). Subtitle files you already have are still synced, cleaned and embedded.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                GridRow(alignment: .top) {
                    Text("ffmpeg").bold()
                    Text("Remuxing, transcoding, removing tracks, embedding subtitles and posters, reading Blu-ray subtitles. Renaming and moving still work.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardRaised.opacity(0.6)))
            VStack(alignment: .leading, spacing: 6) {
                Label("Please read", systemImage: "exclamationmark.shield").font(.headline)
                Text("\(appName) renames, remuxes and moves your actual files, and sends originals and junk to the Trash. Almost everything can be undone with Cmd+Z (Edit > Undo History) or Finder's Put Back, and a preview is shown before Run All. Still, keep a backup of anything you can't replace, and empty the Trash only once you're happy.")
                    .fixedSize(horizontal: false, vertical: true)
                TMDBAttribution().padding(.vertical, 2)
                Text("\(appName) isn't affiliated with TMDB or OpenSubtitles. Film data and images come from TMDB; their terms apply to how you use them. Only file names, lookups and a file fingerprint (for exact subtitle matches) are sent to these services; your videos never leave your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func header(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold())
            Text(sub).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Reset / export / import

extension AppModel {
    /// Everything export and reset cover: preset keys plus the watch folder. Keys, passwords, ffmpeg paths,
    /// window layout and saved preset slots are left alone.
    static var transferKeys: [String] { presetKeys + ["watchEnabled", "watchFolderPath", "keptContainerChoices", "watchInterval", "watchSettle", "watchMinSizeMB", "watchCheckOpen", "watchVerifySFV", "watchVerifyEnd", "watchAction"] }

    func resetAllSettings() {
        let a = NSAlert()
        a.messageText = "Reset all settings?"
        a.informativeText = "Every option goes back to how \(appName) started. Your API keys, password, ffmpeg location, saved presets and the files in your list are kept."
        a.addButton(withTitle: "Reset")
        a.addButton(withTitle: "Cancel")
        a.alertStyle = .warning
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let d = UserDefaults.standard
        for k in Set(AppModel.transferKeys) { d.removeObject(forKey: k) }
        watchEnabled = false
        watchFolderPath = ""
        reloadSettings()
        activePreset = nil
        status = "Settings reset to defaults."
    }

    func exportSettings() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(appName) Settings.plist"
        p.allowedContentTypes = [.propertyList]
        guard p.runModal() == .OK, let url = p.url else { return }
        let d = UserDefaults.standard
        var values: [String: Any] = [:]
        for k in Set(AppModel.transferKeys) { if let v = d.object(forKey: k) { values[k] = v } }
        var root: [String: Any] = ["app": appName, "format": 1, "exported": Date(), "values": values]
        if let slots = d.array(forKey: "presets") { root["presets"] = slots }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
            try data.write(to: url)
            status = "Settings exported to \(url.lastPathComponent) (no keys or passwords)."
        } catch {
            status = "Couldn't export settings: \(error.localizedDescription)"
        }
    }

    func importSettings() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.propertyList]
        guard p.runModal() == .OK, let url = p.url else { return }
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              ["Marquee", "NeatFlix", appName].contains(root["app"] as? String ?? ""), let values = root["values"] as? [String: Any] else {
            status = "That file isn't a \(appName) settings export."
            return
        }
        let a = NSAlert()
        a.messageText = "Import settings from \(url.lastPathComponent)?"
        a.informativeText = "Your current options are replaced. Keys and passwords aren't in the file and stay as they are." + (root["presets"] != nil ? " The file's preset slots replace yours too." : "")
        a.addButton(withTitle: "Import")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let d = UserDefaults.standard
        let allowed = Set(AppModel.transferKeys)
        for k in allowed { d.removeObject(forKey: k) }
        for (k, v) in values where allowed.contains(k) { d.set(v, forKey: k) }
        if let slots = root["presets"] as? [Any] { d.set(slots, forKey: "presets") }
        reloadSettings()
        activePreset = nil
        watchFolderPath = d.string(forKey: "watchFolderPath") ?? ""
        watchEnabled = d.bool(forKey: "watchEnabled")
        objectWillChange.send()
        status = "Imported settings from \(url.lastPathComponent)."
    }
}

/// TMDB requires its logo and this notice wherever its data is used
struct TMDBAttribution: View {
    var body: some View {
        HStack(spacing: 10) {
            if let data = Data(base64Encoded: PresetLogos.tmdb), let img = NSImage(data: data) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 38, height: 38)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Link("themoviedb.org", destination: URL(string: "https://www.themoviedb.org")!).font(.caption)
            }
        }
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Form {
            Section {
                LabeledContent("TMDB") { KeyStatusLine(status: m.hasTMDBKey ? .ok("Key set") : .failed("No key")) }
                LabeledContent("OpenSubtitles") { KeyStatusLine(status: m.hasOSKey ? .ok("Key set") : .failed("No key")) }
                LabeledContent("ffmpeg") { ToolStatusLine(name: "ffmpeg", path: m.ffmpegPath) }
                Button("Open Setup Assistant…") { m.showSetup = true }
            } header: { Text("Setup") } footer: {
                Text("The assistant walks through the keys, ffmpeg and your library folders, and explains what works without each.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Text("\(appName) is free. If it saves you time, a coffee is always appreciated.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(supportURL) }
                }
            }
            Section {
                WrapToggle("Remux two files at once when they're on different drives", isOn: $m.parallelJobs)
                if AppModel.hasTwoMediaEngines {
                    WrapToggle("Transcode two files at once", isOn: $m.parallelTranscodes)
                        .help("This Mac's chip has two video encoders, so two re-encodes at once finish a batch about twice as fast.")
                }
                Picker("Transcode encoder", selection: $m.transcode.encoder) {
                    Text("Apple hardware (fast)").tag("hardware")
                    Text("Software x265 (best quality, many hours)").tag("software")
                }
                if m.transcode.encoder == "software" && !m.ffmpegCaps.isEmpty && !(m.transcode.codec == "h264" ? m.canX264 : m.canX265) {
                    Text("This ffmpeg doesn't include \(m.transcode.codec == "h264" ? "x264" : "x265"), so the hardware encoder is used. Homebrew's ffmpeg has it (brew install ffmpeg).")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                WrapToggle("Hardware decoding for transcodes (recommended)", isOn: $m.transcode.hwPipeline)
                    .help("Decodes and scales on the Mac's media engine too, not just encodes, which is much faster. If a file refuses, it's retried the ordinary way automatically.")
                WrapToggle("Faster encoding (slightly lower quality at the same size)", isOn: $m.transcode.fasterEncode)
            } header: { Text("Performance") } footer: {
                Text(AppModel.hasTwoMediaEngines
                     ? "Remuxing two at once only helps when the files are on different drives."
                     : "Remuxing two at once only helps when the files are on different drives. This Mac's chip has one video encoder, so transcodes run one at a time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                WrapToggle("Show a notification when \(appName) is in the background", isOn: $m.notifyWhenDone)
                    .onChange(of: m.notifyWhenDone) { on in if on { Notify.requestPermission() } }
                WrapToggle("Play a sound", isOn: $m.soundWhenDone)
                WrapToggle("Show progress in the menu bar while a job runs", isOn: $m.menuBarProgress)
            } header: { Text("When a job finishes") } footer: {
                Text("For anything that takes 20 seconds or more: Run All, Remux, Transcode, Move to Library, Find Subtitles… The Dock icon also bounces once if \(appName) is hidden.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Export Settings…") { m.exportSettings() }
                    Button("Import Settings…") { m.importSettings() }
                }
            } header: { Text("Move or share your settings") } footer: {
                Text("A .plist with every option, the watch folder and your 6 preset slots. API keys and passwords are never included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Generate Log Report (Shift+Cmd+L)") { m.generateReport() }
                Button("Open Logs Folder") { AppLog.openFolder() }
                WrapToggle("Hide file and folder names in reports", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: "hideNamesInReports") },
                    set: { UserDefaults.standard.set($0, forKey: "hideNamesInReports"); m.objectWillChange.send() }))
            } header: { Text("Logs") } footer: {
                Text("\(appName) keeps a running log of every rename, cleanup, remux and transcode (including the exact ffmpeg command and its errors) in ~/Library/Logs/Marquee. A report adds your settings, tool versions and every file's tracks and last failure. API keys and passwords are never included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Version") { Text(AppModel.versionString).textSelection(.enabled) }
                if m.bytesSavedTotal > 0 {
                    LabeledContent("Space freed so far") {
                        Text(formatBytes(m.bytesSavedTotal))
                            .help("Counts only files whose original went to the Trash. Right-click to reset.")
                            .contextMenu { Button("Reset") { m.resetSpaceSaved() } }
                    }
                }
                TMDBAttribution()
                Text("Subtitles from OpenSubtitles.com. Remuxing and transcoding by FFmpeg (ffmpeg.org), used under the LGPL/GPL as a separate program.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("About") }
            Section {
                Button("Reset All Settings…", role: .destructive) { m.resetAllSettings() }
            } footer: {
                Text("Keys, ffmpeg location, presets and your file list are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}


/// Square, recognisable media-player choice for the Setup Assistant
struct PlayerTile<Logo: View>: View {
    let name: String
    let selected: Bool
    @ViewBuilder let logo: () -> Logo
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                logo().frame(width: 56, height: 56)
                Text(name).font(.callout.weight(.semibold))
            }
            .frame(width: 104, height: 104)
            .background(RoundedRectangle(cornerRadius: 14).fill(selected ? Theme.accent.opacity(0.16) : Theme.cardRaised.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Theme.accent : Color.white.opacity(0.08), lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).padding(7)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

/// "Works everywhere" mark: a globe with a play button, in the app's blue
struct UniversalLogo: View {
    var body: some View {
        // Scales with its frame: the 60 pt tiles in Settings and the 18 pt toolbar button
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: d * 0.22, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.49, green: 0.73, blue: 1.0), Color(red: 0.12, green: 0.25, blue: 0.69)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "globe")
                    .font(.system(size: d * 0.56, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
                Image(systemName: "play.circle.fill")
                    .font(.system(size: d * 0.3, weight: .bold))
                    .foregroundStyle(.white, Color(red: 0.12, green: 0.25, blue: 0.69))
                    .offset(x: d * 0.27, y: d * 0.27)
            }
            .frame(width: d, height: d)
            .frame(width: g.size.width, height: g.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
