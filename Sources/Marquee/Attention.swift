import SwiftUI
import AppKit

/// Why a file "needs attention", in plain words: a short label for the list, a sentence saying what's wrong,
/// and what to do about it. Problems (red) stop a step from working; warnings (yellow) are worth a look.
struct Issue: Identifiable, Hashable {
    enum Kind { case problem, warning }
    let id = UUID()
    let kind: Kind
    let short: String       // fits in the Issues column: "Remux failed", "No English subtitle"
    let detail: String      // one sentence: what's wrong
    let fix: String?        // what to do

    var icon: String { kind == .problem ? "xmark.octagon.fill" : "exclamationmark.triangle.fill" }
    var color: Color { kind == .problem ? Theme.danger : .yellow }
}

extension AppModel {
    func issues(_ it: MediaItem) -> [Issue] {
        var out: [Issue] = []
        if let f = it.failure {
            out.append(Issue(kind: .problem, short: "\(f.step) failed", detail: f.summary, fix: f.advice))
        } else if case .error(let msg) = it.status, msg != "Cancelled" {
            out.append(Issue(kind: .problem, short: "Error", detail: msg, fix: nil))
        }
        if case .notFound = it.status {
            out.append(Issue(kind: .problem, short: "Not identified",
                             detail: "TMDB had nothing for “\(it.parsed.title)”\(it.parsed.year.map { " (\($0))" } ?? "").",
                             fix: "Right-click > Change Match… to search by another title, or fix the file name and Identify again."))
        }
        if missingSubtitles(it) {
            let langs = list(keepSubLangs).map { languageDisplayName(threeLetter($0)) }
            let what = langs.isEmpty ? "subtitle" : langs.count == 1 ? "\(langs[0]) subtitle" : "subtitle in \(langs.joined(separator: ", "))"
            out.append(Issue(kind: .warning, short: "No \(what)",
                             detail: "There's no \(what) in the file or beside it.",
                             fix: "Subtitles tab > Search, or set “Fetch missing subtitles” to Ask me first."))
        }
        if subtitleSyncUnverified(it) {
            out.append(Issue(kind: .warning, short: "Subtitle timing unchecked",
                             detail: "A subtitle file couldn't be confirmed to line up with the dialogue.",
                             fix: "Play a minute or two to check, or Actions > Sync Subtitles (Ctrl+Cmd+S)."))
        }
        for w in matchWarnings(it) {
            out.append(Issue(kind: .warning, short: "Check the match", detail: w,
                             fix: "Right-click > Change Match… if it's the wrong one."))
        }
        return out
    }

    /// Plain list for the alert and the tooltip
    func issueText(_ list: [Issue]) -> String {
        list.map { i in "• \(i.short): \(i.detail)" + (i.fix.map { "\n   What to do: \($0)" } ?? "") }.joined(separator: "\n\n")
    }

    func showIssues(_ it: MediaItem) {
        let list = issues(it)
        guard !list.isEmpty else { return }
        if list.count == 1, let f = it.failure, !convertFailed(it) {       // a failure has its technical detail too
            Explain.show(f, file: it.fileName)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = list.contains { $0.kind == .problem } ? .critical : .warning
        alert.messageText = "\(list.count == 1 ? "1 issue" : "\(list.count) issues"): \(it.fileName)"
        alert.informativeText = issueText(list)
        alert.addButton(withTitle: "OK")
        if it.failure != nil { alert.addButton(withTitle: "Technical Details…") }
        if convertFailed(it) { alert.addButton(withTitle: "Retry") }
        switch alert.runModal() {
        case .alertSecondButtonReturn: if let f = it.failure { Explain.show(f, file: it.fileName) }
        case .alertThirdButtonReturn: retryConvert([it.id])
        default: break
        }
    }
}

/// Issues column / card badge: icon plus the first issue in a few words; hover for everything, click for the full list.
/// The model is passed in, not read from the environment: Table cells being torn down (Delete key) can be redrawn
/// without the window's environment, and an @EnvironmentObject there crashes the app.
struct IssuesCell: View {
    @ObservedObject var m: AppModel
    let item: MediaItem
    var iconOnly = false

    var body: some View {
        HStack(spacing: 6) { content }
    }

    @ViewBuilder private var content: some View {
        let list = m.issues(item)
        if let first = list.first {
            let worst = list.first { $0.kind == .problem } ?? first
            Button { m.showIssues(item) } label: {
                HStack(spacing: 5) {
                    Image(systemName: worst.icon).foregroundStyle(worst.color)
                    if !iconOnly {
                        Text(worst.short).lineLimit(1).truncationMode(.tail)
                        if list.count > 1 {
                            Text("+\(list.count - 1)").font(.caption2.weight(.bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.25)))
                        }
                    }
                }
                .font(.caption)
                .padding(iconOnly ? 5 : 0)
                .background { if iconOnly { Circle().fill(.black.opacity(0.55)) } }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(m.issueText(list) + "\n\nClick for details.")
            if !iconOnly && m.convertFailed(item) {
                Button { m.retryConvert([item.id]) } label: {
                    Label("Retry", systemImage: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(m.busy)
                .help(item.convertAttempts >= 2 ? "Try again (it has failed \(item.convertAttempts) times; you'll be told why if it fails again)"
                                                : "Try again")
            }
        }
    }
}

/// Top of the Info tab: what's wrong with the selected file and what to do
struct IssuesCard: View {
    @EnvironmentObject var m: AppModel
    let item: MediaItem

    var body: some View {
        let list = m.issues(item)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Needs attention").font(.headline)
                ForEach(list) { i in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: i.icon).foregroundStyle(i.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.short).font(.callout.weight(.semibold))
                            Text(i.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let fix = i.fix {
                                Text(fix).font(.caption).foregroundStyle(Theme.accentLight)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if item.failure != nil {
                    HStack {
                        if m.convertFailed(item) {
                            Button("Retry") { m.retryConvert([item.id]) }.disabled(m.busy)
                            if item.convertAttempts >= 2, let fix = item.failure?.fix, fix.retries {
                                Button(fix.label) { m.applyConvertFix(fix, id: item.id) }.disabled(m.busy)
                            }
                        }
                        Button("Technical Details…") { if let f = item.failure { Explain.show(f, file: item.fileName) } }
                    }
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.yellow.opacity(0.35)))
        }
    }
}
