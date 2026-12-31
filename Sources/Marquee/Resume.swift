import AppKit

// Picks up a Convert, Transcode or Run All that was cut off by quitting, a crash or a restart.
// While a job runs, the files still to do (where they are now) are saved to App Support/Marquee/resume.json.
// A job that finishes or is stopped with Stop removes the file; next launch offers to carry on with what's left.

struct ResumeState: Codable {
    var kind: String                    // "runAll" or "convert"
    var paths: [String]                 // files still to finish, at their current location
    var convertedPaths: [String] = []   // Run All: already converted, so not converted again
    var override: TranscodeSettings?    // Transcode / Crop Black Bars action settings
    var saved = Date()
}

extension AppModel {
    private static var resumeFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Marquee", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("resume.json")
    }

    /// Starts tracking a job. A Convert inside Run All is part of the Run All, so only the outermost job counts.
    func resumeBegin(_ kind: String, _ ids: [UUID]) {
        guard resumeKind == nil else { return }
        resumeKind = kind
        resumeIDs = ids
        resumeConverted = []
        resumeSave()
    }

    /// A file is finished with (converted in Run All, or done/failed in a plain Convert)
    func resumeFinished(_ id: UUID, converted: Bool) {
        guard resumeKind != nil else { return }
        if resumeKind == "runAll" {
            if converted { resumeConverted.insert(id) }
        } else {
            resumeIDs.removeAll { $0 == id }
        }
        resumeSave()
    }

    /// Writes where the remaining files are now (call after anything that moves or renames them)
    func resumeSave() {
        guard let kind = resumeKind else { return }
        let path: (UUID) -> String? = { id in self.items.first { $0.id == id }?.url.path }
        let state = ResumeState(kind: kind, paths: resumeIDs.compactMap(path),
                                convertedPaths: resumeConverted.compactMap(path), override: transcodeOverride)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: AppModel.resumeFile, options: .atomic) }
    }

    /// The job ended normally or was stopped on purpose: nothing to pick up next time
    func resumeEnd() {
        resumeKind = nil
        resumeIDs = []
        resumeConverted = []
        resumeSkipConvert = []
        try? FileManager.default.removeItem(at: AppModel.resumeFile)
    }

    /// At launch: offer to carry on with an interrupted job (files that have since gone are left out)
    func offerResume() {
        guard !resumeOffered else { return }
        resumeOffered = true
        guard !busy, let data = try? Data(contentsOf: AppModel.resumeFile),
              let state = try? JSONDecoder().decode(ResumeState.self, from: data) else { return }
        let fm = FileManager.default
        let paths = state.paths.filter { fm.fileExists(atPath: $0) }
        guard !paths.isEmpty, Date().timeIntervalSince(state.saved) < 14 * 86400 else {
            try? fm.removeItem(at: AppModel.resumeFile)
            return
        }
        let what = state.kind == "runAll" ? "Run All" : (state.override != nil ? "Transcode" : "Remux")
        let alert = NSAlert()
        alert.messageText = "Pick up where \(appName) left off?"
        let names = paths.prefix(5).map { "• " + URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "\n")
        alert.informativeText = "\(what) was interrupted with \(paths.count) file\(paths.count == 1 ? "" : "s") to go:\n\(names)"
            + (paths.count > 5 ? "\n…and \(paths.count - 5) more" : "")
            + "\n\nA file that was halfway through starts again from the beginning."
            + (state.convertedPaths.isEmpty ? "" : " \(state.convertedPaths.count) already done won't be done again.")
        alert.addButton(withTitle: "Resume")
        alert.addButton(withTitle: "Discard")
        guard alert.runModal() == .alertFirstButtonReturn else {
            try? fm.removeItem(at: AppModel.resumeFile)
            return
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        add(urls)
        Task {
            let wanted = Set(paths)
            var ids: [UUID] { items.filter { wanted.contains($0.url.path) }.map(\.id) }
            // add() reads track info in the background
            for _ in 0..<240 where items.contains(where: { wanted.contains($0.url.path) && $0.info == nil }) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let done = Set(state.convertedPaths)
            resumeSkipConvert = Set(items.filter { done.contains($0.url.path) }.map(\.id))
            AppLog.write("Resuming \(what) on \(ids.count) file(s)")
            if state.kind == "runAll" {
                startRunAll(ids)
            } else if let o = state.override {
                startConvert(ids, override: o, what: "Transcode")
            } else {
                selection = Set(ids)
                convert()
            }
        }
    }
}
