import AppKit
import Observation
import ProjectControlCore

/// Every session the owner has open here, from both tools, and what they
/// share: one Codex service, the choices for new sessions, and the folders the
/// owner trusts.
@MainActor @Observable
final class CommandCenter {
    /// Newest first.
    private(set) var sessions: [LiveSession] = []
    private(set) var limits: [AgentProvider: [AgentPlanLimit]] = [:]
    /// The tool whose models are being read.
    private(set) var isReadingModels: Set<AgentProvider> = []
    /// The sign-in whose window is open.
    private(set) var signIn: SignIn?
    /// Tools the owner does without until they are used, so Home is quiet
    /// about them. For as long as the app runs.
    var withoutSignIn: Set<AgentProvider> = []

    /// Carries out commands to all projects with sessions from here.
    @ObservationIgnored weak var fleet: FleetCenter?
    /// The sessions that have a branch and a folder of their own.
    @ObservationIgnored weak var copies: CopyCenter?
    @ObservationIgnored weak var pulls: PullCenter?
    /// What goes on at its time, and when a plan opens again.
    @ObservationIgnored weak var routines: RoutineCenter?
    /// What sessions say to this app, and ask other projects.
    @ObservationIgnored weak var talks: TalkCenter?
    /// Everything in the lists that a live session changes. Set by the
    /// session list.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onSeen: (AgentSessionRecord) -> Void = { _ in }
    /// Sets down on a session's project that it works here, or how that ended.
    /// Set by the portfolio model.
    @ObservationIgnored var onRun: (LiveSession, SessionLifecycle) -> Void = { _, _ in }
    /// The owner signed in to a tool, so the lists have to ask it again. Set by
    /// the session list.
    @ObservationIgnored var onSignedIn: (AgentProvider) -> Void = { _ in }
    /// Opens a page in the owner's browser, and comes back from it.
    @ObservationIgnored var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var comeBack: () -> Void = { SignIn.comeBack() }
    /// How long the owner sees that a sign-in worked.
    @ObservationIgnored var farewell = Duration.milliseconds(1_100)
    /// What was last set down, by this app's ID.
    @ObservationIgnored private var runs: [String: SessionLifecycle] = [:]
    @ObservationIgnored private let workspace: WorkspaceModel
    @ObservationIgnored private var service: (hub: CodexHub, executable: String)?
    @ObservationIgnored private var search: Task<String?, Never>?
    /// Folders the tools themselves were told to trust.
    @ObservationIgnored private var toolTrust: Set<String>?
    /// Folders the owner did not want to trust, for as long as the app runs.
    @ObservationIgnored private var distrusted: Set<String> = []
    @ObservationIgnored private var files: [String: (list: [String], readAt: Date)] = [:]
    /// The windows that come after the one that is open.
    @ObservationIgnored private var nextSignIns: [SignIn] = []
    @ObservationIgnored private var lookedForSignIns = Date.distantPast

    /// Starts the owner's own shell. A test puts its own start files there.
    @ObservationIgnored var shellCommand: (_ command: String, _ folder: String) -> ShellCommand = { ShellCommand($0, folder: $1) }
    /// Commands the owner ran while the app is open, oldest first.
    @ObservationIgnored private(set) var ranCommands: [String] = []

    /// What was run in sessions that were put away: no tool knows it, or only
    /// in part. It is there again when the session is opened once more, for as
    /// long as the app runs.
    @ObservationIgnored private var putAway: [(session: String, runs: [ShellRun], companions: [String: [String]])] = []

    /// What the owner sent to any session while the app is open, oldest first.
    /// It stays in memory.
    @ObservationIgnored private(set) var typedPrompts: [(text: String, folder: String)] = []

    func ran(_ command: String) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        ranCommands.removeAll { $0 == command }
        ranCommands = ranCommands.suffix(199) + [command]
    }

    func typed(_ text: String, in folder: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typedPrompts.removeAll { $0.text == text && $0.folder == folder }
        typedPrompts = typedPrompts.suffix(199) + [(text, folder)]
    }

    /// Idle sessions kept ready to show at once.
    static let keptSessions = 16

    /// How long a session that nobody looks at gathers what it is told. The
    /// more of them work, the longer, so that a hundred leave the window as
    /// quick as three.
    var pause: Duration { max(LiveSession.pause, min(.milliseconds(900), .milliseconds(12) * sessions.count(where: \.isWorking))) }
    var isCrowded: Bool { pause > LiveSession.pause }

    /// With the conversations with the Manager, which no list of sessions shows.
    private var everything: [LiveSession] { sessions + (fleet?.managers.sessions ?? []) }

    /// The command lines of Home and of each project. They keep what is written
    /// there while other pages are open.
    @ObservationIgnored private var desks: [String: StartDesk] = [:]
    var desk: StartDesk { desk(for: nil) }

    func desk(for project: ProjectID?) -> StartDesk {
        let key = CommandState.startPage + (project.map { "/" + $0.rawValue } ?? "")
        if let known = desks[key] { return known }
        let desk = StartDesk(center: self, key: key)
        desks[key] = desk
        return desk
    }

    init(workspace: WorkspaceModel) {
        self.workspace = workspace
        workspace.needsSignIn = { [weak self] in self?.openSignIn($0, asksFirst: true) }
    }

    // MARK: Choices

    /// Whether the owner lets Project Control run the two tools.
    var isOn: Bool { workspace.engineAccessEnabled }
    var choices: CommandState { workspace.state.command }
    var allowsFullAccess: Bool { choices.allowsFullAccess }
    func models(_ provider: AgentProvider) -> [SessionModelChoice] { choices.models[provider.rawValue] ?? [] }

    @discardableResult
    func update(_ change: (inout CommandState) -> Void) -> Bool { workspace.updateCommand(change) }

    /// What a session has used is written down when it comes to rest, and not
    /// with every step.
    func count(_ use: SessionUse, of session: LiveSession) {
        if session.manages != nil { fleet?.managers.count(use, of: session); return }
        guard session.nativeID != nil, choices.uses[session.recordID]?.use != use else { return }
        let project = copies?.model.sessions.project(in: session.folder, id: session.recordID)?.id
        update { $0.count(CountedUse(use, provider: session.provider, project: project, title: session.title), of: session.recordID) }
    }

    func remember(_ settings: SessionSettings, for session: LiveSession) {
        if session.manages != nil { fleet?.change { $0.managerModels[session.provider.rawValue] = settings.model }; return }
        // How something works that the owner did not begin here is no choice for
        // the next session.
        guard session.part == nil, !session.isByItself else { return }
        update { $0.remember(settings, for: session.provider, folder: origin(of: session.folder)) }
    }

    /// What every session of a project is told beside its prompts, and the other
    /// folders it may use. The owner reads all of it on the project's page.
    func told(in folder: String) -> (words: String?, folders: [String]) {
        guard let model = copies?.model else { return (nil, []) }
        let copy = copies?.copy(in: folder)
        guard let project = model.sessions.project(in: folder)?.id else { return (SessionBrief.words(project: nil, context: nil, copy: copy), []) }
        let context = context(of: project)
        return (SessionBrief.words(project: model.projectName(project), context: context, copy: copy),
            context.folders.filter { FileManager.default.fileExists(atPath: $0) })
    }

    /// The project's own folder, also for a session that has one of its own.
    func origin(of folder: String) -> String { copies?.origin(of: folder) ?? folder }

    /// What the owner has set up for a project.
    func context(of project: ProjectID?) -> ProjectContext { project.flatMap { choices.contexts[$0.rawValue] } ?? ProjectContext() }
    func project(of folder: String) -> ProjectID? { copies?.model.sessions.project(in: folder)?.id }
    /// Asked with every key, so it looks for the project only where that matters.
    private func context(in folder: String) -> ProjectContext { choices.contexts.isEmpty ? ProjectContext() : context(of: project(of: folder)) }
    /// Nothing begins or goes on by itself there.
    func isPaused(_ project: ProjectID?) -> Bool { context(of: project).isPaused }

    /// The owner sets it up. New sessions get what is new, and those that are
    /// there already keep what they began with.
    func setUp(_ project: ProjectID, _ change: (inout ProjectContext) -> Void) {
        let before = context(of: project)
        guard update({ $0.change(project, change) }) else { return }
        let now = context(of: project)
        guard now != before else { return }
        // One that got ready before knows only what was there then.
        for desk in desks.values { desk.keepWarm(isAnew: true) }
        copies?.model.sessions.rebuildSoon()
    }

    func setFullAccess(_ isAllowed: Bool) {
        guard isAllowed != allowsFullAccess, update({ $0.allowsFullAccess = isAllowed }) else { return }
        workspace.recordAudit(isAllowed ? "Full access allowed for sessions" : "Full access switched off")
        for session in sessions { session.apply(fullAccess: isAllowed) }
    }

    /// The tool of the last session in a folder, wherever that was started.
    private var lastTools: [String: AgentProvider] = [:]
    /// The session list says so whenever it has changed.
    func know(lastTools: [String: AgentProvider]) { if lastTools != self.lastTools { self.lastTools = lastTools } }

    /// The tool to offer first in a folder: the one the owner set up for its
    /// project, the one they chose there last, or else worked with there last, in
    /// a terminal for example.
    func preferredTool(in folder: String?) -> AgentProvider {
        folder.map(origin(of:)).flatMap { context(in: $0).tool ?? choices.tools[$0] ?? lastTools[$0] } ?? workspace.state.preferences.firstProvider
    }

    /// What the next session in a folder starts with.
    func startSettings(_ provider: AgentProvider, in folder: String?) -> SessionSettings {
        choices.startSettings(provider, in: choices.contexts.isEmpty ? nil : folder.flatMap(project(of:)))
    }

    // MARK: Sessions

    /// By this app's ID or by the ID the lists use.
    func session(_ id: String?) -> LiveSession? {
        guard let id else { return nil }
        return sessions.first { $0.id == id || $0.recordID.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Shows a session of either tool here.
    @discardableResult
    func open(_ record: AgentSessionRecord) -> LiveSession {
        if let known = session(record.id) { return known }
        var settings = startSettings(record.provider, in: record.folder)
        // The model of an old session stays the tool's business.
        settings.model = nil; settings.effort = nil
        let session = LiveSession(center: self, provider: record.provider, folder: record.folder, start: .resume(record.nativeID),
            settings: settings, title: record.title)
        session.draft.text = choices.drafts[record.id] ?? ""
        if let index = putAway.firstIndex(where: { $0.session == session.recordID }) {
            let old = putAway.remove(at: index)
            session.restore(old.runs, old.companions)
        }
        add(session)
        fleet?.opened(session)
        return session
    }

    /// A new session. It exists only here until its first prompt.
    @discardableResult
    func new(_ provider: AgentProvider, in folder: String, settings: SessionSettings? = nil, title: String? = nil) -> LiveSession {
        let session = LiveSession(center: self, provider: provider, folder: SessionListingState.canonicalFolder(folder), start: .new,
            settings: settings ?? startSettings(provider, in: folder), title: title)
        add(session)
        return session
    }

    /// Goes on in a copy, for a session that is open somewhere else.
    @discardableResult
    func copy(_ original: LiveSession) -> LiveSession? {
        guard let native = original.nativeID else { return nil }
        return copy(original, start: .copy(of: native), showing: original.timeline)
    }

    /// Goes back to right before one of the owner's prompts, in a copy: the
    /// session itself stays whole. The prompt returns to the place to write,
    /// to be changed, and nothing is sent.
    func tryAgain(_ promptID: String, of original: LiveSession) async throws -> LiveSession {
        guard case let .prompt(prompt)? = original.timeline[promptID]?.content else { throw SessionCut.missing(original.provider) }
        let (native, cut) = try await original.cut(before: promptID)
        let session: LiveSession
        var past = original.timeline.before(promptID)
        // What went along with the prompt goes along with the new one.
        let runs = original.runs(toldWith: promptID)
        for run in runs { past.apply(.remove(id: run.id)) }
        switch cut {
        case .start:
            // The page shows what came before, and the tool's store has none
            // of it: better to stop than to leave it out unsaid.
            guard past.prompts.isEmpty, past.lastAnswer == nil else { throw SessionCut.missing(original.provider) }
            session = new(original.provider, in: original.folder, settings: copied(original.settings))
        case let .after(place):
            past.settle()
            past.apply(.entry(TimelineEntry(id: "copy", content: .notice(TimelineNotice(
                "This copy goes on from here. Files stay as they are now: going back does not undo changes.")))))
            session = copy(original, start: .copy(of: native, through: place), showing: past)
        }
        session.draft.text = prompt.text
        session.shell.add(runs, root: session.folder)
        if prompt.attachments > 0 { session.problem = "Add the pictures again: they do not come back with the prompt." }
        return session
    }

    private func copy(_ original: LiveSession, start: SessionTarget.Start, showing past: SessionTimeline) -> LiveSession {
        let mark = " (copy)"
        let session = LiveSession(center: self, provider: original.provider, folder: original.folder, start: start,
            settings: copied(original.settings), title: original.title.hasSuffix(mark) ? original.title : original.title + mark)
        // What still runs belongs to the first one alone, and so does a prompt
        // that its tool has not read.
        var past = past
        for entry in past.entries { if case let .prompt(prompt) = entry.content, prompt.delivery != .sent { past.apply(.remove(id: entry.id)) } }
        let runs = original.shell.runs.filter { past[$0.id] != nil }
        for run in runs where !run.isOver { past.apply(.remove(id: run.id)) }
        session.show(past)
        session.shell.take(runs)
        add(session)
        return session
    }

    /// Full access is given to one session, never to those that come from it.
    func copied(_ settings: SessionSettings) -> SessionSettings {
        var settings = settings
        if settings.level == .full { settings.level = .ask }
        return settings
    }

    /// Goes on in the other tool, with what was said so far as the first
    /// prompt. The owner reads it before it is sent.
    func handOver(_ original: LiveSession) -> LiveSession {
        let other = original.provider.other
        let session = new(other, in: original.folder)
        session.draft.text = SessionHandoff.text(title: original.title, from: original.provider, timeline: original.timeline,
            plan: original.plan, folder: original.folder)
        return session
    }

    private func add(_ session: LiveSession) {
        sessions.insert(session, at: 0)
        // Long conversations take memory; what is quiet and out of sight goes.
        let quiet = sessions.filter { !$0.isBusy && !$0.needsOwner && !$0.isOnScreen && $0.draft.isEmpty && $0.shell.next.isEmpty && !isKeptReady($0) && $0 !== session }
        for old in quiet.dropFirst(Self.keptSessions) { discard(old) }
    }

    /// Whether a command line has got it ready, for a prompt that is still being
    /// written there. Nobody else may use it.
    func isKeptReady(_ session: LiveSession) -> Bool { desks.values.contains { $0.warm === session } }

    /// Lets go of a session here. It stays in its tool.
    func discard(_ session: LiveSession) { Task { await release(session) } }

    /// As `discard`, and returns once the tool has let go of it as well.
    func release(_ session: LiveSession) async {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        sessions.remove(at: index)
        if session.lacksSignIn { session.postponeSignIn() }
        keepDraft(of: session)
        onChange()
        await session.close()
        keepDraft(of: session)
        let runs = session.shell.runs.filter { $0.hasRun && (session.provider == .codex || $0.sharing != .told) }
        guard session.nativeID != nil, !runs.isEmpty else { return }
        putAway = putAway.filter { $0.session != session.recordID }.suffix(19) + [(session.recordID, runs, session.companions)]
    }

    func keepDraft(of session: LiveSession) {
        guard let key = session.draftKey, choices.drafts[key] ?? "" != session.draft.text else { return }
        update { $0.keepDraft(session.draft.text, for: key) }
    }

    /// A command of the owner changed, and prompts may have waited for it.
    func goOn() { for session in everything { session.goOn() } }

    /// Sessions that would lose their turn if the app quit now. One that waits
    /// for a plan to open goes on after that as well.
    var working: [LiveSession] {
        everything.filter { session in
            session.isWorking || session.resting != nil && routines?.rest(of: session) == nil || !session.requests.isEmpty || !session.background.isEmpty
        }
    }
    /// The owner's own commands that would end as well.
    var runningCommands: [ShellRun] { (everything.map(\.shell) + desks.values.map(\.shell)).flatMap(\.runs).filter { $0.status == .running } }

    /// The lists as the tools gave them, with what is known here first-hand.
    func merged(into listed: [AgentSessionRecord]) -> [AgentSessionRecord] {
        var records = listed
        for session in sessions where session.isListed {
            let index = records.firstIndex { $0.provider == session.provider && $0.nativeID.caseInsensitiveCompare(session.nativeID ?? "") == .orderedSame }
            let activity = session.activity
            guard let index else {
                // Opened from the list and gone from it since: nothing new.
                guard session.startedAt != nil || session.asksTrust else { continue }
                records.append(AgentSessionRecord(provider: session.provider, nativeID: session.nativeID ?? session.id, title: session.title,
                    folder: session.folder, activity: activity, waitingFor: session.waitingFor, startedAt: session.startedAt,
                    lastActivityAt: session.result?.date ?? session.startedAt, isOpen: activity == .working || session.needsOwner))
                records[records.count - 1].workingSince = session.since
                continue
            }
            records[index].title = session.title
            records[index].workingSince = session.since
            if session.needsOwner || activity == .working {
                records[index].activity = activity; records[index].waitingFor = session.waitingFor; records[index].isOpen = true
                if session.asking != nil, let date = session.result?.date { records[index].lastActivityAt = max(date, records[index].lastActivityAt ?? .distantPast) }
            } else if let date = session.result?.date ?? (activity == .failed ? session.startedAt : nil) {
                // The tool's list may still tell how it was a moment ago.
                records[index].activity = activity; records[index].waitingFor = nil
                records[index].lastActivityAt = max(date, records[index].lastActivityAt ?? .distantPast)
            }
        }
        return records
    }

    /// Whether the session is in use in another app right now, so that writing
    /// here would mix two conversations. `checkedAt` is when the tool was asked.
    func isElsewhere(_ session: LiveSession, _ record: AgentSessionRecord?, checkedAt: Date?) -> Bool {
        guard let record, record.isOpen, !session.isWorking, !session.hasRequest else { return false }
        switch record.provider {
        case .claude:
            // Nil: that process has ended since the list was read.
            guard let process = record.processID, let parent = SessionOpenAction.parentProcess(of: process) else { return false }
            return parent != getpid()
        // Codex lists what this app runs as open too, for a moment longer.
        case .codex: return (checkedAt ?? .distantPast) > (session.result?.date ?? .distantPast).addingTimeInterval(1)
        }
    }

    // MARK: What sessions report

    func changed(_ session: LiveSession) {
        if session.manages != nil { fleet?.managers.changed(session); fleet?.stayAwake(); return }
        onChange()
        guard let run = session.run, runs[session.id] != run else { return }
        runs[session.id] = run
        onRun(session, run)
    }

    /// The connection is gone, so what still ran does not any more.
    func closed(_ session: LiveSession) {
        if runs.removeValue(forKey: session.id) == .running { onRun(session, .cancelled) }
    }

    func offered(_ list: [SessionModelChoice], by provider: AgentProvider) {
        guard !list.isEmpty, list != models(provider) else { return }
        update { $0.models[provider.rawValue] = list }
    }

    func limited(_ list: [AgentPlanLimit], _ provider: AgentProvider) {
        // Claude Code tells about one window at a time.
        var known = limits[provider] ?? []
        for limit in list {
            if let index = known.firstIndex(where: { $0.windowMinutes == limit.windowMinutes }) { known[index] = limit } else { known.append(limit) }
        }
        known.sort { ($0.windowMinutes ?? 0) < ($1.windowMinutes ?? 0) }
        if known != limits[provider] { limits[provider] = known }
    }

    /// When a tool's plan opens again, if its limit is reached now.
    func closedUntil(_ provider: AgentProvider, now: Date = Date()) -> Date? {
        (limits[provider] ?? []).filter { $0.usedPercent >= 99.5 }.compactMap(\.resetsAt).filter { $0 > now }.max()
    }

    func sent(_ session: LiveSession) {
        // It takes a prompt, so somebody has signed in since.
        if workspace.readiness[session.provider]?.needsSignIn == true { Task { await workspace.checkEngines([session.provider]) } }
        guard session.manages == nil else { return }
        remember(session.settings, for: session)
        guard let task = task(of: session), [.backlog, .todo, .review].contains(task.status) else { return }
        move(task, to: .inProgress)
    }

    /// It has come to rest: nothing that was sent waits any more.
    func finished(_ session: LiveSession, _ end: TimelineTurnEnd) {
        if end.outcome == .finished { workspace.signInWasTaken(by: session.provider) }
        guard session.manages == nil else { return }
        copies?.worked(session)
        pulls?.worked(session, end)
        routines?.finished(session, end)
        talks?.finished(session, end)
        guard end.outcome == .finished, let task = task(of: session), task.status == .inProgress else { return }
        move(task, to: .review)
    }

    func identified(_ session: LiveSession) {
        guard let native = session.nativeID else { return }
        if session.manages != nil { fleet?.managers.identified(session, as: native); return }
        if session.part != nil { fleet?.identified(session, as: native) }
        copies?.identified(session)
        // What was said about it before the tool gave it its ID.
        let old = AgentSessionRecord.identifier(provider: session.provider, nativeID: session.id), new = AgentSessionRecord.identifier(provider: session.provider, nativeID: native)
        routines?.identified(session, before: old)
        talks?.identified(session, before: old)
        guard choices.tasks[old] != nil || choices.pinned.contains(old) else { return }
        update { state in
            if let task = state.tasks.removeValue(forKey: old) { state.tasks[new] = task }
            state.pinned = state.pinned.map { $0 == old ? new : $0 }
        }
    }

    func seen(_ session: LiveSession) {
        guard let record = merged(into: []).first(where: { $0.id == session.recordID }) else { return }
        onSeen(record)
    }

    func answered(_ session: LiveSession, _ request: SessionRequest, _ answer: SessionAnswer) {
        guard case let .permission(ask) = request.content else { return }
        let decision = switch answer {
        case .allow: "Allowed"
        case let .allowAlways(standing): "Allowed from now on (\(standing.label))"
        default: "Refused"
        }
        workspace.recordAudit("\(decision): \(ask.tool), asked by \(session.provider.displayName)", target: ask.subject)
    }

    // MARK: Tasks

    func task(of session: LiveSession) -> PlanningTask? {
        guard let id = choices.tasks[session.recordID] else { return nil }
        return workspace.planning.tasks.first { $0.id == id }
    }

    private func move(_ task: PlanningTask, to status: PlanningTaskStatus) {
        var changed = task; changed.status = status
        workspace.change([.upsertTask(changed)], actor: .runtime)
    }

    /// Starts a task in either tool: its text is typed in, and the owner sends
    /// it, or changes it first.
    func begin(_ task: PlanningTask, with provider: AgentProvider, in folder: String) -> LiveSession {
        let session = new(provider, in: folder, title: ApplicationVisibleText.shown(task.title))
        let goal = workspace.planning.plans.first { workspace.canonicalProjectID($0.id) == workspace.canonicalProjectID(task.projectID) }?.goal ?? ""
        session.draft.text = task.firstPrompt(goal: goal, blockers: workspace.planning.blockingReasons(for: task))
        update { $0.link(session.recordID, to: task.id) }
        return session
    }

    // MARK: Trust

    /// Whether the owner trusts a folder's own settings to run. Nil: nobody
    /// has said so yet, neither here nor in one of the tools.
    func trust(of folder: String) async -> Bool? {
        // A folder of its own has the same files as the project's.
        let folder = FolderTrust.canonical(origin(of: folder))
        if FolderTrust.covers(choices.trustedFolders, folder: folder) { return true }
        if distrusted.contains(folder) { return false }
        if toolTrust == nil { await readToolTrust() }
        if FolderTrust.covers(toolTrust ?? [], folder: folder) { return true }
        // Trusted in a terminal since?
        await readToolTrust()
        return FolderTrust.covers(toolTrust ?? [], folder: folder) ? true : nil
    }

    /// The owner's own list of names that Git leaves out everywhere, such as
    /// `.DS_Store`. Their Git runs only in folders that they trust.
    func ignoreList(in folder: String, _ tool: AgentProvider = .claude) async -> String? {
        guard await trust(of: folder) == true else { return nil }
        return await GitClient.ignoreList(in: folder, environment: await configuration(tool).environment)
    }

    /// Asked once for many folders: those that the owner trusts, and those that
    /// nobody has said anything about.
    func trust(of folders: [String]) async -> (trusted: Set<String>, unknown: Set<String>) {
        await readToolTrust()
        let all = choices.trustedFolders.union(toolTrust ?? []), origins = Dictionary(folders.map { ($0, origin(of: $0)) }, uniquingKeysWith: { first, _ in first })
        let covered = FolderTrust.covered(Array(origins.values), by: all), trusted = Set(folders.filter { origins[$0].map(covered.contains) ?? false })
        return (trusted, Set(folders.filter { !trusted.contains($0) && !distrusted.contains(FolderTrust.canonical(origins[$0] ?? $0)) }))
    }

    private func readToolTrust() async {
        let configuration = await configuration(.claude)
        let home = FileManager.default.homeDirectoryForCurrentUser
        var folders = FolderTrust.claudeFolders(home: home, environment: configuration.environment)
        if let hub = try? await hub() { folders.formUnion(await hub.trustedFolders()) }
        toolTrust = Set(folders.map(FolderTrust.canonical))
    }

    func decideTrust(_ folder: String, _ isTrusted: Bool) {
        let folder = FolderTrust.canonical(origin(of: folder))
        guard isTrusted else { distrusted.insert(folder); return }
        distrusted.remove(folder)
        update { $0.trustedFolders.insert(folder) }
        workspace.recordAudit("Folder trusted", target: folder)
    }

    func forgetTrust(_ folder: String) {
        guard update({ $0.trustedFolders.remove(folder) }) else { return }
        workspace.recordAudit("Folder no longer trusted", target: folder)
    }

    // MARK: Signing in

    /// Opens the window in which the owner signs in to a tool. The browser
    /// opens at once, unless the window came up by itself: then it asks first.
    /// `then` runs when they have signed in, and never if they do not.
    func openSignIn(_ provider: AgentProvider, asksFirst: Bool = false, then work: (() -> Void)? = nil) {
        guard isOn else { return }
        // One that is over does not count: its sign-in was not good enough.
        let known = ([signIn].compactMap(\.self) + nextSignIns).first { $0.provider == provider && !$0.isAnswered }
        let wanted = known ?? SignIn(provider, center: self)
        if let work { wanted.after.append(work) }
        if signIn == nil { signIn = wanted }
        guard signIn === wanted else {
            // One window at a time, and one browser page.
            if known == nil { nextSignIns.append(wanted) }
            if !asksFirst { wanted.isWanted = true }
            return
        }
        if !asksFirst { wanted.start() }
    }

    func close(_ closed: SignIn) {
        guard signIn === closed else { return }
        signIn = nil
        while signIn == nil, !nextSignIns.isEmpty {
            let next = nextSignIns.removeFirst()
            if next.isWanted || workspace.signInProblem(next.provider) != nil || fleet?.lacksSignIn(next.provider, inCloud: true) == true { signIn = next }
        }
    }

    func toolSignIn(_ provider: AgentProvider) async throws -> any ToolSignIn {
        if provider == .codex { return CodexSignIn(hub: try await hub()) }
        let configuration = await configuration(.claude)
        guard !configuration.executablePath.isEmpty else { throw AgentRuntimeError.unavailable("Claude Code was not found. Choose its executable in Settings.") }
        return ClaudeSignIn(configuration: configuration)
    }

    /// The tool says that it has the sign-in. It has to say who that is as
    /// well: an account that is billed per use would not do.
    func finishSignIn(_ provider: AgentProvider) async throws {
        await workspace.checkSignIn(provider)
        if let problem = workspace.signInProblem(provider) { throw AgentRuntimeError.unavailable(problem) }
        withoutSignIn.remove(provider)
        workspace.recordAudit("Signed in to \(provider.displayName)")
        await goOn(with: provider)
    }

    /// Everything here uses the new sign-in, and what waited for it goes out.
    private func goOn(with provider: AgentProvider) async {
        for session in everything where session.provider == provider { session.signedIn() }
        await workspace.renewPlanners(provider)
        onSignedIn(provider)
        fleet?.signedIn(provider)
    }

    /// The owner may have signed in somewhere else while they were away.
    func lookForSignIns(now: Date = Date()) async {
        guard isOn, signIn == nil || signIn?.step == .asking, now.timeIntervalSince(lookedForSignIns) > 10 else { return }
        let missing = AgentProvider.allCases.filter { workspace.readiness[$0]?.needsSignIn == true }
        guard !missing.isEmpty else { return }
        lookedForSignIns = now
        await workspace.checkEngines(missing)
        for provider in missing where workspace.readiness[provider]?.authenticated == true {
            await goOn(with: provider)
            if let signIn, signIn.provider == provider, signIn.step == .asking { signIn.isNoLongerNeeded() }
        }
    }

    /// Whether something the owner wrote goes out after this sign-in.
    func isAwaited(_ signIn: SignIn) -> Bool {
        !signIn.after.isEmpty || fleet?.orders.contains { $0.waitsForSignIn && $0.provider == signIn.provider } == true || everything.contains { $0.provider == signIn.provider && $0.lacksSignIn && !$0.waiting.isEmpty }
    }

    /// A tool did not take a prompt, because nobody is signed in to it. The
    /// owner has just sent it, so the window comes up.
    func turnedDown(_ session: LiveSession) {
        workspace.foundSignedOut(session.provider)
        openSignIn(session.provider, asksFirst: true)
    }

    /// Found out while the owner still writes: the page says so, and nothing
    /// comes between them and the text.
    func foundSignedOut(_ provider: AgentProvider) { workspace.foundSignedOut(provider) }

    /// A turn broke off, perhaps long after it began. The window comes up only
    /// where the owner is watching.
    func brokeOff(_ session: LiveSession) {
        workspace.signInWasRefused(by: session.provider)
        // An answer of the Manager is waited for on other pages as well.
        if session.isOnScreen || session.manages != nil { openSignIn(session.provider, asksFirst: true) }
    }

    // MARK: The tools

    var claudeHome: URL {
        workspace.configuration(.claude).environment["CLAUDE_CONFIG_DIR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    func executable(of provider: AgentProvider) -> String { workspace.configuration(provider).executablePath }

    /// The tools run with the search path of the owner's terminal: an app
    /// opened from the Finder has a much shorter one, and would not find what
    /// their projects are built with.
    func configuration(_ provider: AgentProvider) async -> AgentRuntimeConfiguration {
        var configuration = workspace.configuration(provider)
        guard workspace.runtimeConfigurationOverride == nil, !UIAuditLaunchConfiguration.isRequested else { return configuration }
        if search == nil { search = Task.detached { await LoginShell.searchPath() } }
        configuration.environment["PATH"] = LoginShell.joined(await search?.value, configuration.environment["PATH"])
        return configuration
    }

    func hub() async throws -> CodexHub {
        let configuration = await configuration(.codex)
        guard !configuration.executablePath.isEmpty else { throw AgentRuntimeError.unavailable("Codex was not found. Choose its executable in Settings.") }
        if let service, service.executable == configuration.executablePath { return service.hub }
        let old = service?.hub
        let hub = CodexHub(configuration: configuration)
        service = (hub, configuration.executablePath)
        if let old { Task { await old.close() } }
        return hub
    }

    /// Tests put another side of a conversation here.
    @ObservationIgnored var connects: ((SessionTarget) -> any SessionConnection)?

    func connection(to target: SessionTarget) async throws -> any SessionConnection {
        if let connects { return connects(target) }
        guard isOn else { throw AgentRuntimeError.unavailable("Project Control may not run \(target.provider.displayName) yet. Turn it on in Settings.") }
        if target.provider == .codex { return CodexSessionConnection(hub: try await hub(), target: target) }
        let configuration = await configuration(.claude)
        guard !configuration.executablePath.isEmpty else { throw AgentRuntimeError.unavailable("Claude Code was not found. Choose its executable in Settings.") }
        return ClaudeSessionConnection(configuration: configuration, home: claudeHome, target: target)
    }

    /// Learns which models a tool offers, once, so that one can be chosen
    /// before the first session.
    func readModels(_ provider: AgentProvider) async {
        guard isOn, models(provider).isEmpty, isReadingModels.insert(provider).inserted else { return }
        defer { isReadingModels.remove(provider) }
        if provider == .codex {
            if let list = try? await hub().models() { offered(list, by: .codex) }
            return
        }
        // Claude Code tells it at a session's start. This one gets no prompt,
        // so nothing of it is stored.
        guard let folder = try? workspace.madePlanningFolder(),
              let connection = try? await connection(to: SessionTarget(provider: .claude, folder: folder)) else { return }
        let reading = Task { () -> [SessionModelChoice] in
            for await update in connection.updates { if case let .models(list) = update { return list } }
            return []
        }
        try? await connection.prepare()
        await connection.close()
        offered(await reading.value, by: .claude)
    }

    /// The files of a folder, to name them with @.
    func files(in folder: String) async -> [String] {
        if let known = files[folder], Date().timeIntervalSince(known.readAt) < 30 { return known.list }
        let list = await ProjectFiles.list(in: URL(fileURLWithPath: folder, isDirectory: true))
        files[folder] = (list, Date())
        return list
    }

    /// Ends every connection. The sessions stay with their tools.
    func shutdown() async {
        fleet?.interrupted()
        nextSignIns = []
        if let signIn { self.signIn = nil; await signIn.end() }
        desk.recall()
        let open = everything, written = desk.draft.text, shells = desks.values.map(\.shell)
        keepUnsent(of: open, after: written)
        sessions = []
        fleet?.managers.letGo()
        await withTaskGroup(of: Void.self) { group in
            for session in open { group.addTask { await session.close() } }
            for shell in shells { group.addTask { await shell.end() } }
        }
        // By now the tools have given back what they had not read.
        keepUnsent(of: open, after: written)
        await service?.hub.close()
        service = nil
    }

    /// What was written and not sent is there again after a restart: in its
    /// session, or on Home when no tool knows of the session yet.
    private func keepUnsent(of open: [LiveSession], after written: String) {
        var unsent = [written]
        for session in open.reversed() {
            if session.lacksSignIn { session.postponeSignIn() }
            if session.draftKey == nil, !unsent.contains(session.draft.text) { unsent.append(session.draft.text) }
            keepDraft(of: session)
        }
        desk.draft.text = unsent.filter { !$0.isEmpty }.joined(separator: "\n\n")
        for desk in desks.values { desk.keep() }
    }
}
