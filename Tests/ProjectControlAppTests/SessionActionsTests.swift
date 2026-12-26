import Darwin
import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

@Suite("Opening sessions, notifications, and navigation")
@MainActor
struct SessionActionsTests {
    private let claudeID = "0a000000-0000-4000-8000-00000000000a"
    private func session(_ provider: AgentProvider, id: String, folder: String = NSTemporaryDirectory(), activity: AgentSessionActivity = .past,
                         open: Bool = false, pid: Int32? = nil, background: String? = nil,
                         minutes: Double = 1) -> AgentSessionRecord {
        AgentSessionRecord(provider: provider, nativeID: id, title: "Cache tiles", folder: folder, activity: activity,
            waitingFor: activity == .needsAnswer ? "Asks for permission" : nil, lastActivityAt: Date().addingTimeInterval(-minutes * 60),
            processID: pid, isOpen: open, isBackground: background != nil, backgroundID: background)
    }

    /// An app with windows, as the walk up from a session's process finds it.
    private func app(_ name: String, _ bundle: String, editor: Bool = false) -> SessionHost.App {
        SessionHost.App(processID: 42, name: name, bundleID: bundle, isEditor: editor)
    }
    private var terminal: SessionHost.App { app("Terminal", "com.apple.Terminal") }
    private func action(_ session: AgentSessionRecord, _ host: SessionHost? = nil) -> SessionOpenAction {
        SessionOpenAction.forSession(session, claudeExecutable: "/usr/local/bin/claude", host: { _ in host })
    }

    @Test("A session opens where it lives: its Codex thread, its tab, a new Terminal window, or this app")
    func openActions() throws {
        #expect(action(session(.codex, id: "01900000-aaaa-7bbb-8ccc-0123456789ab")) == .openLink(try #require(URL(string: "codex://threads/01900000-aaaa-7bbb-8ccc-0123456789ab"))))
        // A background session has no window; Claude Code opens it in any terminal.
        for open in [true, false] {
            #expect(action(session(.claude, id: claudeID, open: open, pid: open ? 7 : nil, background: "0a00beef"))
                == .runInTerminal(command: "'/usr/local/bin/claude' attach '0a00beef'"))
        }
        #expect(WorkspaceModel.claudeAttachCommand("0a00beef", executable: "/it's/claude") == "'/it'\\''s/claude' attach '0a00beef'")
        for id in ["", "-x", "a b", "x';id;'", "0a00beef\n"] { #expect(WorkspaceModel.claudeAttachCommand(id, executable: "/bin/claude") == nil, "\(id)") }
        #expect(WorkspaceModel.claudeAttachCommand("0a00beef", executable: "claude") == nil)
        guard case let .runInTerminal(command) = action(session(.claude, id: claudeID)) else { Issue.record("Expected a resume"); return }
        #expect(command.hasSuffix("'/usr/local/bin/claude' --resume '\(claudeID)'"))
        #expect(action(session(.claude, id: claudeID, folder: "/nonexistent/folder")) == .unavailable("The folder this session ran in is gone."))
        // Nothing but a UUID can reach the shell, and nothing but an ID a link.
        for id in ["x'; rm -rf ~; '", ""] {
            guard case .unavailable = action(session(.claude, id: id)) else { Issue.record("Opened \(id)"); continue }
            guard case .unavailable = action(session(.codex, id: id)) else { Issue.record("Opened \(id)"); continue }
        }
        // The tooltip says what a click does.
        for (session, help) in [
            (session(.codex, id: "thread-1234"), "Opens this chat in the Codex app"),
            (session(.claude, id: claudeID, open: true), "Shows the window this session runs in"),
            (session(.claude, id: claudeID), "Resumes this session in a new Terminal window"),
            (session(.claude, id: claudeID, background: "0a00beef"), "Opens this background session in a new Terminal window"),
        ] {
            #expect(SessionOpenAction.help(for: session) == help)
        }
    }

    @Test("Show it goes to the tab of that very session, also where one app has many")
    func showsThatSession() {
        // Both are open in Terminal. Bringing Terminal forward would show
        // whichever of the two was in front there last.
        let atlas = session(.claude, id: claudeID, folder: "/work/atlas", activity: .needsAnswer, open: true, pid: 7)
        let harbor = session(.claude, id: "0b000000-0000-4000-8000-00000000000b", folder: "/work/harbor", open: true, pid: 8)
        let hosts: [Int32: SessionHost] = [7: SessionHost(app: terminal, tty: "ttys004"), 8: SessionHost(app: terminal, tty: "ttys007")]
        func shown(_ session: AgentSessionRecord) -> SessionOpenAction {
            SessionOpenAction.forSession(session, claudeExecutable: "/usr/local/bin/claude", host: { hosts[$0] })
        }
        #expect(shown(atlas) == .showTab(.terminal, tty: "ttys004", processID: 42))
        #expect(shown(harbor) == .showTab(.terminal, tty: "ttys007", processID: 42))
        #expect(action(atlas, SessionHost(app: app("iTerm2", "com.googlecode.iterm2"), tty: "ttys012")) == .showTab(.iTerm, tty: "ttys012", processID: 42))
    }

    @Test("Where an app cannot be told which window, nothing else is shown in its place")
    func saysWhatCannotBeShown() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = parent.appendingPathComponent("atlas", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let open = session(.claude, id: claudeID, folder: folder.path, open: true, pid: 7)

        // The Claude app runs its sessions without a terminal and has a link to each.
        let claude = app("Claude", SessionHost.claudeApp)
        #expect(action(open, SessionHost(app: claude)) == .openLink(try #require(URL(string: "claude://resume?session=\(claudeID)"))))
        var strange = open; strange.nativeID = "x&folder=/"
        for other in [action(strange, SessionHost(app: claude)), action(open, SessionHost(app: claude, tty: "ttys004"))] {
            guard case .offerApp = other else { Issue.record("Linked \(other)"); continue }
        }
        // An editor shows the window of a folder.
        let code = app("Code", "com.microsoft.VSCode", editor: true)
        #expect(action(open, SessionHost(app: code, tty: "ttys004")) == .showFolder(folder.path, processID: 42,
            note: "Code was asked to show “atlas”. The session runs in a terminal there, on ttys004."))
        #expect(action(open, SessionHost(app: code)) == .showFolder(folder.path, processID: 42,
            note: "Code was asked to show “atlas”. Look for the session in the Claude Code panel there."))
        // Not one that is gone, and not the whole home folder.
        for other in ["/nonexistent/atlas", FileManager.default.homeDirectoryForCurrentUser.path, "/"] {
            var moved = open; moved.folder = other
            guard case .offerApp = action(moved, SessionHost(app: code)) else { Issue.record("Opened \(other)"); continue }
        }
        // Any other app is offered, with what to look for there.
        #expect(action(open, SessionHost(app: app("Warp", "dev.warp.Warp-Stable"), tty: "ttys004")) == .offerApp(processID: 42, name: "Warp",
            note: "Project Control cannot choose the window of this session in Warp. Look there for “atlas”, on ttys004."))
        // A terminal is told nothing but the name of a device.
        for tty in ["ttys004; id", "console", nil] {
            guard case .offerApp = action(open, SessionHost(app: terminal, tty: tty)) else { Issue.record("Chose \(tty ?? "nothing")"); continue }
        }
        // Where no window is, the words say so.
        for (host, reason) in [
            (SessionHost(tty: "ttys007", between: .tmux), "This session runs inside tmux, where no window can be chosen from here. Attach to it, and look for “atlas”, on ttys007."),
            (SessionHost(tty: "ttys007", between: .screen), "This session runs inside screen, where no window can be chosen from here. Attach to it, and look for “atlas”, on ttys007."),
            (SessionHost(tty: "ttys007", between: .ssh), "This session was started over SSH, so no window on this Mac shows it. It works in “atlas”, on ttys007."),
            (SessionHost(), "No window can be shown for this session from here. It works in “atlas”."),
            (nil, "This session has just ended where it ran."),
        ] as [(SessionHost?, String)] {
            #expect(action(open, host) == .unavailable(reason))
        }
    }

    @Test("A process leads to its app, to the device of its tab, and to what stands in between")
    func walk() {
        /// Each step is a process ID, its name, and its device; the next one is its parent.
        func host(_ steps: [(Int32, String, String?)], apps: [Int32: SessionHost.App] = [:], iTerm: SessionHost.App? = nil) -> SessionHost? {
            let tree = Dictionary(uniqueKeysWithValues: steps.enumerated().map { index, step in
                (step.0, SessionHost.Process(parent: index + 1 < steps.count ? steps[index + 1].0 : 1, tty: step.2, name: step.1))
            })
            return SessionHost.of(steps[0].0, process: { tree[$0] }, app: { apps[$0] }, iTerm: { iTerm })
        }
        // Terminal starts each shell through `login`. Under `script` or `sudo`
        // a session has a device of its own; the tab goes by the outer one.
        #expect(host([(40, "claude", "ttys009"), (30, "zsh", "ttys009"), (25, "script", "ttys004"), (20, "login", "ttys004"), (10, "Terminal", nil)],
            apps: [10: terminal]) == SessionHost(app: terminal, tty: "ttys004"))
        // tmux, screen, and SSH have servers that no app's window started.
        for (server, between) in [("tmux", SessionHost.Between.tmux), ("screen", .screen), ("sshd-session", .ssh)] {
            #expect(host([(40, "claude", "ttys007"), (30, "zsh", "ttys007"), (20, server, nil)]) == SessionHost(tty: "ttys007", between: between), "\(server)")
        }
        // iTerm2's own server is no child of iTerm2.
        let iTerm = app("iTerm2", "com.googlecode.iterm2")
        #expect(host([(40, "claude", "ttys005"), (30, "zsh", "ttys005"), (25, "login", "ttys005"), (20, "iTermServer-3.5.", nil)], iTerm: iTerm)
            == SessionHost(app: iTerm, tty: "ttys005"))
        // An editor's extension starts it with no terminal at all.
        let code = app("Code", "com.microsoft.VSCode", editor: true)
        #expect(host([(40, "claude", nil), (30, "Code Helper (Plu", nil), (10, "Code", nil)], apps: [10: code]) == SessionHost(app: code))
        #expect(host([(40, "claude", nil)]) == SessionHost())
        #expect(SessionHost.of(40, process: { _ in nil }, app: { _ in nil }, iTerm: { nil }) == nil)
    }

    @Test("Only the name of a terminal device reaches a script, and the scripts can be read")
    func scripts() throws {
        for tty in ["", "ttys", "ttys12345", "tty004", "ttys00a", "ttys004\n", "ttys004; rm -rf ~", "/dev/ttys004", "ttys00$(id)", "ttys١"] {
            #expect(!TerminalTabs.isDevice(tty), "\(tty)")
            #expect(TerminalTabs.terminal.files(choosing: tty) == nil)
        }
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        func passes(_ program: String, _ arguments: [String]) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        for tabs in TerminalTabs.allCases {
            #expect(TerminalTabs(bundleID: tabs.bundleID) == tabs)
            let files = try #require(tabs.files(choosing: "ttys0412"))
            #expect(files.map(\.name) == [TerminalTabs.commandName, TerminalTabs.scriptName])
            #expect(files[0].text.contains("\" choose ttys0412 \"$(/usr/bin/tty)\""))
            #expect(!files[1].text.contains("ttys0412"), "The device is an argument, never a part of the script")
            let command = place.appendingPathComponent(files[0].name)
            try Data(files[0].text.utf8).write(to: command)
            #expect(try passes("/bin/sh", ["-n", command.path]))
        }
        #expect(TerminalTabs(bundleID: "com.apple.TextEdit") == nil && TerminalTabs(bundleID: nil) == nil)
        // Compiled, never run. iTerm2's words are known only where it is installed.
        let source = place.appendingPathComponent("terminal.applescript")
        try Data(TerminalTabs.terminal.script.utf8).write(to: source)
        #expect(try passes("/usr/bin/osacompile", ["-o", place.appendingPathComponent("terminal.scpt").path, source.path]))

        #expect(TerminalTabs.Answer("shown 812\n") == .shown)
        #expect(TerminalTabs.Answer("missing 0\n") == .missing)
        #expect(TerminalTabs.Answer("error -1743 812\n") == .failed(-1743))
        #expect(TerminalTabs.Answer("\n") == .failed(nil))
        #expect(TerminalTabs.Answer("shown 812") == nil, "Not all of it is written yet")
    }

    /// Stands in for the screen: what was asked of it, and what the script says.
    @MainActor private final class Seen {
        var opened: [URL] = [], front: [Int32] = [], links: [URL] = []
        var says = "shown 812\n"
    }

    @Test("The terminal chooses the tab itself, and only then does it come forward")
    func choosesTheTab() async throws {
        let sessions = SessionCenter(workspace: WorkspaceModel())
        let seen = Seen()
        var screen = SessionScreen()
        let terminal = terminal
        screen.host = { $0 == 7 ? SessionHost(app: terminal, tty: "ttys004") : SessionHost(app: SessionHost.App(processID: 43, name: "Warp")) }
        screen.open = { seen.links.append($0); return true }
        screen.openIn = { script, processID, activates in
            seen.opened.append(script)
            #expect(processID == 42 && !activates)
            try? Data(seen.says.utf8).write(to: script.deletingLastPathComponent().appendingPathComponent(TerminalTabs.answerName))
            return true
        }
        screen.bringForward = { seen.front.append($0); return true }
        screen.patience = .milliseconds(300)
        sessions.screen = screen
        defer { for script in seen.opened { WorkspaceModel.removeOpenScriptDirectory(script.deletingLastPathComponent()) } }
        let waiting = session(.claude, id: claudeID, folder: "/work/atlas", activity: .needsAnswer, open: true, pid: 7)

        await sessions.openInTool(waiting)?.value
        #expect(seen.front == [42] && sessions.notice == nil)
        let script = try #require(seen.opened.last)
        #expect(script.lastPathComponent == TerminalTabs.commandName && FileManager.default.isExecutableFile(atPath: script.path))
        #expect(try String(contentsOf: script, encoding: .utf8).contains("choose ttys004 "))

        // A double click opens no second window.
        let windows = seen.opened.count
        let first = sessions.openInTool(waiting), second = sessions.openInTool(waiting)
        await first?.value
        await second?.value
        #expect(seen.opened.count == windows + 1 && seen.front == [42, 42])
        seen.front = [42]

        // The tab is gone: nothing comes forward in its place.
        seen.says = "missing 812\n"
        await sessions.openInTool(waiting)?.value
        #expect(sessions.notice == "Terminal has no tab on ttys004 any more. The session may have ended or moved.")
        #expect(sessions.offered == nil && seen.front == [42])
        // Refused, or no answer at all: the words say where to look, and the
        // owner may still bring Terminal forward.
        for (answer, told) in [("error -1743 812\n", " (error -1743)"), ("", "")] {
            seen.says = answer
            await sessions.openInTool(waiting)?.value
            #expect(sessions.notice == "Terminal did not choose the tab\(told). Look there for “atlas”, on ttys004.")
            #expect(sessions.offered == SessionCenter.OfferedApp(processID: 42, name: "Terminal") && seen.front == [42])
        }
        await sessions.bringForward(try #require(sessions.offered)).value
        #expect(seen.front == [42, 42] && sessions.notice == nil && sessions.offered == nil)

        // An app that cannot be told which window stays where it is.
        let other = session(.claude, id: claudeID, folder: "/work/atlas", open: true, pid: 8)
        #expect(sessions.openInTool(other) == nil)
        #expect(sessions.offered == SessionCenter.OfferedApp(processID: 43, name: "Warp") && seen.front.count == 2 && seen.links.isEmpty)
        sessions.notice = nil
        #expect(sessions.offered == nil, "It goes with its notice")
    }

    @Test("A session opens on its own page here; its tool is one click further")
    func opening() {
        let sessions = SessionCenter(workspace: WorkspaceModel())
        var shown: [String] = []
        sessions.present = { shown.append($0.id) }
        let closed = session(.claude, id: claudeID, folder: "/nonexistent")
        sessions.open(closed)
        #expect(shown == [closed.id] && sessions.notice == nil)
        sessions.openInTool(closed)
        #expect(sessions.notice == "The folder this session ran in is gone.")
        #expect(shown.count == 1)
        #expect(sessions.current(closed.id) == nil, "It neither waits nor works")
    }

    @Test("The app that hosts a process is found through its parents")
    func parents() throws {
        #expect(SessionOpenAction.parentProcess(of: getpid()) == getppid())
        let own = try #require(SessionHost.process(getpid()))
        #expect(own.parent == getppid() && !own.name.isEmpty)
        #expect(own.tty.map(TerminalTabs.isDevice) != false, "A device reads as the terminals name it")
        // Terminal's `login`, between the app and every shell, runs as root
        // like launchd: another user's process must be readable too.
        #expect(SessionOpenAction.parentProcess(of: 1) == 0)
        #expect(SessionOpenAction.parentProcess(of: 99_999_999) == nil)
        #expect(SessionHost.of(0) == nil && SessionHost.of(99_999_999) == nil)
    }

    @Test("A session that ran here opens in a new window, and one that runs elsewhere stays where it is")
    func movingOut() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep"); child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let here = SessionOpenAction.released(session(.claude, id: claudeID, open: true, pid: child.processIdentifier))
        #expect(!here.isOpen && here.processID == nil)
        guard case .runInTerminal = action(here) else { Issue.record("It looks for a window that this app never had"); return }
        for other in [session(.claude, id: claudeID, open: true, pid: 1), session(.claude, id: claudeID), session(.codex, id: "thread-1234", open: true)] {
            #expect(SessionOpenAction.released(other) == other)
        }
    }

    @Test("A session is announced once when it starts to wait, and again when it finishes again")
    func notifications() throws {
        func today(_ sessions: [AgentSessionRecord]) -> PortfolioToday {
            PortfolioToday(projects: [], workspaces: [], sessions: sessions, state: SessionListingState(seenBefore: Date().addingTimeInterval(-86_400)))
        }
        let notifier = SessionNotifier()
        let first = session(.codex, id: "thread-0001", activity: .finished, minutes: 30)
        // What already waits when the app starts is on the page, not news.
        #expect(notifier.newlyWaiting(in: today([first])).isEmpty)
        let asks = session(.claude, id: claudeID, activity: .needsAnswer, open: true)
        #expect(notifier.newlyWaiting(in: today([first, asks])).map(\.id) == [asks.id])
        #expect(notifier.newlyWaiting(in: today([first, asks])).isEmpty)
        var working = asks; working.activity = .working
        #expect(notifier.newlyWaiting(in: today([first, working])).isEmpty)
        #expect(notifier.newlyWaiting(in: today([first, asks])).count == 1)
        var later = first; later.lastActivityAt = Date()
        #expect(notifier.newlyWaiting(in: today([later, asks])).map(\.id) == [first.id])

        let one = try #require(SessionNotifier.content(for: [asks]) { _ in "atlas" })
        #expect(one.title == "atlas: Asks for permission" && one.body == "Cache tiles" && one.sessionID == asks.id)
        let many = try #require(SessionNotifier.content(for: [asks, first]) { $0.provider == .claude ? "atlas" : nil })
        #expect(many.title == "2 sessions wait for you" && many.body == "Codex, atlas" && many.sessionID == nil)
        #expect(SessionNotifier.content(for: []) { _ in nil } == nil)
        // A test process is not an app, so nothing is ever posted from here.
        #expect(!SessionNotifier.isAvailable)
    }

    @Test("The accessibility audit presses the shortcuts the menu really has")
    func shortcuts() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: repository.appendingPathComponent("Scripts/accessibility-audit.applescript"), encoding: .utf8)
        let pressed = script.matches(of: #/pressNavigationShortcut\(targetProcess, "(\d)", "project-control\.view\.(\w+)"/#)
        #expect(pressed.count >= 9)
        for match in pressed {
            let index = try #require(Int(match.1)) - 1
            #expect(PortfolioSection.allCases[index].rawValue == String(match.2))
        }
        let chosen = script.matches(of: #/pressNavigationMenu\(targetProcess, "([^"]+)", "project-control\.view\.(\w+)"/#)
        for match in chosen { #expect(PortfolioSection(rawValue: String(match.2))?.title == String(match.1)) }
        let covered = Set(pressed.map { String($0.2) } + chosen.map { String($0.2) })
        #expect(covered == Set(PortfolioSection.allCases.map(\.rawValue)))
        // The menu they are chosen from.
        let app = try String(contentsOf: repository.appendingPathComponent("Sources/ProjectControlApp/ProjectControlApp.swift"), encoding: .utf8)
        let menu = try #require(script.firstMatch(of: #/of menu "([^"]+)" of menu bar item "([^"]+)"/#))
        #expect(menu.1 == menu.2 && app.contains("CommandMenu(\"\(menu.1)\")"))
        for name in ["smoke-app.sh", "smoke-distribution.sh"] {
            let smoke = try String(contentsOf: repository.appendingPathComponent("Scripts/\(name)"), encoding: .utf8)
            for section in PortfolioSection.allCases { #expect(smoke.contains("        \(section.rawValue) \\\n") || smoke.contains("        \(section.rawValue)\n"), "\(name) \(section.rawValue)") }
        }
        // Every page has its place in the sidebar; Settings is at its foot.
        #expect(Set(PortfolioSection.everyDay + PortfolioSection.records + [.settings]) == Set(PortfolioSection.allCases))
        #expect(!PortfolioSection.records.contains(.settings), "Opening Settings leaves Records folded")
    }

    @Test("Search looks at names, branches, session titles, and tasks")
    func search() {
        let project = ProjectSnapshot(id: ProjectID("p"), displayName: "Atlas Maps", asOf: Date(), activity: .unknown, reportedDeliveryStage: .unknown,
            deliveryStage: .unknown, gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [], sourceStatuses: [],
            coverage: .complete, isStale: false, nextAction: nil, attentionItems: [])
        let item = ProjectToday(project: project, repositories: [RepositoryStatus(path: "/a", branch: "feature/offline", readAt: Date())],
            sessions: [session(.codex, id: "thread-0001")], openTasks: [PlanningTask(projectID: project.id, title: "Write the guide")], newCommitCount: 0)
        // The name as the pages show it, with the folder that tells twins apart.
        func found(_ text: String) -> Int { ProjectSearch.matches(text, in: [item]) { _ in "atlas-maps (archive)" }.count }
        for text in ["", "  ", "atlas", "MAPS offline", "cache tiles", "guide", "maps (archive)"] { #expect(found(text) == 1, "\(text)") }
        for text in ["harbor", "atlas harbor"] { #expect(found(text) == 0, "\(text)") }
    }
}
