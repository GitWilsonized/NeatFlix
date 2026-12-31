import SwiftUI

// List view columns. Right-click any column header to tick which columns show (macOS 14+, where SwiftUI tables can be
// customized; widths and order are remembered too). Defaults: Original Name, Current Name, New Name, Status, Issues.

extension MediaItem {
    /// The name the file had when it was added, kept through renames (Current Name follows the file)
    var originalFileName: String { originalName.isEmpty ? fileName : originalName }

    var kindLabel: String { isEpisode ? "Episode" : "Movie" }
    var yearLabel: String { (match?.year ?? parsed.year).map(String.init) ?? "" }
    var sizeLabel: String {
        guard let s = info?.size, s > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: s, countStyle: .file)
    }
    var durationLabel: String {
        guard let d = info?.duration, d > 0 else { return "" }
        let t = Int(d.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    var resolutionLabel: String {
        guard let info else { return "" }
        let hdr = info.mainVideo?.hdr ?? ""
        return [info.resolution, hdr].filter { !$0.isEmpty }.joined(separator: " ")
    }
    var videoLabel: String { info?.mainVideo.map { $0.codec.uppercased() } ?? "" }
    var audioLabel: String {
        guard let info else { return "" }
        let a = info.streams.filter { $0.type == "audio" }
        guard let first = a.first else { return "" }
        let main = "\(first.codec.uppercased()) \(first.channelLayout.isEmpty ? "\(first.channels) ch" : first.channelLayout)"
        return a.count > 1 ? "\(main) +\(a.count - 1)" : main
    }
    var subtitlesLabel: String {
        let inside = (info?.streams ?? []).filter { $0.type == "subtitle" }.map { languageDisplayName($0.language) + ($0.isForced ? " (forced)" : "") }
        let beside = externalSubs.map { languageDisplayName(threeLetter($0.language)) + " (file)" }
        return (inside + beside).joined(separator: ", ")
    }
    var containerLabel: String { ext.uppercased() }
    var folderLabel: String { url.deletingLastPathComponent().path }
}

struct FileTable: View {
    @EnvironmentObject var m: AppModel
    let onChangeMatch: (UUID) -> Void

    var body: some View {
        if #available(macOS 14, *) {
            CustomizableFileTable(onChangeMatch: onChangeMatch)
        } else {
            basicTable
        }
    }

    // macOS 13: fixed columns
    private var basicTable: some View {
        Table(of: MediaItem.self, selection: $m.selection) {
            TableColumn("Original Name") { (item: MediaItem) in NameCell(text: item.originalFileName, help: item.url.path) }
            TableColumn("Current Name") { (item: MediaItem) in NameCell(text: item.fileName, help: item.url.path) }
            TableColumn("New Name") { (item: MediaItem) in
                NameCell(text: item.newName, help: item.newName, dim: item.newName == item.fileName)
            }
            TableColumn("Status") { (item: MediaItem) in StatusText(status: item.status, compact: true) }
                .width(min: 90, ideal: 300)
            TableColumn("Issues") { (item: MediaItem) in IssuesCell(m: m, item: item) }
                .width(min: 28, ideal: 180)
        } rows: {
            ForEach(m.visibleItems) { (item: MediaItem) in
                TableRow(item).itemProvider { NSItemProvider(contentsOf: item.url) }
            }
        }
        .fileTableChrome(m: m, onChangeMatch: onChangeMatch)
    }
}

@available(macOS 14, *)
private struct CustomizableFileTable: View {
    @EnvironmentObject var m: AppModel
    let onChangeMatch: (UUID) -> Void
    @State private var columns: TableColumnCustomization<MediaItem> = CustomizableFileTable.load()

    private static let key = "listColumns"
    private static func load() -> TableColumnCustomization<MediaItem> {
        guard let d = UserDefaults.standard.data(forKey: key),
              let c = try? JSONDecoder().decode(TableColumnCustomization<MediaItem>.self, from: d) else { return .init() }
        return c
    }
    /// Saved whenever a column is shown, hidden, moved or resized
    private var binding: Binding<TableColumnCustomization<MediaItem>> {
        Binding(get: { columns }, set: { new in
            columns = new
            if let d = try? JSONEncoder().encode(new) { UserDefaults.standard.set(d, forKey: Self.key) }
        })
    }

    var body: some View {
        // Rows (not the name cell) are the drag source: a drag handler on a cell swallowed clicks,
        // so Cmd-click and Shift-click on the name didn't change the selection
        Table(of: MediaItem.self, selection: $m.selection, columnCustomization: binding) {
            Group {
                TableColumn("Original Name") { (item: MediaItem) in NameCell(text: item.originalFileName, help: item.url.path) }
                    .customizationID("original")
                TableColumn("Current Name") { (item: MediaItem) in NameCell(text: item.fileName, help: item.url.path) }
                    .customizationID("current")
                TableColumn("Match") { (item: MediaItem) in
                    Text(item.matchLabel.isEmpty ? item.parsed.title : item.matchLabel)
                        .foregroundStyle(item.match == nil ? .secondary : .primary)
                        .lineLimit(1)
                }
                .customizationID("match").defaultVisibility(.hidden)
                TableColumn("New Name") { (item: MediaItem) in
                    NameCell(text: item.newName, help: item.newName, dim: item.newName == item.fileName)
                }
                .customizationID("new")
                TableColumn("Status") { (item: MediaItem) in StatusText(status: item.status, compact: true) }
                    .width(min: 90, ideal: 300)
                    .customizationID("status")
                TableColumn("Issues") { (item: MediaItem) in IssuesCell(m: m, item: item) }
                    .width(min: 28, ideal: 180)
                    .customizationID("issues")
            }
            Group {
                TableColumn("Type") { (item: MediaItem) in Text(item.kindLabel).foregroundStyle(.secondary) }
                    .width(min: 50, ideal: 70)
                    .customizationID("type").defaultVisibility(.hidden)
                TableColumn("Year") { (item: MediaItem) in Text(item.yearLabel).monospacedDigit() }
                    .width(min: 40, ideal: 50)
                    .customizationID("year").defaultVisibility(.hidden)
                TableColumn("Size") { (item: MediaItem) in Text(item.sizeLabel).monospacedDigit() }
                    .width(min: 50, ideal: 75)
                    .customizationID("size").defaultVisibility(.hidden)
                TableColumn("Length") { (item: MediaItem) in Text(item.durationLabel).monospacedDigit() }
                    .width(min: 50, ideal: 70)
                    .customizationID("length").defaultVisibility(.hidden)
                TableColumn("Resolution") { (item: MediaItem) in Text(item.resolutionLabel) }
                    .width(min: 60, ideal: 100)
                    .customizationID("resolution").defaultVisibility(.hidden)
            }
            Group {
                TableColumn("Video") { (item: MediaItem) in Text(item.videoLabel) }
                    .width(min: 45, ideal: 60)
                    .customizationID("video").defaultVisibility(.hidden)
                TableColumn("Audio") { (item: MediaItem) in Text(item.audioLabel).lineLimit(1) }
                    .width(min: 60, ideal: 120)
                    .customizationID("audio").defaultVisibility(.hidden)
                TableColumn("Subtitles") { (item: MediaItem) in Text(item.subtitlesLabel).lineLimit(1).help(item.subtitlesLabel) }
                    .width(min: 60, ideal: 140)
                    .customizationID("subtitles").defaultVisibility(.hidden)
                TableColumn("Format") { (item: MediaItem) in Text(item.containerLabel) }
                    .width(min: 40, ideal: 55)
                    .customizationID("format").defaultVisibility(.hidden)
                TableColumn("Folder") { (item: MediaItem) in NameCell(text: item.folderLabel, help: item.folderLabel) }
                    .customizationID("folder").defaultVisibility(.hidden)
            }
        } rows: {
            ForEach(m.visibleItems) { (item: MediaItem) in
                // Drag rows to Finder, a player or any app that takes files
                TableRow(item).itemProvider { NSItemProvider(contentsOf: item.url) }
            }
        }
        .fileTableChrome(m: m, onChangeMatch: onChangeMatch)
    }
}

private struct NameCell: View {
    let text: String
    let help: String
    var dim = false
    var body: some View {
        Text(text)
            .foregroundStyle(dim ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(help)
    }
}

private extension View {
    func fileTableChrome(m: AppModel, onChangeMatch: @escaping (UUID) -> Void) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.card)
            .contextMenu(forSelectionType: UUID.self) { ids in
                FileContextMenu(m: m, ids: ids, onChangeMatch: onChangeMatch)
            } primaryAction: { ids in
                if let id = ids.first { onChangeMatch(id) }
            }
            .overlay { if m.visibleItems.isEmpty { NoMatchesView() } }
    }
}
