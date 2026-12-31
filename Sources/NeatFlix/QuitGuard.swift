import AppKit

// Quit (Cmd+Q, closing the window, logging out) while a job is running asks first instead of cutting it off:
// quit when it finishes, keep working, or stop now and quit (next launch offers to pick up where it left off).

extension AppModel {
    /// Called by the app delegate's applicationShouldTerminate
    func replyToQuit() -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        let alert = NSAlert()
        let job = status.isEmpty ? "A job" : "“\(status)”"
        if quitWhenDone {
            alert.messageText = "\(appName) is already set to quit when this finishes"
            alert.informativeText = job + (batchETA.isEmpty ? "" : "\n\(batchETA)")
            alert.addButton(withTitle: "Keep Waiting")
            alert.addButton(withTitle: "Stop and Quit Now")
            alert.addButton(withTitle: "Don't Quit")
        } else {
            alert.messageText = "\(appName) is still working"
            alert.informativeText = job + " is in progress" + (batchETA.isEmpty ? "." : " (\(batchETA)).")
                + "\n\nStop and Quit ends it now: a file that was halfway through is left as it was, and next launch offers to carry on."
            alert.addButton(withTitle: "Quit When Finished")
            alert.addButton(withTitle: "Stop and Quit Now")
            alert.addButton(withTitle: "Keep Working")
        }
        alert.buttons[1].hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            quitWhenDone = true
            AppLog.write("Quit requested while busy: quitting when the current job finishes")
            return .terminateCancel
        case .alertSecondButtonReturn:
            AppLog.write("Quit requested while busy: stopped and quit")
            quitWhenDone = false
            cancel()
            return .terminateNow
        default:
            quitWhenDone = false
            return .terminateCancel
        }
    }

    /// From busyChanged: the job ended and Quit When Finished is on. A short pause lets the summary and the
    /// "done" notification go out first; a job that started meanwhile (watch folder) waits for its turn.
    func quitIfWaiting() {
        guard quitWhenDone else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if quitWhenDone && !busy { NSApp.terminate(nil) }
        }
    }
}
