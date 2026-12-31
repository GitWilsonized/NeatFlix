import Foundation
import AppKit

struct RenameRecord {
    let from: URL
    let to: URL
}

@MainActor
final class AppModel: ObservableObject {
    // Files
    @Published var items: [MediaItem] = []
    @Published var selection = Set<UUID>() { didSet {
        // Subtitle search results and messages belong to one file; don't show them under another
        if let owner = subResultsFor, selection != [owner] {
            subResults = []
            subMessage = ""
            subResultsFor = nil
        }
    } }
    /// The file the subtitle search results / message are for
    var subResultsFor: UUID?
    @Published var busy = false { didSet { busyChanged(from: oldValue) } }
    /// Disk space freed (SpaceSaved.swift)
    @Published var bytesSavedSession: Int64 = 0
    /// Whole-queue time left during Convert ("3 files left · about 1 h 20 min"), empty otherwise
    @Published var batchETA = ""
    /// Quit was chosen while busy: quit as soon as the current job ends (QuitGuard.swift)
    @Published var quitWhenDone = false
    var batchMedia: [UUID: Double] = [:]        // seconds of film per file still in the queue
    var batchProgress: [UUID: Double] = [:]     // seconds done in the running ffmpeg, per file
    var batchSpeed: [UUID: Double] = [:]        // ffmpeg speed (1.0 = real time), per running file
    /// Interrupted-job tracking (Resume.swift)
    var resumeKind: String?
    var resumeIDs: [UUID] = []
    var resumeConverted = Set<UUID>()
    var resumeSkipConvert = Set<UUID>()
    var resumeOffered = false
    @Published var bytesSavedTotal: Int64 = Int64(UserDefaults.standard.double(forKey: "bytesSavedTotal"))
    var busyStarted: Date?
    /// Subtitle files whose timing couldn't be checked against the dialogue (shown under Needs attention)
    @Published var unverifiedSubs: Set<String> = []
    // List search, filter and sort (ListTools.swift)
    @Published var filterText = "" { didSet { pruneHiddenSelection() } }
    @Published var filterKind: ItemFilter = .all { didSet { pruneHiddenSelection() } }
    @Published var sortKey: SortKey { didSet { defaults.set(sortKey.rawValue, forKey: "sortKey") } }
    @Published var sortAscending: Bool { didSet { defaults.set(sortAscending, forKey: "sortAscending") } }
    // Finished alert for jobs of 20 s or more
    @Published var notifyWhenDone: Bool { didSet { defaults.set(notifyWhenDone, forKey: "notifyWhenDone") } }
    @Published var soundWhenDone: Bool { didSet { defaults.set(soundWhenDone, forKey: "soundWhenDone") } }
    /// Audio track that becomes the default: "auto" = the one the file marks as default, else a 3-letter code
    @Published var defaultAudioLang: String { didSet { defaults.set(defaultAudioLang, forKey: "defaultAudioLang") } }
    /// Subtitles are checked against the film's dialogue and re-timed (downloads, Embed, Convert)
    @Published var autoSyncSubs: Bool { didSet { defaults.set(autoSyncSubs, forKey: "autoSyncSubs") } }
    /// Run All finds a subtitle for files that have none in your languages (uses OpenSubtitles downloads)
    @Published var subsInRunAll: Bool { didSet { defaults.set(subsInRunAll, forKey: "subsInRunAll") } }
    /// Run All files a movie's extras into Featurettes/, Behind The Scenes/… (Extras/ for Kodi)
    @Published var sortExtrasInRunAll: Bool { didSet { defaults.set(sortExtrasInRunAll, forKey: "sortExtrasInRunAll") } }
    /// Convert two files at once when they're on different drives
    @Published var parallelJobs: Bool { didSet { defaults.set(parallelJobs, forKey: "parallelJobs") } }
    /// Keep both versions of a movie in the library, named "Title (Year) - 2160p" / "- 1080p"
    @Published var multiVersionNaming: Bool { didSet { defaults.set(multiVersionNaming, forKey: "multiVersionNaming") } }
    /// Menu bar icon with progress while a job runs
    @Published var menuBarProgress: Bool { didSet { defaults.set(menuBarProgress, forKey: "menuBarProgress") } }
    // Watch folder (WatchFolder.swift)
    @Published var watchEnabled: Bool { didSet { defaults.set(watchEnabled, forKey: "watchEnabled"); restartWatcher() } }
    @Published var watchFolderPath: String { didSet { defaults.set(watchFolderPath, forKey: "watchFolderPath"); restartWatcher() } }
    var watcherTask: Task<Void, Never>?
    /// Seconds between checks
    @Published var watchInterval: Int { didSet { defaults.set(watchInterval, forKey: "watchInterval"); restartWatcher() } }
    /// A download counts as finished once it (and its folder) hasn't changed for this many seconds
    @Published var watchSettle: Int { didSet { defaults.set(watchSettle, forKey: "watchSettle") } }
    /// Smaller videos are ignored (samples, trailers), in MB
    @Published var watchMinSizeMB: Int { didSet { defaults.set(watchMinSizeMB, forKey: "watchMinSizeMB") } }
    /// Skip files another app still has open for writing (browsers, Usenet clients)
    @Published var watchCheckOpen: Bool { didSet { defaults.set(watchCheckOpen, forKey: "watchCheckOpen") } }
    /// Check the release's .sfv checksums when there is one
    @Published var watchVerifySFV: Bool { didSet { defaults.set(watchVerifySFV, forKey: "watchVerifySFV") } }
    /// Decode the last seconds of the video to catch truncated files
    @Published var watchVerifyEnd: Bool { didSet { defaults.set(watchVerifyEnd, forKey: "watchVerifyEnd") } }
    /// Check downloads piece by piece against their checksum manifest, found in manifestFolderPath
    @Published var watchVerifyPieces: Bool { didSet { defaults.set(watchVerifyPieces, forKey: "watchVerifyPieces") } }
    @Published var manifestFolderPath: String { didSet { defaults.set(manifestFolderPath, forKey: "manifestFolderPath") } }
    /// Strict: a download with no matching checksum manifest is never picked up
    @Published var watchRequireManifest: Bool { didSet { defaults.set(watchRequireManifest, forKey: "watchRequireManifest") } }
    /// "runAll" = Run All on finished downloads, "add" = only add them to the list
    @Published var watchAction: String { didSet { defaults.set(watchAction, forKey: "watchAction") } }
    /// Last check's summary ("2 still downloading"), shown on the header chip
    @Published var watchNote = ""
    /// Per-file reasons from the last watch-folder check ("Name: still growing"), shown when hovering the chip
    @Published var watchDetails: [String] = []
    /// path -> "size|mtime|ok" so checksums and end checks aren't redone every tick
    /// Integrity results per file (size|date|ok or bad), kept across launches so a broken file isn't re-checked
    /// on every start; a file that changes (finished, repaired) gets checked again
    var watchVerifyCache: [String: String] = UserDefaults.standard.dictionary(forKey: "watchVerifyCache") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(watchVerifyCache, forKey: "watchVerifyCache") }
    }
    var watchVerifyWhy: [String: String] = UserDefaults.standard.dictionary(forKey: "watchVerifyWhy") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(watchVerifyWhy, forKey: "watchVerifyWhy") }
    }
    var watchTickRunning = false
    /// Episode gaps report sheet
    @Published var gapReport: GapReport?
    /// Right-hand pane tab (model-level so other panes can jump to a tab)
    @Published var inspectorTab: InspectorTab = .info
    /// Setup Assistant sheet: shown on first launch, and from Help > Setup Assistant…
    @Published var showSetup = !UserDefaults.standard.bool(forKey: "setupDone")
    /// Move to Library only counts when at least one library folder is set; otherwise files are processed in place
    var libraryActive: Bool { libraryInRunAll && !(moviesLibraryPath.isEmpty && tvLibraryPath.isEmpty) }
    var hasTMDBKey: Bool { !tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty }
    var hasOSKey: Bool { !osKey.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Commentary audio/subtitle tracks are unticked by default
    @Published var dropCommentary: Bool { didSet { defaults.set(dropCommentary, forKey: "dropCommentary") } }
    @Published var status = "Drop movies or TV episodes here, or press Cmd+O."
    /// Edit > Undo history, newest last (see Undo.swift)
    @Published var undoStack: [UndoStep] = []
    /// Keeps the Mac awake while busy (Hardening.swift)
    var sleepActivity: NSObjectProtocol?
    var recordingStep: UndoStep?
    /// "Do the same for the rest" answer to a library conflict, for the current Move to Library run
    var conflictPolicy: LibraryConflict?
    var duplicatePolicy: DuplicateChoice?
    /// Extra line for the status bar after a file action (e.g. "Plex is scanning Movies.")
    var pendingNote: String?
    var undoDepth = 0

    // Naming
    @Published var movieTemplate: [TemplatePart] { didSet { saveTemplate(movieTemplate, "movieTemplate"); recomputeNames() } }
    @Published var tvTemplate: [TemplatePart] { didSet { saveTemplate(tvTemplate, "tvTemplate"); recomputeNames() } }
    @Published var useDots: Bool { didSet { defaults.set(useDots, forKey: "useDots"); recomputeNames() } }
    @Published var renameSidecars: Bool { didSet { defaults.set(renameSidecars, forKey: "renameSidecars") } }

    // Remux
    @Published var remux = RemuxOptions() { didSet {
        saveRemux()
        if remux.extractImageSubs && !oldValue.extractImageSubs && dropUnreadableImageSubs { dropUnreadableImageSubs = false }
    } }

    // Artwork and descriptions
    @Published var setFinderIcon: Bool { didSet { defaults.set(setFinderIcon, forKey: "setFinderIcon") } }
    @Published var posterFile: PosterFileStyle { didSet { defaults.set(posterFile.rawValue, forKey: "posterFile") } }
    @Published var writeNFO: Bool { didSet { defaults.set(writeNFO, forKey: "writeNFO") } }
    @Published var artAfterRename: Bool { didSet { defaults.set(artAfterRename, forKey: "artAfterRename") } }

    // Identify
    @Published var useAIIdentify: Bool { didSet { defaults.set(useAIIdentify, forKey: "useAIIdentify") } }

    // Subtitle sidecars
    /// One switch with trashEmbeddedSubs: subtitle files are embedded and then trashed, or left alone
    @Published var embedSidecarSubs: Bool {
        didSet {
            defaults.set(embedSidecarSubs, forKey: "embedSidecarSubs")
            if trashEmbeddedSubs != embedSidecarSubs { trashEmbeddedSubs = embedSidecarSubs }
            for i in items.indices { items[i].externalSubs = AppModel.sidecarSubs(for: items[i].url) }
        }
    }
    @Published var trashEmbeddedSubs: Bool { didSet { defaults.set(trashEmbeddedSubs, forKey: "trashEmbeddedSubs") } }
    /// After converting, move a file that sits alone in its own folder up one level
    @Published var moveOutOfFolder: Bool {
        didSet {
            defaults.set(moveOutOfFolder, forKey: "moveOutOfFolder")
            if moveOutOfFolder && organizeInRunAll { organizeInRunAll = false }   // the two pull in opposite directions
        }
    }
    /// Run All puts each movie in a Title (Year) folder and each episode in Show/Season NN
    @Published var organizeInRunAll: Bool {
        didSet {
            defaults.set(organizeInRunAll, forKey: "organizeInRunAll")
            if organizeInRunAll && moveOutOfFolder { moveOutOfFolder = false }
        }
    }
    /// Run All renames a folder that holds just one movie (or one show) to match it
    @Published var renameFolderInRunAll: Bool { didSet { defaults.set(renameFolderInRunAll, forKey: "renameFolderInRunAll") } }
    /// Run All finishes by moving files into the library folders chosen in Settings
    @Published var libraryInRunAll: Bool { didSet { defaults.set(libraryInRunAll, forKey: "libraryInRunAll") } }
    @Published var moviesLibraryPath: String { didSet { defaults.set(moviesLibraryPath, forKey: "moviesLibraryPath") } }
    @Published var tvLibraryPath: String { didSet { defaults.set(tvLibraryPath, forKey: "tvLibraryPath") } }
    /// Plex/Jellyfin to rescan after Move to Library (token in the Keychain)
    @Published var serverKind: MediaServerKind {
        didSet {
            defaults.set(serverKind.rawValue, forKey: "serverKind")
            if serverURL.isEmpty || MediaServerKind.allCases.map(\.defaultURL).contains(serverURL) { serverURL = serverKind.defaultURL }
        }
    }
    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: "serverURL") } }
    @Published var serverToken: String { didSet { Keychain.set("mediaserver-token", serverToken) } }
    /// Show the Run All preview sheet before anything is changed
    @Published var runPlan: RunPlan?
    /// Strip release/site ads from SRT files (sidecars in Run All, before embedding, and downloads)
    @Published var cleanSubAds: Bool { didSet { defaults.set(cleanSubAds, forKey: "cleanSubAds") } }
    /// Read PGS picture subtitles to text (Vision OCR) so they can go inside an MP4
    @Published var ocrImageSubs: Bool { didSet { defaults.set(ocrImageSubs, forKey: "ocrImageSubs") } }
    @Published var preferTextSubs: Bool { didSet { defaults.set(preferTextSubs, forKey: "preferTextSubs") } }
    @Published var downloadForVobSub: Bool { didSet { defaults.set(downloadForVobSub, forKey: "downloadForVobSub") } }
    /// "ask" (default), "never", "auto": whether Convert / Run All may spend OpenSubtitles downloads (SubDownloadGate.swift)
    @Published var subDownloadMode: String { didSet { defaults.set(subDownloadMode, forKey: "subDownloadMode") } }
    /// Try up to 3 candidates to find the best-synced subtitle (up to 3 downloads); off = 1 download per subtitle
    @Published var tryThreeSubtitles: Bool { didSet { defaults.set(tryThreeSubtitles, forKey: "tryThreeSubtitles") } }
    /// Re-encoding settings (Transcode tab). The two boxes start unticked each launch; presets can turn them on.
    @Published var transcode = TranscodeSettings() {
        didSet { if let data = try? JSONEncoder().encode(transcode) { defaults.set(data, forKey: "transcode") } }
    }
    /// Encoders and filters the installed ffmpeg has (filled on first use)
    @Published var ffmpegCaps: Set<String> = []
    /// Set while the Transcode / Crop Black Bars actions run, instead of the tab's settings
    var transcodeOverride: TranscodeSettings?
    /// Two re-encodes at once (Settings > General); on by default on chips with two video encoders
    @Published var parallelTranscodes: Bool { didSet { defaults.set(parallelTranscodes, forKey: "parallelTranscodes") } }
    /// The original after a re-encode: "same" (as after converting), "keep" or "all" (FileManagement.swift)
    @Published var transcodeOriginal: String { didSet { defaults.set(transcodeOriginal, forKey: "transcodeOriginal") } }
    @Published var transcodeSampleNote = ""
    /// 0…1 while a 30-second sample is encoding, nil otherwise (bar under the note in the Transcode tab)
    @Published var transcodeSampleProgress: Double?
    /// The sample's ffmpeg, so Stop can end it
    var sampleProcess: Process?
    /// Downloads allowed for the current run ("uuid|lang")
    var approvedSubDownloads: Set<String> = []
    /// True while a watch-folder run is going: nobody is there to answer "ask first"
    var unattendedRun = false
    @Published var onePerLanguageSubs: Bool { didSet { defaults.set(onePerLanguageSubs, forKey: "onePerLanguageSubs") } }
    @Published var dropUnreadableImageSubs: Bool { didSet {
        defaults.set(dropUnreadableImageSubs, forKey: "dropUnreadableImageSubs")
        // Leaving them out and saving them as .sup contradict each other
        if dropUnreadableImageSubs && remux.extractImageSubs { remux.extractImageSubs = false }
    } }
    @Published var convertExtrasToMP4: Bool { didSet { defaults.set(convertExtrasToMP4, forKey: "convertExtrasToMP4") } }
    @Published var subAdEdgesOnly: Bool { didSet { defaults.set(subAdEdgesOnly, forKey: "subAdEdgesOnly") } }
    /// One per line; /regex/ or plain text
    @Published var subAdPatterns: String { didSet { defaults.set(subAdPatterns, forKey: "subAdPatterns") } }
    @Published var previewRunAll: Bool { didSet { defaults.set(previewRunAll, forKey: "previewRunAll") } }
    /// One picker in the Files tab over the three folder options above
    var folderAction: FolderAction {
        get { organizeInRunAll ? .organize : moveOutOfFolder ? .moveUp : renameFolderInRunAll ? .rename : .leave }
        set {
            organizeInRunAll = newValue == .organize
            moveOutOfFolder = newValue == .moveUp
            renameFolderInRunAll = newValue == .rename
        }
    }
    var originalPolicy: OriginalPolicy {
        get { remux.trashOriginal ? .all : remux.trashMKV ? .mkv : .keep }
        set {
            var r = remux
            r.trashOriginal = newValue == .all
            r.trashMKV = newValue == .mkv
            remux = r
        }
    }
    /// Shown in the Remux tab when the Output format works against the media player picked in Settings > Presets.
    /// The user can switch format in one click, or keep theirs (remembered per player + format, so it stays quiet).
    struct ContainerNote { let key, text, suggested, suggestedLabel, keepLabel: String }
    var containerTargetNote: ContainerNote? {
        let key = "\(libraryTarget.rawValue)-\(remux.container)"
        guard !(defaults.stringArray(forKey: "keptContainerChoices") ?? []).contains(key) else { return nil }
        let player = libraryTarget.rawValue
        switch (libraryTarget, remux.container) {
        case (.plex, "mkv"), (.jellyfin, "mkv"):
            return ContainerNote(key: key,
                text: "Your media player is set to \(player) (Settings > Presets). \(player) streams MP4 to more TVs and phones as-is; with MKV the server may have to convert on the fly.",
                suggested: "mp4", suggestedLabel: "Use MP4", keepLabel: "Keep MKV")
        case (.kodi, "mp4"):
            return ContainerNote(key: key,
                text: "Your media player is set to Kodi (Settings > Presets). Kodi plays MKV files directly, so remuxing to MP4 isn't needed for it. MP4 still works fine: picture subtitles get a text version or are left out.",
                suggested: "same", suggestedLabel: "Use Same as Source", keepLabel: "Keep MP4")
        default: return nil
        }
    }
    func keepContainerChoice(_ note: ContainerNote) {
        var kept = defaults.stringArray(forKey: "keptContainerChoices") ?? []
        kept.append(note.key)
        defaults.set(kept, forKey: "keptContainerChoices")
        objectWillChange.send()
    }
    /// Picking a target sets the matching art, .nfo and container options
    @Published var libraryTarget: LibraryTarget {
        didSet {
            defaults.set(libraryTarget.rawValue, forKey: "libraryTarget")
            // Art and .nfo stay as set in Info & Art (Finder icon on, no image file, no .nfo by default)
            remux.container = libraryTarget.container
        }
    }

    // Junk cleanup
    @Published var cleanupInRunAll: Bool { didSet { defaults.set(cleanupInRunAll, forKey: "cleanupInRunAll") } }
    /// A release folder holding only leftovers (unused subtitles, junk, empty placeholders) once its videos are in the library goes to the Trash
    @Published var sweepLeftovers: Bool { didSet { defaults.set(sweepLeftovers, forKey: "sweepLeftovers") } }
    /// A download that finishes in full in "Name-1" sends the broken earlier "Name" copy to the Trash
    @Published var trashBrokenTwins: Bool { didSet { defaults.set(trashBrokenTwins, forKey: "trashBrokenTwins") } }
    /// Extras left in a film's old folder when the film moves up: "hide" (.nomedia, Kodi skips them), "leave", "trash"
    @Published var flatExtras: String { didSet { defaults.set(flatExtras, forKey: "flatExtras") } }

    // Subtitles
    @Published var subResults: [SubtitleResult] = []
    @Published var subSearching = false
    @Published var subMessage = ""
    @Published var subsRemaining: Int?

    // Settings (keys live in the Keychain)
    @Published var tmdbKey: String { didSet { Keychain.set("tmdb", tmdbKey) } }
    @Published var osKey: String { didSet { Keychain.set("opensubtitles", osKey) } }
    @Published var osUser: String { didSet { Keychain.set("opensubtitles-user", osUser) } }
    @Published var osPassword: String { didSet { Keychain.set("opensubtitles-password", osPassword) } }
    @Published var tmdbLanguage: String { didSet { defaults.set(tmdbLanguage, forKey: "tmdbLanguage") } }
    @Published var subLanguages: String { didSet { defaults.set(subLanguages, forKey: "subLanguages") } }
    @Published var keepAudioLangs: String { didSet { defaults.set(keepAudioLangs, forKey: "keepAudioLangs") } }
    @Published var keepSubLangs: String {
        didSet {
            defaults.set(keepSubLangs, forKey: "keepSubLangs")
            // Remember the last real list, so switching "All languages" off brings it back
            let l = list(keepSubLangs)
            if !l.isEmpty && !l.contains("none") { defaults.set(keepSubLangs, forKey: "lastKeepSubLangs") }
        }
    }
    /// Subtitles whose language isn't known (no tag, not detected): kept unless unticked in Carry Over
    @Published var keepUnknownSubs: Bool { didSet { defaults.set(keepUnknownSubs, forKey: "keepUnknownSubs") } }
    /// The languages to keep before "All languages" (or "No subtitles") replaced them
    var lastKeepSubLangs: String {
        let r = defaults.string(forKey: "lastKeepSubLangs") ?? ""
        return list(r).isEmpty ? "none" : r
    }
    /// OpenSubtitles searches use the languages to keep (on by default), or their own list when off
    @Published var searchSameAsKeep: Bool { didSet { defaults.set(searchSameAsKeep, forKey: "searchSameAsKeep") } }
    @Published var ffmpegPath: String { didSet { defaults.set(ffmpegPath, forKey: "ffmpegPath") } }
    @Published var ffprobePath: String { didSet { defaults.set(ffprobePath, forKey: "ffprobePath") } }

    private let defaults = UserDefaults.standard
    let tmdb = TMDB()
    private let tvmaze = TVmaze()
    let subs = OpenSubtitles()
    /// ffmpeg processes running now (two when converting in parallel); Stop ends them all
    var runningProcesses: [Process] = []      // ffmpeg jobs, so Stop can end them (AppModel+Convert.swift)
    var cancelRequested = false

    init() {
        let d = UserDefaults.standard
        AppModel.migrateRenamedKeys(d)
        movieTemplate = AppModel.loadTemplate("movieTemplate") ?? Naming.defaultMovie
        tvTemplate = AppModel.loadTemplate("tvTemplate") ?? Naming.defaultTV
        useDots = d.bool(forKey: "useDots")
        renameSidecars = d.object(forKey: "renameSidecars") as? Bool ?? true
        setFinderIcon = d.object(forKey: "setFinderIcon") as? Bool ?? true
        posterFile = PosterFileStyle(rawValue: d.string(forKey: "posterFile") ?? "") ?? .none
        writeNFO = d.bool(forKey: "writeNFO")
        artAfterRename = d.object(forKey: "artAfterRename") as? Bool ?? true
        cleanupInRunAll = d.object(forKey: "cleanupInRunAll") as? Bool ?? true
        sweepLeftovers = d.object(forKey: "sweepLeftovers") as? Bool ?? true
        trashBrokenTwins = d.object(forKey: "trashBrokenTwins") as? Bool ?? true
        flatExtras = d.string(forKey: "flatExtras") ?? "hide"
        embedSidecarSubs = d.object(forKey: "embedSidecarSubs") as? Bool ?? true
        trashEmbeddedSubs = d.object(forKey: "trashEmbeddedSubs") as? Bool ?? true
        moveOutOfFolder = d.bool(forKey: "moveOutOfFolder")
        organizeInRunAll = d.bool(forKey: "organizeInRunAll")
        renameFolderInRunAll = d.bool(forKey: "renameFolderInRunAll")
        libraryInRunAll = d.bool(forKey: "libraryInRunAll")
        moviesLibraryPath = d.string(forKey: "moviesLibraryPath") ?? ""
        tvLibraryPath = d.string(forKey: "tvLibraryPath") ?? ""
        serverKind = MediaServerKind(rawValue: d.string(forKey: "serverKind") ?? "") ?? .none
        serverURL = d.string(forKey: "serverURL") ?? ""
        serverToken = Keychain.get("mediaserver-token")
        previewRunAll = d.object(forKey: "previewRunAll") as? Bool ?? true
        cleanSubAds = d.object(forKey: "cleanSubAds") as? Bool ?? true
        subAdEdgesOnly = d.object(forKey: "subAdEdgesOnly") as? Bool ?? true
        ocrImageSubs = d.object(forKey: "ocrImageSubs") as? Bool ?? true
        preferTextSubs = d.object(forKey: "preferTextSubs") as? Bool ?? true
        downloadForVobSub = d.object(forKey: "downloadForVobSub") as? Bool ?? true
        subDownloadMode = d.string(forKey: "subDownloadMode") ?? (d.bool(forKey: "subsInRunAll") ? "ask" : "never")
        // Earlier builds turned this on for Pro chips, which have only one encoder: correct it once
        var twoAtOnce = d.object(forKey: "parallelTranscodes") as? Bool ?? AppModel.hasTwoMediaEngines
        if !d.bool(forKey: "parallelTranscodesChecked") {
            d.set(true, forKey: "parallelTranscodesChecked")
            if twoAtOnce && !AppModel.hasTwoMediaEngines { twoAtOnce = false; d.set(false, forKey: "parallelTranscodes") }
        }
        parallelTranscodes = twoAtOnce
        transcodeOriginal = d.string(forKey: "transcodeOriginal") ?? "same"
        tryThreeSubtitles = d.bool(forKey: "tryThreeSubtitles")
        onePerLanguageSubs = d.object(forKey: "onePerLanguageSubs") as? Bool ?? true
        dropUnreadableImageSubs = d.object(forKey: "dropUnreadableImageSubs") as? Bool ?? true
        convertExtrasToMP4 = d.object(forKey: "convertExtrasToMP4") as? Bool ?? true
        sortKey = SortKey(rawValue: d.string(forKey: "sortKey") ?? "") ?? .added
        sortAscending = d.object(forKey: "sortAscending") as? Bool ?? true
        notifyWhenDone = d.object(forKey: "notifyWhenDone") as? Bool ?? true
        soundWhenDone = d.object(forKey: "soundWhenDone") as? Bool ?? true
        defaultAudioLang = d.string(forKey: "defaultAudioLang") ?? "auto"
        dropCommentary = d.object(forKey: "dropCommentary") as? Bool ?? true
        autoSyncSubs = d.object(forKey: "autoSyncSubs") as? Bool ?? true
        subsInRunAll = d.bool(forKey: "subsInRunAll")
        sortExtrasInRunAll = d.object(forKey: "sortExtrasInRunAll") as? Bool ?? true
        parallelJobs = d.object(forKey: "parallelJobs") as? Bool ?? true
        multiVersionNaming = d.bool(forKey: "multiVersionNaming")
        menuBarProgress = d.object(forKey: "menuBarProgress") as? Bool ?? true
        watchFolderPath = d.string(forKey: "watchFolderPath") ?? ""
        watchEnabled = d.bool(forKey: "watchEnabled")
        watchInterval = d.object(forKey: "watchInterval") as? Int ?? 30
        watchSettle = d.object(forKey: "watchSettle") as? Int ?? 120
        watchMinSizeMB = d.object(forKey: "watchMinSizeMB") as? Int ?? 50
        watchCheckOpen = d.object(forKey: "watchCheckOpen") as? Bool ?? true
        watchVerifySFV = d.object(forKey: "watchVerifySFV") as? Bool ?? true
        watchVerifyEnd = d.object(forKey: "watchVerifyEnd") as? Bool ?? true
        watchVerifyPieces = d.object(forKey: "watchVerifyPieces") as? Bool ?? true
        manifestFolderPath = d.string(forKey: "manifestFolderPath") ?? ""
        watchRequireManifest = d.bool(forKey: "watchRequireManifest")
        watchAction = d.string(forKey: "watchAction") ?? "runAll"
        subAdPatterns = d.string(forKey: "subAdPatterns") ?? ""
        libraryTarget = LibraryTarget(rawValue: d.string(forKey: "libraryTarget") ?? "") ?? .universal
        useAIIdentify = d.object(forKey: "useAIIdentify") as? Bool ?? true
        tmdbKey = Keychain.get("tmdb")
        osKey = Keychain.get("opensubtitles")
        osUser = Keychain.get("opensubtitles-user")
        osPassword = Keychain.get("opensubtitles-password")
        tmdbLanguage = d.string(forKey: "tmdbLanguage") ?? "en-US"
        subLanguages = d.string(forKey: "subLanguages") ?? "en"
        keepAudioLangs = d.string(forKey: "keepAudioLangs") ?? "eng"
        keepSubLangs = d.string(forKey: "keepSubLangs") ?? "eng"
        keepUnknownSubs = d.object(forKey: "keepUnknownSubs") as? Bool ?? true
        searchSameAsKeep = d.object(forKey: "searchSameAsKeep") as? Bool ?? true
        let ff = d.string(forKey: "ffmpegPath") ?? ""
        ffmpegPath = FileManager.default.isExecutableFile(atPath: ff) ? ff : Shell.find("ffmpeg")
        let fp = d.string(forKey: "ffprobePath") ?? ""
        ffprobePath = FileManager.default.isExecutableFile(atPath: fp) ? fp : Shell.find("ffprobe")
        if let data = d.data(forKey: "remux"), let r = try? JSONDecoder().decode(RemuxSettings.self, from: data) {
            remux = r.options
        }
        // Transcode settings are kept, but the two "re-encode" boxes always start unticked
        if let data = d.data(forKey: "transcode"), var t = try? JSONDecoder().decode(TranscodeSettings.self, from: data) {
            t.video = false
            t.audio = false
            transcode = t
            // Saved by builds with per-hour sizing: write it back without those fields
            if let text = String(data: data, encoding: .utf8), text.contains("gbPerHour") || text.contains("sizeBasis"),
               let clean = try? JSONEncoder().encode(t) {
                d.set(clean, forKey: "transcode")
            }
        }
        // Settings from removed features (Simple/Advanced mode)
        for k in ["simpleMode"] where d.object(forKey: k) != nil { d.removeObject(forKey: k) }
        Children.stopLeftovers()
        Task { await refreshSubsQuota() }
        restartWatcher()
        Safety.cleanLeftovers()
        loadUndoHistory()
    }

    /// Re-reads every preset-able setting from UserDefaults (after a preset is applied). Keys and ffmpeg paths are untouched.
    func reloadSettings() {
        let d = UserDefaults.standard
        movieTemplate = AppModel.loadTemplate("movieTemplate") ?? Naming.defaultMovie
        tvTemplate = AppModel.loadTemplate("tvTemplate") ?? Naming.defaultTV
        useDots = d.bool(forKey: "useDots")
        renameSidecars = d.object(forKey: "renameSidecars") as? Bool ?? true
        setFinderIcon = d.object(forKey: "setFinderIcon") as? Bool ?? true
        artAfterRename = d.object(forKey: "artAfterRename") as? Bool ?? true
        cleanupInRunAll = d.object(forKey: "cleanupInRunAll") as? Bool ?? true
        sweepLeftovers = d.object(forKey: "sweepLeftovers") as? Bool ?? true
        trashBrokenTwins = d.object(forKey: "trashBrokenTwins") as? Bool ?? true
        flatExtras = d.string(forKey: "flatExtras") ?? "hide"
        embedSidecarSubs = d.object(forKey: "embedSidecarSubs") as? Bool ?? true
        trashEmbeddedSubs = d.object(forKey: "trashEmbeddedSubs") as? Bool ?? true
        let organize = d.bool(forKey: "organizeInRunAll"), moveUp = d.bool(forKey: "moveOutOfFolder")
        organizeInRunAll = organize
        moveOutOfFolder = moveUp && !organize
        renameFolderInRunAll = d.bool(forKey: "renameFolderInRunAll")
        libraryInRunAll = d.bool(forKey: "libraryInRunAll")
        moviesLibraryPath = d.string(forKey: "moviesLibraryPath") ?? ""
        tvLibraryPath = d.string(forKey: "tvLibraryPath") ?? ""
        serverKind = MediaServerKind(rawValue: d.string(forKey: "serverKind") ?? "") ?? .none
        serverURL = d.string(forKey: "serverURL") ?? ""
        previewRunAll = d.object(forKey: "previewRunAll") as? Bool ?? true
        cleanSubAds = d.object(forKey: "cleanSubAds") as? Bool ?? true
        subAdEdgesOnly = d.object(forKey: "subAdEdgesOnly") as? Bool ?? true
        ocrImageSubs = d.object(forKey: "ocrImageSubs") as? Bool ?? true
        preferTextSubs = d.object(forKey: "preferTextSubs") as? Bool ?? true
        downloadForVobSub = d.object(forKey: "downloadForVobSub") as? Bool ?? true
        subDownloadMode = d.string(forKey: "subDownloadMode") ?? (d.bool(forKey: "subsInRunAll") ? "ask" : "never")
        parallelTranscodes = d.object(forKey: "parallelTranscodes") as? Bool ?? AppModel.hasTwoMediaEngines
        transcodeOriginal = d.string(forKey: "transcodeOriginal") ?? "same"
        tryThreeSubtitles = d.bool(forKey: "tryThreeSubtitles")
        onePerLanguageSubs = d.object(forKey: "onePerLanguageSubs") as? Bool ?? true
        dropUnreadableImageSubs = d.object(forKey: "dropUnreadableImageSubs") as? Bool ?? true
        convertExtrasToMP4 = d.object(forKey: "convertExtrasToMP4") as? Bool ?? true
        sortKey = SortKey(rawValue: d.string(forKey: "sortKey") ?? "") ?? .added
        sortAscending = d.object(forKey: "sortAscending") as? Bool ?? true
        notifyWhenDone = d.object(forKey: "notifyWhenDone") as? Bool ?? true
        soundWhenDone = d.object(forKey: "soundWhenDone") as? Bool ?? true
        defaultAudioLang = d.string(forKey: "defaultAudioLang") ?? "auto"
        dropCommentary = d.object(forKey: "dropCommentary") as? Bool ?? true
        autoSyncSubs = d.object(forKey: "autoSyncSubs") as? Bool ?? true
        subsInRunAll = d.bool(forKey: "subsInRunAll")
        sortExtrasInRunAll = d.object(forKey: "sortExtrasInRunAll") as? Bool ?? true
        parallelJobs = d.object(forKey: "parallelJobs") as? Bool ?? true
        multiVersionNaming = d.bool(forKey: "multiVersionNaming")
        menuBarProgress = d.object(forKey: "menuBarProgress") as? Bool ?? true
        watchFolderPath = d.string(forKey: "watchFolderPath") ?? ""
        watchEnabled = d.bool(forKey: "watchEnabled")
        watchInterval = d.object(forKey: "watchInterval") as? Int ?? 30
        watchSettle = d.object(forKey: "watchSettle") as? Int ?? 120
        watchMinSizeMB = d.object(forKey: "watchMinSizeMB") as? Int ?? 50
        watchCheckOpen = d.object(forKey: "watchCheckOpen") as? Bool ?? true
        watchVerifySFV = d.object(forKey: "watchVerifySFV") as? Bool ?? true
        watchVerifyEnd = d.object(forKey: "watchVerifyEnd") as? Bool ?? true
        watchVerifyPieces = d.object(forKey: "watchVerifyPieces") as? Bool ?? true
        manifestFolderPath = d.string(forKey: "manifestFolderPath") ?? ""
        watchRequireManifest = d.bool(forKey: "watchRequireManifest")
        watchAction = d.string(forKey: "watchAction") ?? "runAll"
        subAdPatterns = d.string(forKey: "subAdPatterns") ?? ""
        useAIIdentify = d.object(forKey: "useAIIdentify") as? Bool ?? true
        tmdbLanguage = d.string(forKey: "tmdbLanguage") ?? "en-US"
        subLanguages = d.string(forKey: "subLanguages") ?? "en"
        keepAudioLangs = d.string(forKey: "keepAudioLangs") ?? "eng"
        keepSubLangs = d.string(forKey: "keepSubLangs") ?? "eng"
        keepUnknownSubs = d.object(forKey: "keepUnknownSubs") as? Bool ?? true
        searchSameAsKeep = d.object(forKey: "searchSameAsKeep") as? Bool ?? true
        // The target's didSet sets the container, so the saved remux options and art choices go after it
        let remuxData = d.data(forKey: "remux")
        let poster = PosterFileStyle(rawValue: d.string(forKey: "posterFile") ?? "") ?? .none
        let nfo = d.bool(forKey: "writeNFO")
        libraryTarget = LibraryTarget(rawValue: d.string(forKey: "libraryTarget") ?? "") ?? .universal
        if let data = remuxData, let r = try? JSONDecoder().decode(RemuxSettings.self, from: data) {
            remux = r.options
        } else {
            remux = RemuxOptions()
        }
        posterFile = poster
        writeNFO = nfo
        // A preset can carry ticked "re-encode" boxes; this is the one place they come back on
        if let data = d.data(forKey: "transcode"), let t = try? JSONDecoder().decode(TranscodeSettings.self, from: data) {
            transcode = t
        } else {
            transcode = TranscodeSettings()
        }
        recomputeNames()
    }

    // MARK: Persistence

    private static func loadTemplate(_ key: String) -> [TemplatePart]? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([TemplatePart].self, from: data)
    }

    private func saveTemplate(_ t: [TemplatePart], _ key: String) {
        if let data = try? JSONEncoder().encode(t) { defaults.set(data, forKey: key) }
    }

    private func saveRemux() {
        if let data = try? JSONEncoder().encode(RemuxSettings(remux)) { defaults.set(data, forKey: "remux") }
    }

    // MARK: Helpers

    /// "1.4 (build 20261231.0630)"; the build number is the date and time build.sh ran
    nonisolated static var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (build \(b))"
    }

    var ffmpegFound: Bool { FileManager.default.isExecutableFile(atPath: ffmpegPath) }
    var targets: [UUID] {
        // What's shown, in the order shown; with a selection, only the selected files that are shown
        let shown = visibleItems.map(\.id)
        return selection.isEmpty ? shown : shown.filter { selection.contains($0) }
    }
    var selectedItem: MediaItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return items.first { $0.id == id }
    }

    func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    func update(_ id: UUID, _ change: (inout MediaItem) -> Void) {
        guard let i = index(id) else { return }
        change(&items[i])
    }

    /// Languages sent to OpenSubtitles: the ones to keep (as 2-letter codes) unless "Same as languages to keep" is off.
    /// "Keep all" or "none" can't be searched for, so those fall back to the search list.
    var searchLanguages: String {
        guard searchSameAsKeep, keepSubLangs.lowercased() != "none" else { return subLanguages }
        var codes: [String] = []
        for c in list(keepSubLangs) where c != "und" {
            if let t = twoLetter(c), !codes.contains(t) { codes.append(t) }
        }
        return codes.isEmpty ? subLanguages : codes.joined(separator: ",")
    }

    var searchFallsBack: Bool {
        searchSameAsKeep && (keepSubLangs.lowercased() == "none" || list(keepSubLangs).filter { $0 != "und" }.compactMap(twoLetter).isEmpty)
    }

    func list(_ s: String) -> [String] {
        // Commas, spaces or semicolons; names, 2-letter and alternate codes all become the 3-letter code files use
        s.split(whereSeparator: { ",; ".contains($0) }).map { threeLetter(String($0)) }.filter { !$0.isEmpty }
    }

    // MARK: Adding files

    func pickFiles() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    func add(_ urls: [URL]) {
        var found: [URL] = []
        let fm = FileManager.default
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                found += AppModel.videos(in: u)
            } else if videoExtensions.contains(u.pathExtension.lowercased()) {
                found.append(u)
            }
        }
        let existing = Set(items.map(\.url.path))
        // Extras (featurettes, deleted scenes, trailers…) stay with their movie instead of being listed as movies
        var fresh = found.filter { !existing.contains($0.path) && !AppModel.isSample($0) && !Extras.isExtra($0) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        // iCloud Drive files that are only in the cloud would be downloaded (or fail) mid-job
        let cloudOnly = fresh.filter { Safety.isCloudOnly($0) }
        fresh.removeAll { Safety.isCloudOnly($0) }
        if !cloudOnly.isEmpty {
            pendingNote = "\(cloudOnly.count) file(s) skipped: they're only in iCloud. Right-click > Download Now in Finder, then add them again."
            AppLog.write("Skipped iCloud-only files: " + cloudOnly.map(\.lastPathComponent).joined(separator: ", "))
        }
        guard !fresh.isEmpty else { status = cloudOnly.isEmpty ? "No new video files found." : (pendingNote ?? ""); pendingNote = nil; return }

        var newIDs: [UUID] = []
        for u in fresh {
            var item = MediaItem(url: u, parsed: FilenameParser.parse(u))
            item.originalName = u.lastPathComponent
            item.externalSubs = AppModel.sidecarSubs(for: u)
            newIDs.append(item.id)
            items.append(item)
        }
        recomputeNames()
        status = "Added \(fresh.count) files. Reading track info…"
        let probePath = ffprobePath
        Task { @MainActor in
            // Up to 4 files read at once, so big libraries don't take forever (and don't swamp a NAS)
            var done = 0
            let jobs: [(UUID, URL)] = newIDs.compactMap { id in items.first(where: { $0.id == id }).map { (id, $0.url) } }
            await withTaskGroup(of: (UUID, MediaInfo?).self) { group in
                var next = 0
                while next < min(4, jobs.count) {
                    let job = jobs[next]; next += 1
                    group.addTask { (job.0, await Probe.run(ffprobe: probePath, url: job.1)) }
                }
                while let result = await group.next() {
                    let (id, info) = result
                    update(id) { $0.info = info }
                    done += 1
                    if jobs.count > 20 && done % 10 == 0 { status = "Reading track info… \(done) of \(jobs.count)" }
                    if next < jobs.count {
                        let job = jobs[next]; next += 1
                        group.addTask { (job.0, await Probe.run(ffprobe: probePath, url: job.1)) }
                    }
                }
            }
            recomputeNames()
            var msg = "Added \(fresh.count) files. Click Identify to look them up."
            if let note = pendingNote { msg += " " + note; pendingNote = nil }
            status = msg
        }
    }

    nonisolated static func videos(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        while let u = e.nextObject() as? URL {
            // Marquee's own set-aside folder on drives without a Trash
            if Safety.trashFolderNames.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            if videoExtensions.contains(u.pathExtension.lowercased()) { out.append(u) }
        }
        return out
    }

    nonisolated static func isSample(_ u: URL) -> Bool {
        let n = u.deletingPathExtension().lastPathComponent.lowercased()
        guard n.contains("sample") || n.contains("trailer") else { return false }
        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return size < 400_000_000
    }

    /// "Movie (2019).en.srt" style files next to the video
    nonisolated static func sidecarSubs(for video: URL) -> [ExternalSub] {
        Sidecars.find(for: video)
    }

    /// Re-scans the subtitle files beside a video but keeps each file's tick as the user left it, following the
    /// file through renames/moves (by old→new path, else by file name). Only files new to the list get the defaults.
    nonisolated static func refreshedSidecars(old: [ExternalSub], for video: URL,
                                              moves: [(from: String, to: String)] = [], forceOff: Set<String> = []) -> [ExternalSub] {
        var byPath: [String: Bool] = [:]
        var byName: [String: Bool] = [:]
        for e in old {
            byPath[e.path] = e.include
            byName[(e.path as NSString).lastPathComponent] = e.include
        }
        for m in moves { if let v = byPath[m.from] { byPath[m.to] = v } }
        return Sidecars.find(for: video).map { found in
            var s = found
            if let v = byPath[s.path] ?? byName[(s.path as NSString).lastPathComponent] { s.include = v }
            if forceOff.contains(s.path) { s.include = false }
            return s
        }
    }

    /// Set by Actions > Change Match; ContentView opens the match sheet for it
    @Published var matchRequest: UUID?
    /// Set by Choose Poster…; ContentView opens the poster picker for it
    @Published var posterRequest: UUID?

    func reveal(_ ids: Set<UUID>? = nil) {
        let set = ids ?? Set(targets)
        let urls = items.filter { set.contains($0.id) }.map(\.url)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        beginUndo(ids.count == 1 ? "Remove from List" : "Remove \(ids.count) Files from List", keepWithoutFiles: true)
        defer { endUndo() }
        // Deselect first so the list never holds a selection for rows that are gone
        selection.subtract(ids)
        items.removeAll { ids.contains($0.id) }
    }

    func clearAll() {
        guard !items.isEmpty else { return }
        beginUndo("Clear List", keepWithoutFiles: true)
        defer { endUndo() }
        items = []
        selection = []
        status = "Cleared the list. Edit > Undo brings it back."
    }

    // MARK: Naming

    func recomputeNames() {
        for i in items.indices {
            let template = items[i].isEpisode ? tvTemplate : movieTemplate
            let base = Naming.render(template, for: items[i], dots: useDots)
            items[i].newName = base.isEmpty ? items[i].fileName : base + "." + items[i].ext
        }
    }

    func applyPreset(_ p: NamingPreset) {
        movieTemplate = p.movie
        tvTemplate = p.tv
    }

    // MARK: Identify

    func identify() {
        let ids = targets
        guard !ids.isEmpty else { return }
        busy = true
        cancelRequested = false
        beginUndo("Identify", keepWithoutFiles: true)
        Task {
            _ = await identifyItems(ids)
            endUndo()
            busy = false
        }
    }

    /// Looks up each file on TMDB. Returns false if lookups couldn't run at all (no key) or were stopped.
    @discardableResult
    func identifyItems(_ ids: [UUID]) async -> Bool {
        status = "Looking up \(ids.count) files…"
        await tmdb.configure(key: tmdbKey, language: tmdbLanguage)
        var found = 0
        var fatal = false
        for id in ids {
            if cancelRequested { break }
            guard let item = items.first(where: { $0.id == id }) else { continue }
            let ai = useAIIdentify && AIGuess.isAvailable
            if item.parsed.title.isEmpty && !ai {
                update(id) { $0.status = .notFound }
                continue
            }
            update(id) { $0.status = .working("Searching…") }
            // Shows already matched in this list (e.g. other episodes in the folder) get a head start
            let known = items.compactMap(\.match)
            do {
                if let r = try await SmartMatch.identify(url: item.url, parsed: item.parsed, tmdb: tmdb, tvmaze: tvmaze,
                                                         known: known, useAI: ai) {
                    update(id) {
                        if r.match.kind == .tv {
                            $0.parsed.season = r.season
                            $0.parsed.episodes = r.episodes
                        }
                    }
                    try await applyMatch(r.match, to: id)
                    update(id) { $0.matchNote = r.note }
                    if !r.note.isEmpty { update(id) { $0.status = .done("Matched, " + r.note) } }
                    found += 1
                } else {
                    update(id) { $0.status = .notFound }
                }
            } catch {
                let f = Failure(step: "Identify", summary: "The TMDB lookup didn't go through.",
                                advice: "Check your internet connection and your TMDB key in Settings (Cmd+,), then Identify again.",
                                detail: error.localizedDescription)
                AppLog.write("Identify FAILED \(item.fileName): \(error.localizedDescription)")
                update(id) { $0.status = .error(error.localizedDescription); $0.failure = f }
                if case APIError.noKey(let msg) = error { status = msg; fatal = true; break }
            }
        }
        recomputeNames()
        if fatal { return false }
        status = cancelRequested ? "Stopped." : "Matched \(found) of \(ids.count). Check the New Name column, then Rename."
        return !cancelRequested
    }

    func applyMatch(_ m: Match, to id: UUID) async throws {
        var titles: [String] = []
        var overview = ""
        var seasonPoster: String?
        var still: String?
        if m.kind == .tv, let item = items.first(where: { $0.id == id }), let season = item.parsed.season {
            // A season TMDB doesn't have (episode kept with the file's own numbering) just has no titles
            let info = (try? await tmdb.season(show: m.tmdbID, season: season)) ?? SeasonInfo()
            let eps = item.parsed.episodes.compactMap { info.episodes[$0] }
            // TMDB's placeholder names ("Episode 9") give way to the name in the file ("[24hr enduro]")
            let hint = item.parsed.episodeHint
            titles = item.parsed.episodes.map { e in
                let name = info.episodes[e]?.name ?? ""
                let placeholder = name.isEmpty || name.range(of: #"^Episode \d+$"#, options: .regularExpression) != nil
                return placeholder && item.parsed.episodes.count == 1 && hint.count >= 3 ? hint : name
            }
            overview = eps.map(\.overview).filter { !$0.isEmpty }.joined(separator: "\n\n")
            seasonPoster = info.posterPath
            still = eps.first?.stillPath
        }
        update(id) {
            if $0.match?.tmdbID != m.tmdbID || $0.match?.kind != m.kind { $0.customPosterPath = nil }
            $0.match = m
            $0.episodeTitles = titles
            $0.episodeOverview = overview
            $0.seasonPosterPath = seasonPoster
            $0.episodeStillPath = still
            $0.status = .matched
        }
    }

    func chooseMatch(_ m: Match, for id: UUID) {
        beginUndo("Change Match", keepWithoutFiles: true)
        Task {
            defer { endUndo() }
            await tmdb.configure(key: tmdbKey, language: tmdbLanguage)
            do {
                try await applyMatch(m, to: id)
            } catch {
                update(id) { $0.status = .error(error.localizedDescription) }
            }
            recomputeNames()
        }
    }

    func searchTMDB(_ kind: MatchKind, query: String, year: Int?) async -> Result<[Match], Error> {
        await tmdb.configure(key: tmdbKey, language: tmdbLanguage)
        do { return .success(try await tmdb.search(kind, query: query, year: year)) } catch { return .failure(error) }
    }

    func setEpisode(for id: UUID, season: Int?, episodes: [Int]) {
        update(id) {
            $0.parsed.season = season
            $0.parsed.episodes = episodes
        }
        recomputeNames()
    }

    // MARK: Rename

    func rename() {
        beginUndo("Rename")
        rename(targets, autoArtwork: true)
        endUndo()
    }

    @discardableResult
    private func rename(_ ids: [UUID], autoArtwork: Bool) -> Int {
        let fm = FileManager.default
        var log: [RenameRecord] = []
        var errors = 0
        defer { for r in log { record(.moved(from: r.from, to: r.to)) } }
        for id in ids {
            guard let item = items.first(where: { $0.id == id }), item.newName != item.fileName, !item.newName.isEmpty else { continue }
            let src = item.url
            let dest = src.deletingLastPathComponent().appendingPathComponent(item.newName)
            do {
                try AppModel.move(src, to: dest)
                log.append(RenameRecord(from: src, to: dest))
                var subMoves: [RenameRecord] = []
                if renameSidecars {
                    subMoves = AppModel.renameSidecars(oldBase: src.deletingPathExtension().lastPathComponent,
                                                       newBase: dest.deletingPathExtension().lastPathComponent,
                                                       in: src.deletingLastPathComponent())
                    log += subMoves
                }
                let before = item.externalSubs
                update(id) {
                    $0.url = dest
                    $0.status = .renamed
                    $0.externalSubs = AppModel.refreshedSidecars(old: before, for: dest,
                                                                 moves: subMoves.map { (from: $0.from.path, to: $0.to.path) })
                }
                tidySidecars(id)
            } catch {
                errors += 1
                let exists = fm.fileExists(atPath: dest.path)
                let f = Failure(step: "Rename",
                                summary: exists ? "Another file already has the new name, so nothing was overwritten." : "macOS refused the rename.",
                                advice: exists ? "Check whether it's a duplicate copy of the same title; remove one, or change the naming template." : "Check the folder is writable and the file isn't open in another app.",
                                detail: error.localizedDescription)
                AppLog.write("Rename FAILED \(item.fileName) -> \(item.newName): \(error.localizedDescription)")
                update(id) { $0.status = .error(exists ? "A file with that name exists" : error.localizedDescription); $0.failure = f }
            }
        }
        recomputeNames()
        let videos = log.filter { videoExtensions.contains($0.to.pathExtension.lowercased()) }.count
        status = "Renamed \(videos) files" + (errors > 0 ? ", \(errors) failed." : ".")
        if autoArtwork && artAfterRename && videos > 0 { applyArtwork() }
        return videos
    }

    nonisolated static func move(_ src: URL, to dest: URL) throws {
        let fm = FileManager.default
        if src.path == dest.path { return }
        if src.path.lowercased() == dest.path.lowercased() {
            // Case-only change on a case-insensitive disk: go through a temporary name
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".marquee-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: tmp)
            try fm.moveItem(at: tmp, to: dest)
            return
        }
        if fm.fileExists(atPath: dest.path) {
            throw NSError(domain: appName, code: 1, userInfo: [NSLocalizedDescriptionKey: "A file with that name exists"])
        }
        try fm.moveItem(at: src, to: dest)
    }

    nonisolated static func renameSidecars(oldBase: String, newBase: String, in dir: URL) -> [RenameRecord] {
        let exts = ["srt", "ass", "ssa", "vtt", "sub", "idx", "sup", "nfo", "jpg", "png"]
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [RenameRecord] = []
        for n in names where n.hasPrefix(oldBase + ".") {
            let rest = String(n.dropFirst(oldBase.count))   // ".en.srt"
            guard let ext = rest.split(separator: ".").last, exts.contains(ext.lowercased()) else { continue }
            let src = dir.appendingPathComponent(n)
            let dest = dir.appendingPathComponent(newBase + rest)
            if (try? move(src, to: dest)) != nil { out.append(RenameRecord(from: src, to: dest)) }
        }
        for suffix in ["-poster.jpg", "-thumb.jpg", "-fanart.jpg"] where names.contains(oldBase + suffix) {
            let src = dir.appendingPathComponent(oldBase + suffix)
            let dest = dir.appendingPathComponent(newBase + suffix)
            if (try? move(src, to: dest)) != nil { out.append(RenameRecord(from: src, to: dest)) }
        }
        return out
    }

    // MARK: Tracks

    func trackSelection(for item: MediaItem) -> Set<Int> {
        if let s = item.trackSelection { return s }
        guard let info = item.info else { return [] }
        // Text subtitle files beside the video count as that language being covered
        let sidecarText = Set(item.externalSubs.filter { e in
            !e.forced && e.include && e.isText
        }.map { threeLetter($0.language) })
        return Remuxer.defaultSelection(info, audioLangs: list(keepAudioLangs), subLangs: list(keepSubLangs), dropCommentary: dropCommentary,
                                        onePerLanguage: onePerLanguageSubs, preferText: preferTextSubs, textElsewhere: sidecarText,
                                        keepUnknown: keepUnknownSubs)
    }

    func toggleTrack(_ index: Int, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        var s = trackSelection(for: item)
        if s.contains(index) {
            s.remove(index)
            update(id) { $0.trackSelection = s }
            return
        }
        s.insert(index)
        // One per language: ticking a subtitle unticks the others in that language (forced counted apart)
        var untickSidecars: (lang: String, forced: Bool)?
        if onePerLanguageSubs, let t = item.info?.streams.first(where: { $0.index == index }), t.type == "subtitle" {
            let lang = threeLetter(t.language)
            for o in item.info?.streams ?? [] where o.type == "subtitle" && o.index != index
                && threeLetter(o.language) == lang && o.isForced == t.isForced {
                s.remove(o.index)
            }
            untickSidecars = (lang, t.isForced)
        }
        update(id) {
            $0.trackSelection = s
            if let u = untickSidecars {
                for j in $0.externalSubs.indices where threeLetter($0.externalSubs[j].language) == u.lang && $0.externalSubs[j].forced == u.forced {
                    $0.externalSubs[j].include = false
                }
            }
        }
    }

    func resetTracks(for id: UUID) {
        update(id) { $0.trackSelection = nil }
    }

    func toggleExternal(_ path: String, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              let e = item.externalSubs.first(where: { $0.path == path }) else { return }
        var sel = trackSelection(for: item)
        let turningOn = !e.include
        let lang = threeLetter(e.language)
        if turningOn && onePerLanguageSubs {
            // One per language: this file replaces the ticked tracks and files in the same language
            for o in item.info?.streams ?? [] where o.type == "subtitle" && threeLetter(o.language) == lang && o.isForced == e.forced {
                sel.remove(o.index)
            }
        }
        update(id) {
            for j in $0.externalSubs.indices {
                let x = $0.externalSubs[j]
                if x.path == path { $0.externalSubs[j].include = turningOn }
                else if turningOn && onePerLanguageSubs && threeLetter(x.language) == lang && x.forced == e.forced {
                    $0.externalSubs[j].include = false
                }
            }
            if turningOn && onePerLanguageSubs { $0.trackSelection = sel }
        }
    }

    // MARK: Artwork and descriptions

    /// Finder icon, optional poster file and .nfo for every matched target
    /// Files without a TMDB match yet are identified first, so the button always does something.
    func applyArtwork(_ only: [UUID]? = nil) {
        let all = only ?? targets
        guard !all.isEmpty else { return }
        busy = true
        cancelRequested = false
        beginUndo("Add Artwork")
        Task {
            defer { busy = false; endUndo() }
            let unmatched = all.filter { id in items.first { $0.id == id }?.match == nil }
            if !unmatched.isEmpty {
                guard await identifyItems(unmatched) else { return }
            }
            let ids = all.filter { id in items.first { $0.id == id }?.match != nil }
            guard !ids.isEmpty else { status = "No TMDB matches, so there's no artwork to add. Double-click a file to pick its match."; return }
            await artworkItems(ids)
        }
    }

    private func artworkItems(_ ids: [UUID]) async {
            var done = 0, failed = 0
            for id in ids {
                if cancelRequested { break }
                guard let item = items.first(where: { $0.id == id }) else { continue }
                update(id) { $0.status = .working("Getting artwork…") }
                do {
                    var notes: [String] = []
                    var iconFailed = false
                    if let path = item.posterPath {
                        let poster = try await Artwork.image(path)
                        if setFinderIcon && !Transfer.keepsFinderIcons(item.url) {
                            notes.append("no icon (\(Transfer.volumeFormat(item.url)) drive can't store one)")
                        } else if setFinderIcon {
                            if let img = NSImage(contentsOf: poster), setIconRecorded(Artwork.squareIcon(from: img), for: item.url) {
                                notes.append("icon")
                                update(id) { $0.iconVersion += 1 }
                            } else {
                                iconFailed = true
                            }
                        }
                        let dests = Artwork.sidecarURLs(for: item.url, style: posterFile, isEpisode: item.isEpisode)
                        if !dests.isEmpty {
                            // Episodes get their 16:9 still for Kodi thumbs / Plex episode images when there is one
                            var source = poster
                            if item.isEpisode, let still = item.episodeStillPath {
                                source = (try? await Artwork.image(still)) ?? poster
                            }
                            for dest in dests {
                                prepareToWrite(dest)
                                try FileManager.default.copyItem(at: source, to: dest)
                                record(.created(dest))
                            }
                            notes.append("image file")
                        }
                    }
                    if writeNFO {
                        let nfo = item.url.deletingPathExtension().appendingPathExtension("nfo")
                        prepareToWrite(nfo)
                        try Artwork.nfo(for: item).write(to: nfo, atomically: true, encoding: .utf8)
                        record(.created(nfo))
                        notes.append(".nfo")
                    }
                    if iconFailed && notes.isEmpty {
                        let f = Failure(step: "Artwork",
                                        summary: "macOS wouldn't save a custom icon on this file.",
                                        advice: "Drives formatted as exFAT/FAT and many network shares (NAS/SMB) can't store Finder icons. Plex and Kodi still use the image file or the art embedded by Remux.",
                                        detail: item.url.path)
                        update(id) { $0.status = .error("Couldn't set the icon (the drive may not support custom icons)"); $0.failure = f }
                        failed += 1
                        continue
                    }
                    var msg = notes.isEmpty ? "No poster on TMDB" : "Added " + notes.joined(separator: ", ")
                    if iconFailed { msg += " (icon couldn't be set)" }
                    if item.posterPath != nil && !setFinderIcon && notes.isEmpty { msg = "Nothing to do: Finder icons are off in Info & Art" }
                    update(id) { $0.status = .done(msg) }
                    done += 1
                } catch {
                    let f = Failure(step: "Artwork", summary: "The poster couldn't be downloaded or saved.",
                                    advice: "Check your internet connection and that the folder is writable, then try Artwork again.",
                                    detail: error.localizedDescription)
                    AppLog.write("Artwork FAILED \(item.fileName): \(error.localizedDescription)")
                    update(id) { $0.status = .error("Artwork: \(error.localizedDescription)"); $0.failure = f }
                    failed += 1
                }
            }
            status = cancelRequested ? "Stopped." : "Artwork added to \(done) files" + (failed > 0 ? ", \(failed) failed." : ".")
    }

    // MARK: Logs

    /// Writes a troubleshooting report (system, tools, settings without keys, every file's state and analysis,
    /// recent log lines) to ~/Library/Logs/Marquee/Reports and shows it in Finder.
    func generateReport(_ only: Set<UUID>? = nil) {
        let chosen = only.map { ids in items.filter { ids.contains($0.id) } } ?? items
        let ffmpeg = ffmpegPath, ffprobe = ffprobePath
        status = "Writing log report…"
        Task {
            let ffv = ffmpeg.isEmpty ? "not found" : (String(decoding: (await Shell.run(ffmpeg, ["-version"])).stdout, as: UTF8.self)
                .split(separator: "\n").first.map(String.init) ?? "?")
            var r = "MARQUEE LOG REPORT\n"
            r += "Generated: \(Date())\n"
            r += "App version: \(AppModel.versionString)\n"
            r += "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
            r += "ffmpeg: \(ffmpeg) — \(ffv)\nffprobe: \(ffprobe.isEmpty ? "not found" : ffprobe)\n"
            r += "Apple Intelligence: \(AIGuess.statusText)\n\n"
            r += "SETTINGS (API keys and passwords are never included)\n"
            r += "  TMDB key set: \(!tmdbKey.isEmpty), OpenSubtitles key set: \(!osKey.isEmpty), language: \(tmdbLanguage)\n"
            r += "  Output: \(remux.container), compat audio: \(remux.addCompatAudio), strip metadata: \(remux.cleanMetadata), "
            r += "embed poster: \(remux.embedPoster), embed subs: \(embedSidecarSubs), trash embedded subs: \(trashEmbeddedSubs)\n"
            r += "  Trash MKVs: \(remux.trashMKV), trash any original: \(remux.trashOriginal), cleanup in Run All: \(cleanupInRunAll), move up out of folder: \(moveOutOfFolder), organize in Run All: \(organizeInRunAll), library target: \(libraryTarget.rawValue)\n"
            r += "  Rename folders in Run All: \(renameFolderInRunAll), library in Run All: \(libraryInRunAll), movies library set: \(!moviesLibraryPath.isEmpty), TV library set: \(!tvLibraryPath.isEmpty)\n"
            r += "  Keep audio: \(keepAudioLangs), keep subs: \(keepSubLangs)\n"
            r += "  Default audio: \(defaultAudioLang), drop commentary: \(dropCommentary), OCR PGS: \(ocrImageSubs), text over picture subs: \(preferTextSubs) (downloads: \(subDownloadMode), try 3: \(tryThreeSubtitles)), one per language: \(onePerLanguageSubs), drop unreadable picture subs: \(dropUnreadableImageSubs), convert extras: \(convertExtrasToMP4), auto-sync subs: \(autoSyncSubs), sort: \(sortKey.rawValue)\n\n"
            r += "FILES (\(chosen.count))\n"
            for it in chosen {
                r += "\n• \(it.url.path)\n"
                r += "  Status: \(it.status.label.isEmpty ? "new" : it.status.label)\n"
                r += "  Parsed: title=\"\(it.parsed.title)\" year=\(it.parsed.year.map(String.init) ?? "-") S=\(it.parsed.season.map(String.init) ?? "-") E=\(it.parsed.episodes.map(String.init).joined(separator: ","))\(it.parsed.episodeHint.isEmpty ? "" : " hint=\"\(it.parsed.episodeHint)\"")\n"
                r += "  Match: \(it.match.map { "\($0.kind.rawValue) \($0.title) (\($0.year.map(String.init) ?? "?")) tmdb:\($0.tmdbID)" } ?? "none")\n"
                r += "  New name: \(it.newName)\n"
                if let i = it.info {
                    r += "  Container: \(i.formatName), \(Fmt.bytes(i.size)), \(Fmt.duration(i.duration)), \(Fmt.bitrate(i.bitRate)), chapters \(i.chapters)\n"
                    for s in i.streams {
                        r += "    #\(s.index) \(s.type) \(s.codec)\(s.profile.isEmpty ? "" : " (\(s.profile))") lang=\(s.language)"
                        if s.type == "video" { r += " \(s.width)x\(s.height) \(s.aspect) \(String(format: "%.3f", s.frameRate))fps \(s.bitDepth)bit \(s.hdr)" }
                        if s.type == "audio" { r += " \(s.channelLayout.isEmpty ? "\(s.channels)ch" : s.channelLayout) \(s.sampleRate)Hz" }
                        if s.isDefault { r += " default" }
                        if s.isForced { r += " forced" }
                        r += "\n"
                    }
                } else {
                    r += "  No ffprobe data\n"
                }
                for s in it.externalSubs {
                    r += "    sidecar \(s.path) lang=\(s.language)\(s.forced ? " forced" : "")\(s.sdh ? " sdh" : "") include=\(s.include)\n"
                }
                if let f = it.failure {
                    r += "  LAST FAILURE (\(f.step)): \(f.summary)\n  Advice: \(f.advice)\n  Detail:\n"
                    r += f.detail.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n") + "\n"
                }
            }
            r += "\n\nRECENT LOG (last 400 lines)\n" + AppLog.tail(400) + "\n"
            if UserDefaults.standard.bool(forKey: "hideNamesInReports") {
                let paths = chosen.flatMap { [$0.url] + $0.externalSubs.map { URL(fileURLWithPath: $0.path) } }
                r = Safety.anonymize(r, paths: paths)
                r = r.replacingOccurrences(of: #"(?m)^  (Parsed|Match|New name): .*$"#, with: "  $1: [hidden]", options: .regularExpression)
            }

            let dir = AppLog.folder.appendingPathComponent("Reports", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
            let url = dir.appendingPathComponent("\(appName)-Report-\(f.string(from: Date())).txt")
            do {
                try r.write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                status = "Log report saved: \(url.lastPathComponent)"
            } catch {
                status = "Couldn't write the log report: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Junk cleanup

    /// Toolbar button: shows what will go to the Trash and asks first
    func cleanUp() {
        let videos = targets.compactMap { id in items.first { $0.id == id }?.url }
        guard !videos.isEmpty else { return }
        busy = true
        status = "Looking for junk files…"
        Task {
            let plan = await Task.detached { Cleanup.plan(for: videos) }.value
            busy = false
            guard !plan.trash.isEmpty else {
                status = "No junk files found." + skippedNote(plan)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Move \(plan.trash.count) junk item(s) to the Trash?"
            var list = plan.trash.prefix(15).map { "• " + $0.lastPathComponent }.joined(separator: "\n")
            if plan.trash.count > 15 { list += "\n…and \(plan.trash.count - 15) more" }
            alert.informativeText = list + "\n\nVideos, subtitles, audio tracks and Plex/Kodi artwork are kept. You can put items back from the Trash."
            if !plan.skipped.isEmpty {
                alert.informativeText += "\n\nLeft alone: " + plan.skipped.prefix(3)
                    .map { "\($0.folder.lastPathComponent) (\($0.reason))" }.joined(separator: ", ")
            }
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { status = "Cleanup cancelled."; return }
            beginUndo("Clean Up")
            let n = trash(plan.trash)
            endUndo()
            AppLog.write("Clean Up trashed \(n): " + plan.trash.map(\.path).joined(separator: ", "))
            status = "Moved \(n) junk item(s) to the Trash." + skippedNote(plan)
        }
    }

    /// Used by Run All: no prompt, everything goes to the Trash. Returns how many items were trashed.
    private func cleanupItems(_ ids: [UUID]) async -> Int {
        let videos = ids.compactMap { id in items.first { $0.id == id }?.url }
        let plan = await Task.detached { Cleanup.plan(for: videos) }.value
        if !plan.trash.isEmpty { AppLog.write("Run All cleanup trashed: " + plan.trash.map(\.path).joined(separator: ", ")) }
        for s in plan.skipped { AppLog.write("Cleanup skipped \(s.folder.path): \(s.reason)") }
        return trash(plan.trash)
    }

    private func trash(_ urls: [URL]) -> Int {
        var n = 0
        var freed: Int64 = 0
        for u in urls {
            let size = AppModel.diskSize(u)
            if tryTrashRecorded(u) { n += 1; freed += size }
        }
        noteSpaceSaved(freed)
        return n
    }

    private func skippedNote(_ plan: Cleanup.Plan) -> String {
        guard let first = plan.skipped.first else { return "" }
        return " Skipped \(plan.skipped.count) folder(s), e.g. \(first.folder.lastPathComponent): \(first.reason)."
    }

    // MARK: Run All

    /// Identify → Rename → Convert → Artwork on the targets, using the current settings. Subtitles are left out.
    /// Convert runs before Artwork so the Finder icon, image file and .nfo end up on the final file, not the MKV.
    /// Toolbar / Shift+Cmd+R: shows the preview first (unless turned off), then runs
    func runAll() {
        if previewRunAll { prepareRunAllPreview() } else { startRunAll(targets) }
    }

    func startRunAll(_ ids: [UUID]) {
        guard !ids.isEmpty, !busy else { return }
        busy = true
        cancelRequested = false
        beginUndo("Run All", keepWithoutFiles: true)
        resumeBegin("runAll", ids)
        Task {
            defer { busy = false; endUndo(); resumeEnd() }
            await approveSubtitleDownloads(ids, includeMissing: subsInRunAll)

            // Order: identify → tidy the folder (junk, extras) → rename → subtitles (find, then strip ads) →
            // convert / transcode → extras → folders → artwork (after folders, so folder-level poster files land in the
            // final folder) → library (last, so it moves the finished, smaller file).
            // No TMDB key: everything that doesn't need a match still runs; naming, artwork, folders and library are skipped
            let noKey = tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty
            var stages: [String] = []
            if !noKey { stages.append("identifying") }
            if cleanupInRunAll || sortExtrasInRunAll { stages.append("tidying folders") }
            if !noKey { stages.append("renaming") }
            if (subsInRunAll && !osKey.isEmpty) || cleanSubAds { stages.append("subtitles") }
            if ffmpegFound { stages.append(transcode.video ? "transcoding" : "remuxing") }
            if ffmpegFound && convertExtrasToMP4 && remux.container != "mkv" { stages.append("remuxing extras") }
            if !noKey && !libraryActive && (organizeInRunAll || moveOutOfFolder || renameFolderInRunAll) { stages.append("folders") }
            if !noKey { stages.append("artwork") }
            if !noKey && libraryActive { stages.append("moving into the library") }
            let stageList = stages
            func stageText(_ name: String) -> String {
                "Run All \((stageList.firstIndex(of: name) ?? 0) + 1)/\(stageList.count): \(name)…"
            }

            // Files that already have a match (including ones fixed by hand) keep it
            let unmatched = ids.filter { id in items.first { $0.id == id }?.match == nil }
            if !unmatched.isEmpty && !noKey {
                status = stageText("identifying")
                guard await identifyItems(unmatched) else { return }
            }
            let matched = ids.filter { id in items.first { $0.id == id }?.match != nil }
            guard noKey || !matched.isEmpty else { status = "Run All stopped: nothing matched on TMDB."; return }
            let work = noKey ? ids : matched

            var cleaned = 0, extrasSorted = 0
            if cleanupInRunAll || sortExtrasInRunAll {
                status = stageText("tidying folders")
                if cleanupInRunAll { cleaned = await cleanupItems(work) }
                if sortExtrasInRunAll { extrasSorted = sortExtrasItems(work) }
            }

            var renamed = 0
            if !matched.isEmpty && !noKey {
                status = stageText("renaming")
                renamed = rename(matched, autoArtwork: false)
                resumeSave()
                if cancelRequested { status = "Stopped."; return }
            }

            var subsFound = 0, adLines = 0
            if (subsInRunAll && !osKey.isEmpty) || cleanSubAds {
                status = stageText("subtitles")
                if subsInRunAll && !osKey.isEmpty {
                    subsFound = await fetchSubtitles(work, inRunAll: true)
                    if cancelRequested { status = "Stopped."; return }
                }
                // After finding, so every subtitle file beside the video is covered (downloads are cleaned too)
                if cleanSubAds { adLines = cleanSubtitleItems(work).lines }
            }

            var converted = 0
            var failedConvert = Set<UUID>()
            if ffmpegFound {
                status = stageText(transcode.video ? "transcoding" : "remuxing")
                let convertible = work.filter { id in items.first { $0.id == id }?.info != nil }
                await convertItems(convertible)
                for id in convertible {
                    switch items.first(where: { $0.id == id })?.status {
                    case .done?: converted += 1
                    case .error?: failedConvert.insert(id)
                    default: break
                    }
                }
                if cancelRequested { status = "Stopped."; return }
            }
            var extrasConverted = 0
            if ffmpegFound && convertExtrasToMP4 && remux.container != "mkv" {
                status = stageText("remuxing extras")
                extrasConverted = await convertExtras(work.filter { !failedConvert.contains($0) })
                if cancelRequested { status = "Stopped."; return }
            }

            // Runs whether or not the file needed converting (already-MP4 files are skipped by Convert)
            var movedUp = 0, organized = 0, renamedFolders = 0, shelved = 0
            let okIDs = matched.filter { !failedConvert.contains($0) }
            if libraryActive || noKey {
                // Move to Library builds Title (Year)/ and Show/Season NN/ itself, so the folder step is skipped
            } else if organizeInRunAll {
                status = stageText("folders")
                organized = organizeItems(okIDs).moved
            } else if moveOutOfFolder {
                status = stageText("folders")
                movedUp = moveUpItems(okIDs).moved
            } else if renameFolderInRunAll {
                status = stageText("folders")
                renamedFolders = renameFolderItems(okIDs).moved
            }

            resumeSave()
            // Files whose convert failed keep their error in the Status column instead of being overwritten
            if !okIDs.isEmpty && !noKey {
                status = stageText("artwork")
                await artworkItems(okIDs)
                if cancelRequested { status = "Stopped."; return }
            }

            if libraryActive && !okIDs.isEmpty && !noKey {
                status = stageText("moving into the library")
                shelved = await moveToLibraryItems(okIDs).moved
            }

            let skipped = noKey ? 0 : ids.count - matched.count
            var convertNote = "remux skipped (ffmpeg not found)"
            if ffmpegFound {
                convertNote = "\(converted) \(transcode.video ? "transcoded" : "remuxed")"
                if !failedConvert.isEmpty { convertNote += " (\(failedConvert.count) failed)" }
            }
            var summary = "Run All done: \(matched.count) matched, \(renamed) renamed, \(convertNote)\(noKey ? "" : ", artwork added")."
            if movedUp > 0 { summary += " \(movedUp) moved up out of their folders." }
            if organized > 0 { summary += " \(organized) organized into folders." }
            if renamedFolders > 0 { summary += " \(renamedFolders) folder(s) renamed." }
            if shelved > 0 { summary += " \(shelved) moved into the library." }
            if let note = pendingNote { summary += " " + note; pendingNote = nil }
            if cleaned > 0 { summary += " \(cleaned) junk item(s) moved to the Trash." }
            if adLines > 0 { summary += " \(adLines) subtitle ad line(s) removed." }
            if subsFound > 0 { summary += " \(subsFound) subtitle(s) found." }
            if extrasSorted > 0 { summary += " \(extrasSorted) extra(s) sorted into folders." }
            if extrasConverted > 0 { summary += " \(extrasConverted) extra(s) remuxed to MP4." }
            if skipped > 0 { summary += " \(skipped) unmatched file(s) left untouched." }
            if noKey { summary += " No TMDB key, so renaming, artwork, folders and the library were skipped (add one in Settings > Accounts)." }
            status = summary
            AppLog.write(summary)
        }
    }

    func removeIcons(_ ids: [UUID]? = nil) {
        var n = 0
        beginUndo("Remove Custom Icon")
        defer { endUndo() }
        for id in ids ?? targets {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            if setIconRecorded(nil, for: item.url) {
                n += 1
                update(id) { $0.iconVersion += 1 }
            }
        }
        status = "Removed custom icons from \(n) files."
    }

    // MARK: Subtitles

    func configureSubs() async {
        await subs.configure(apiKey: osKey, username: osUser, password: osPassword)
    }

    func searchSubtitles(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        subSearching = true
        subResults = []
        subMessage = "Searching…"
        subResultsFor = id
        Task {
            await configureSubs()
            let hash = await Task.detached { OpenSubtitles.hash(item.url) }.value
            do {
                let r = try await subs.search(hash: hash, tmdbID: item.match?.tmdbID, isEpisode: item.isEpisode,
                                              season: item.parsed.season, episode: item.parsed.episodes.first,
                                              query: item.match?.title ?? item.parsed.title, languages: searchLanguages)
                subResults = SubSync.rank(r, for: item)
                let exact = r.filter(\.hashMatch).count
                subMessage = r.isEmpty ? "No subtitles found." : "\(r.count) found" + (exact > 0 ? ", \(exact) matched to this exact file." : ".")
            } catch {
                subMessage = error.localizedDescription
            }
            subsRemaining = await subs.remaining
            subSearching = false
        }
    }

    /// Asks OpenSubtitles how many downloads are left today, so the header counter shows from launch
    /// (before, it only appeared after the first search or download). Costs no download.
    func refreshSubsQuota() async {
        guard hasOSKey else { subsRemaining = nil; return }
        await configureSubs()
        if let r = try? await subs.test() { subsRemaining = r.1 }
    }

    func downloadSubtitle(_ r: SubtitleResult, for id: UUID) {
        beginUndo("Download Subtitle")
        Task {
            if let note = await download(r, for: id) {
                update(id) { $0.status = .done("Subtitle saved (\(note))") }
                if embedsDownloads && !busy {
                    busy = true
                    cancelRequested = false
                    _ = await embedItems([id])
                    busy = false
                }
            }
            endUndo()
            subsRemaining = await subs.remaining
        }
    }

    /// Downloads one subtitle, re-times it to the film unless it's an exact file match, strips ads.
    /// Returns a short note for the status ("exact match", "synced: shifted +1.2 s"…), nil on failure.
    private func download(_ r: SubtitleResult, for id: UUID) async -> String? {
        guard items.contains(where: { $0.id == id }) else { return nil }
        await configureSubs()
        do {
            let data = try await subs.download(r.fileID)
            return await saveSubtitle(data, r, for: id, knownSync: nil)
        } catch {
            subMessage = "Download failed: \(error.localizedDescription)"
            return nil
        }
    }

    /// Writes Name.<lang>[.forced|.sdh].srt beside the video. knownSync = the check already made (best-of-3), so it isn't repeated.
    private func saveSubtitle(_ data: Data, _ r: SubtitleResult, for id: UUID, knownSync: (text: String?, result: SyncResult)?) async -> String? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        do {
            var tag = r.language.isEmpty ? "und" : r.language
            if r.forced { tag += ".forced" } else if r.hearingImpaired { tag += ".sdh" }
            let base = item.url.deletingPathExtension()
            var dest = base.appendingPathExtension("\(tag).srt")
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = base.appendingPathExtension("\(tag).\(n).srt")
                n += 1
            }
            if let fixed = knownSync?.text {
                try fixed.write(to: dest, atomically: true, encoding: .utf8)
            } else {
                try data.write(to: dest)
            }
            record(.created(dest))
            var note = r.hashMatch ? "exact match" : "sync not verified"
            if let k = knownSync {
                note = k.result.note
                markSync(dest.path, k.result)
            } else if !r.hashMatch && autoSyncSubs, let res = await syncSubtitleFile(dest, item: item, id: id, recordUndo: false) {
                note = res.note
            }
            if cleanSubAds { cleanSubtitleInPlace(dest, duration: item.info?.duration) }
            let lang = threeLetter(r.language)
            update(id) {
                $0.externalSubs = AppModel.refreshedSidecars(old: $0.externalSubs, for: $0.url)
                // The subtitle just downloaded is the one to carry over; with one per language it replaces the others
                for i in $0.externalSubs.indices {
                    if $0.externalSubs[i].path == dest.path { $0.externalSubs[i].include = true }
                    else if onePerLanguageSubs && threeLetter($0.externalSubs[i].language) == lang && $0.externalSubs[i].forced == r.forced {
                        $0.externalSubs[i].include = false
                    }
                }
            }
            subMessage = "Saved \(dest.lastPathComponent) (\(note))"
            subResultsFor = id
            return note
        } catch {
            subMessage = "Couldn't save the subtitle: \(error.localizedDescription)"
            return nil
        }
    }

    /// D: when there's no exact file match and "try 3" is on, try up to 3 of the best candidates and keep the one that lines up best with the dialogue
    func bestOfCandidates(_ ranked: [SubtitleResult], for id: UUID) async throws -> String? {
        guard let item = items.first(where: { $0.id == id }), let first = ranked.first else { return nil }
        if first.hashMatch || !autoSyncSubs || !tryThreeSubtitles { return await download(first, for: id) }
        let pool = Array(ranked.filter { $0.language == first.language && $0.forced == first.forced }.prefix(3))
        var best: (r: SubtitleResult, data: Data, sync: (text: String?, result: SyncResult))?
        for (n, c) in pool.enumerated() {
            if cancelRequested { break }
            if n > 0, let left = await subs.remaining, left < 3 { break }      // keep some of the daily quota
            update(id) { $0.status = .working("Trying subtitle \(n + 1) of \(pool.count)…") }
            let data = try await subs.download(c.fileID)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("marquee-cand-\(UUID().uuidString).srt")
            try? data.write(to: tmp)
            let text = SubCleaner.read(tmp) ?? String(decoding: data, as: UTF8.self)
            try? FileManager.default.removeItem(at: tmp)
            let check = await syncSubtitleText(text, item: item, id: id)
            AppLog.write(String(format: "Candidate %d %@: %@ (confidence %.1f)", n + 1, c.release, check.result.note, check.result.confidence))
            if best == nil || check.result.confidence > best!.sync.result.confidence { best = (c, data, check) }
            // Already lines up clearly without changes: no need to spend more downloads
            if check.result.reliable && !check.result.changes { break }
        }
        guard let b = best else { return nil }
        return await saveSubtitle(b.data, b.r, for: id, knownSync: b.sync)
    }

    /// Best subtitle for each target file: an exact file match if there is one, else the most downloaded.
    func autoSubtitles() {
        let ids = targets
        busy = true
        cancelRequested = false
        beginUndo("Find Subtitles")
        Task {
            defer { endUndo() }
            let saved = await fetchSubtitles(ids, inRunAll: false)
            var msg = "Saved subtitles for \(saved) of \(ids.count) files."
            if saved > 0 && embedsDownloads && !cancelRequested {
                let r = await embedItems(idsWithSubsToEmbed(ids))
                msg = "Found and embedded subtitles for \(r.ok) of \(ids.count) files" + (r.failed > 0 ? ", \(r.failed) couldn't be embedded (see Why Did It Fail?)." : ".")
            }
            busy = false
            status = msg
        }
    }

    /// Finds, re-times and saves the best subtitle for each file. In Run All only files missing a subtitle
    /// in your languages are searched, and it stops before the daily download quota runs out.
    func fetchSubtitles(_ ids: [UUID], inRunAll: Bool) async -> Int {
            await configureSubs()
            var saved = 0
            for id in ids {
                if cancelRequested { break }
                guard let item = items.first(where: { $0.id == id }) else { continue }
                if inRunAll {
                    guard missingSubtitles(item), subDownloadApproved(id, "*") else { continue }
                    if let left = await subs.remaining, left < 2 {
                        pendingNote = "Stopped finding subtitles: the daily OpenSubtitles downloads are nearly used up."
                        break
                    }
                }
                update(id) { $0.status = .working("Finding subtitles…") }
                let hash = await Task.detached { OpenSubtitles.hash(item.url) }.value
                do {
                    let r = try await subs.search(hash: hash, tmdbID: item.match?.tmdbID, isEpisode: item.isEpisode,
                                                  season: item.parsed.season, episode: item.parsed.episodes.first,
                                                  query: item.match?.title ?? item.parsed.title, languages: searchLanguages)
                    let ranked = SubSync.rank(r, for: item)
                    let main = ranked.filter { !$0.forced }
                    if let note = try await bestOfCandidates(main.isEmpty ? ranked : main, for: id) {
                        saved += 1
                        update(id) { $0.status = .done("Subtitle saved (\(note))") }
                    } else {
                        update(id) { $0.status = inRunAll ? .done("No subtitle found") : .notFound }
                    }
                } catch {
                    if !inRunAll { update(id) { $0.status = .error(error.localizedDescription) } }
                    AppLog.write("Find Subtitles \(item.fileName): \(error.localizedDescription)")
                    if case APIError.http(let code, _) = error, code == 406 || code == 429 { break }
                }
            }
            subsRemaining = await subs.remaining
            return saved
    }
}

/// Codable wrapper so the remux options survive relaunches
struct RemuxSettings: Codable {
    var container: String
    var addCompatAudio: Bool
    var cleanMetadata: Bool
    var writeTags: Bool
    var keepChapters: Bool
    var extractImageSubs: Bool
    var trashOriginal: Bool
    var trashMKV: Bool?
    var embedPoster: Bool?
    var embedDescription: Bool?

    init(_ o: RemuxOptions) {
        container = o.container
        addCompatAudio = o.addCompatAudio
        cleanMetadata = o.cleanMetadata
        writeTags = o.writeTags
        keepChapters = o.keepChapters
        extractImageSubs = o.extractImageSubs
        trashOriginal = o.trashOriginal
        trashMKV = o.trashMKV
        embedPoster = o.embedPoster
        embedDescription = o.embedDescription
    }

    var options: RemuxOptions {
        RemuxOptions(container: container, addCompatAudio: addCompatAudio, cleanMetadata: cleanMetadata,
                     writeTags: writeTags, keepChapters: keepChapters, extractImageSubs: extractImageSubs,
                     trashOriginal: trashOriginal, trashMKV: trashMKV ?? false,
                     embedPoster: embedPoster ?? true, embedDescription: embedDescription ?? true)
    }
}

extension AppModel {
    /// Length of the first video track alone: per-track DURATION tag, stream duration,
    /// or the last video packet's timestamp near the end.
    func videoTrackDuration(_ url: URL, near total: Double) async -> Double? {
        guard !ffprobePath.isEmpty else { return nil }
        let r = await Shell.run(ffprobePath, ["-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=duration:stream_tags=DURATION", "-of", "default=nw=1", url.path])
        if let text = String(data: r.stdout, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                if parts[0] == "duration", let d = Double(parts[1]), d > 0 { return d }
                if parts[0].uppercased().hasSuffix("DURATION") {
                    let hms = parts[1].split(separator: ":").compactMap { Double($0) }
                    if hms.count == 3 { return hms[0] * 3600 + hms[1] * 60 + hms[2] }
                }
            }
        }
        // Fall back to the last video packet in the final couple of minutes
        let start = max(0, total - 120)
        let p = await Shell.run(ffprobePath, ["-v", "error", "-select_streams", "v:0",
            "-read_intervals", String(format: "%.0f%%", start),
            "-show_entries", "packet=pts_time,duration_time", "-of", "csv=p=0", url.path])
        guard let text = String(data: p.stdout, encoding: .utf8) else { return nil }
        var last: Double?
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: ",").compactMap { Double($0) }
            if let pts = f.first { last = max(last ?? 0, pts + (f.count > 1 ? f[1] : 0)) }
        }
        return last
    }
}

extension AppModel {
    /// Settings saved under older key names move to their current names once (values kept)
    static func migrateRenamedKeys(_ d: UserDefaults) {
        let renames = ["watchVerifyTorrent": "watchVerifyPieces", "torrentFolderPath": "manifestFolderPath",
                       "watchRequireTorrent": "watchRequireManifest"]
        for (old, new) in renames {
            if d.object(forKey: new) == nil, let v = d.object(forKey: old) { d.set(v, forKey: new) }
            d.removeObject(forKey: old)
        }
        // 12-31: "Embed subtitle files" and "Trash them once embedded" became one switch, and "Fetch missing
        // subtitles" + "Before downloading" one picker (Off = never). Line up older settings once.
        if !d.bool(forKey: "merged1231") {
            d.set(true, forKey: "merged1231")
            if d.object(forKey: "embedSidecarSubs") != nil || d.object(forKey: "trashEmbeddedSubs") != nil {
                d.set(d.object(forKey: "embedSidecarSubs") as? Bool ?? true, forKey: "trashEmbeddedSubs")
            }
            if !d.bool(forKey: "subsInRunAll") { d.set("never", forKey: "subDownloadMode") }
            if d.string(forKey: "subDownloadMode") == "never" { d.set(false, forKey: "subsInRunAll") }
        }
    }
}
