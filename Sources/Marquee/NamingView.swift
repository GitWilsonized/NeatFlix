import SwiftUI

/// Wrapping row layout for token chips
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}

struct Chip: View {
    let text: String
    var isToken = true
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(isToken ? .callout.weight(.semibold) : .callout.monospaced())
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.caption2.bold()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isToken ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isToken ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.3))
        )
    }
}

struct NamingView: View {
    @EnvironmentObject var m: AppModel
    @State private var kind: MatchKind = .movie
    @State private var customText = ""

    private var parts: Binding<[TemplatePart]> {
        kind == .movie ? $m.movieTemplate : $m.tvTemplate
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("", selection: $kind) {
                        Text("Movies").tag(MatchKind.movie)
                        Text("TV Episodes").tag(MatchKind.tv)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                    Spacer()
                    Menu("Presets") {
                        ForEach(Naming.presets) { p in
                            Button(p.name) { m.applyPreset(p) }
                        }
                    }
                    .fixedSize()
                }

                section("Template") {
                    TemplateBar(parts: parts)
                    Text("Drag to reorder, drop new pieces on a chip to insert before it, or click a piece below to add it at the end.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("Preview") {
                    Text(preview)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                    Text(m.selectedItem == nil ? "Sample file. Select a file in the list to preview it." : "Selected file")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("Attributes") {
                    FlowLayout {
                        ForEach(kind == .movie ? Token.movieTokens : Token.tvTokens) { t in
                            Chip(text: t.rawValue)
                                .help(t.help)
                                .draggable("token:\(t.rawValue)")
                                .onTapGesture { parts.wrappedValue.append(.token(t)) }
                        }
                    }
                }

                section("Separators and text") {
                    FlowLayout {
                        ForEach(Naming.separators, id: \.self) { s in
                            Chip(text: s == " " ? "␣ space" : s, isToken: false)
                                .draggable("text:\(s)")
                                .onTapGesture { parts.wrappedValue.append(.text(s)) }
                        }
                    }
                    HStack {
                        TextField("Custom text", text: $customText)
                        Button("Add") {
                            guard !customText.isEmpty else { return }
                            parts.wrappedValue.append(.text(customText))
                            customText = ""
                        }
                    }
                }

                section("Options") {
                    Toggle("Use dots instead of spaces", isOn: $m.useDots)
                    Toggle("Rename matching subtitle and .nfo files too", isOn: $m.renameSidecars)
                }
                section("Matching") {
                    WrapToggle("Use Apple Intelligence for files TMDB can't find", isOn: $m.useAIIdentify)
                        .help("When a file name is too messy for a TMDB search, the on-device model suggests the likely title and year. Nothing leaves this Mac.")
                    Text(AIGuess.statusText).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
    }

    private var preview: String {
        let item = m.selectedItem ?? (kind == .movie ? SampleItems.movie : SampleItems.episode)
        let template = item.isEpisode ? m.tvTemplate : m.movieTemplate
        let base = Naming.render(template, for: item, dots: m.useDots)
        return base.isEmpty ? "(empty)" : base + "." + item.ext
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }
}

struct TemplateBar: View {
    @Binding var parts: [TemplatePart]

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                Chip(text: part.display, isToken: isToken(part)) {
                    parts.remove(at: idx)
                }
                .draggable("move:\(idx)")
                .dropDestination(for: String.self) { items, _ in
                    handle(items.first, insertAt: idx)
                }
            }
            Text(parts.isEmpty ? "Drop attributes here" : "Drop here")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.secondary))
                .dropDestination(for: String.self) { items, _ in
                    handle(items.first, insertAt: parts.count)
                }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }

    private func isToken(_ p: TemplatePart) -> Bool {
        if case .token = p { return true }
        return false
    }

    private func handle(_ payload: String?, insertAt index: Int) -> Bool {
        guard let payload else { return false }
        if payload.hasPrefix("token:"), let t = Token(rawValue: String(payload.dropFirst(6))) {
            parts.insert(.token(t), at: min(index, parts.count))
            return true
        }
        if payload.hasPrefix("text:") {
            parts.insert(.text(String(payload.dropFirst(5))), at: min(index, parts.count))
            return true
        }
        if payload.hasPrefix("move:"), let from = Int(payload.dropFirst(5)), parts.indices.contains(from) {
            let item = parts.remove(at: from)
            let to = from < index ? index - 1 : index
            parts.insert(item, at: min(max(0, to), parts.count))
            return true
        }
        return false
    }
}

enum SampleItems {
    static let info = MediaInfo(duration: 8160, streams: [
        StreamInfo(index: 0, type: "video", codec: "hevc", language: "eng", title: "", channels: 0, width: 3840, height: 1600,
                   isDefault: true, isForced: false, isHearingImpaired: false, isCoverArt: false, filename: "", mimetype: "", hdr: "DV HDR10"),
        StreamInfo(index: 1, type: "audio", codec: "truehd", language: "eng", title: "", channels: 8, width: 0, height: 0,
                   isDefault: true, isForced: false, isHearingImpaired: false, isCoverArt: false, filename: "", mimetype: "", hdr: "")
    ])

    static var movie: MediaItem {
        var p = ParsedName()
        p.title = "The Matrix"
        p.year = 1999
        p.source = "BluRay"
        p.edition = "Remastered"
        var item = MediaItem(url: URL(fileURLWithPath: "/Movies/The.Matrix.1999.2160p.BluRay.mkv"), parsed: p)
        item.match = Match(kind: .movie, tmdbID: 603, title: "The Matrix", year: 1999, overview: "")
        item.info = info
        return item
    }

    static var episode: MediaItem {
        var p = ParsedName()
        p.title = "Breaking Bad"
        p.season = 1
        p.episodes = [1]
        p.source = "WEB-DL"
        var item = MediaItem(url: URL(fileURLWithPath: "/TV/Breaking.Bad.S01E01.1080p.WEB-DL.mkv"), parsed: p)
        item.match = Match(kind: .tv, tmdbID: 1396, title: "Breaking Bad", year: 2008, overview: "")
        item.episodeTitles = ["Pilot"]
        item.info = info
        return item
    }
}
