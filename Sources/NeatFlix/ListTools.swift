import SwiftUI
import AppKit
import UserNotifications

// MARK: - Filter and sort (6, 7)

enum ItemFilter: String, CaseIterable, Identifiable {
    case all, attention, noSubs, syncUnverified, unmatched, ready, done, movies, tv
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All files"
        case .attention: return "Needs attention"
        case .noSubs: return "Missing subtitles"
        case .syncUnverified: return "Subtitle sync not verified"
        case .unmatched: return "Not identified"
        case .ready: return "Identified, not renamed"
        case .done: return "Renamed or done"
        case .movies: return "Movies"
        case .tv: return "TV episodes"
        }
    }
    @MainActor func matches(_ it: MediaItem, in m: AppModel) -> Bool {
        switch self {
        case .all: return true
        case .attention: return m.needsAttention(it)
        case .noSubs: return m.missingSubtitles(it)
        case .syncUnverified: return m.subtitleSyncUnverified(it)
        case .unmatched: return it.match == nil
        case .ready: return it.match != nil && it.newName != it.fileName && !it.newName.isEmpty
        case .done:
            switch it.status { case .renamed, .done: return true; default: return it.match != nil && it.newName == it.fileName }
        case .movies: return !it.isEpisode
        case .tv: return it.isEpisode
        }
    }
}

enum SortKey: String, CaseIterable, Identifiable {
    case added, name, title, year, size, status
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: return "Order Added"
        case .name: return "File Name"
        case .title: return "Title"
        case .year: return "Year"
        case .size: return "Size"
        case .status: return "Status"
        }
    }
}

extension MediaItem {
    var sortTitle: String {
        var t = match?.title ?? parsed.title
        for article in ["The ", "A ", "An "] where t.hasPrefix(article) { t = String(t.dropFirst(article.count)); break }
        if let s = parsed.season { t += String(format: " %03d", s) }
        if let e = parsed.episodes.first { t += String(format: " %03d", e) }
        return t
    }
    var sortYear: Int { match?.year ?? parsed.year ?? 0 }
    var sortSize: Int64 {
        if let s = info?.size, s > 0 { return s }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    /// Problems first, then work in progress, then the rest in workflow order
    var statusRank: Int {
        if failure != nil { return 0 }
        switch status {
        case .error: return 0
        case .notFound: return 1
        case .working: return 2
        case .new: return 3
        case .matched: return 4
        case .renamed: return 5
        case .done: return 6
        }
    }
}

extension AppModel {
    var isFiltered: Bool { filterKind != .all || !filterText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The list as shown: filtered by the search box and the filter menu, then sorted
    var visibleItems: [MediaItem] {
        let words = filterText.lowercased().split(separator: " ").map(String.init)
        var list = items.filter { it in
            guard filterKind.matches(it, in: self) else { return false }
            guard !words.isEmpty else { return true }
            let hay = [it.fileName, it.newName, it.matchLabel, it.parsed.title, it.status.label,
                       it.match?.year.map { String($0) } ?? ""].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        let byName: (MediaItem, MediaItem) -> Bool = {
            $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
        }
        switch sortKey {
        case .added: break
        case .name: list.sort(by: byName)
        case .title: list.sort { $0.sortTitle.localizedStandardCompare($1.sortTitle) == .orderedAscending }
        case .year: list.sort { $0.sortYear != $1.sortYear ? $0.sortYear < $1.sortYear : byName($0, $1) }
        case .size: list.sort { $0.sortSize != $1.sortSize ? $0.sortSize < $1.sortSize : byName($0, $1) }
        case .status: list.sort { $0.statusRank != $1.statusRank ? $0.statusRank < $1.statusRank : byName($0, $1) }
        }
        return sortAscending ? list : list.reversed()
    }

    func count(_ f: ItemFilter) -> Int { items.filter { f.matches($0, in: self) }.count }

    /// Failed, not found, no subtitle in your languages, or a subtitle whose timing couldn't be verified
    func needsAttention(_ it: MediaItem) -> Bool { !issues(it).isEmpty }

    /// No full (non-forced) subtitle in the "Keep subtitle languages", embedded or ticked beside the video
    func missingSubtitles(_ it: MediaItem) -> Bool {
        guard let info = it.info else { return false }
        let wanted = list(keepSubLangs).map(threeLetter)
        if keepSubLangs.lowercased() == "none" { return false }
        let embedded = info.streams.contains { $0.type == "subtitle" && !$0.isForced && (wanted.isEmpty || wanted.contains($0.language)) }
        let sidecar = it.externalSubs.contains { $0.include && !$0.forced && (wanted.isEmpty || wanted.contains(threeLetter($0.language))) }
        return !embedded && !sidecar
    }

    func subtitleSyncUnverified(_ it: MediaItem) -> Bool {
        !unverifiedSubs.isEmpty && it.externalSubs.contains { unverifiedSubs.contains($0.path) }
    }

    /// Files the filter hides drop out of the selection, so actions never touch something you can't see
    func pruneHiddenSelection() {
        guard !selection.isEmpty else { return }
        let shown = Set(visibleItems.map(\.id))
        if !selection.isSubset(of: shown) { selection.formIntersection(shown) }
    }

    func clearFilter() {
        filterText = ""
        filterKind = .all
    }
}

struct ListFilterBar: View {
    @EnvironmentObject var m: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.slate)
                TextField("Search names, titles, years, status", text: $m.filterText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onExitCommand { m.filterText = ""; searchFocused = false }
                if !m.filterText.isEmpty {
                    Button { m.filterText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.slate)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(searchFocused ? Theme.accent : Theme.stroke, lineWidth: 1))

            Picker("Show", selection: $m.filterKind) {
                ForEach(ItemFilter.allCases) { f in
                    Text(f == .all ? f.label : "\(f.label) (\(m.count(f)))").tag(f)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Show only some files. Actions with nothing selected apply to the files shown.")

            Menu {
                Picker("Sort by", selection: $m.sortKey) {
                    ForEach(SortKey.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Order", selection: $m.sortAscending) {
                    Text("Ascending").tag(true)
                    Text("Descending").tag(false)
                }
                .pickerStyle(.inline)
            } label: {
                Label(m.sortKey.label, systemImage: m.sortAscending ? "arrow.up" : "arrow.down")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort the list and thumbnails")

            // Cmd+F jumps to the search box
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.card)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

/// Shown over the list when the filter hides everything
struct NoMatchesView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 28)).foregroundStyle(Theme.slate)
            Text("No files match").font(.headline)
            Button("Show All Files") { m.clearFilter() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Finished alert (8)

enum Notify {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Banner when Marquee is in the background, a sound either way, and a Dock bounce if hidden
    @MainActor static func finished(_ body: String, seconds: Int, sound: Bool, banner: Bool) {
        if sound { (NSSound(named: "Glass") ?? NSSound(named: "Ping"))?.play() }
        guard !NSApp.isActive else { return }
        if banner {
            let c = UNMutableNotificationContent()
            c.title = "\(appName) finished"
            c.body = body
            c.subtitle = seconds >= 60 ? "Took \(seconds / 60) min \(seconds % 60) s" : "Took \(seconds) s"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
        NSApp.requestUserAttention(.informationalRequest)
    }
}

extension AppModel {
    /// Called whenever busy flips. Jobs of 20 seconds or more announce themselves when they end.
    func busyChanged(from old: Bool) {
        updateKeepAwake()
        if !busy && old { quitIfWaiting() }
        if busy && !old {
            busyStarted = Date()
        } else if !busy && old, let start = busyStarted {
            busyStarted = nil
            let secs = Int(Date().timeIntervalSince(start))
            guard secs >= 20, notifyWhenDone || soundWhenDone else { return }
            // Let the job write its summary to the status line first
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                Notify.finished(status, seconds: secs, sound: soundWhenDone, banner: notifyWhenDone)
            }
        }
    }
}

// MARK: - Menu bar progress (11)

extension AppModel {
    /// Files being worked on now
    var workingItems: [MediaItem] {
        items.filter { if case .working = $0.status { return true }; return false }
    }

    /// Menu bar text: an icon plus the furthest-along percentage, e.g. "🎞 42%"
    var menuBarTitle: String {
        let pcts = workingItems.compactMap { it -> Int? in
            guard case .working(let s) = it.status,
                  let r = s.range(of: #"\d{1,3}%"#, options: .regularExpression) else { return nil }
            return Int(s[r].dropLast())
        }
        if let p = pcts.max() { return "▶︎ \(p)%" }
        return "▶︎ \(appName)"
    }
}

struct MenuBarProgressView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(appName).font(.headline)
                Spacer()
                ProgressView().controlSize(.small)
            }
            Text(m.status).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !m.batchETA.isEmpty {
                Text(m.batchETA).font(.callout.weight(.semibold)).monospacedDigit()
            }
            ForEach(m.workingItems.prefix(4)) { it in
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.newName.isEmpty ? it.fileName : it.newName).font(.caption.weight(.semibold)).lineLimit(1)
                    StatusText(status: it.status)
                }
            }
            Divider()
            HStack {
                Button("Show \(appName)") {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.windows.first { $0.toolbar != nil }?.makeKeyAndOrderFront(nil)
                }
                Spacer()
                Button("Stop") { m.cancel() }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
