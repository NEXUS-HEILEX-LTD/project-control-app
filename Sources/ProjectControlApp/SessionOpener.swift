import AppKit
import Darwin
import ProjectControlCore

/// How a session opens in its own tool, outside of this app. Decided here
/// without side effects, so the rules can be tested; `SessionCenter` carries it
/// out.
enum SessionOpenAction: Equatable {
    /// Opens the exact thread in the Codex app.
    case openLink(URL)
    /// The session is open in another app: bring that app to the front.
    case showApp(processID: Int32)
    /// Resumes the session, or attaches to it, in a new Terminal window.
    case runInTerminal(command: String)
    case unavailable(String)

    static func forSession(
        _ session: AgentSessionRecord, claudeExecutable: String,
        hostApp: (Int32) -> Int32? = SessionOpenAction.hostApplication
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
            if session.isOpen, let processID = session.processID {
                guard let host = hostApp(processID) else {
                    return .unavailable("This session runs where no window can be shown from here, for example in tmux. Open it there.")
                }
                return .showApp(processID: host)
            }
            guard let command = WorkspaceModel.claudeResumeCommand(session.nativeID, in: session.folder, executable: claudeExecutable) else {
                return .unavailable(FileManager.default.fileExists(atPath: session.folder)
                    ? "This session cannot be resumed from here. Open it with `claude --resume` in Terminal."
                    : "The folder this session ran in is gone.")
            }
            return .runInTerminal(command: command)
        }
    }

    /// What the button does, for its tooltip.
    static func help(for session: AgentSessionRecord) -> String {
        if session.provider == .codex { return "Opens this chat in the Codex app" }
        if session.backgroundID != nil { return "Opens this background session in a new Terminal window" }
        return session.isOpen ? "Brings the app this session runs in to the front" : "Resumes this session in a new Terminal window"
    }

    /// The app whose window a process runs in: the nearest ancestor that is a
    /// regular app, such as Terminal.
    static func hostApplication(of processID: Int32) -> Int32? {
        var current = processID
        for _ in 0..<32 {
            guard current > 1 else { return nil }
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular { return current }
            guard let parent = parentProcess(of: current), parent != current else { return nil }
            current = parent
        }
        return nil
    }

    /// Terminal starts each shell through `login`, which runs as root.
    /// `proc_pidinfo` refuses to describe another user's process; this call,
    /// the one `ps` uses, does not.
    static func parentProcess(of processID: Int32) -> Int32? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processID]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
