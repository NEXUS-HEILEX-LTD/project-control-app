import Foundation
import Testing
@testable import ProjectControlCore

extension ProjectID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}

/// What the Today page answers: which project a session belongs to, what
/// waits for the owner, what runs, and what changed.
@Suite("Today: what runs, what waits, and what changed")
struct PortfolioTodayTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }

    private func project(_ name: String, id: String? = nil) -> ProjectSnapshot {
        ProjectSnapshot(id: ProjectID(id ?? name), displayName: name, asOf: now, activity: .unknown, reportedDeliveryStage: .unknown,
            deliveryStage: .unknown, gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [],
            sourceStatuses: [], coverage: .complete, isStale: false, nextAction: nil, attentionItems: [])
    }
    private func workspace(_ path: String, _ project: String, origin: String? = nil) -> PersistedWorkspaceIdentity {
        PersistedWorkspaceIdentity(id: WorkspaceID("w" + path), projectID: ProjectID(project), currentPath: path, gitCommonDirectory: path + "/.git",
            repositoryFingerprints: origin.map { [GitClient.originFingerprint($0)] } ?? [], lastSeenAt: now)
    }
    private func session(_ id: String, _ folder: String, _ activity: AgentSessionActivity = .past, hours: Double = 1, title: String = "Work",
                         provider: AgentProvider = .claude, origin: String? = nil, open: Bool = false) -> AgentSessionRecord {
        AgentSessionRecord(provider: provider, nativeID: id, title: title, folder: folder, activity: activity,
            lastActivityAt: ago(hours), originURL: origin, isOpen: open)
    }

    // MARK: Which project

    @Test("The owner's choice wins, then the folder, then the Git remote, then the only project inside")
    func matching() {
        let projects = [project("atlas"), project("harbor"), project("tools")]
        let workspaces = [
            workspace("/code/atlas", "atlas", origin: "https://example.com/Team/atlas.git"),
            workspace("/code/atlas/vendor-tools", "tools"),
            workspace("/code/harbor", "harbor", origin: "git@example.com:team/harbor.git"),
            workspace("/chats/2026-02-10/new-chat/harbor-copy", "harbor"),
        ]
        var state = SessionListingState()
        func place(_ session: AgentSessionRecord) -> ProjectID? {
            SessionProjectMatcher(projects: projects, workspaces: workspaces, state: state).project(for: session)
        }
        #expect(place(session("a", "/code/atlas/Sources")) == "atlas")
        // The innermost project wins, and a similar name is not a parent.
        #expect(place(session("a", "/code/atlas/vendor-tools/x")) == "tools")
        #expect(place(session("a", "/code/atlas-old")) == nil)
        // The same remote written the other way.
        #expect(place(session("a", "/elsewhere", origin: "git@example.com:team/atlas.git")) == "atlas")
        #expect(place(session("a", "/elsewhere", origin: "ssh://git@example.com/Team/harbor")) == "harbor")
        #expect(place(session("a", "/elsewhere", origin: "https://token@example.com/team/harbor.git")) == "harbor")
        #expect(place(session("a", "/elsewhere", origin: "https://example.com/team/other.git")) == nil)
        // Codex gave the chat a folder and cloned one project into it.
        #expect(place(session("a", "/chats/2026-02-10/new-chat")) == "harbor")
        // A folder that holds several projects says nothing.
        #expect(place(session("a", "/code")) == nil)

        state.assign(folder: "/code/", to: "harbor")
        #expect(place(session("a", "/code")) == "harbor")
        state.assign(sessionID: "claude:a", to: "tools")
        #expect(place(session("a", "/code/atlas")) == "tools")
        // A choice for a project that is gone falls back instead of hiding the session.
        state.assign(sessionID: "claude:a", to: "deleted")
        state.assign(folder: "/code", to: nil)
        #expect(place(session("a", "/code/atlas")) == "atlas")
    }

    @Test("Two projects with the same remote leave the session for the owner to place")
    func ambiguousRemote() {
        let origin = "https://example.com/team/atlas.git"
        let matcher = SessionProjectMatcher(projects: [project("one"), project("two")],
            workspaces: [workspace("/a/atlas", "one", origin: origin), workspace("/b/atlas", "two", origin: origin)], state: SessionListingState())
        #expect(matcher.project(for: session("a", "/elsewhere", origin: origin)) == nil)
    }

    @Test("Sessions follow a project that was merged into another")
    func aliases() {
        let alias = ProjectCanonicalAlias(id: IdentityAliasID("alias"), fromProjectID: "copy", toProjectID: "atlas", workspaceID: WorkspaceID("w"), workspacePath: "/b/atlas",
            repositoryFingerprint: "f", confirmedAt: now)
        let matcher = SessionProjectMatcher(projects: [project("atlas")], workspaces: [workspace("/b/atlas", "copy")], aliases: [alias],
            state: SessionListingState(sessionProjects: ["claude:x": "copy"]))
        #expect(matcher.project(for: session("a", "/b/atlas")) == "atlas")
        #expect(matcher.project(for: session("x", "/elsewhere")) == "atlas")
    }

    @Test("A title that names one project suggests it and assigns nothing")
    func suggestions() {
        let projects = [project("garden-book"), project("garden"), project("api"), project("twin", id: "t1"), project("twin", id: "t2")]
        let matcher = SessionProjectMatcher(projects: projects, workspaces: [], state: SessionListingState())
        #expect(matcher.suggestion(for: session("a", "/", title: "Export the Garden Book as PDF")) == "garden-book")
        #expect(matcher.suggestion(for: session("a", "/", title: "Water the garden twice")) == "garden")
        // Too short, a part of a word, or two projects with one name.
        #expect(matcher.suggestion(for: session("a", "/", title: "Fix the api")) == nil)
        #expect(matcher.suggestion(for: session("a", "/", title: "Gardening notes")) == nil)
        #expect(matcher.suggestion(for: session("a", "/", title: "The twin problem")) == nil)
        #expect(matcher.project(for: session("a", "/", title: "Water the garden twice")) == nil)
    }

    // MARK: What is new

    @Test("A result is news until the owner sees it, and news again when the session finishes again")
    func news() {
        var state = SessionListingState(seenBefore: ago(24))
        var finished = session("a", "/code", .finished, hours: 2)
        #expect(state.isNews(finished))
        #expect(state.isNews(session("b", "/code", .failed, hours: 2)))
        #expect(!state.isNews(session("b", "/code", .finished, hours: 48)))
        for activity in [AgentSessionActivity.working, .needsAnswer, .past] { #expect(!state.isNews(session("b", "/code", activity))) }
        state.markSeen(finished)
        #expect(!state.isNews(finished))
        finished.lastActivityAt = ago(1)
        #expect(state.isNews(finished))
        state.markAllSeen(now: now)
        #expect(!state.isNews(finished))
        #expect(state.seen.isEmpty)
    }

    @Test("Choices survive storage, older checkpoints read as off, and a restore turns the list off")
    func persistence() throws {
        var workspace = PersonalWorkspaceState()
        #expect(!workspace.sessions.isEnabled)
        workspace.sessions = SessionListingState(isEnabled: true, sessionProjects: ["claude:a": "atlas"], folderProjects: ["/code": "atlas"],
            seen: ["claude:a": ago(1)], seenBefore: ago(24), hidden: ["codex:b"], notifies: true)
        workspace.trackedFolders = ["/notes"]
        let decoded = try JSONDecoder().decode(PersonalWorkspaceState.self, from: JSONEncoder().encode(workspace))
        #expect(decoded == workspace)

        var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
        old.removeValue(forKey: "sessionListing"); old.removeValue(forKey: "trackedFolders")
        let upgraded = try JSONDecoder().decode(PersonalWorkspaceState.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(!upgraded.sessions.isEnabled && upgraded.trackedFolders == nil)
        #expect(try JSONDecoder().decode(SessionListingState.self, from: Data("{}".utf8)) == SessionListingState())

        let restored = DurableApplicationState(workspaceState: workspace).preparedForRestore(replacing: nil)
        #expect(!restored.workspaceState.sessions.isEnabled)
        #expect(restored.workspaceState.sessions.sessionProjects == ["claude:a": "atlas"])
    }

    // MARK: The whole page

    @Test("The page sorts sessions by what they need and projects by activity")
    func page() throws {
        let repositories = [
            "/code/atlas": RepositoryStatus(path: "/code/atlas", branch: "main",
                activity: GitActivity(changedFiles: 2, untrackedFiles: 1, recentCommits: [GitCommitSummary(committedAt: ago(3), subject: "new"), GitCommitSummary(committedAt: ago(90), subject: "old")]), readAt: now),
            // A second checkout of the same project shares its history.
            "/code/atlas-wt": RepositoryStatus(path: "/code/atlas-wt", branch: "topic",
                activity: GitActivity(recentCommits: [GitCommitSummary(committedAt: ago(3), subject: "new")]), readAt: now),
        ]
        let sessions = [
            session("idle", "/code/atlas", .past, hours: 100),
            session("busy", "/code/harbor", .working, hours: 0.1, open: true),
            session("done", "/code/harbor", .finished, hours: 2, open: true),
            session("seen", "/code/harbor", .finished, hours: 50, open: true),
            session("asks", "/code/atlas", .needsAnswer, hours: 5, open: true),
            session("error", "/code/quiet", .failed, hours: 1),
            session("loose", "/home", .past, hours: 4, title: "Ideas for harbor"),
            session("secret", "/code/harbor", .needsAnswer, hours: 1),
        ]
        let tasks = [
            PlanningTask(id: "low", projectID: "atlas", title: "Low", status: .todo, priority: .low),
            PlanningTask(id: "high", projectID: "atlas", title: "High", status: .inProgress, priority: .high),
            PlanningTask(id: "done", projectID: "atlas", title: "Done", status: .done, priority: .critical),
        ]
        let today = PortfolioToday(
            projects: [project("quiet"), project("atlas"), project("harbor"), project("empty")],
            workspaces: [workspace("/code/atlas", "atlas"), workspace("/code/atlas-wt", "atlas"), workspace("/code/harbor", "harbor"), workspace("/code/quiet", "quiet")],
            repositories: repositories, sessions: sessions, tasks: tasks,
            state: SessionListingState(isEnabled: true, seenBefore: ago(24), hidden: ["claude:secret"]))

        #expect(today.needsAnswer.map(\.nativeID) == ["asks"])
        #expect(today.working.map(\.nativeID) == ["busy"])
        #expect(today.news.map(\.nativeID) == ["error", "done"])
        #expect(today.waitingCount == 3)
        #expect(today.unplaced.map(\.nativeID) == ["loose"])
        #expect(today.suggestions == ["claude:loose": "harbor"])
        #expect(today.projects.map(\.project.displayName) == ["harbor", "quiet", "atlas", "empty"])

        let atlas = try #require(today.projects.first { $0.id == "atlas" })
        #expect(atlas.newCommitCount == 1)
        #expect(atlas.uncommittedFiles == 3)
        #expect(atlas.repositories.map(\.path) == ["/code/atlas", "/code/atlas-wt"])
        #expect(atlas.openTasks.map(\.id) == ["high", "low"])
        #expect(atlas.sessions.map(\.nativeID) == ["asks", "idle"])
        #expect(atlas.needsAnswerCount == 1)
        #expect(atlas.lastActivityAt == ago(3))
        #expect(today.projects.first { $0.id == "harbor" }?.sessions.map(\.nativeID) == ["busy", "done", "seen"])
        #expect(today.projects.last?.lastActivityAt == nil)
        #expect(today.changedProjects.map(\.id) == ["atlas"])
    }

    @Test("Every day has its commits and sessions, checkouts of one project count once, and summer time loses no day")
    func days() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        // Three days after the clocks went forward on 14 March 2027.
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 17, hour: 10)))
        func at(_ day: Int, _ hour: Int, month: Int = 3) throws -> Date { try #require(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))) }
        var long = session("long", "/code/atlas"); long.startedAt = try at(13, 22); long.lastActivityAt = try at(14, 1)
        var short = session("short", "/code/atlas"); short.startedAt = try at(17, 8); short.lastActivityAt = try at(17, 9)
        let days = DayActivity.days(5, commits: [
            [try at(17, 9), try at(14, 23), try at(14, 0), try at(13, 23), try at(1, 12)],
            // A second checkout with the same commits and one more.
            [try at(14, 23), try at(14, 0), try at(14, 12)],
            // A commit dated in the future belongs to no day.
            [try at(17, 23)],
        ], sessions: [long, short], now: now, calendar: calendar)
        #expect(days.map { calendar.component(.day, from: $0.day) } == [13, 14, 15, 16, 17])
        #expect(days.map(\.commits) == [1, 3, 0, 0, 1])
        #expect(days.map(\.sessions) == [1, 1, 0, 0, 1], "A session counts on the day it started and the day it was last active")
        #expect(days.map(\.total) == [2, 4, 0, 0, 2])
        #expect(DayActivity.days(3, commits: [], sessions: [], now: now, calendar: calendar).allSatisfy { $0.total == 0 })
    }

    @Test("A project with a running session comes first, however long ago that session last wrote")
    func runningFirst() {
        let sessions = [session("build", "/code/atlas", .working, hours: 5, open: true), session("done", "/code/harbor", hours: 1)]
        func order(_ sessions: [AgentSessionRecord]) -> [ProjectID] {
            PortfolioToday(projects: [project("atlas"), project("harbor")], workspaces: [workspace("/code/atlas", "atlas"), workspace("/code/harbor", "harbor")],
                sessions: sessions, state: SessionListingState()).projects.map(\.id)
        }
        #expect(order(sessions) == ["atlas", "harbor"])
        #expect(order([session("build", "/code/atlas", .finished, hours: 5, open: true), sessions[1]]) == ["harbor", "atlas"])
    }

    @Test("A folder beside the projects is offered as one; chat folders, the folder itself, and covered folders are not")
    func folderCandidates() {
        let sessions = [session("a", "/code/notes"), session("b", "/code/notes/deep/er"), session("c", "/code/2026-02-11/new-chat"),
            session("d", "/code"), session("e", "/home"), session("f", "/code/atlas/x"), session("g", "/code/.cache/x")]
        let today = PortfolioToday(projects: [project("atlas")], workspaces: [workspace("/code/atlas", "atlas")], sessions: sessions,
            state: SessionListingState(), folders: ["/code"])
        #expect(today.folderCandidates == [.init(path: "/code/notes", sessionCount: 2)])
        #expect(PortfolioToday(projects: [], workspaces: [], sessions: sessions, state: SessionListingState()).folderCandidates.isEmpty)
        // With one approved folder inside another, the nearest one counts.
        let nested = PortfolioToday(projects: [], workspaces: [], sessions: [session("a", "/home/code/notes"), session("b", "/home/letters")],
            state: SessionListingState(), folders: ["/home", "/home/code"])
        #expect(Set(nested.folderCandidates.map(\.path)) == ["/home/code/notes", "/home/letters"])
    }

    @Test("A session in a folder that holds the projects belongs to none, even with a single project there")
    func besideTheProjects() {
        let sessions = [session("a", "/code"), session("b", "/"), session("c", "/code/2026-02-11/new-chat"), session("d", "/code/2026-02-11")]
        let today = PortfolioToday(projects: [project("atlas")], workspaces: [workspace("/code/2026-02-11/new-chat/atlas", "atlas")],
            sessions: sessions, state: SessionListingState(), folders: ["/code"])
        #expect(Set(today.unplaced.map(\.nativeID)) == ["a", "b"])
        #expect(Set(today.projects[0].sessions.map(\.nativeID)) == ["c", "d"])
    }

    @Test("A project outside the owner's folders, or whose checkout is gone, is not listed, and its sessions stay visible")
    func coverage() {
        let gone = ProjectSnapshot(id: "gone", displayName: "gone", asOf: now, activity: .unknown, reportedDeliveryStage: .unknown, deliveryStage: .unknown,
            gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [], sourceStatuses: [], coverage: .complete,
            isStale: false, nextAction: nil, attentionItems: [], presence: .absent)
        let workspaces = [workspace("/code/atlas", "atlas"), workspace("/other/harbor", "harbor"), workspace("/code/gone", "gone")]
        func listed(_ folders: [String]?) -> PortfolioToday {
            PortfolioToday(projects: [project("atlas"), project("harbor"), gone], workspaces: workspaces,
                sessions: [session("a", "/other/harbor")], state: SessionListingState(), folders: folders)
        }
        #expect(listed(["/code"]).projects.map(\.id) == ["atlas"])
        #expect(listed(["/code"]).unplaced.map(\.nativeID) == ["a"])
        #expect(Set(listed(["/code", "/other/harbor"]).projects.map(\.id)) == ["atlas", "harbor"])
        #expect(listed([]).projects.isEmpty)
        #expect(listed(nil).projects.count == 3)
    }

    // MARK: Into the tools

    @Test("The link to a Codex chat refuses anything that is not an ID")
    func links() {
        #expect(CodexSessionListing.link(toThread: "01900000-aaaa-7bbb-8ccc-0123456789ab")?.absoluteString == "codex://threads/01900000-aaaa-7bbb-8ccc-0123456789ab")
        for id in ["", "short", "a/../../settings", "thread id", "thread?x=1"] { #expect(CodexSessionListing.link(toThread: id) == nil) }
    }

    @Test("A task becomes a first message with its goal, criteria, and blockers")
    func taskPrompt() {
        let task = PlanningTask(projectID: "atlas", title: "Add offline tiles", details: "Use the disk cache.", acceptanceCriteria: ["Works in flight mode"])
        #expect(task.firstPrompt(goal: "Ship 2.0", blockers: ["Needs the new API"]) == """
            Add offline tiles

            Use the disk cache.

            Project goal: Ship 2.0

            Done when:
            - Works in flight mode

            Known blockers:
            - Needs the new API
            """)
        #expect(PlanningTask(projectID: "atlas", title: "Tidy up\u{E0041}").firstPrompt(goal: "", blockers: []) == "Tidy up\\u{E0041}")
    }

    @Test("Alerts about the app's own data are told apart from decisions")
    func ownData() {
        #expect(AttentionKind.allCases.filter(\.isAboutOwnData) == [.sourceUnavailable, .staleEvidence])
    }
}
