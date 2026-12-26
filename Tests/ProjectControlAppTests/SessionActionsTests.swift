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

    @Test("A session opens where it lives: its Codex thread, its app, a new Terminal window, or this app")
    func openActions() throws {
        func action(_ session: AgentSessionRecord, host: Int32? = 42) -> SessionOpenAction {
            SessionOpenAction.forSession(session, claudeExecutable: "/usr/local/bin/claude", hostApp: { _ in host })
        }
        #expect(action(session(.codex, id: "01900000-aaaa-7bbb-8ccc-0123456789ab")) == .openLink(try #require(URL(string: "codex://threads/01900000-aaaa-7bbb-8ccc-0123456789ab"))))
        #expect(action(session(.claude, id: claudeID, open: true, pid: 7)) == .showApp(processID: 42))
        guard case let .unavailable(reason) = action(session(.claude, id: claudeID, open: true, pid: 7), host: nil) else { Issue.record("Expected no app"); return }
        #expect(reason.contains("tmux"))
        // A background session has no window; Claude Code opens it in any terminal.
        for open in [true, false] {
            #expect(action(session(.claude, id: claudeID, open: open, pid: open ? 7 : nil, background: "0a00beef"), host: nil)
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
            (session(.claude, id: claudeID, open: true), "Brings the app this session runs in to the front"),
            (session(.claude, id: claudeID), "Resumes this session in a new Terminal window"),
            (session(.claude, id: claudeID, background: "0a00beef"), "Opens this background session in a new Terminal window"),
        ] {
            #expect(SessionOpenAction.help(for: session) == help)
        }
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
    func parents() {
        #expect(SessionOpenAction.parentProcess(of: getpid()) == getppid())
        // Terminal's `login`, between the app and every shell, runs as root
        // like launchd: another user's process must be readable too.
        #expect(SessionOpenAction.parentProcess(of: 1) == 0)
        #expect(SessionOpenAction.parentProcess(of: 99_999_999) == nil)
        #expect(SessionOpenAction.hostApplication(of: 0) == nil)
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
