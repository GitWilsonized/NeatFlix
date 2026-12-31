import Foundation
import AppKit

/// One reversible change on disk. Undo replays these in reverse order.
enum FileOp {
    case moved(from: URL, to: URL)                 // rename, move up
    case trashed(original: URL, inTrash: URL)      // cleanup, originals and subtitle files after convert
    case created(URL)                              // converted file, poster image, .nfo, downloaded subtitle
    case icon(file: URL, previous: NSImage?)       // Finder icon set or removed (previous nil = none before)
}

/// One entry in Edit > Undo: the file changes it made plus the list as it was before it ran.
struct UndoStep {
    let name: String
    var ops: [FileOp] = []
    let itemsBefore: [MediaItem]
    let selectionBefore: Set<UUID>
    /// List-only steps (Remove from List, Change Match, Identify) are kept even with no file changes
    let keepWithoutFiles: Bool
    /// Loaded from disk after a relaunch: file changes can be undone, the old list can't be restored
    var restored = false
}

/// Undo history saved to disk so it survives quitting (file changes only; Finder icon changes aren't kept)
private struct SavedStep: Codable {
    struct Op: Codable { let kind: String; let a: String; let b: String? }
    let name: String
    let ops: [Op]
}

extension AppModel {
    static let undoLimit = 30

    var undoName: String? { undoStack.last?.name }
    var canUndo: Bool { !undoStack.isEmpty && !busy }

    // MARK: Recording

    /// Starts recording an undo step. Nested calls (e.g. Convert inside Run All) join the outer step.
    func beginUndo(_ name: String, keepWithoutFiles: Bool = false) {
        if undoDepth == 0 {
            recordingStep = UndoStep(name: name, itemsBefore: items, selectionBefore: selection, keepWithoutFiles: keepWithoutFiles)
        }
        undoDepth += 1
    }

    func endUndo() {
        guard undoDepth > 0 else { return }
        undoDepth -= 1
        guard undoDepth == 0, let step = recordingStep else { return }
        recordingStep = nil
        guard !step.ops.isEmpty || step.keepWithoutFiles else { return }
        undoStack.append(step)
        if undoStack.count > AppModel.undoLimit { undoStack.removeFirst(undoStack.count - AppModel.undoLimit) }
        saveUndoHistory()
    }

    private static var undoFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Marquee", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("undo-history.json")
    }

    func saveUndoHistory() {
        let saved: [SavedStep] = undoStack.compactMap { s in
            let ops: [SavedStep.Op] = s.ops.compactMap { op in
                switch op {
                case .moved(let f, let t): return .init(kind: "moved", a: f.path, b: t.path)
                case .trashed(let o, let t): return .init(kind: "trashed", a: o.path, b: t.path)
                case .created(let u): return .init(kind: "created", a: u.path, b: nil)
                case .icon: return nil
                }
            }
            return ops.isEmpty ? nil : SavedStep(name: s.name, ops: ops)
        }
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: AppModel.undoFile, options: .atomic) }
    }

    func loadUndoHistory() {
        guard let data = try? Data(contentsOf: AppModel.undoFile),
              let saved = try? JSONDecoder().decode([SavedStep].self, from: data) else { return }
        undoStack = saved.map { s in
            var step = UndoStep(name: s.name, itemsBefore: [], selectionBefore: [], keepWithoutFiles: false)
            step.restored = true
            step.ops = s.ops.compactMap { o in
                switch o.kind {
                case "moved": return o.b.map { .moved(from: URL(fileURLWithPath: o.a), to: URL(fileURLWithPath: $0)) }
                case "trashed": return o.b.map { .trashed(original: URL(fileURLWithPath: o.a), inTrash: URL(fileURLWithPath: $0)) }
                case "created": return .created(URL(fileURLWithPath: o.a))
                default: return nil
                }
            }
            return step
        }
    }

    func record(_ op: FileOp) {
        recordingStep?.ops.append(op)
    }

    /// Moves a file to the Trash and remembers where it went so Undo can put it back.
    func trashRecorded(_ u: URL) throws {
        // Network shares and some drives have no Trash: those go to "_NeatFlix Trash" (the app's name) on the same drive instead
        let t = try Safety.trashOrSetAside(u)
        if t != u { record(.trashed(original: u, inTrash: t)) }
    }

    @discardableResult
    func tryTrashRecorded(_ u: URL) -> Bool {
        (try? trashRecorded(u)) != nil
    }

    /// Before writing over an existing file (poster image, .nfo): send the old one to the Trash so Undo can restore it.
    func prepareToWrite(_ u: URL) {
        if FileManager.default.fileExists(atPath: u.path) { tryTrashRecorded(u) }
    }

    /// Sets or clears a Finder icon, remembering the custom icon that was there before (if any).
    func setIconRecorded(_ image: NSImage?, for file: URL) -> Bool {
        let previous = AppModel.hasCustomIcon(file) ? NSWorkspace.shared.icon(forFile: file.path) : nil
        let ok = NSWorkspace.shared.setIcon(image, forFile: file.path, options: [])
        if ok {
            NSWorkspace.shared.noteFileSystemChanged(file.path)
            record(.icon(file: file, previous: previous))
        }
        return ok
    }

    /// Finder's "has custom icon" flag lives in byte 8 of the FinderInfo extended attribute
    nonisolated static func hasCustomIcon(_ u: URL) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        let n = getxattr(u.path, "com.apple.FinderInfo", &info, 32, 0, 0)
        return n >= 9 && (info[8] & 0x04) != 0
    }

    // MARK: Undo

    /// True while a text field or text view has the keyboard, so Cmd+Z goes to the text instead
    static var isEditingText: Bool {
        guard let w = NSApp.keyWindow else { return false }
        return w.firstResponder is NSText || w.attachedSheet != nil || w.isSheet
            || (w.identifier?.rawValue.contains("Settings") ?? false)
    }

    /// Undo History: undoes the newest `steps` entries, newest first
    func undo(steps: Int) {
        guard !busy, !undoStack.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            for _ in 0..<max(1, steps) {
                guard let step = undoStack.popLast() else { break }
                status = "Undoing \(step.name)…"
                await perform(step)
            }
            saveUndoHistory()
        }
    }

    func undo() { undo(steps: 1) }

    private func perform(_ step: UndoStep) async {
        var failed: [String] = []
        for op in step.ops.reversed() {
            let problem: String?
            if case .moved(let from, let to) = op {
                problem = await revertMove(from: from, to: to)   // may copy between drives, so off the main thread
            } else {
                problem = revert(op)
            }
            if let problem { failed.append(problem) }
        }
        if !step.restored { restoreItems(step.itemsBefore, selection: step.selectionBefore) }
        let left = undoStack.isEmpty ? "" : " \(undoStack.count) earlier step(s) can still be undone."
        if failed.isEmpty {
            status = "Undid \(step.name)." + left
        } else {
            status = "Undid \(step.name), but \(failed.count) change(s) couldn't be reversed (see Log)." + left
        }
        AppLog.write("Undo \(step.name): \(step.ops.count) file change(s) reversed" + (failed.isEmpty ? "" : ", failed: " + failed.joined(separator: "; ")))
    }

    private func revertMove(from: URL, to: URL) async -> String? {
        await Task.detached {
            let fm = FileManager.default
            guard fm.fileExists(atPath: to.path) else { return "\(to.lastPathComponent) is gone" }
            try? fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try AppModel.move(to, to: from); return nil } catch { return "\(to.lastPathComponent): \(error.localizedDescription)" }
        }.value
    }

    /// Returns nil on success, or a short description of what couldn't be put back.
    private func revert(_ op: FileOp) -> String? {
        let fm = FileManager.default
        switch op {
        case .moved(let from, let to):
            guard fm.fileExists(atPath: to.path) else { return "\(to.lastPathComponent) is gone" }
            try? fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try AppModel.move(to, to: from) } catch { return "\(to.lastPathComponent): \(error.localizedDescription)" }
        case .trashed(let original, let inTrash):
            guard fm.fileExists(atPath: inTrash.path) else { return "\(original.lastPathComponent) is no longer in the Trash" }
            guard !fm.fileExists(atPath: original.path) else { return "\(original.lastPathComponent) already exists again" }
            try? fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try fm.moveItem(at: inTrash, to: original) } catch { return "\(original.lastPathComponent): \(error.localizedDescription)" }
        case .created(let u):
            // Created files go to the Trash rather than being deleted, so nothing is lost for good
            guard fm.fileExists(atPath: u.path) else { return nil }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                // A folder Organize made: only remove it if nothing else has been put in it since
                let left = (try? fm.contentsOfDirectory(atPath: u.path))?.filter { !$0.hasPrefix(".") } ?? []
                if !left.isEmpty { return "folder \(u.lastPathComponent) isn't empty, so it was left in place" }
            }
            do { _ = try Safety.trashOrSetAside(u) } catch { return "\(u.lastPathComponent): \(error.localizedDescription)" }
        case .icon(let file, let previous):
            guard fm.fileExists(atPath: file.path) else { return nil }
            if NSWorkspace.shared.setIcon(previous, forFile: file.path, options: []) {
                NSWorkspace.shared.noteFileSystemChanged(file.path)
            } else {
                return "icon on \(file.lastPathComponent)"
            }
        }
        return nil
    }

    /// Puts the list back as it was, keeping files added since and track info read since.
    private func restoreItems(_ before: [MediaItem], selection oldSelection: Set<UUID>) {
        let current = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let beforeIDs = Set(before.map(\.id))
        var out = before.map { old -> MediaItem in
            var s = old
            if s.info == nil, let info = current[s.id]?.info { s.info = info }
            s.iconVersion = max(s.iconVersion, current[s.id]?.iconVersion ?? 0) + 1
            return s
        }
        out += items.filter { !beforeIDs.contains($0.id) }
        items = out
        let ids = Set(out.map(\.id))
        selection = oldSelection.intersection(ids)
        recomputeNames()
    }
}
