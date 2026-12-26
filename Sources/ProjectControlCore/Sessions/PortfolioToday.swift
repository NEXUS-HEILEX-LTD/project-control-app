import Foundation

/// A repository as it was last read, for display. Kept in memory.
public struct RepositoryStatus: Equatable, Identifiable, Sendable {
    public var path: String
    public var branch: String?
    public var revision: String?
    public var activity: GitActivity
    public var outsideWorktreeCount: Int
    public var readAt: Date
    /// Set when the last read failed; the other values are then the last known.
    public var failure: RepositoryInspectionFailureCode?
    public var id: String { path }

    public init(path: String, branch: String? = nil, revision: String? = nil, activity: GitActivity = GitActivity(),
                outsideWorktreeCount: Int = 0, readAt: Date, failure: RepositoryInspectionFailureCode? = nil) {
        self.path = path; self.branch = branch; self.revision = revision; self.activity = activity
        self.outsideWorktreeCount = outsideWorktreeCount; self.readAt = readAt; self.failure = failure
    }

    public init(_ metadata: GitRepositoryMetadata, path: String, readAt: Date) {
        self.init(path: path, branch: metadata.branch, revision: metadata.head,
            activity: metadata.activity ?? GitActivity(), outsideWorktreeCount: metadata.outsideWorktreeCount, readAt: readAt)
    }
}

/// What happened in a project on one day.
public struct DayActivity: Equatable, Identifiable, Sendable {
    /// The start of the day.
    public var day: Date
    public var commits: Int
    /// Sessions that started or were last active on this day.
    public var sessions: Int
    public var id: Date { day }
    public var total: Int { commits + sessions }

    public init(day: Date, commits: Int = 0, sessions: Int = 0) {
        self.day = day; self.commits = commits; self.sessions = sessions
    }

    /// The last `count` days, oldest first. Several checkouts of one project
    /// share most of their history, so the busiest one counts for each day.
    static func days(_ count: Int, commits: [[Date]], sessions: [AgentSessionRecord], now: Date, calendar: Calendar) -> [DayActivity] {
        let today = calendar.startOfDay(for: now)
        let starts = (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        func index(_ date: Date) -> Int? { date > now ? nil : starts.lastIndex { $0 <= date } }
        var days = starts.map { DayActivity(day: $0) }
        for checkout in commits {
            var counts = [Int](repeating: 0, count: starts.count)
            for date in checkout { if let index = index(date) { counts[index] += 1 } }
            for (index, value) in counts.enumerated() { days[index].commits = max(days[index].commits, value) }
        }
        for session in sessions {
            for index in Set([session.startedAt, session.lastActivityAt].compactMap { $0 }.compactMap(index)) { days[index].sessions += 1 }
        }
        return days
    }
}

/// Everything known about one project, from both tools and from Git.
public struct ProjectToday: Identifiable, Equatable, Sendable {
    public var project: ProjectSnapshot
    public var repositories: [RepositoryStatus]
    /// Newest first, open sessions before closed ones.
    public var sessions: [AgentSessionRecord]
    public var openTasks: [PlanningTask]
    public var newCommitCount: Int
    public var lastActivityAt: Date?
    /// The project has a Git repository that has not been read since the app
    /// opened.
    public var hasUnreadRepository = false
    /// The last 30 days, oldest first.
    public var days: [DayActivity] = []
    /// Sessions with a result the owner has not seen.
    public var unseen: [AgentSessionRecord] = []
    public var id: ProjectID { project.id }

    /// The sessions that something goes on in, the most urgent first: questions,
    /// then results the owner has not seen, failures before the others, then work.
    public var goingOn: [AgentSessionRecord] { AgentSessionRecord.goingOn(sessions, unseen: unseen) }
    public var needsAnswerCount: Int { sessions.count { $0.activity == .needsAnswer } }
    public var workingCount: Int { sessions.count { $0.activity == .working } }
    public var uncommittedFiles: Int { repositories.reduce(0) { $0 + $1.activity.uncommittedFiles } }
    public func sessionCount(_ provider: AgentProvider) -> Int { sessions.count { $0.provider == provider } }
}

/// The answer to "what is running, what waits for me, and what changed",
/// across every project and both tools.
public struct PortfolioToday: Equatable, Sendable {
    /// Sessions that cannot continue without the owner.
    public var needsAnswer: [AgentSessionRecord] = []
    /// Results the owner has not seen: finished or failed turns.
    public var news: [AgentSessionRecord] = []
    public var working: [AgentSessionRecord] = []
    /// Every project, most recently active first.
    public var projects: [ProjectToday] = []
    /// Sessions that belong to no project yet, newest first.
    public var unplaced: [AgentSessionRecord] = []
    /// For an unplaced session, a project its title names.
    public var suggestions: [String: ProjectID] = [:]
    /// The project of each placed session.
    public var projectBySession: [String: ProjectID] = [:]
    /// Folders next to the projects, without a Git repository, that sessions
    /// ran in. Each could be a project of its own.
    public var folderCandidates: [FolderCandidate] = []

    public struct FolderCandidate: Equatable, Identifiable, Sendable {
        public var path: String
        public var sessionCount: Int
        public var id: String { path }
    }

    public init() {}

    public var changedProjects: [ProjectToday] { projects.filter { $0.newCommitCount > 0 } }
    /// How many things wait for the owner, for the menu bar.
    public var waitingCount: Int { needsAnswer.count + news.count }

    /// `folders` are the ones the owner approved or added. A project outside
    /// all of them, or whose checkout is gone, is left out, and its sessions
    /// show as not in a project. Nil lists every project.
    public init(
        projects: [ProjectSnapshot], workspaces: [PersistedWorkspaceIdentity],
        aliases: [ProjectCanonicalAlias] = [], repositories: [String: RepositoryStatus] = [:],
        sessions: [AgentSessionRecord] = [], tasks: [PlanningTask] = [], state: SessionListingState,
        folders: [String]? = nil, origins: CopyOrigins = CopyOrigins(), now: Date = Date(), calendar: Calendar = .current
    ) {
        let registry = IdentityRegistry(aliases: aliases)
        let projects = folders.map { folders in
            let covered = Set(workspaces.filter { workspace in
                folders.contains { SessionProjectMatcher.contains(workspace.currentPath, in: $0) }
            }.map { registry.canonicalProjectID($0.projectID) })
            return projects.filter { covered.contains($0.id) && $0.presence != .absent }
        } ?? projects
        let matcher = SessionProjectMatcher(projects: projects, workspaces: workspaces, aliases: aliases, state: state,
            ownerFolders: folders ?? [], origins: origins)
        let listed = sessions.filter { !state.hidden.contains($0.id) }.sorted(by: Self.isBefore)

        var placed: [ProjectID: [AgentSessionRecord]] = [:]
        for session in listed {
            if let project = matcher.project(for: session) {
                placed[project, default: []].append(session)
                projectBySession[session.id] = project
            } else {
                unplaced.append(session)
                if let suggestion = matcher.suggestion(for: session) { suggestions[session.id] = suggestion }
            }
        }
        folderCandidates = Self.candidates(from: unplaced, beside: folders ?? [])
        needsAnswer = listed.filter { $0.activity == .needsAnswer }
        working = listed.filter { $0.activity == .working }
        news = listed.filter(state.isNews).sorted { Self.time($0) > Self.time($1) }

        let pathsByProject = Dictionary(grouping: workspaces) { registry.canonicalProjectID($0.projectID) }
            .mapValues { Set($0.map(\.currentPath)).sorted() }
        let repositoryPaths = Set(workspaces.filter { !$0.gitCommonDirectory.isEmpty }.map(\.currentPath))
        let tasksByProject = Dictionary(grouping: tasks.filter { !$0.status.isFinished }) {
            registry.canonicalProjectID($0.projectID)
        }
        self.projects = projects.map { project in
            let paths = pathsByProject[project.id] ?? []
            let repositories = paths.compactMap { repositories[$0] }
            let sessions = placed[project.id] ?? []
            let commits = repositories.flatMap(\.activity.recentCommits)
            // Several checkouts of one project share most of their history.
            let newCommits = Set(commits.filter { $0.committedAt > state.seenBefore })
            return ProjectToday(
                project: project, repositories: repositories, sessions: sessions,
                openTasks: (tasksByProject[project.id] ?? []).sorted(by: Self.isMoreUrgent),
                newCommitCount: newCommits.count,
                lastActivityAt: (sessions.compactMap { $0.lastActivityAt ?? $0.startedAt } + commits.map(\.committedAt)).max(),
                hasUnreadRepository: repositories.isEmpty && !repositoryPaths.isDisjoint(with: paths),
                days: DayActivity.days(30, commits: repositories.map(\.activity.commitTimes), sessions: sessions, now: now, calendar: calendar),
                unseen: sessions.filter(state.isNews)
            )
        }.sorted {
            // A running session is activity now, however long ago it last wrote.
            let running = ($0.workingCount > 0, $1.workingCount > 0)
            if running.0 != running.1 { return running.0 }
            let left = $0.lastActivityAt ?? .distantPast, right = $1.lastActivityAt ?? .distantPast
            if left != right { return left > right }
            return $0.project.displayName.localizedStandardCompare($1.project.displayName) == .orderedAscending
        }
    }

    /// Only folders directly inside an approved one count. Codex names the
    /// folders it makes for single chats by date; those are not projects.
    static func candidates(from sessions: [AgentSessionRecord], beside folders: [String]) -> [FolderCandidate] {
        var counts: [String: Int] = [:], order: [String] = []
        for session in sessions {
            // With one approved folder inside another, the nearest one counts.
            guard let parent = folders.filter({ SessionProjectMatcher.contains(session.folder, in: $0) }).max(by: { $0.count < $1.count }),
                  let name = session.folder.dropFirst(parent.count).split(separator: "/").first,
                  name.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) == nil, !name.hasPrefix(".") else { continue }
            let path = (parent == "/" ? "" : parent) + "/" + name
            if counts[path] == nil { order.append(path) }
            counts[path, default: 0] += 1
        }
        return order.map { FolderCandidate(path: $0, sessionCount: counts[$0] ?? 0) }
    }

    static func time(_ session: AgentSessionRecord) -> Date { session.lastActivityAt ?? session.startedAt ?? .distantPast }

    static func isBefore(_ left: AgentSessionRecord, _ right: AgentSessionRecord) -> Bool {
        func rank(_ session: AgentSessionRecord) -> Int {
            switch session.activity {
            case .needsAnswer: 0
            case .working: 1
            case .failed, .finished: session.isOpen ? 2 : 3
            case .past: 3
            }
        }
        let ranks = (rank(left), rank(right))
        if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
        if time(left) != time(right) { return time(left) > time(right) }
        return left.id < right.id
    }

    static func isMoreUrgent(_ left: PlanningTask, _ right: PlanningTask) -> Bool {
        if left.priority.rank != right.priority.rank { return left.priority.rank < right.priority.rank }
        let due = (left.dueAt ?? .distantFuture, right.dueAt ?? .distantFuture)
        return due.0 != due.1 ? due.0 < due.1 : left.id < right.id
    }
}

extension AgentSessionRecord {
    /// In the order in which they want the owner's eyes. `unseen` are results
    /// among `sessions`.
    public static func goingOn(_ sessions: [AgentSessionRecord], unseen: [AgentSessionRecord]) -> [AgentSessionRecord] {
        sessions.filter { $0.activity == .needsAnswer } + unseen.filter { $0.activity == .failed } + unseen.filter { $0.activity != .failed }
            + sessions.filter { $0.activity == .working }
    }
}

extension PlanningTask {
    /// What a task looks like as the first message of a session. The Manager
    /// may have written it, so nothing in it stays hidden from the owner, who
    /// sends it.
    public func firstPrompt(goal: String, blockers: [String]) -> String {
        var parts = [title]
        if !details.isEmpty { parts.append(details) }
        if !goal.isEmpty { parts.append("Project goal: " + goal) }
        if !acceptanceCriteria.isEmpty { parts.append("Done when:\n" + acceptanceCriteria.map { "- " + $0 }.joined(separator: "\n")) }
        if !blockers.isEmpty { parts.append("Known blockers:\n" + blockers.map { "- " + $0 }.joined(separator: "\n")) }
        return ReadableText.shown(parts.joined(separator: "\n\n"))
    }
}
