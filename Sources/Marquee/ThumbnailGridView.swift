import SwiftUI
import AppKit

enum FileViewMode: String {
    case list, thumbnails
}

/// Large-thumbnail view of the file list: each card shows the file's Finder icon as it is now
/// (it updates once Artwork sets the poster), with its name, the new name and the status.
struct ThumbnailGridView: View {
    @EnvironmentObject var m: AppModel
    let onChangeMatch: (UUID) -> Void
    @State private var anchor: UUID?
    @State private var keyMonitor: Any?
    /// Icon height in points, set by the slider in the bottom bar
    @AppStorage("thumbnailSize") private var thumbSize: Double = 220

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: thumbSize * 0.86, maximum: thumbSize * 1.2), spacing: 14)]
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(m.visibleItems) { item in
                        ThumbnailCard(item: item, selected: m.selection.contains(item.id), size: thumbSize)
                            .overlay(alignment: .topLeading) { IssuesCell(m: m, item: item, iconOnly: true).padding(14) }
                            .contentShape(Rectangle())
                            // One tap handler that reads the click itself (modifier keys and click count), so
                            // Cmd/Shift-clicks aren't lost while SwiftUI waits to see if it's a double-click
                            .onTapGesture { click(item.id) }
                            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                            .contextMenu { FileContextMenu(m: m, ids: menuIDs(for: item.id), onChangeMatch: onChangeMatch) }
                    }
                }
                .padding(14)
                // Fill the visible area so clicks between and below the cards land here and clear the selection,
                // like the list. Cards handle their own clicks first.
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { m.selection = [] }
            }
        }
        .background(Theme.card)
        .onAppear(perform: installSelectAll)
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    /// Cmd+A selects every file, unless you're typing in a text field (where it selects the text as usual)
    private func installSelectAll() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a",
                  !(event.window?.firstResponder is NSText) else { return event }
            MainActor.assumeIsolated { m.selection = Set(m.visibleItems.map(\.id)) }   // local monitors run on the main thread
            return nil
        }
    }

    private func click(_ id: UUID) {
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? NSEvent.modifierFlags
        if (event?.clickCount ?? 1) >= 2 && !flags.contains(.command) && !flags.contains(.shift) {
            m.selection = [id]
            onChangeMatch(id)
            return
        }
        select(id, flags: flags)
    }

    /// Plain click selects one, Cmd-click adds or removes one, Shift-click selects a range
    private func select(_ id: UUID, flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            if m.selection.contains(id) { m.selection.remove(id) } else { m.selection.insert(id) }
            anchor = id
        } else if flags.contains(.shift), let a = anchor,
                  case let shown = m.visibleItems,
                  let i = shown.firstIndex(where: { $0.id == a }),
                  let j = shown.firstIndex(where: { $0.id == id }) {
            m.selection = Set(shown[min(i, j)...max(i, j)].map(\.id))
        } else {
            m.selection = [id]
            anchor = id
        }
    }

    /// Right-clicking a selected card acts on the whole selection; otherwise just that card
    private func menuIDs(for id: UUID) -> Set<UUID> {
        m.selection.contains(id) ? m.selection : [id]
    }
}

private struct ThumbnailCard: View {
    let item: MediaItem
    let selected: Bool
    let size: Double

    @State private var icon: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.background.opacity(0.6))
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else {
                    Image(systemName: "film").font(.system(size: 34)).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: size)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(size < 160 ? .caption.weight(.medium) : .callout.weight(.medium))
                    .lineLimit(2).truncationMode(.middle)
                    .help(item.url.path)
                if item.newName != item.fileName {
                    Text("→ " + item.newName)
                        .font(.caption)
                        .foregroundStyle(Theme.accentLight)
                        .lineLimit(1).truncationMode(.middle)
                        .help(item.newName)
                }
                StatusText(status: item.status)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.16) : Theme.cardRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 2 : 1)
        )
        .shadow(color: selected ? Theme.accent.opacity(0.35) : .clear, radius: 10)
        // The file's Finder icon as it is right now. Re-read whenever the file moves or its status changes,
        // so it switches to the poster as soon as Artwork (or Remux) sets it. Progress ticks ("Remuxing 42%")
        // don't count as a change, and the read happens off the main thread: reading an icon from a busy USB
        // drive mid-remux used to freeze the whole app (beach ball) on every progress update.
        .task(id: "\(item.url.path)|\(iconStatusKey)|\(item.iconVersion)") {
            let path = item.url.path
            let img = await Task.detached(priority: .utility) { IconBox(image: NSWorkspace.shared.icon(forFile: path)) }.value
            icon = img.image
        }
    }

    /// The status without its progress text, so the icon isn't re-read twice a second while a job runs
    private var iconStatusKey: String {
        if case .working = item.status { return "working" }
        return item.status.label
    }
}

/// Right-click menu shared by the list and thumbnail views
struct FileContextMenu: View {
    @ObservedObject var m: AppModel
    let ids: Set<UUID>
    let onChangeMatch: (UUID) -> Void

    var body: some View {
        if ids.count == 1, let id = ids.first, let item = m.items.first(where: { $0.id == id }) {
            let list = m.issues(item)
            if !list.isEmpty {
                Button(list.count == 1 ? "Issue: \(list[0].short)…" : "Show \(list.count) Issues…") { m.showIssues(item) }
                Divider()
            }

            Button("Change Match…") { onChangeMatch(id) }
            if item.match != nil {
                Button("Choose Poster…") { m.choosePoster(for: id) }
            }
        }
        let failedConverts = m.items.filter { ids.contains($0.id) && m.convertFailed($0) }.map(\.id)
        if !failedConverts.isEmpty {
            Button(failedConverts.count == 1 ? "Retry" : "Retry \(failedConverts.count) Failed Files") { m.retryConvert(failedConverts) }
                .disabled(m.busy)
            Divider()
        }
        Button("Reveal in Finder") { m.reveal(ids) }
        Button("Organize into Folders") { m.organize(m.items.map(\.id).filter { ids.contains($0) }) }
            .disabled(m.busy)
        Button("Rename Folder to Match") { m.renameFolders(m.items.map(\.id).filter { ids.contains($0) }) }
            .disabled(m.busy)
        Button("Move to Library") { m.moveToLibrary(m.items.map(\.id).filter { ids.contains($0) }) }
            .disabled(m.busy || (m.moviesLibraryPath.isEmpty && m.tvLibraryPath.isEmpty))
        Button("Move Up Out of Folder") { m.moveUp(m.items.map(\.id).filter { ids.contains($0) }) }
        .disabled(m.busy)
        Button("Remove Subtitle Ads") { m.cleanSubtitles(m.items.map(\.id).filter { ids.contains($0) }) }
        Button("Embed Subtitles") { m.embedSubtitles(m.items.map(\.id).filter { ids.contains($0) }) }
        Button("Sync Subtitles") { m.syncSubtitles(m.items.map(\.id).filter { ids.contains($0) }) }
            .disabled(m.busy)
        Button("Remove Custom Icon") { m.removeIcons(Array(ids)) }
        Divider()
        Button("Generate Log for \(ids.count == 1 ? "This File" : "\(ids.count) Files")") { m.generateReport(ids) }
        Divider()
        Button("Remove from List") { m.remove(ids) }
    }
}

/// NSImage is only Sendable on macOS 14+; this box lets the icon cross from the background read on macOS 13.
private struct IconBox: @unchecked Sendable { let image: NSImage }
