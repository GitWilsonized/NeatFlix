import SwiftUI

/// Collapsible right-hand pane: a full technical breakdown of the selected file, or a summary of
/// the whole list when zero or several files are selected. It reads the same ffprobe data Marquee
/// refreshes after every convert, so it always reflects the files as they are now.
struct AnalysisPane: View {
    @EnvironmentObject var m: AppModel

    private var scope: [MediaItem] {
        m.selection.count > 1 ? m.items.filter { m.selection.contains($0.id) } : m.items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Analysis").font(.system(size: 17, weight: .bold))
                Spacer()
                if let item = m.selectedItem, item.info != nil {
                    Text(Fmt.verdict(item).label)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Fmt.verdict(item).color.opacity(0.18)))
                        .foregroundStyle(Fmt.verdict(item).color)
                }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 10)
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let item = m.selectedItem {
                        FileAnalysis(item: item)
                    } else if m.items.isEmpty {
                        Text("Add files to see their codecs, tracks and languages.")
                            .font(.callout).foregroundStyle(Theme.slate)
                    } else {
                        LibrarySummary(items: scope, title: m.selection.count > 1 ? "\(scope.count) selected files" : "All \(scope.count) files")
                    }
                }
                .padding(16)
            }
        }
    }
}

// MARK: - One file

private struct FileAnalysis: View {
    let item: MediaItem

    var body: some View {
        if let info = item.info {
            Section2(title: "File", icon: "doc") {
                Row("Name", item.fileName)
                Row("Container", Fmt.container(info, ext: item.ext))
                Row("Size", Fmt.bytes(info.size))
                Row("Duration", Fmt.duration(info.duration))
                Row("Overall bitrate", Fmt.bitrate(info.bitRate))
                Row("Chapters", info.chapters == 0 ? "None" : "\(info.chapters)")
                if !info.containerTitle.isEmpty { Row("Title tag", info.containerTitle) }
                if !info.encoder.isEmpty { Row("Encoder", info.encoder) }
            }

            let videos = info.streams.filter { $0.type == "video" && !$0.isCoverArt }
            ForEach(videos, id: \.index) { v in
                Section2(title: videos.count > 1 ? "Video #\(v.index)" : "Video", icon: "film") {
                    Row("Codec", [v.codecName, v.profile].filter { !$0.isEmpty }.joined(separator: " · "))
                    Row("Resolution", "\(v.width) × \(v.height)  (\(info.resolution))")
                    Row("Aspect ratio", Fmt.aspectName(v.aspect))
                    Row("Frame rate", v.frameRate > 0 ? String(format: "%.3g fps", v.frameRate) : "—")
                    Row("Scan", v.scanType)
                    Row("Bit depth", v.bitDepth > 0 ? "\(v.bitDepth)-bit" + (v.pixelFormat.isEmpty ? "" : " (\(v.pixelFormat))") : "—")
                    Row("HDR", v.hdr.isEmpty ? "SDR" : v.hdr)
                    if !v.colorPrimaries.isEmpty { Row("Colour", v.colorPrimaries.uppercased()) }
                    Row("Bitrate", Fmt.bitrate(v.bitRate))
                }
            }

            let audio = info.streams.filter { $0.type == "audio" }
            Section2(title: "Audio · \(audio.count) track\(audio.count == 1 ? "" : "s")", icon: "speaker.wave.2") {
                if audio.isEmpty { Text("No audio").font(.callout).foregroundStyle(Theme.slate) }
                ForEach(audio, id: \.index) { a in
                    TrackRow(
                        title: Fmt.language(a.language),
                        detail: [Fmt.audioFormat(a), Fmt.layout(a), a.sampleRate > 0 ? "\(a.sampleRate / 1000) kHz" : "",
                                 a.bitRate > 0 ? Fmt.bitrate(a.bitRate) : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                        note: a.title,
                        badges: [a.isDefault ? "Default" : "", a.isForced ? "Forced" : "",
                                 AppleSupport.audioOK(a.codec) ? "" : "Not Apple-native"].filter { !$0.isEmpty })
                }
            }

            let subs = info.streams.filter { $0.type == "subtitle" }
            Section2(title: "Subtitles · \(subs.count + item.externalSubs.count)", icon: "captions.bubble") {
                if subs.isEmpty && item.externalSubs.isEmpty { Text("None").font(.callout).foregroundStyle(Theme.slate) }
                ForEach(subs, id: \.index) { s in
                    TrackRow(title: Fmt.language(s.language),
                             detail: s.codecName + (s.isTextSubtitle ? " · text" : " · image"),
                             note: s.title,
                             badges: [s.isDefault ? "Default" : "", s.isForced ? "Forced" : "", s.isHearingImpaired ? "SDH" : ""].filter { !$0.isEmpty })
                }
                ForEach(item.externalSubs) { s in
                    TrackRow(title: Fmt.language(threeLetter(s.language)), detail: "Sidecar file · " + (s.name as NSString).pathExtension.uppercased(),
                             note: s.name, badges: s.include ? ["Will embed"] : [])
                }
            }

            let attachments = info.streams.filter { $0.type == "attachment" || $0.isCoverArt }
            if !attachments.isEmpty {
                Section2(title: "Attachments · \(attachments.count)", icon: "paperclip") {
                    let fonts = attachments.filter(\.isFontAttachment).count
                    let art = attachments.filter(\.isCoverArt).count
                    if fonts > 0 { Row("Fonts", "\(fonts)") }
                    if art > 0 { Row("Cover art", "\(art)") }
                    let other = attachments.count - fonts - art
                    if other > 0 { Row("Other", "\(other)") }
                }
            }

            let notes = Insights.forFile(item)
            if !notes.isEmpty {
                Section2(title: "Insights", icon: "lightbulb") {
                    ForEach(notes, id: \.text) { n in
                        Label { Text(n.text).font(.callout).fixedSize(horizontal: false, vertical: true) } icon: {
                            Image(systemName: n.icon).foregroundStyle(n.color)
                        }
                    }
                }
            }
        } else {
            Text("No track info for this file yet. \(appName) reads it with ffprobe when files are added; check that ffmpeg is set up (Settings > Tools).")
                .font(.callout).foregroundStyle(Theme.slate)
        }
    }
}

// MARK: - Several files

private struct LibrarySummary: View {
    let items: [MediaItem]
    let title: String

    var body: some View {
        let infos = items.compactMap(\.info)
        Section2(title: title, icon: "square.stack.3d.up") {
            Row("Total size", Fmt.bytes(infos.reduce(0) { $0 + $1.size }))
            Row("Total runtime", Fmt.duration(infos.reduce(0) { $0 + ($1.duration ?? 0) }))
            Row("Analysed", "\(infos.count) of \(items.count)")
        }
        Breakdown(title: "Resolution", icon: "rectangle.on.rectangle", counts: count(infos.map { $0.resolution.isEmpty ? "Unknown" : $0.resolution }))
        Breakdown(title: "Video codec", icon: "film", counts: count(infos.map { $0.videoCodec.isEmpty ? "Unknown" : $0.videoCodec }))
        Breakdown(title: "HDR", icon: "sun.max", counts: count(infos.map { $0.hdr.isEmpty ? "SDR" : $0.hdr }))
        Breakdown(title: "Main audio", icon: "speaker.wave.2", counts: count(infos.compactMap { i in i.firstAudio.map { Fmt.audioFormat($0) + " " + Fmt.layout($0) } }))
        Breakdown(title: "Audio languages", icon: "globe",
                  counts: count(infos.flatMap { i in Set(i.streams.filter { $0.type == "audio" }.map { Fmt.language($0.language) }) }))
        Breakdown(title: "Subtitle languages", icon: "captions.bubble",
                  counts: count(infos.flatMap { i in Set(i.streams.filter { $0.type == "subtitle" }.map { Fmt.language($0.language) }) }))
        Breakdown(title: "Container", icon: "shippingbox", counts: count(items.map { $0.ext.uppercased() }))
        let flagged = items.filter { !Insights.forFile($0).filter { $0.isWarning }.isEmpty }
        if !flagged.isEmpty {
            Section2(title: "Worth a look · \(flagged.count)", icon: "exclamationmark.triangle") {
                ForEach(flagged.prefix(12)) { i in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.fileName).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(Insights.forFile(i).filter(\.isWarning).map(\.short).joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.slate)
                    }
                }
            }
        }
    }

    private func count(_ values: [String]) -> [(String, Int)] {
        Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }
}

private struct Breakdown: View {
    let title: String
    let icon: String
    let counts: [(String, Int)]

    var body: some View {
        if !counts.isEmpty {
            let top = counts.map { $0.1 }.max() ?? 1
            Section2(title: title, icon: icon) {
                ForEach(Array(counts.prefix(8).enumerated()), id: \.offset) { pair in
                    let i = pair.offset
                    let c = pair.element
                    HStack(spacing: 8) {
                        Text(c.0).font(.callout).lineLimit(1).frame(width: 110, alignment: .leading)
                        GeometryReader { g in
                            Capsule().fill(Theme.cardRaised)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(i == 0 ? Theme.accent : Theme.accentLight.opacity(0.55))
                                        .frame(width: max(6, g.size.width * CGFloat(c.1) / CGFloat(top)))
                                }
                        }
                        .frame(height: 7)
                        Text("\(c.1)").font(.caption.monospacedDigit()).foregroundStyle(Theme.slate).frame(width: 28, alignment: .trailing)
                    }
                }
            }
        }
    }
}

// MARK: - Building blocks

private struct Section2<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accentLight)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12, raised: true)
    }
}

private struct Row: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.callout).foregroundStyle(Theme.slate)
            Spacer(minLength: 10)
            Text(value.isEmpty ? "—" : value).font(.callout).multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}

private struct TrackRow: View {
    let title: String
    let detail: String
    let note: String
    let badges: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).font(.callout.weight(.semibold))
                ForEach(badges, id: \.self) { b in
                    Text(b).font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill((b == "Not Apple-native" ? Theme.danger : Theme.accent).opacity(0.18)))
                        .foregroundStyle(b == "Not Apple-native" ? Theme.danger : Theme.accentLight)
                }
            }
            Text(detail).font(.caption).foregroundStyle(Theme.slate)
            if !note.isEmpty { Text(note).font(.caption2).foregroundStyle(Theme.slate.opacity(0.8)).lineLimit(1).truncationMode(.middle) }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Formatting and insights

enum AppleSupport {
    /// Audio Apple TV / Infuse / QuickTime play without transcoding
    static let audio: Set<String> = ["aac", "ac3", "eac3", "alac", "mp3", "flac", "opus"]
    static func audioOK(_ codec: String) -> Bool { audio.contains(codec) }
    static let video: Set<String> = ["h264", "hevc", "av1", "mpeg4", "prores"]
}

enum Fmt {
    static func bytes(_ b: Int64) -> String {
        b <= 0 ? "—" : ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static func duration(_ d: Double?) -> String {
        guard let d, d > 0 else { return "—" }
        let s = Int(d.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func bitrate(_ bps: Int) -> String {
        guard bps > 0 else { return "—" }
        return bps >= 1_000_000 ? String(format: "%.1f Mb/s", Double(bps) / 1_000_000) : "\(bps / 1000) kb/s"
    }

    static func container(_ info: MediaInfo, ext: String) -> String {
        let name = info.formatName.isEmpty ? "" : " (\(info.formatName))"
        return ext.uppercased() + name
    }

    static func language(_ code: String) -> String {
        if code.isEmpty || code == "und" { return "Undetermined" }
        return Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    /// Named ratios read better than numbers
    static func aspectName(_ dar: String) -> String {
        guard let r = Double(dar.replacingOccurrences(of: ":1", with: "")) else { return dar.isEmpty ? "—" : dar }
        let known: [(Double, String)] = [(1.33, "4:3"), (1.78, "16:9"), (1.85, "Flat 1.85"), (2.0, "2:1 Univisium"),
                                         (2.2, "2.20 Todd-AO"), (2.35, "Scope 2.35"), (2.39, "Scope 2.39"), (2.4, "Scope 2.40")]
        if let k = known.first(where: { abs($0.0 - r) < 0.015 }) { return "\(dar)  ·  \(k.1)" }
        return dar
    }

    static func audioFormat(_ a: StreamInfo) -> String {
        let p = a.profile.lowercased()
        switch a.codec {
        case "dts":
            if p.contains("ma") { return "DTS-HD MA" + (p.contains("x") ? " (DTS:X)" : "") }
            if p.contains("hra") || p.contains("hi res") { return "DTS-HD HRA" }
            if p.contains("es") { return "DTS-ES" }
            return "DTS"
        case "truehd": return p.contains("atmos") ? "TrueHD Atmos" : "Dolby TrueHD"
        case "eac3": return p.contains("atmos") ? "E-AC3 Atmos (DD+)" : "E-AC3 (DD+)"
        case "ac3": return "AC3 (Dolby Digital)"
        case "aac": return a.profile.isEmpty ? "AAC" : "AAC " + a.profile
        default: return a.codecName
        }
    }

    static func layout(_ a: StreamInfo) -> String {
        let name = a.channelName
        if name.isEmpty { return a.channelLayout }
        return name
    }

    static func verdict(_ item: MediaItem) -> (label: String, color: Color) {
        let warnings = Insights.forFile(item).filter(\.isWarning).count
        if warnings == 0 { return ("Direct Play ready", Theme.cyan) }
        return ("\(warnings) to review", Theme.accentLight)
    }
}

struct Insight {
    let text: String
    let short: String
    let icon: String
    let color: Color
    let isWarning: Bool
}

enum Insights {
    static func forFile(_ item: MediaItem) -> [Insight] {
        guard let info = item.info else { return [] }
        var out: [Insight] = []
        func warn(_ t: String, _ s: String) { out.append(Insight(text: t, short: s, icon: "exclamationmark.circle", color: Theme.accentLight, isWarning: true)) }
        func good(_ t: String) { out.append(Insight(text: t, short: "", icon: "checkmark.circle", color: Theme.cyan, isWarning: false)) }

        let audio = info.streams.filter { $0.type == "audio" }
        let subs = info.streams.filter { $0.type == "subtitle" }
        let ext = item.ext.lowercased()

        if let v = info.mainVideo, !AppleSupport.video.contains(v.codec) {
            warn("\(v.codecName) video isn't played natively by Apple devices; Plex will transcode it.", v.codecName + " video")
        }
        if let v = info.mainVideo, v.scanType == "Interlaced" {
            warn("Interlaced video. It may show combing on modern displays.", "Interlaced")
        }
        let bad = audio.filter { !AppleSupport.audioOK($0.codec) }
        if !bad.isEmpty, !audio.contains(where: { AppleSupport.audioOK($0.codec) }) {
            warn("Only \(bad.map { Fmt.audioFormat($0) }.joined(separator: ", ")) audio. Remux to MP4 adds a compatible E-AC3/AAC copy.", "No Apple-native audio")
        } else if !bad.isEmpty {
            good("Has a compatible audio track alongside \(bad.map { Fmt.audioFormat($0) }.joined(separator: ", ")).")
        }
        if subs.contains(where: { !$0.isTextSubtitle }) {
            warn("Picture subtitles (PGS/VobSub) can't go in MP4. Remux replaces them with a text version when one is found.", "Picture subtitles")
        }
        if audio.contains(where: { $0.language == "und" }) || subs.contains(where: { $0.language == "und" }) {
            warn("Some tracks have no language tag, so players may pick the wrong one.", "Untagged languages")
        }
        if !info.containerTitle.isEmpty, info.containerTitle != item.match?.title {
            warn("Has a title tag (\"\(info.containerTitle)\") that players may show instead of the real title. Remux with \"Remove release tags\" removes it.", "Junk title tag")
        }
        if ext == "mkv" || ext == "avi" || ext == "wmv" {
            warn("\(ext.uppercased()) container: Apple TV apps and Plex on Apple devices handle MP4 more smoothly.", ext.uppercased() + " container")
        }
        if let v = info.mainVideo, v.bitRate > 0 {
            let low: Int = v.width >= 3200 ? 8_000_000 : (v.width >= 1800 ? 2_500_000 : 0)
            if low > 0 && v.bitRate < low { warn("Video bitrate (\(Fmt.bitrate(v.bitRate))) is low for \(info.resolution); expect softness.", "Low bitrate") }
        }
        if !item.externalSubs.filter(\.include).isEmpty {
            good("\(item.externalSubs.filter(\.include).count) subtitle file(s) will be embedded on Remux.")
        }
        if out.filter(\.isWarning).isEmpty { good("Should Direct Play in Plex and Infuse on Apple devices.") }
        return out
    }
}
