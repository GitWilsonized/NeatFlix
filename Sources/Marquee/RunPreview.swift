import SwiftUI

/// What Run All is about to do, file by file, shown before anything changes
struct RunPlan: Identifiable {
    struct Step: Identifiable {
        let id = UUID()
        let icon: String
        let text: String
        var warning = false
    }
    struct File: Identifiable {
        let id: UUID
        let name: String
        var steps: [Step]
    }
    let id = UUID()
    let ids: [UUID]
    var files: [File]
    var untouched: [String]
    var frees: Int64 = 0         // rough disk space freed (junk trashed, originals replaced by smaller files)
    var warnings: Int { files.reduce(0) { $0 + $1.steps.filter(\.warning).count } }
}

extension AppModel {
    /// Identifies unmatched files (no file changes), then works out every step without touching anything
    func prepareRunAllPreview() {
        let ids = targets
        guard !ids.isEmpty, !busy else { return }
        busy = true
        cancelRequested = false
        Task {
            defer { busy = false }
            let unmatched = ids.filter { id in items.first { $0.id == id }?.match == nil }
            if !unmatched.isEmpty && !tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty {
                beginUndo("Identify", keepWithoutFiles: true)
                let ok = await identifyItems(unmatched)
                endUndo()
                guard ok else { return }
            }
            status = "Working out what Run All will do…"
            runPlan = await buildPlan(ids)
            status = "Review the Run All preview."
        }
    }

    private func buildPlan(_ ids: [UUID]) async -> RunPlan {
        let fm = FileManager.default
        let noKey = tmdbKey.trimmingCharacters(in: .whitespaces).isEmpty
        let matchedItems = ids.compactMap { id in items.first { $0.id == id } }.filter { noKey || $0.match != nil }
        let untouched = ids.compactMap { id in items.first { $0.id == id } }.filter { !noKey && $0.match == nil }.map(\.fileName)
        var junk: [URL] = []
        if cleanupInRunAll {
            let videos = matchedItems.map(\.url)
            junk = await Task.detached { Cleanup.plan(for: videos).trash }.value
        }
        var files: [RunPlan.File] = []
        var frees: Int64 = 0
        for j in junk { frees += AppModel.diskSize(j) }
        for item in matchedItems {
            let m = item.match
            var steps: [RunPlan.Step] = []
            let folder = item.url.deletingLastPathComponent()
            if m == nil {
                steps.append(.init(icon: "key", text: "No TMDB key: not renamed, no artwork, folders and library left as they are", warning: true))
            }
            // Anime numbering, specials, daily shows, remakes, indirect matches: worth a look before renaming
            for w in matchWarnings(item) { steps.append(.init(icon: "questionmark.circle", text: w, warning: true)) }
            if let why = Safety.writeProblem(folder) { steps.append(.init(icon: "lock", text: why + " Nothing here can be changed.", warning: true)) }

            // Clean up
            let mine = junk.filter { $0.deletingLastPathComponent() == folder || $0.deletingLastPathComponent().deletingLastPathComponent() == folder }
            if !mine.isEmpty {
                let names = mine.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
                steps.append(.init(icon: "trash", text: "Trash \(mine.count) junk item\(mine.count == 1 ? "" : "s"): \(names)\(mine.count > 3 ? "…" : "")"))
            }

            // Subtitle ads
            if cleanSubAds {
                let srts = Sidecars.find(for: item.url).filter { $0.path.lowercased().hasSuffix(".srt") }.count
                if srts > 0 { steps.append(.init(icon: "captions.bubble", text: "Remove ad lines from \(srts) subtitle file\(srts == 1 ? "" : "s"), if any")) }
            }

            // Rename
            let finalName = item.newName.isEmpty ? item.fileName : item.newName
            if finalName != item.fileName {
                steps.append(.init(icon: "pencil.line", text: "Rename to \(finalName)"))
            }
            let renamedURL = folder.appendingPathComponent(finalName)

            if subsInRunAll && !osKey.isEmpty && missingSubtitles(item) {
                steps.append(.init(icon: "captions.bubble", text: "Find a subtitle (none in your languages yet), re-time it and embed it"))
            }
            if sortExtrasInRunAll && !item.isEpisode {
                let extras = AppModel.videos(in: item.url.deletingLastPathComponent()).filter { Extras.isExtra($0) }.count
                if extras > 0 { steps.append(.init(icon: "film.stack", text: "Sort \(extras) extra\(extras == 1 ? "" : "s") into " + (libraryTarget == .kodi ? "Extras/" : "Featurettes/, Behind The Scenes/…")
                    + (convertExtrasToMP4 && ffmpegFound && remux.container != "mkv" ? " and remux them to MP4" : ""))) }
            }
            // Convert
            var finalURL = renamedURL
            if ffmpegFound, let info = item.info {
                let isMP4 = AppModel.mp4Extensions.contains(item.ext.lowercased())
                let subs = item.externalSubs.filter(\.include).count
                let job = transcodeJob(for: item)
                for n in job.notes { steps.append(.init(icon: "film", text: n, warning: n.contains("left as it is"))) }
                let tagAudio = untaggedAudioLanguage(item)
                if remux.container == "mp4" && isMP4 && subs == 0 && !job.isActive && !hasSupWork(item, container: remux.container) && tagAudio == nil {
                    steps.append(.init(icon: "checkmark.circle", text: "Already MP4, nothing to remux"))
                } else {
                    let ext = Remuxer.outputExtension(for: renamedURL, container: remux.container)
                    finalURL = renamedURL.deletingPathExtension().appendingPathExtension(ext)
                    var t = "Remux to \(ext.uppercased()) (tracks copied, nothing re-encoded)"
                    if let l = tagAudio { t += ", audio tagged \(languageDisplayName(l))" }
                    if !job.videoArgs.isEmpty {
                        let codec = transcode.codec == "hevc" ? "HEVC 10-bit" : "H.264"
                        let size = transcode.mode == "size" ? ", \(transcode.sizeSummary)" : ", constant quality \(Int(transcode.quality))"
                        t = "Transcode to \(ext.uppercased()): video re-encoded to \(codec) \(job.outWidth)×\(job.outHeight)\(size)"
                            + (job.reencodeAudio ? ", audio to \(transcode.audioCodec == "eac3" ? "E-AC3 5.1" : "AAC stereo")" : "")
                    } else if job.reencodeAudio {
                        t = "Remux to \(ext.uppercased()): video copied, audio re-encoded to \(transcode.audioCodec == "eac3" ? "E-AC3 5.1" : "AAC stereo")"
                    }
                    let sups = hasSupWork(item, container: remux.container) ? AppModel.supSidecars(for: item.url).count : 0
                    if sups > 0 { t += ", read \(sups) .sup picture subtitle file\(sups == 1 ? "" : "s") to text or drop \(sups == 1 ? "it" : "them") if a text version is going in" }
                    if subs > 0 { t += ", embed \(subs) subtitle file\(subs == 1 ? "" : "s")" + (autoSyncSubs ? " (timing checked against the dialogue)" : "") + (trashEmbeddedSubs ? " then trash them" : "") }
                    steps.append(.init(icon: "arrow.triangle.2.circlepath", text: t))
                    let replacing = finalURL.path == renamedURL.path
                    let ruleTrashes = trashesOriginal(isMKV: item.ext.lowercased() == "mkv", transcoded: job.isActive)
                    let trashIt = replacing ? !(job.isActive && !ruleTrashes) : ruleTrashes
                    let losesImageSubs = remux.container == "mp4" && !remux.extractImageSubs && !dropUnreadableImageSubs
                        && info.streams.contains { $0.type == "subtitle" && !$0.isTextSubtitle && !($0.codec == "hdmv_pgs_subtitle" && ocrImageSubs)
                            && !($0.codec == "dvd_subtitle" && (vobSubReplaced($0, item: item) || (preferTextSubs && subDownloadMode != "never" && !osKey.isEmpty))) }
                    if trashIt && !replacing && !losesImageSubs {
                        steps.append(.init(icon: "trash", text: "Original \(item.ext.uppercased()) goes to the Trash" + (job.isActive ? " (transcoded)" : "")))
                    } else if !trashIt && job.isActive {
                        steps.append(.init(icon: "doc.on.doc", text: replacing ? "Original kept as “\(renamedURL.deletingPathExtension().lastPathComponent) (original).\(item.ext)” (transcoded originals are kept)"
                                                                         : "Original \(item.ext.uppercased()) kept (transcoded originals are kept)"))
                    }
                    if trashIt && !losesImageSubs, let est = estimatedOutputSize(item, job: job), info.size > est {
                        frees += info.size - est
                        if info.size - est > 100_000_000 {
                            steps.append(.init(icon: "externaldrive.badge.checkmark", text: "Frees about \(formatBytes(info.size - est)) (\(formatBytes(info.size)) → about \(formatBytes(est)))"))
                        }
                    }
                    let ticked = trackSelection(for: item)
                    let pgsTicked = info.streams.filter { $0.type == "subtitle" && $0.codec == "hdmv_pgs_subtitle" && ticked.contains($0.index) }
                    let pgsCount = pgsTicked.filter { !vobSubReplaced($0, item: item) }.count
                    if remux.container == "mp4" && preferTextSubs && subDownloadMode != "never" && !osKey.isEmpty && pgsCount > 0 {
                        steps.append(.init(icon: "arrow.down.circle", text: "Look for a text subtitle to download before reading PGS pictures (OCR only if none is found)"))
                    }
                    if remux.container == "mp4" && ocrImageSubs && pgsCount > 0 {
                        steps.append(.init(icon: "text.viewfinder", text: "Read up to \(pgsCount) PGS subtitle track\(pgsCount == 1 ? "" : "s") to text (OCR) and embed in the MP4 (takes a minute or two each)"))
                    }
                    let vobCount = info.streams.filter { $0.type == "subtitle" && $0.codec == "dvd_subtitle" && ticked.contains($0.index) }.count
                    if remux.container == "mp4" && preferTextSubs && vobCount > 0 {
                        steps.append(.init(icon: "captions.bubble", text: "Replace \(vobCount) VobSub track\(vobCount == 1 ? "" : "s") with text subtitles in the same language" + (subDownloadMode != "never" && !osKey.isEmpty ? " (downloaded if missing, once you allow it)" : " where one exists")))
                    }
                    if remux.container == "mp4", losesImageSubs, info.streams.contains(where: { $0.type == "subtitle" && ($0.codec == "dvd_subtitle" || ($0.codec == "hdmv_pgs_subtitle" && !ocrImageSubs)) }) {
                        steps.append(.init(icon: "exclamationmark.triangle", text: "Has picture subtitles (PGS/VobSub) that MP4 can't hold" + (remux.extractImageSubs ? "; saved as .sup files" : "; not in the MP4, so the original is kept instead of trashed. Turn on \"Save PGS as .sup\" to keep them"), warning: !remux.extractImageSubs))
                    }
                }
            } else if !ffmpegFound {
                steps.append(.init(icon: "exclamationmark.triangle", text: "Not remuxed: ffmpeg not found", warning: true))
            }

            // Folders
            if let m, !libraryActive {
                switch folderAction {
                case .leave: break
                case .rename:
                    let wanted = item.isEpisode ? showFolderName(m) : movieFolderName(item, m)
                    if folder.lastPathComponent != wanted {
                        if ownsFolder(item.url, title: m.title) {
                            steps.append(.init(icon: "folder", text: "Rename folder “\(folder.lastPathComponent)” to “\(wanted)”"))
                        } else {
                            steps.append(.init(icon: "folder", text: "Folder “\(folder.lastPathComponent)” is shared, so it won't be renamed"))
                        }
                    }
                case .organize:
                    let target = item.isEpisode ? "\(showFolderName(m))/\(String(format: "Season %02d", item.parsed.season ?? 1))" : movieFolderName(item, m)
                    steps.append(.init(icon: "folder.badge.plus", text: "Organize into \(target)/"))
                case .moveUp:
                    steps.append(.init(icon: "arrow.up.doc", text: "Move up out of “\(folder.lastPathComponent)” if it's the only video there"))
                }
            }

            // Artwork
            var art: [String] = []
            if setFinderIcon { art.append(Transfer.keepsFinderIcons(item.url) ? "Finder icon" : "no Finder icon (\(Transfer.volumeFormat(item.url)) drive)") }
            let images = Artwork.sidecarURLs(for: finalURL, style: posterFile, isEpisode: item.isEpisode).map(\.lastPathComponent)
            art += images
            if writeNFO { art.append(finalURL.deletingPathExtension().lastPathComponent + ".nfo") }
            if m != nil && !art.isEmpty { steps.append(.init(icon: "photo", text: "Artwork: " + art.joined(separator: ", "))) }

            // Library
            if let m, libraryActive {
                let rootPath = item.isEpisode ? tvLibraryPath : moviesLibraryPath
                if rootPath.isEmpty {
                    steps.append(.init(icon: "exclamationmark.triangle", text: "No \(item.isEpisode ? "TV Shows" : "Movies") library folder set, so it stays put", warning: true))
                } else if !fm.fileExists(atPath: rootPath) {
                    steps.append(.init(icon: "exclamationmark.triangle", text: "Library folder \(rootPath) isn't available (drive not connected?)", warning: true))
                } else {
                    let root = URL(fileURLWithPath: rootPath)
                    let dest = item.isEpisode
                        ? root.appendingPathComponent(showFolderName(m)).appendingPathComponent(String(format: "Season %02d", item.parsed.season ?? 1))
                        : root.appendingPathComponent(movieFolderName(item, m))
                    let cross = !Transfer.sameVolume(item.url, root)
                    steps.append(.init(icon: "books.vertical", text: "Move to \(dest.path)" + (cross ? " (copied to the other drive)" : "")))
                    if let existing = existingCopies(in: dest, for: item).first {
                        let q = QualitySummary(await Probe.run(ffprobe: ffprobePath, url: existing), url: existing)
                        let mineQ = QualitySummary(item.info, url: item.url)
                        steps.append(.init(icon: "square.on.square", text: "Already in the library: \(existing.lastPathComponent) (\(q.label)) vs this \(mineQ.label). You'll be asked which to keep.", warning: true))
                    }
                }
            }
            if steps.isEmpty { steps.append(.init(icon: "checkmark.circle", text: "Nothing to do")) }
            files.append(.init(id: item.id, name: item.fileName, steps: steps))
        }
        return RunPlan(ids: ids, files: files, untouched: untouched, frees: frees)
    }
}

struct RunPreviewSheet: View {
    @EnvironmentObject var m: AppModel
    let plan: RunPlan
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Run All Preview").font(.title2.bold())
                Text("\(plan.files.count) file\(plan.files.count == 1 ? "" : "s") will be processed" +
                     (plan.untouched.isEmpty ? "" : ", \(plan.untouched.count) unmatched left alone") +
                     (plan.frees > 100_000_000 ? ", freeing about \(formatBytes(plan.frees))" : "") +
                     (plan.warnings > 0 ? ". \(plan.warnings) item\(plan.warnings == 1 ? " needs" : "s need") a look." : ". Everything can be undone with Cmd+Z."))
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(plan.files) { f in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(f.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            ForEach(f.steps) { s in
                                Label {
                                    Text(s.text).fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: s.icon).foregroundStyle(s.warning ? .orange : Theme.accent)
                                }
                                .font(.callout)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardRaised.opacity(0.6)))
                    }
                    if !plan.untouched.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Not matched on TMDB, left untouched").font(.headline)
                            ForEach(plan.untouched, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                            Text("Double-click a file to pick its match by hand.").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Toggle("Show this preview before every Run All", isOn: $m.previewRunAll)
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Run All") {
                    let ids = plan.ids
                    dismiss()
                    m.startRunAll(ids)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.files.isEmpty)
            }
            .padding(16)
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 420, idealHeight: 620)
        .background(Theme.background)
    }
}
