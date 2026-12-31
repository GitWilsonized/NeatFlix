import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the window's model exists; files opened before that wait in `pending`
    var openHandler: (@MainActor ([URL]) -> Void)? {
        didSet {
            if let openHandler, !pending.isEmpty { openHandler(pending); pending = [] }
        }
    }
    private var pending: [URL] = []
    /// Set when the window appears, so Quit can ask about a running job
    weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model?.replyToQuit() ?? .terminateNow
    }

    /// Finder "Open With", double-click (if the app is the default) and drops on the Dock icon
    func application(_ application: NSApplication, open urls: [URL]) {
        NSApp.activate(ignoringOtherApps: true)
        if let openHandler { openHandler(urls) } else { pending += urls }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.write("\(appName) \(AppModel.versionString) launched")
        // First launch asks at the end of the Setup Assistant instead, so prompts don't pile up before setup
        if UserDefaults.standard.bool(forKey: "setupDone"),
           UserDefaults.standard.object(forKey: "notifyWhenDone") as? Bool ?? true { Notify.requestPermission() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Quitting stops every ffmpeg/ffprobe the app started, so none keep running on their own afterwards
    func applicationWillTerminate(_ notification: Notification) {
        Children.stopAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct NeatFlixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("showAnalysis") private var showAnalysis = true

    init() {
        // build.sh runs the built-in checks this way; nothing opens
        if CommandLine.arguments.contains("--self-test") { exit(SelfTest.run() ? 0 : 1) }
    }

    var body: some Scene {
        WindowGroup(appName) {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1180, minHeight: 700)
                .onAppear {
                    delegate.openHandler = { [weak model] urls in model?.add(urls) }
                    delegate.model = model
                }
        }
        .commands {
            // About window with the credits TMDB requires
            CommandGroup(replacing: .appInfo) {
                Button("About \(appName)") {
                    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
                    let credits = NSMutableAttributedString(
                        string: "This product uses the TMDB API but is not endorsed or certified by TMDB.\nSubtitles from OpenSubtitles.com. Remuxing and transcoding by FFmpeg (ffmpeg.org).\n\n",
                        attributes: small)
                    var link = small
                    link[.link] = supportURL
                    credits.append(NSAttributedString(string: "\(appName) is free. If it saves you time, you can buy me a coffee on Ko-fi ☕", attributes: link))
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Support \(appName)…") { NSWorkspace.shared.open(supportURL) }
                    .help("Opens ko-fi.com/wilsonized in your browser")
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Files or Folders…") { model.pickFiles() }
                    .keyboardShortcut("o", modifiers: .command)
            }
            // Cmd+Z undoes Marquee's last action; while you're typing in a field it undoes the typing instead
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoName.map { "Undo \($0)" } ?? "Undo") {
                    if AppModel.isEditingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { model.undo() }
                }
                .keyboardShortcut("z", modifiers: .command)
                Button("Redo") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                Menu("Undo History") {
                    ForEach(Array(model.undoStack.enumerated().reversed()), id: \.offset) { i, step in
                        let back = model.undoStack.count - i
                        Button(back == 1 ? step.name : "\(step.name) (undoes \(back) steps)") { model.undo(steps: back) }
                    }
                }
                .disabled(!model.canUndo)
            }
            CommandGroup(after: .toolbar) {
                Button(showAnalysis ? "Hide Analysis" : "Show Analysis") { showAnalysis.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
            // Every action, so any step can be run on its own. They act on the selected files, or all files if none are selected.
            CommandMenu("Presets") {
                let list = model.presets
                ForEach(0..<AppModel.presetSlots, id: \.self) { i in
                    Button(list[i].map { "\(i + 1)  \($0.name)" } ?? "\(i + 1)  (empty)") { model.applyPreset(i) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .control])
                        .disabled(list[i] == nil || model.busy)
                }
                Divider()
                Menu("Save Current Settings to Slot") {
                    ForEach(0..<AppModel.presetSlots, id: \.self) { i in
                        Button(list[i].map { "\(i + 1)  \($0.name)" } ?? "\(i + 1)  (empty)") { model.saveNewPreset(i) }
                    }
                }
                Divider()
                ForEach(LibraryTarget.pickerOrder) { t in
                    Button("Optimize for \(t.rawValue)") { model.applyMediaTarget(t) }
                        .disabled(model.busy)
                }
            }
            CommandMenu("Actions") {
                let noItems = model.items.isEmpty || model.busy
                Button("Run All") { model.runAll() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(noItems)
                Divider()
                // Same order as Run All
                Button("Identify") { model.identify() }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(noItems)
                Button("Clean Up Junk Files") { model.cleanUp() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Sort Extras") { model.sortExtras() }
                    .keyboardShortcut("x", modifiers: [.command, .control])
                    .disabled(noItems)
                Button("Rename") { model.rename() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(noItems)
                Divider()
                Button("Find Subtitles") { model.autoSubtitles() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Remove Subtitle Ads") { model.cleanSubtitles() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Sync Subtitles") { model.syncSubtitles() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .disabled(noItems)
                Button("Embed Subtitles") { model.embedSubtitles() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(noItems)
                Divider()
                Button("Remux (No Re-encode)") { model.convert() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Transcode") { model.transcodeSelected() }
                    .keyboardShortcut("t", modifiers: [.command, .control])
                    .disabled(noItems || !model.ffmpegFound)
                Button("Crop Black Bars…") { model.cropBlackBars() }
                    .keyboardShortcut("b", modifiers: [.command, .control])
                    .disabled(noItems || !model.ffmpegFound)
                Divider()
                Button("Move Up Out of Folder") { model.moveUp() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Organize into Folders") { model.organize() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Rename Folder to Match") { model.renameFolders() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Add Artwork") { model.applyArtwork() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(noItems)
                Button("Remove Custom Icon") { model.removeIcons() }
                    .keyboardShortcut("i", modifiers: [.command, .control])
                    .disabled(noItems)
                Button("Move to Library") { model.moveToLibrary() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(noItems || (model.moviesLibraryPath.isEmpty && model.tvLibraryPath.isEmpty))
                Divider()
                Button(model.undoName.map { "Undo \($0)" } ?? "Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(!model.canUndo)
                Button("Episode Gaps Report") { model.episodeGapsReport() }
                    .keyboardShortcut("g", modifiers: [.command, .control])
                    .disabled(noItems)
                Button("Check Watch Folder Now") { model.checkWatchFolderNow() }
                    .keyboardShortcut("w", modifiers: [.command, .control])
                    .disabled(model.watchFolderPath.isEmpty || model.busy)
                Divider()
                Button("Change Match…") { if let id = model.selectedItem?.id { model.matchRequest = id } }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(model.selectedItem == nil || model.busy)
                Button("Choose Poster…") { model.choosePoster(for: model.selectedItem?.id) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(model.selectedItem?.match == nil || model.busy)
                Button("Why Did It Fail?") {
                    if let item = model.selectedItem, let f = item.failure { Explain.show(f, file: item.fileName) }
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.selectedItem?.failure == nil)
                Button("Reveal in Finder") { model.reveal() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model.items.isEmpty)
                Divider()
                Button("Remove from List") { model.remove(model.selection) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selection.isEmpty || model.busy)
                Button("Clear List") { model.clearAll() }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(noItems)
                Divider()
                Button("Generate Log Report") { model.generateReport() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Open Logs Folder") { AppLog.openFolder() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Button("Stop") { model.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.busy)
            }
            CommandGroup(before: .help) {
                Button("Setup Assistant…") { model.showSetup = true }
                Divider()
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
        .windowResizability(.contentMinSize)
        // Progress in the menu bar while a job runs, so the window can be hidden or minimized
        MenuBarExtra(isInserted: Binding(get: { model.busy && model.menuBarProgress }, set: { _ in })) {
            MenuBarProgressView().environmentObject(model)
        } label: {
            Text(model.menuBarTitle)
        }
        .menuBarExtraStyle(.window)
    }
}
