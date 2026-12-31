import SwiftUI
import AppKit

struct GapReport: Identifiable {
    let id = UUID()
    let text: String
    let missingCount: Int
}

extension AppModel {
    /// Actions > Episode Gaps Report: for every TV season in the list, which aired episodes aren't there
    func episodeGapsReport() {
        let eps = (selection.isEmpty ? items : items.filter { selection.contains($0.id) })
            .filter { $0.isEpisode && $0.match?.kind == .tv && $0.parsed.season != nil }
        guard !eps.isEmpty else {
            status = "No identified TV episodes in the list. Identify them first (Cmd+I)."
            return
        }
        guard !busy else { return }
        busy = true
        status = "Checking seasons on TMDB…"
        Task {
            defer { busy = false }
            await tmdb.configure(key: tmdbKey, language: tmdbLanguage)
            // show id -> (title, season -> episode numbers you have)
            var shows: [Int: (title: String, seasons: [Int: Set<Int>])] = [:]
            for e in eps {
                guard let m = e.match, let s = e.parsed.season else { continue }
                let label = m.title + (m.year.map { " (\($0))" } ?? "")
                var entry: (title: String, seasons: [Int: Set<Int>]) = shows[m.tmdbID] ?? (title: label, seasons: [:])
                entry.seasons[s, default: []].formUnion(e.parsed.episodes)
                shows[m.tmdbID] = entry
            }
            let today = ISO8601DateFormatter().string(from: Date()).prefix(10)
            var lines: [String] = []
            var missingTotal = 0
            for (id, show) in shows.sorted(by: { $0.value.title < $1.value.title }) {
                lines.append(show.title)
                let allSeasons = (try? await tmdb.seasonNumbers(show: id))?.filter { $0 > 0 } ?? []
                for (season, have) in show.seasons.sorted(by: { $0.key < $1.key }) {
                    guard let info = try? await tmdb.season(show: id, season: season) else {
                        lines.append(String(format: "  Season %02d: couldn't load from TMDB", season))
                        continue
                    }
                    let aired = info.episodes.filter { !$0.value.airDate.isEmpty && $0.value.airDate.prefix(10) <= today }.map(\.key)
                    let missing = aired.filter { !have.contains($0) }.sorted()
                    let upcoming = info.episodes.count - aired.count
                    missingTotal += missing.count
                    var line = String(format: "  Season %02d: %d of %d aired episodes", season, have.intersection(aired).count, aired.count)
                    if missing.isEmpty {
                        line += " ✓ complete"
                    } else {
                        line += ". Missing " + missing.map { String(format: "E%02d", $0) }.joined(separator: ", ")
                    }
                    if upcoming > 0 { line += " (\(upcoming) not aired yet)" }
                    lines.append(line)
                }
                let absent = allSeasons.filter { show.seasons[$0] == nil }
                if !absent.isEmpty {
                    lines.append("  Not in the list: season " + absent.map(String.init).joined(separator: ", "))
                }
                lines.append("")
            }
            let text = lines.joined(separator: "\n")
            AppLog.write("Episode gaps report\n" + text)
            gapReport = GapReport(text: text, missingCount: missingTotal)
            status = missingTotal == 0 ? "No missing episodes in the seasons you have." : "\(missingTotal) aired episode\(missingTotal == 1 ? "" : "s") missing. See the report."
        }
    }
}

struct GapReportSheet: View {
    let report: GapReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Episode Gaps").font(.title2.bold())
            Text(report.missingCount == 0 ? "Every aired episode of the seasons in your list is there."
                 : "\(report.missingCount) aired episode\(report.missingCount == 1 ? " is" : "s are") missing from the seasons in your list.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(report.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 260)
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
    }
}
