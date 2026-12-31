import SwiftUI

/// Says at a glance whether a step copies tracks (Remux) or re-encodes them (Transcode)
struct ModeBadge: View {
    let reencodes: Bool
    var body: some View {
        Label(reencodes ? "Re-encodes, some quality loss" : "No re-encode, no quality loss",
              systemImage: reencodes ? "slider.horizontal.3" : "checkmark.seal.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(reencodes ? Color.orange : Color.green)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((reencodes ? Color.orange : Color.green).opacity(0.15), in: Capsule())
            .help(reencodes
                  ? "Transcode decodes the picture and compresses it again, smaller. It's slower and some detail is lost for good."
                  : "Remux copies the tracks into a new file without decoding them. The picture and sound are bit-for-bit the original's.")
    }
}

/// Dark dashboard look: charcoal background, raised rounded cards, blue accents.
enum Theme {
    static let background = Color(red: 0.110, green: 0.118, blue: 0.137)   // #1C1E23
    static let card       = Color(red: 0.157, green: 0.169, blue: 0.196)   // #282B32
    static let cardRaised = Color(red: 0.192, green: 0.204, blue: 0.235)   // #31343C
    static let stroke     = Color.white.opacity(0.06)

    static let accent      = Color(red: 0.231, green: 0.510, blue: 0.965)  // #3B82F6
    static let accentLight = Color(red: 0.490, green: 0.725, blue: 1.000)  // #7DB9FF
    static let accentDeep  = Color(red: 0.118, green: 0.251, blue: 0.686)  // #1E40AF
    static let cyan        = Color(red: 0.384, green: 0.851, blue: 0.957)  // #62D9F4
    static let slate       = Color(red: 0.561, green: 0.639, blue: 0.749)  // #8FA3BF
    static let danger      = Color(red: 0.937, green: 0.408, blue: 0.408)  // errors only

    static let accentGradient = LinearGradient(colors: [accentLight, accent, accentDeep],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
    static let cornerRadius: CGFloat = 18
}

extension View {
    /// Rounded dashboard card
    func card(padding: CGFloat = 16, raised: Bool = false) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(raised ? Theme.cardRaised : Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(Theme.stroke)
            )
    }
}

/// Text tabs with a short blue underline under the selected one
struct UnderlineTabs<T: Hashable & Identifiable>: View {
    let tabs: [T]
    @Binding var selection: T
    let title: (T) -> String
    @Namespace private var ns

    // Tab names never wrap: tighter spacing when the pane is narrow, then a sideways-scrolling row
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(spacing: 22)
            row(spacing: 14)
            ScrollView(.horizontal, showsIndicators: false) { row(spacing: 14) }
        }
    }

    private func row(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(tabs) { t in
                let on = t == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) { selection = t }
                } label: {
                    VStack(spacing: 6) {
                        Text(title(t))
                            .font(.system(size: 13, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.white : Theme.slate)
                            .lineLimit(1)
                            .fixedSize()
                        ZStack {
                            Capsule().fill(Color.clear).frame(width: 22, height: 3)
                            if on {
                                Capsule().fill(Theme.accent).frame(width: 22, height: 3)
                                    .matchedGeometryEffect(id: "underline", in: ns)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Library summary above the file list: a match-progress ring plus three stat cards
struct DashboardHeader: View {
    @EnvironmentObject var m: AppModel

    private var total: Int { m.items.count }
    private var matched: Int { m.items.filter { $0.match != nil }.count }
    private var processed: Int {
        m.items.filter { if case .renamed = $0.status { return true }; if case .done = $0.status { return true }; return false }.count
    }
    private var attention: Int {
        m.items.filter { m.needsAttention($0) }.count
    }
    private var episodes: Int { m.items.filter(\.isEpisode).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Library").font(.system(size: 28, weight: .bold))
                    if !m.hasTMDBKey { KeyWarningChip(text: "No TMDB key", help: "Files can't be identified, renamed or given artwork. Run All still cleans, remuxes and handles subtitles.") }
                    if !m.ffmpegFound { KeyWarningChip(text: "ffmpeg not found", help: "Remuxing, transcoding and embedding are off until ffmpeg is installed.") }
                    if !m.watchFolderPath.isEmpty {
                        // Eye turns watching on and off; ⟳ checks right away
                        let on = m.watchEnabled
                        let name = URL(fileURLWithPath: m.watchFolderPath).lastPathComponent
                        HStack(spacing: 6) {
                            Button { m.toggleWatching() } label: { Image(systemName: on ? "eye.fill" : "eye.slash") }
                                .buttonStyle(.plain)
                                .help(on ? "Pause watching \(name)" : "Start watching \(name) again")
                            Text(on ? "Watching \(name)" : "Not watching \(name)")
                            if on && !m.watchNote.isEmpty {
                                Text("· \(m.watchNote)").foregroundStyle(.secondary)
                            }
                            Button { m.checkWatchFolderNow() } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.plain)
                                .disabled(m.busy)
                                .help("Check for finished downloads now (Ctrl+Cmd+W)")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill((on ? Theme.cyan : Color.secondary).opacity(0.16)))
                        .foregroundStyle(on ? Theme.cyan : Color.secondary)
                        .help(watchHelp)
                    }
                    Spacer()
                }
                Text(total == 0 ? "Drop movies or TV episodes to get started"
                                : "\(total - episodes) movies · \(episodes) episodes")
                    .font(.callout).foregroundStyle(Theme.slate)
            }
            // Four cards in a row when there's room, otherwise a 2 × 2 grid so labels never truncate
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { cards }
                    .frame(minWidth: 4 * 165 + 3 * 14)
                    .frame(height: 86)
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        ringCard
                        matchedCard
                    }
                    HStack(spacing: 12) {
                        processedCard
                        attentionCard
                    }
                }
                .frame(height: 2 * 84 + 12)
            }
        }
    }

    /// Hover text for the watch chip: each waiting file's reason, or what watching does
    private var watchHelp: String {
        guard m.watchEnabled else { return "Watching is paused. Click the eye to start again." }
        if !m.watchDetails.isEmpty {
            var lines = Array(m.watchDetails.prefix(20))
            if m.watchDetails.count > 20 { lines.append("…and \(m.watchDetails.count - 20) more") }
            return "Waiting on:\n" + lines.joined(separator: "\n")
        }
        let action = m.watchAction == "runAll" ? "put through Run All" : "added to the list"
        return "New downloads in \(m.watchFolderPath) are \(action) once finished (checked every \(m.watchInterval) seconds). Click the eye to pause."
    }

    @ViewBuilder private var cards: some View {
        ringCard
        matchedCard
        processedCard
        attentionCard
    }
    private var matchedCard: some View {
        StatCard(icon: "sparkle.magnifyingglass", value: "\(matched)", label: "Matched", tint: Theme.accent)
    }
    private var processedCard: some View {
        StatCard(icon: "checkmark", value: "\(processed)", label: "Processed", tint: Theme.cyan)
    }
    private var attentionCard: some View {
        StatCard(icon: attention > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal", value: "\(attention)", label: "Need attention",
                 tint: attention > 0 ? .yellow : Theme.slate)
            .contentShape(Rectangle())
            .onTapGesture { if attention > 0 { m.filterKind = m.filterKind == .attention ? .all : .attention } }
            .help(attention > 0 ? "Click to show only these files (click again for all). The Issues column says what's wrong; hover or click it for details." : "Nothing needs a look")
    }

    private var ringCard: some View {
        let fraction = total == 0 ? 0 : Double(matched) / Double(total)
        return HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Theme.cardRaised, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors: [Theme.accentDeep, Theme.accent, Theme.accentLight, Theme.cyan],
                                            center: .center),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.5), value: fraction)
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.system(size: 13, weight: .bold)).monospacedDigit()
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(total)").font(.system(size: 22, weight: .bold)).monospacedDigit()
                Text("Files").font(.caption).foregroundStyle(Theme.slate).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

struct StatCard: View {
    let icon: String
    let value: String
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit()
                Text(label).font(.caption).foregroundStyle(Theme.slate).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}


/// Orange capsule in the dashboard header that opens the Setup Assistant
struct KeyWarningChip: View {
    @EnvironmentObject var m: AppModel
    let text: String
    let help: String
    var body: some View {
        Button { m.showSetup = true } label: {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.orange.opacity(0.18)))
                .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .help(help + " Click to set up.")
    }
}
