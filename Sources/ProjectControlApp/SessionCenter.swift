import AppKit
import Combine
import Darwin
import Foundation
import ProjectControlCore

/// Keeps the list of Codex and Claude Code sessions current and works out what
/// is running, what waits for the owner, and what changed. It asks the two
/// tools only after the owner turned the session list on, and only to list.
@MainActor
final class SessionCenter: ObservableObject {
    @Published private(set) var catalog = AgentSessionCatalog()
    @Published private(set) var today = PortfolioToday()
    /// Set while the owner waits for a refresh they asked for.
    @Published private(set) var isChecking = false
    /// Set while the two tools are connected for the first time.
    @Published private(set) var isConnecting = false
    /// What connecting brought, until the owner has read it.
    @Published var greeting: String?
    /// Why the last click could not do what its button says.
    @Published var notice: String? { didSet { offered = nil } }
    /// The app of that notice, where bringing it forward is the step that is left.
    @Published private(set) var offered: OfferedApp?
    struct OfferedApp: Equatable { var processID: Int32; var name: String }
    /// What opening a session does on the screen.
    var screen = SessionScreen()
    /// The terminal devices whose tab is being chosen right now.
    private var choosing: Set<String> = []

    /// Repositories as last read, by checkout path. Set by the portfolio model.
    var repositories: [String: RepositoryStatus] = [:] { didSet { if repositories != oldValue { rebuild() } } }
    /// The folders the owner approved. Projects outside them are not listed.
    var approvedFolders: [String] = []

    /// Goes to a session's own page. Set by the portfolio model.
    var present: ((AgentSessionRecord) -> Void)?

    /// The sessions this app is connected to itself.
    let center: CommandCenter
    /// Those that run in the cloud. No tool on this Mac lists them.
    weak var cloud: CloudCenter?
    /// Sessions with a folder of their own belong to the project it was made from.
    weak var copies: CopyCenter?
    private let workspace: WorkspaceModel
    private let lister = AgentSessionLister()
    private let notifier = SessionNotifier()
    private var current: Task<Void, Never>?
    private var observation: AnyCancellable?
    private var rebuiltAt = ContinuousClock.now - .seconds(1)
    private var rebuilding: Task<Void, Never>?

    init(workspace: WorkspaceModel, center: CommandCenter? = nil) {
        self.workspace = workspace
        self.center = center ?? CommandCenter(workspace: workspace)
        // Tasks, projects, and choices live in the workspace model. Streamed
        // conversation text changes it many times a second, so wait for a pause.
        observation = workspace.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.rebuild() } }
        self.center.onChange = { [weak self] in self?.rebuildSoon() }
        self.center.onSeen = { [weak self] in self?.markSeen($0) }
        self.center.onSignedIn = { [weak self] provider in
            Task {
                await self?.lister.renew(provider)
                await self?.refresh()
            }
        }
    }

    var isEnabled: Bool { workspace.state.sessions.isEnabled }
    var state: SessionListingState { workspace.state.sessions }

    /// At once. Only where many sessions work, which together change many times
    /// a second, the lists take a breath between two times.
    func rebuildSoon() {
        guard rebuilding == nil else { return }
        let wait = .milliseconds(150) - (ContinuousClock.now - rebuiltAt)
        guard center.isCrowded || cloud?.isCrowded == true, wait > .zero else { return rebuild() }
        rebuilding = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.rebuild()
        }
    }

    func rebuild() {
        rebuilding?.cancel(); rebuilding = nil
        defer { rebuiltAt = .now }
        // Manager conversations run in this app's own empty folder. They are
        // no work on a project, so they are not listed as sessions.
        let listed = isEnabled ? catalog.sessions.filter { $0.folder != workspace.planningFolder.path } : []
        let next = PortfolioToday(projects: workspace.projects, workspaces: workspace.workspaces,
            aliases: workspace.identityAliases, repositories: repositories,
            sessions: center.merged(into: listed) + (cloud?.records ?? []),
            tasks: workspace.planning.tasks, state: state,
            folders: approvedFolders + (workspace.state.trackedFolders ?? []), origins: copies?.origins ?? CopyOrigins())
        if next != today { today = next }
        center.know(lastTools: lastTools(in: next))
        center.fleet?.stayAwake()
        // Before the first list arrives nothing is known to wait, and the
        // whole list would look new.
        guard !catalog.sources.isEmpty else { return }
        let started = notifier.newlyWaiting(in: next).filter { isTold(of: next.projectBySession[$0.id], isNeeded: $0.activity != .finished) }
        if state.notifies, !started.isEmpty, NSApp?.isActive != true {
            notifier.post(started) { session in
                next.projectBySession[session.id].map { workspace.title(for: $0) }
            }
        }
    }

    /// The tool of the newest session in each project, and in each folder
    /// outside of them. What a command to all projects chose is no choice for
    /// the next session, unless there is no other.
    private func lastTools(in today: PortfolioToday) -> [String: AgentProvider] {
        let commanded = Set((center.fleet?.missions ?? []).flatMap(\.items).compactMap(\.session))
        func newest(_ sessions: [AgentSessionRecord]) -> AgentProvider? {
            sessions.max { ($0.lastActivityAt ?? .distantPast) < ($1.lastActivityAt ?? .distantPast) }?.provider
        }
        func last(_ sessions: [AgentSessionRecord]) -> AgentProvider? { newest(sessions.filter { !commanded.contains($0.nativeID) }) ?? newest(sessions) }
        var tools = Dictionary(grouping: today.unplaced, by: \.folder).compactMapValues(last)
        for item in today.projects {
            guard let tool = last(item.sessions) else { continue }
            for folder in workspace.paths(for: item.id) + item.sessions.map(\.folder) { tools[folder] = tool }
        }
        return tools
    }

    /// Tells the owner that the Manager's plan waits for them.
    func tell(_ plan: FleetPlan) {
        guard state.notifies, NSApp?.isActive != true else { return }
        let count = Set(plan.work.map(\.project)).count
        notifier.post(plan.isAnswer ? "The Manager has answered" : plan.work.isEmpty ? "The Manager has a question for you" : "The Manager has a plan for " + (plan.project == nil ? "\(count) project\(count == 1 ? "" : "s")" : ApplicationVisibleText.shown(plan.work[0].name)),
            "“\(ApplicationVisibleText.shown(String(plan.command.prefix(80))))”", session: ManagerCenter.key(plan.project))
    }

    /// Everything that waits for the owner: sessions, and questions from one
    /// project to another.
    var waitingCount: Int { today.waitingCount + (center.talks?.waiting().count ?? 0) }

    /// Whether macOS may say something about a project, by its own setting.
    /// `isNeeded`: something does not go on without the owner.
    func isTold(of project: ProjectID?, isNeeded: Bool) -> Bool {
        switch center.context(of: project).notices {
        case .everything: true
        case .needsMe: isNeeded
        case .nothing: false
        }
    }

    /// Tells the owner something about one session.
    func tell(_ title: String, _ body: String, session: String?, of project: ProjectID? = nil, isNeeded: Bool = true) {
        guard state.notifies, NSApp?.isActive != true, isTold(of: project ?? session.flatMap { today.projectBySession[$0] }, isNeeded: isNeeded) else { return }
        notifier.post(title, body, session: session)
    }

    /// Tells the owner that a command to all projects is over.
    func tell(_ mission: Mission) {
        guard state.notifies, NSApp?.isActive != true else { return }
        let count = mission.projects
        notifier.post(count == 1 ? "Your command is carried out" + (mission.items.first.map { " in \(ApplicationVisibleText.shown($0.name))" } ?? "") : "Your command to \(count) projects is carried out",
            "“\(ApplicationVisibleText.shown(String(mission.command.prefix(80))))”: \(mission.summary)")
    }

    /// Turns notifications on or off. Returns false when macOS does not allow them.
    func setNotifications(_ enabled: Bool) async -> Bool {
        if enabled {
            guard await SessionNotifier.requestPermission() else { return false }
        }
        return workspace.updateSessions { $0.notifies = enabled }
    }

    func project(for session: AgentSessionRecord) -> ProjectID? { today.projectBySession[session.id] }

    /// The project a session belongs to, or for one that is not listed yet the
    /// project its folder lies in.
    func project(in folder: String, id: String? = nil) -> ProjectSnapshot? {
        if let known = id.flatMap({ today.projectBySession[$0] }) { return today.projects.first { $0.id == known }?.project }
        let folder = copies?.origin(of: folder) ?? SessionListingState.canonicalFolder(folder)
        return today.projects.compactMap { item -> (project: ProjectSnapshot, length: Int)? in
            let paths = workspace.paths(for: item.id).filter { SessionProjectMatcher.contains(folder, in: $0) }
            return paths.map(\.count).max().map { (item.project, $0) }
        }.max { $0.length < $1.length }?.project
    }

    /// The listed projects by name, for menus.
    var projectChoices: [ProjectSnapshot] {
        today.projects.map(\.project).sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The one step of the setup: lets the owner work in both tools here, and
    /// lists their sessions. Work comes first, so that the place to write is
    /// there while the lists are still read.
    func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        workspace.error = nil
        async let access: Void = workspace.setEngineAccess(true)
        if !isEnabled { await setEnabled(true) }
        await access
        rebuild()
        if center.isOn {
            greeting = Self.greeting(catalog, hasProjects: !today.projects.isEmpty)
            for provider in AgentProvider.allCases.reversed() where workspace.signInProblem(provider) != nil { center.openSignIn(provider, asksFirst: true) }
        } else if workspace.error == nil { workspace.error = "Connecting did not work. Try again." }
    }

    /// What connecting brought, in one line.
    static func greeting(_ catalog: AgentSessionCatalog, hasProjects: Bool) -> String {
        let counts = AgentProvider.allCases.reversed().compactMap { provider -> String? in
            guard let source = catalog.sources[provider], source.status == .ok else { return nil }
            return "\(source.sessionCount) \(provider.displayName) session\(source.sessionCount == 1 ? "" : "s")"
        }
        return "Connected. " + (counts.isEmpty ? "" : "Found \(counts.joined(separator: " and ")). ")
            + "Write what should be done and press Return, or open a session "
            + (hasProjects ? "from its project to go on with it." : "below to go on with it.")
    }

    /// Ends every session here and runs neither tool any more. The sessions
    /// stay with their tools, and stay listed.
    func disconnect() async {
        await cloud?.letGo()
        await center.shutdown()
        await workspace.setEngineAccess(false)
        rebuild()
    }

    /// Turns the session list on or off. Turning it off forgets every listed
    /// session and stops the Codex service the list started.
    func setEnabled(_ enabled: Bool) async {
        if !enabled, center.isOn {
            await disconnect()
            guard !center.isOn else { return }
        }
        guard workspace.setSessionListing(enabled) else { return }
        guard !enabled else { await refresh(askedByOwner: true); return }
        await lister.stop()
        // Turned on again meanwhile: the new list stays.
        guard !isEnabled else { return }
        forget()
    }

    /// Asks both tools again. One request runs at a time: an automatic one
    /// gives way to it, and the owner's own waits for it and then asks afresh.
    func refresh(askedByOwner: Bool = false) async {
        if askedByOwner { isChecking = true }
        defer { if askedByOwner { isChecking = false } }
        while let current {
            await current.value
            guard askedByOwner else { return }
        }
        guard isEnabled, workspace.isReady else { return }
        let configuration = configuration, ticket = lister.ticket
        let work = Task {
            let next = await lister.refresh(configuration, ticket: ticket, askingAgain: askedByOwner)
            current = nil
            // The owner may have turned the list off while the tools answered,
            // and perhaps on again: then the next answer counts.
            if isEnabled, ticket == lister.ticket { show(next) }
        }
        current = work
        await work.value
    }

    func show(_ next: AgentSessionCatalog) {
        if next != catalog { catalog = next }
        rebuild()
    }

    func stop() async { await lister.stop() }

    /// Lets go of what was listed, when the storage behind it was replaced.
    func forget() { catalog = AgentSessionCatalog(); notifier.reset(); rebuild() }

    private var configuration: AgentSessionLister.Configuration {
        func engine(_ provider: AgentProvider) -> AgentRuntimeConfiguration? {
            let configuration = workspace.configuration(provider)
            return configuration.executablePath.isEmpty ? nil : configuration
        }
        let environment = workspace.configuration(.claude).environment
        let home = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        return AgentSessionLister.Configuration(codex: engine(.codex), claude: engine(.claude), claudeHome: home)
    }

    // MARK: - What the owner does with a session

    /// Opens a session on its own page, wherever it was started.
    func open(_ session: AgentSessionRecord) {
        notice = nil
        present?(session)
        markSeen(session)
    }

    /// Opens a session in the window it runs in, or in its tool. Returns what
    /// is still being done, where an app has to answer first.
    @discardableResult
    func openInTool(_ session: AgentSessionRecord) -> Task<Void, Never>? {
        notice = nil
        switch SessionOpenAction.forSession(session, claudeExecutable: workspace.state.preferences.claudeExecutable, host: screen.host) {
        case let .openLink(link):
            guard screen.open(link) else {
                notice = link.scheme == "codex" ? "Codex did not open. Open the ChatGPT app and find the chat there."
                    : "The Claude app did not open. Find the session there."
                return nil
            }
        case let .showTab(tabs, tty, processID):
            return Task { await choose(tabs, tty, processID, for: session) }
        case let .showFolder(folder, processID, note):
            return Task {
                guard await screen.openIn(URL(fileURLWithPath: folder, isDirectory: true), processID, true) else {
                    notice = "The window this session runs in is gone."; return
                }
                notice = note
                markSeen(session)
            }
        case let .offerApp(processID, name, note):
            notice = note
            offered = OfferedApp(processID: processID, name: name)
            return nil
        case let .runInTerminal(command):
            guard workspace.openInTerminal(command: command) else {
                notice = "Terminal could not be opened."; return nil
            }
        case let .unavailable(reason):
            notice = reason; return nil
        }
        markSeen(session)
        return nil
    }

    /// Has the terminal itself choose the tab, then brings it forward. Nothing
    /// comes to the front unless that very tab was chosen.
    private func choose(_ tabs: TerminalTabs, _ tty: String, _ processID: Int32, for session: AgentSessionRecord) async {
        // A second click while the first is under way would open another window.
        guard choosing.insert(tty).inserted else { return }
        defer { choosing.remove(tty) }
        var answer: TerminalTabs.Answer?
        if let files = tabs.files(choosing: tty), let folder = workspace.makeScriptFolder(files),
           await screen.openIn(folder.appendingPathComponent(TerminalTabs.commandName), processID, false) {
            answer = await TerminalTabs.answer(in: folder, within: screen.patience)
        }
        var problem = ""
        switch answer {
        case .shown:
            guard await screen.bringForward(processID) else { notice = "\(tabs.name) could not be brought to the front."; return }
            markSeen(session)
            return
        case .missing:
            notice = "\(tabs.name) has no tab on \(tty) any more. The session may have ended or moved."
            return
        case let .failed(number): problem = number.map { " (error \($0))" } ?? ""
        case nil: break
        }
        notice = "\(tabs.name) did not choose the tab\(problem). Look there for “\(SessionText.place(session.folder))”, on \(tty)."
        offered = OfferedApp(processID: processID, name: tabs.name)
    }

    /// The step a notice offers: the app comes forward with what is in front there.
    @discardableResult
    func bringForward(_ app: OfferedApp) -> Task<Void, Never> {
        notice = nil
        return Task {
            if await !screen.bringForward(app.processID) { notice = "\(app.name) could not be brought to the front." }
        }
    }

    /// Ends a session in the terminal it is open in, so that it goes on here.
    /// Claude Code saves everything before it ends.
    func moveHere(_ session: AgentSessionRecord) async {
        notice = nil
        // The list may be a few seconds old, and by now the process ID could
        // belong to another program.
        await refresh(askedByOwner: true)
        guard let now = catalog.sessions.first(where: { $0.id == session.id }), now.isOpen, let process = now.processID else { return }
        guard session.provider == .claude, !now.isBackground, process == session.processID, process > 1,
              SessionOpenAction.parentProcess(of: process) != getpid() else {
            notice = "This session changed meanwhile. Look at it again, then move it."; return
        }
        workspace.recordAudit("Session moved here from the app it was open in", target: now.folder)
        guard kill(process, SIGTERM) == 0 else { notice = "It could not be ended there. Close it in its own window."; return }
        for _ in 0..<60 where kill(process, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        if kill(process, 0) == 0 { notice = "It did not end there. Close it in its own window, then go on here." }
        await refresh(askedByOwner: true)
    }

    /// A session that waits or works, by the ID a notification carries.
    func current(_ id: String) -> AgentSessionRecord? {
        (today.needsAnswer + today.news + today.working).first { $0.id == id }
    }

    func markSeen(_ session: AgentSessionRecord) {
        guard state.isNews(session) else { return }
        update { $0.markSeen(session) }
    }

    func markAllSeen() { update { $0.markAllSeen() } }

    func assign(_ sessions: [AgentSessionRecord], to projectID: ProjectID?) {
        update { for session in sessions { $0.assign(sessionID: session.id, to: projectID) } }
    }

    func hide(_ sessions: [AgentSessionRecord]) { update { $0.hidden.formUnion(sessions.map(\.id)) } }
    func showHidden() { update { $0.hidden.removeAll() } }

    /// What the owner just chose shows at once, not after the next pause.
    private func update(_ change: (inout SessionListingState) -> Void) {
        workspace.updateSessions(change)
        rebuild()
    }
}
