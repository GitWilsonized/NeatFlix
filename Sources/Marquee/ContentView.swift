import SwiftUI
import AppKit

struct MatchTarget: Identifiable {
    let id: UUID
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case info = "Info & Art"
    case naming = "Naming"
    case subtitles = "Subtitles"
    case remux = "Remux"
    case transcode = "Transcode"
    case files = "Files"
    var id: String { rawValue }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @State private var matchTarget: MatchTarget?
    @State private var posterTarget: PosterTarget?
    @State private var deleteMonitor: Any?
    @AppStorage("fileViewMode") private var viewMode: FileViewMode = .list
    @AppStorage("thumbnailSize") private var thumbSize: Double = 220
    @AppStorage("showAnalysis") private var showAnalysis = true

    @AppStorage("analysisWidth") private var analysisWidth: Double = 320
    @AppStorage("inspectorWidth") private var inspectorWidth: Double = 560

    var body: some View {
        VStack(spacing: 0) {
            // Library | Analysis | Inspector. The two right-hand panes keep the widths you drag them to,
            // including after hiding and showing Analysis again.
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    DashboardHeader()
                    fileList
                        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
                        .card(padding: 0)
                }
                .padding(EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 4))
                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)

                if showAnalysis {
                    PaneDivider(width: $analysisWidth, range: 260...560)
                    AnalysisPane()
                        .card(padding: 0)
                        .padding(.vertical, 18)
                        .frame(width: analysisWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                PaneDivider(width: $inspectorWidth, range: 420...820)
                inspector
                    .card(padding: 0)
                    .padding(.vertical, 18)
                    .padding(.trailing, 18)
                    .frame(width: inspectorWidth + 18)
            }
            statusBar
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .toolbar { toolbar }
        .sheet(item: $matchTarget) { t in
            MatchSheet(itemID: t.id).environmentObject(m)
        }
        .sheet(item: $m.runPlan) { plan in
            RunPreviewSheet(plan: plan).environmentObject(m)
        }
        .sheet(isPresented: $m.showSetup) { SetupAssistantView().environmentObject(m) }
        .sheet(item: $m.gapReport) { r in
            GapReportSheet(report: r)
        }
        .sheet(item: $posterTarget) { t in
            PosterPickerSheet(itemID: t.id).environmentObject(m)
        }
        .onChange(of: m.posterRequest) { id in
            if let id { posterTarget = PosterTarget(id: id); m.posterRequest = nil }
        }
        .onChange(of: m.matchRequest) { id in
            if let id { matchTarget = MatchTarget(id: id); m.matchRequest = nil }
        }
        .onAppear(perform: installDeleteKey)
        .onAppear(perform: hideWindowTitle)
        .onAppear {
            // A Convert or Run All cut off by quitting or a crash: offer to carry on (after the window is up)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if !m.showSetup { m.offerResume() } }
        }
        .onAppear {
            // Six inspector tabs need more room than four did: widen once for people who kept the old width
            if !UserDefaults.standard.bool(forKey: "inspectorWidenedFor6Tabs") {
                if inspectorWidth < 560 { inspectorWidth = 560 }
                UserDefaults.standard.set(true, forKey: "inspectorWidenedFor6Tabs")
            }
        }
        .onDisappear {
            if let deleteMonitor { NSEvent.removeMonitor(deleteMonitor) }
            deleteMonitor = nil
        }
    }

    /// The window title would repeat "Marquee" next to the toolbar's own label, so it's hidden
    private func hideWindowTitle() {
        DispatchQueue.main.async {
            for w in NSApp.windows where w.toolbar != nil && !(w is NSPanel) {
                w.titleVisibility = .hidden
            }
        }
    }

    /// Delete (or Forward Delete) removes the selected files from the list, in List and Thumbnail view.
    /// Ignored while typing in a text field, while a sheet is open, in Settings, and while a task is running.
    private func installDeleteKey() {
        guard deleteMonitor == nil else { return }
        deleteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard flags.isEmpty, event.keyCode == 51 || event.keyCode == 117,
                  let window = event.window, !(window is NSPanel), window.attachedSheet == nil,
                  !(window.identifier?.rawValue.contains("Settings") ?? false),
                  !(window.firstResponder is NSText) else { return event }
            let handled: Bool = MainActor.assumeIsolated {     // local monitors run on the main thread
                guard !m.selection.isEmpty, !m.busy else { return false }
                let n = m.selection.count
                m.remove(m.selection)
                m.status = "Removed \(n) file\(n == 1 ? "" : "s") from the list (nothing was deleted from disk)."
                return true
            }
            return handled ? nil : event
        }
    }

    private var statusBar: some View {
        HStack {
            if m.busy { ProgressView().controlSize(.small) }
            Circle().fill(m.busy ? Theme.accent : Theme.accentLight.opacity(0.5)).frame(width: 7, height: 7)
            Text(m.status).lineLimit(1).truncationMode(.middle)
            if !m.batchETA.isEmpty {
                Text("· \(m.batchETA)").lineLimit(1).monospacedDigit()
            }
            if m.quitWhenDone {
                Label("Quits when finished", systemImage: "power")
                    .foregroundStyle(.orange)
                Button("Don't Quit") { m.quitWhenDone = false }
                    .buttonStyle(.link)
            }
            Spacer()
            Text(statusCount)
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(Theme.slate)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private var statusCount: String {
        if !m.selection.isEmpty { return "\(m.selection.count) selected" }
        if m.isFiltered { return "\(m.visibleItems.count) of \(m.items.count) shown · actions apply to those shown" }
        return "\(m.items.count) files · actions apply to all"
    }

    /// Footer inside the thumbnail card, like the size slider at the bottom of a Finder window
    private var thumbnailFooter: some View {
        HStack(spacing: 8) {
            Text(m.isFiltered ? "\(m.visibleItems.count) of \(m.items.count)" : "\(m.items.count) item\(m.items.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.slate)
            Spacer()
            Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Theme.slate)
            Slider(value: $thumbSize, in: 110...420)
                .controlSize(.mini)
                .frame(width: 130)
                .help("Thumbnail size")
            Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(Theme.slate)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.cardRaised.opacity(0.6))
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // The app name sits at the far left (the window's own title is hidden, see hideWindowTitle)
        ToolbarItem(placement: .navigation) {
            Text(appName)
                .font(.system(size: 15, weight: .bold))
                .padding(.horizontal, 10)
                .fixedSize()
        }
        ToolbarItemGroup(placement: .navigation) {
            Picker("View", selection: $viewMode) {
                Label("List", systemImage: "list.bullet").tag(FileViewMode.list)
                Label("Thumbnails", systemImage: "square.grid.2x2").tag(FileViewMode.thumbnails)
            }
            .pickerStyle(.segmented)
            .help("Switch between the list and large thumbnails showing each file's icon now and after Artwork")
            Button { withAnimation(.easeInOut(duration: 0.2)) { showAnalysis.toggle() } } label: {
                Label("Analysis", systemImage: "sidebar.right")
            }
            .help(showAnalysis ? "Hide the analysis pane (Option+Cmd+I)" : "Show codecs, tracks and languages (Option+Cmd+I)")
        }
        ToolbarItem(placement: .principal) {
            PresetSlotsBar()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Text("Actions")
                .font(.system(size: 10, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(Theme.slate)
                .fixedSize()
                .padding(.leading, 8)
                .padding(.trailing, 4)
            // Same order as Run All: identify → clean up → rename → subtitles → remux → transcode → artwork
            Button { m.pickFiles() } label: { Label("Add", systemImage: "plus") }
                .help("Add files or folders (Cmd+O)")
            Button { m.runAll() } label: { Label("Run All", systemImage: "play.fill") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Every step below in order, with your current settings (Shift+Cmd+R)")
            Button { m.identify() } label: { Label("Identify", systemImage: "sparkle.magnifyingglass") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Look up titles on TMDB (Cmd+I)")
            Button { m.cleanUp() } label: { Label("Clean Up", systemImage: "wand.and.stars") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Move junk files (release .txt/.nfo, branding images, links, sample clips) beside the videos to the Trash (Shift+Cmd+K)")
            Button { m.rename() } label: { Label("Rename", systemImage: "pencil.line") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Rename to the New Name column (Cmd+R)")
            Button { m.autoSubtitles() } label: { Label("Find Subtitles", systemImage: "captions.bubble") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Download the best subtitle for each file (Shift+Cmd+S)")
            Button { m.convert() } label: { Label("Remux", systemImage: "arrow.triangle.2.circlepath") }
                .disabled(m.items.isEmpty || m.busy)
                .help(m.effectiveTranscode.video || m.effectiveTranscode.audio
                       ? "Remux with the Remux tab settings. Re-encode is ticked in the Transcode tab, so this re-encodes too (Shift+Cmd+C)"
                       : "Remux: copies the tracks you keep into a clean new file. Nothing is re-encoded, so there's no quality loss (Shift+Cmd+C)")
            Button { m.transcodeSelected() } label: { Label("Transcode", systemImage: "film.stack") }
                .disabled(m.items.isEmpty || m.busy || !m.ffmpegFound)
                .help("Transcode: re-encodes the video with the Transcode tab's settings to make it smaller. Slower, with some quality loss (Ctrl+Cmd+T)")
            Button { m.applyArtwork() } label: { Label("Add Artwork", systemImage: "photo.on.rectangle.angled") }
                .disabled(m.items.isEmpty || m.busy)
                .help("Set posters as Finder icons and save artwork (Shift+Cmd+A)")
            if m.busy {
                Button { m.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
            }
        }
    }

    private var fileList: some View {
        Group {
            if m.items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Theme.accentLight)
                        .frame(width: 84, height: 84)
                        .background(Circle().fill(Theme.accent.opacity(0.15)))
                    Text("Drop movies or TV episodes here").font(.title3.bold())
                    Text("Folders are searched for video files. Samples and trailers are skipped.")
                        .foregroundStyle(Theme.slate)
                    Button { m.pickFiles() } label: {
                        Text("Add Files or Folders…").font(.callout.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(Capsule().fill(Theme.accentGradient))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.card)
            } else if viewMode == .thumbnails {
                VStack(spacing: 0) {
                    ListFilterBar()
                    ThumbnailGridView(onChangeMatch: { matchTarget = MatchTarget(id: $0) })
                        .overlay { if m.visibleItems.isEmpty { NoMatchesView() } }
                    thumbnailFooter
                }
            } else {
                VStack(spacing: 0) {
                ListFilterBar()
                FileTable(onChangeMatch: { matchTarget = MatchTarget(id: $0) })
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            m.add(urls)
            return true
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            UnderlineTabs(tabs: InspectorTab.allCases, selection: $m.inspectorTab, title: { $0.rawValue })
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 8)
            Rectangle().fill(Theme.stroke).frame(height: 1)
            switch m.inspectorTab {
            case .info: InfoView()
            case .naming: NamingView()
            case .subtitles: SubtitlesView()
            case .remux: TracksView()
            case .transcode: TranscodeView()
            case .files: FileManagementView()
            }
        }
    }
}

struct StatusText: View {
    let status: ItemStatus
    /// Table rows are one line high: bar, percent and a short label side by side.
    /// Elsewhere (thumbnail cards, menu bar) the label sits on its own line above a full-width bar.
    var compact = false

    var body: some View {
        content.help(tip)
    }

    /// Hover explanation for steps whose short label can't say everything
    private var tip: String {
        if case .working(let s) = status, s.range(of: "optimizing MP4", options: .caseInsensitive) != nil {
            return "Last pass: moving the MP4's index to the front so Plex, Kodi and other players can start it right away and skip around without delay. Nothing is re-encoded."
        }
        return ""
    }

    @ViewBuilder private var content: some View {
        if let pct = parts.percent {
            if compact {
                HStack(spacing: 6) {
                    ProgressView(value: pct, total: 100)
                        .progressViewStyle(.linear)
                        .frame(width: 44)
                        .tint(Theme.accent)
                    Text("\(Int(pct))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(color)
                        .fixedSize()
                    Text(parts.title)
                        .font(.caption)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    // Transcodes: "69 fps · 2.9x, about 30 min left" (fps first, so it's what stays when space is short)
                    if let detail = parts.detail {
                        Text(detail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                    }
                }
                .help(status.label)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Wraps instead of cutting off: long steps ("Reading English subtitles (OCR 2 of 3)") get 3 lines
                        Text(parts.title)
                            .font(.caption)
                            .foregroundStyle(color)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(Int(pct))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(color)
                            .fixedSize()
                    }
                    ProgressView(value: pct, total: 100)
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                    if let detail = parts.detail {
                        Text(detail)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(status.label)
            }
        } else {
            Text(status.label)
                .font(.caption)
                .foregroundStyle(color)
                .lineLimit(compact ? 1 : 4)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: !compact)
                .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
                .help(status.label)
        }
    }

    /// "Moving to library… 45% · 30 MB/s" → title "Moving to library", 45, detail "30 MB/s"
    private var parts: (title: String, percent: Double?, detail: String?) {
        guard case .working(let s) = status,
              let r = s.range(of: #"\s*\(?(\d{1,3})%\)?"#, options: .regularExpression) else { return (status.label, nil, nil) }
        let digits = s[r].filter(\.isNumber)
        var title = String(s[..<r.lowerBound])
        var detail = String(s[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        if detail.hasPrefix("·") { detail = String(detail.dropFirst()).trimmingCharacters(in: .whitespaces) }
        // "Reading English subtitles (OCR 2 of 3) 45%": keep the bracket in the title
        title = title.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("…") || title.hasSuffix(".") { title.removeLast() }
        return (title.isEmpty ? "Working" : title, Double(digits).map { min($0, 100) }, detail.isEmpty ? nil : detail)
    }

    private var color: Color {
        switch status {
        case .matched: return Theme.accentLight
        case .renamed, .done: return Theme.cyan
        case .notFound: return Theme.slate
        case .error: return Theme.danger
        case .working: return Theme.accent
        case .new: return .secondary
        }
    }
}

// MARK: - Match picker

struct MatchSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID

    @State private var kind: MatchKind = .movie
    @State private var query = ""
    @State private var year = ""
    @State private var season = ""
    @State private var episodes = ""
    @State private var results: [Match] = []
    @State private var picked: Int?
    @State private var message = ""
    @State private var searching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change Match").font(.title2.bold())
            if let item = m.items.first(where: { $0.id == itemID }) {
                Text(item.fileName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack {
                Picker("", selection: $kind) {
                    Text("Movie").tag(MatchKind.movie)
                    Text("TV Show").tag(MatchKind.tv)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                TextField("Title", text: $query).onSubmit(search)
                TextField("Year", text: $year).frame(width: 60).onSubmit(search)
                Button("Search", action: search).keyboardShortcut(.defaultAction)
            }
            if kind == .tv {
                HStack {
                    Text("Season")
                    TextField("1", text: $season).frame(width: 44)
                    Text("Episode(s)")
                    TextField("1 or 1-2", text: $episodes).frame(width: 80)
                    Spacer()
                }
            }
            List(selection: $picked) {
                ForEach(results, id: \.tmdbID) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title + (r.year.map { " (\($0))" } ?? "")).font(.headline)
                        Text(r.overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .tag(r.tmdbID as Int?)
                }
            }
            .frame(minHeight: 260)
            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Match") { apply() }.disabled(picked == nil)
            }
        }
        .padding(20)
        .frame(width: 620)
        .onAppear(perform: load)
    }

    private func load() {
        guard let item = m.items.first(where: { $0.id == itemID }) else { return }
        kind = item.isEpisode ? .tv : .movie
        query = item.match?.title ?? item.parsed.title
        year = (item.match?.year ?? item.parsed.year).map(String.init) ?? ""
        season = item.parsed.season.map(String.init) ?? ""
        if let f = item.parsed.episodes.first {
            episodes = item.parsed.episodes.count > 1 ? "\(f)-\(item.parsed.episodes.last!)" : "\(f)"
        }
        search()
    }

    private func search() {
        guard !query.isEmpty else { return }
        searching = true
        message = "Searching…"
        let y = kind == .tv ? nil : Int(year)
        Task {
            switch await m.searchTMDB(kind, query: query, year: y) {
            case .success(let r):
                results = r
                picked = r.first?.tmdbID
                message = r.isEmpty ? "No results. Try a shorter title or no year." : "\(r.count) results"
            case .failure(let e):
                message = e.localizedDescription
            }
            searching = false
        }
    }

    private func apply() {
        guard let id = picked, let match = results.first(where: { $0.tmdbID == id }) else { return }
        if kind == .tv {
            let parts = episodes.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            var eps = parts
            if parts.count == 2, parts[1] > parts[0] { eps = Array(parts[0]...parts[1]) }
            m.setEpisode(for: itemID, season: Int(season), episodes: eps)
        } else {
            m.setEpisode(for: itemID, season: nil, episodes: [])
        }
        m.chooseMatch(match, for: itemID)
        dismiss()
    }
}


/// Draggable splitter between panes. Dragging left widens the pane to its right; the width is stored.
struct PaneDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(hovering || start != nil ? Theme.accent : Theme.stroke)
                .frame(width: 3, height: 44)
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if start == nil { start = width }
                    width = min(range.upperBound, max(range.lowerBound, (start ?? width) - g.translation.width))
                }
                .onEnded { _ in start = nil }
        )
        .help("Drag to resize")
    }
}
