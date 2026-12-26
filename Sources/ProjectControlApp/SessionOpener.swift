import Foundation
import ProjectControlCore

/// How a session opens in its own tool, outside of this app. Decided here
/// without side effects, so the rules can be tested; `SessionCenter` carries it
/// out.
enum SessionOpenAction: Equatable {
    /// Opens the exact thread in the Codex app, or session in the Claude app.
    case openLink(URL)
    /// Selects the tab on this terminal device, and brings its window forward.
    case showTab(TerminalTabs, tty: String, processID: Int32)
    /// Brings the window of the session's folder forward, in an editor.
    case showFolder(String, processID: Int32, note: String)
    /// The app cannot be told which window. Nothing comes to the front: the
    /// note says where to look, and the owner may bring the app forward.
    case offerApp(processID: Int32, name: String, note: String)
    /// Resumes the session, or attaches to it, in a new Terminal window.
    case runInTerminal(command: String)
    case unavailable(String)

    static func forSession(
        _ session: AgentSessionRecord, claudeExecutable: String,
        host: (Int32) -> SessionHost? = SessionHost.of
    ) -> SessionOpenAction {
        switch session.provider {
        case .codex:
            guard let link = CodexSessionListing.link(toThread: session.nativeID) else {
                return .unavailable("Codex gave this chat an ID that cannot be opened from here.")
            }
            return .openLink(link)
        case .claude:
            // Claude Code opens a background session, running or finished, in
            // any terminal.
            if let id = session.backgroundID, let command = WorkspaceModel.claudeAttachCommand(id, executable: claudeExecutable) {
                return .runInTerminal(command: command)
            }
            if session.isOpen, let processID = session.processID { return window(of: session, in: host(processID)) }
            guard let command = WorkspaceModel.claudeResumeCommand(session.nativeID, in: session.folder, executable: claudeExecutable) else {
                return .unavailable(FileManager.default.fileExists(atPath: session.folder)
                    ? "This session cannot be resumed from here. Open it with `claude --resume` in Terminal."
                    : "The folder this session ran in is gone.")
            }
            return .runInTerminal(command: command)
        }
    }

    /// Exactly the window and tab of a session that is open elsewhere, or words
    /// that say what cannot be done. An app comes to the front only where what
    /// it shows then is this session or its folder.
    private static func window(of session: AgentSessionRecord, in host: SessionHost?) -> SessionOpenAction {
        guard let host else { return .unavailable("This session has just ended where it ran.") }
        let place = "“\(SessionText.place(session.folder))”", on = host.tty.map { ", on \($0)" } ?? ""
        if let between = host.between {
            return .unavailable(between == .ssh
                ? "This session was started over SSH, so no window on this Mac shows it. It works in \(place)\(on)."
                : "This session runs inside \(between.rawValue), where no window can be chosen from here. Attach to it, and look for \(place)\(on).")
        }
        guard let app = host.app else { return .unavailable("No window can be shown for this session from here. It works in \(place)\(on).") }
        if let tabs = TerminalTabs(bundleID: app.bundleID), let tty = host.tty, TerminalTabs.isDevice(tty) {
            return .showTab(tabs, tty: tty, processID: app.processID)
        }
        // The Claude app runs its own sessions without a terminal, and goes to
        // one by the link that Claude Code's `/desktop` uses.
        if app.bundleID == SessionHost.claudeApp, host.tty == nil, UUID(uuidString: session.nativeID) != nil,
           let link = URL(string: "claude://resume?session=\(session.nativeID.lowercased())") {
            return .openLink(link)
        }
        let name = ApplicationVisibleText.shown(app.name)
        // An editor shows the window that has this folder open. Never the home
        // folder, which would be opened anew with everything in it.
        var isFolder: ObjCBool = false
        if app.isEditor, session.folder != "/", session.folder != FileManager.default.homeDirectoryForCurrentUser.path,
           FileManager.default.fileExists(atPath: session.folder, isDirectory: &isFolder), isFolder.boolValue {
            let inside = host.tty.map { "The session runs in a terminal there, on \($0)." } ?? "Look for the session in the Claude Code panel there."
            return .showFolder(session.folder, processID: app.processID, note: "\(name) was asked to show \(place). \(inside)")
        }
        return .offerApp(processID: app.processID, name: name,
            note: "Project Control cannot choose the window of this session in \(name). Look there for \(place)\(on).")
    }

    /// What the button does, for its tooltip.
    static func help(for session: AgentSessionRecord) -> String {
        if session.provider == .codex { return "Opens this chat in the Codex app" }
        if session.backgroundID != nil { return "Opens this background session in a new Terminal window" }
        return session.isOpen ? "Shows the window this session runs in" : "Resumes this session in a new Terminal window"
    }

    static func parentProcess(of processID: Int32) -> Int32? { SessionHost.info(of: processID)?.kp_eproc.e_ppid }

    /// How a session stands once this app has let go of it: a process that the
    /// app itself runs for it has no window, and ends with that.
    static func released(_ session: AgentSessionRecord) -> AgentSessionRecord {
        guard let processID = session.processID, parentProcess(of: processID) == getpid() else { return session }
        var session = session
        session.isOpen = false; session.processID = nil
        return session
    }
}
