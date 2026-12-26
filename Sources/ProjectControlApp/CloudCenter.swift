import AppKit
import Observation
import ProjectControlCore

/// Whether a project can run in the cloud of a tool, and if not, why, and what
/// helps.
struct CloudCheck: Equatable, Sendable {
    enum Fix: Equatable, Sendable { case signIn, trust, openTool, settings }
    var place = CloudPlace()
    var obstacle: String?
    var fix: Fix?
    var canRun: Bool { obstacle == nil }
}

/// What was said in a session in the cloud, as far as this Mac has heard it.
/// It is only in memory: the whole of it stays with the tool.
struct CloudTalk: Equatable {
    enum Content: Equatable { case asked(String), step(CloudStep), commit(CloudCommit) }
    struct Entry: Identifiable, Equatable {
        let id: String
        let date: Date
        var content: Content
    }
    fileprivate(set) var entries: [Entry] = []
    fileprivate(set) var news: CloudNews?
    /// The last words of the tool while it begins.
    fileprivate(set) var progress = ""
    /// What the owner writes to it, until it has gone out.
    var draft = ""
    /// Why the last click could not do what its button says.
    var problem: String?
    fileprivate(set) var isSending = false
    fileprivate(set) var isLooking = false

    /// In the order in which it happened. Git counts in whole seconds, so a
    /// commit comes at the end of its own.
    var shown: [Entry] {
        (entries + (news?.commits.reversed() ?? []).map { Entry(id: $0.id, date: $0.date.addingTimeInterval(0.999), content: .commit($0)) }).sorted { $0.date < $1.date }
    }
}

/// Every session that runs in the cloud of a tool instead of this Mac: it
/// starts them, reads along through GitHub, answers, and brings their work
/// home. No limit of this Mac counts for them, and they go on without it.
@MainActor @Observable
final class CloudCenter {
    /// Newest first.
    private(set) var sessions: [CloudSession] = []
    private(set) var talks: [String: CloudTalk] = [:]
    /// Why GitHub could not be read last, by the folder of the project.
    private(set) var problems: [String: String] = [:]

    /// What stands in the way where a command line is to go to the cloud, by
    /// folder and tool.
    var checks: [String: CloudCheck] = [:]
    /// Why nothing began from a command line.
    var refusals: [ObjectIdentifier: String] = [:]
    /// The window that says what leaves this Mac.
    var question: CloudQuestion?

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored let workspace: WorkspaceModel
    /// Something about a session has changed, or the owner took it off the
    /// list. For whoever gave it its work.
    @ObservationIgnored var onChange: (CloudSession) -> Void = { _ in }
    @ObservationIgnored var onForget: (String) -> Void = { _ in }
    /// Runs a command in a new window of Terminal.
    @ObservationIgnored var openTerminal: (String) -> Bool
    /// How Codex is listened to. Tests let it take its time.
    @ObservationIgnored var listen: (CodexCloudRun) -> AsyncStream<CodexCloudRun.Event> = { $0.start() }
    /// How long to wait before looking for its work again.
    @ObservationIgnored var pause: (CloudSession, Date) -> TimeInterval? = { $0.pause(now: $1) }
    /// How long Claude Code may be silent while it begins, and how long it may
    /// stay once it has begun.
    @ObservationIgnored var patience: (quiet: Duration, farewell: Duration) = (.seconds(60), .seconds(8))

    /// Prompts that have not gone out: a few begin at the same time.
    @ObservationIgnored private var waiting: [(id: String, prompt: String)] = []
    /// The words that perhaps never arrived. The checkpoint has them too, as
    /// far as there is room for them.
    @ObservationIgnored private var held: [String: String] = [:]
    @ObservationIgnored private var beginning: Set<String> = []
    /// The tools whose cloud did not take the sign-in, though it may be good on
    /// this Mac.
    private(set) var refusedSignIns: Set<AgentProvider> = []
    @ObservationIgnored private var starts: [String: ClaudeCloudStart] = [:]
    /// Codex tells about these itself.
    @ObservationIgnored private var runs: [String: CodexCloudRun] = [:]
    @ObservationIgnored private var lastWords: [String: String] = [:]
    @ObservationIgnored private var lookedAt: [String: Date] = [:]
    /// By folder: the look that is under way, and the one after it.
    @ObservationIgnored private var looking: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextLook: [String: (ids: Set<String>, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var saving: (at: ContinuousClock.Instant, task: Task<Void, Never>)?
    @ObservationIgnored private var savedAt = ContinuousClock.now - .seconds(1)
    /// Something waits to be written down before it may go out.
    @ObservationIgnored private var mustSave = false
    /// What the next save writes beside the sessions: words that have not gone
    /// out, by record (empty: they have), and decisions of the owner.
    @ObservationIgnored private var drafts: [String: String] = [:]
    @ObservationIgnored private var audits: [(action: String, target: String)] = []
    /// Stopped while they were about to begin.
    @ObservationIgnored private var withdrawn: Set<String> = []
    /// Every message to Claude Code's cloud is a program of its own, so only a
    /// few are on their way at once. The others wait here.
    @ObservationIgnored private var sending = 0
    @ObservationIgnored private var nextToSend: [CheckedContinuation<Void, Never>] = []

    /// Only while it begins does a session need this Mac.
    static let startsAtOnce = max(4, min(16, ProcessInfo.processInfo.activeProcessorCount))
    static let foldersAtOnce = 6
    /// It goes to Claude Code on a command line, which cannot be endless.
    static let longestPrompt = 100_000

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        openTerminal = { [workspace = model.workspace] in workspace.openInTerminal(command: $0) }
        model.sessions.cloud = self
        let before = workspace.activated
        workspace.activated = { [weak self] in before(); self?.load() }
    }

    /// By this app's ID, or by the one that the lists use.
    subscript(id: String?) -> CloudSession? { id.flatMap { id in sessions.first { $0.id == id } ?? sessions.first { id.hasSuffix($0.id) && $0.recordID == id } } }
    func talk(_ id: String) -> CloudTalk { talks[id] ?? CloudTalk() }
    func talk(_ id: String, _ change: (inout CloudTalk) -> Void) {
        // It may have been put away since.
        guard self[id] != nil else { return }
        var talk = talk(id)
        change(&talk)
        if talk != talks[id] { talks[id] = talk }
    }

    /// How they stand in the lists, beside the sessions of this Mac.
    var records: [AgentSessionRecord] { sessions.map { model.fleet.record($0) } }
    /// So many at work that the lists take a breath between two changes.
    var isCrowded: Bool { sessions.count { $0.state.isOpen } > 8 }
    /// Whether Codex tells what goes on in it right now.
    func isWatched(_ id: String) -> Bool { runs[id] != nil }

    // MARK: What is stored

    private func load() {
        sessions = workspace.state.command.cloud.sessions.map { var session = $0; session.interrupted(); return session }
        talks = [:]; lookedAt = [:]; held = [:]; drafts = [:]; audits = []
        model.fleet.catchUp()
        model.sessions.rebuild()
        if !sessions.isEmpty { Task { await look() } }
    }

    private func save() {
        saving?.task.cancel(); saving = nil; mustSave = false; savedAt = .now
        let isSaved = workspace.updateCommand(audits: audits) { state in
            state.cloud.keep(sessions)
            for (id, text) in drafts { state.keepDraft(text, for: id) }
        }
        if isSaved { drafts = [:]; audits = [] }
    }

    /// Every save writes the whole encrypted checkpoint. What no crash may take
    /// is written at once, and where many begin together, everything of the same
    /// tenth of a second in one go.
    private func keep(atOnce: Bool) {
        let soon = savedAt + .milliseconds(100)
        if atOnce, !isCrowded || soon < .now { return save() }
        if atOnce { mustSave = true }
        let at = atOnce ? soon : .now + .seconds(1)
        guard saving.map({ at < $0.at }) ?? true else { return }
        saving?.task.cancel()
        saving = (at, Task { [weak self] in
            try? await Task.sleep(until: at)
            if !Task.isCancelled { self?.save() }
        })
    }
    /// Comes back when all of that is written.
    private func written() async { while mustSave, let saving { await saving.task.value } }

    /// What became of its pull request.
    func keep(_ request: PullRequest?, for id: String, atOnce: Bool) { change(id, atOnce: atOnce) { $0.request = request } }

    private func change(_ id: String, atOnce: Bool = false, _ change: (inout CloudSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let before = sessions[index]
        change(&sessions[index])
        guard sessions[index] != before else { return }
        keep(atOnce: atOnce)
        changed(id)
    }

    private func changed(_ id: String) {
        // First whoever gave it its work: the lists show what they make of it.
        if let session = self[id] { onChange(session) }
        model.sessions.rebuildSoon()
        wind()
    }

    /// The owner's words that never went out, or perhaps did not.
    func unsent(_ session: CloudSession) -> String? {
        (held[session.id] ?? drafts[session.recordID] ?? center.choices.drafts[session.recordID]).flatMap { $0.isEmpty ? nil : $0 }
    }
    private func forgetUnsent(_ id: String) {
        guard let session = self[id], unsent(session) != nil else { return }
        held[id] = nil
        if center.choices.drafts[session.recordID] == nil { drafts[session.recordID] = nil } else { drafts[session.recordID] = ""; keep(atOnce: false) }
    }

    // MARK: Whether a project can

    func hasAgreed(to tool: AgentProvider) -> Bool { center.choices.cloud.hasAgreed(to: tool) }
    /// Why nothing goes to this cloud. It is looked at right before anything
    /// would, because the owner may take their permission back at any time.
    private func refusal(_ tool: AgentProvider) -> String? { hasAgreed(to: tool) ? nil : "You have not allowed the cloud of \(tool.maker)." }
    /// The owner has read what leaves this Mac, and wants it.
    func agree(to tools: [AgentProvider]) {
        center.update { for tool in tools { $0.cloud.agree(to: tool) } }
        for tool in tools { workspace.recordAudit("Sessions may run in the cloud of \(tool.maker)") }
    }

    /// The owner no longer wants it. What runs there goes on to the end of its
    /// turn, and nothing more goes there.
    func withdraw(from tools: [AgentProvider]) {
        if tools.contains(.claude) { maySendRepository = false }
        // Nothing needs that sign-in there any more.
        refusedSignIns.subtract(tools)
        center.update { for tool in tools { $0.cloud.agree(to: tool, false) } }
        for tool in tools { workspace.recordAudit("No session may run in the cloud of \(tool.maker)") }
    }

    /// Whether Claude Code may send the repository from this Mac where Anthropic
    /// cannot read it on GitHub.
    var maySendRepository: Bool {
        get { center.choices.cloud.maySendRepository }
        set { if newValue != maySendRepository { center.update { $0.cloud.maySendRepository = newValue }; workspace.recordAudit(newValue ? "Claude Code may send repositories to its cloud" : "Claude Code may send no repository to its cloud") } }
    }

    /// The folders of which the owner told Claude Code itself that they trust
    /// them. Its file can be large.
    func claudeFolders() async -> Set<String> {
        let home = FileManager.default.homeDirectoryForCurrentUser, environment = await center.configuration(.claude).environment
        return await Task.detached { Set(FolderTrust.claudeFolders(home: home, environment: environment).map(FolderTrust.canonical)) }.value
    }

    /// Whether this project can run in the cloud of a tool. It asks nobody
    /// outside this Mac. `evenUntrusted`: the owner may still say that they
    /// trust the folder. `claude`: what `claudeFolders` said, where many are
    /// checked at once.
    func check(_ folder: String, with tool: AgentProvider, evenUntrusted: Bool = false, claude: Set<String>? = nil) async -> CloudCheck {
        guard center.isOn else { return CloudCheck(obstacle: "Allow Project Control to run Codex and Claude Code first.", fix: .settings) }
        let configuration = await center.configuration(tool)
        guard !configuration.executablePath.isEmpty else { return CloudCheck(obstacle: "\(tool.displayName) was not found. Choose its executable in Settings.", fix: .settings) }
        var check = CloudCheck(place: await CloudPlace.read(folder))
        check.obstacle = check.place.obstacle
        guard check.canRun else { return check }
        if !evenUntrusted, await center.trust(of: folder) != true {
            check.obstacle = "Git and \(tool.displayName) follow the settings that lie in this project. Do you trust its folder?"; check.fix = .trust
            return check
        }
        if let problem = workspace.signInProblem(tool) { check.obstacle = problem; check.fix = .signIn; return check }
        guard tool == .claude else { return check }
        // Claude Code would ask that itself, in a window that nobody sees.
        let known = if let claude { claude } else { await claudeFolders() }
        if await Task.detached(operation: { FolderTrust.covered([folder], by: known).isEmpty }).value {
            check.obstacle = "Claude Code has not asked you yet whether you trust this folder, and only asks in a terminal. Open it there once, answer, and close it."; check.fix = .openTool
        }
        return check
    }

    // MARK: Starting

    /// Starts a session with this prompt. It returns when the session is
    /// written down and the tool is asked, and throws where nothing goes out.
    /// `isOwners`: they wrote the words, so they find them again in the line.
    @discardableResult
    func start(_ text: String, in folder: String, with tool: AgentProvider, title: String? = nil, isOwners: Bool = true) async throws -> CloudSession {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), folder = SessionListingState.canonicalFolder(folder)
        guard !text.isEmpty else { throw AgentRuntimeError.unavailable("Say what should be done.") }
        guard text.utf8.count <= Self.longestPrompt else { throw AgentRuntimeError.unavailable("This is too long for the cloud. Put the long part into a file of the project, push it, and name it here.") }
        if let refusal = refusal(tool) { throw AgentRuntimeError.unavailable(refusal) }
        let check = await check(folder, with: tool)
        try Task.checkCancellation()
        if check.fix == .signIn { throw AgentRuntimeError.signedOut(tool) }
        guard let repository = check.place.repository, check.canRun else { throw AgentRuntimeError.unavailable(check.obstacle ?? "This project cannot run in the cloud.") }
        let title = AgentSessionRecord.displayTitle(title ?? text, fallback: "A session in the cloud")
        let session = CloudSession(provider: tool, folder: folder, repository: repository, title: title, branch: CloudBrief.branch(for: title, tool),
            startBranch: check.place.unpushed == nil ? nil : check.place.branch, startCommit: check.place.commit)
        sessions.insert(session, at: 0)
        held[session.id] = text; drafts[session.recordID] = text
        audits.append(("Session sent to the cloud of \(tool.maker)", folder))
        keep(atOnce: true)
        if isOwners { center.typed(text, in: folder) }
        queue(session.id, text)
        changed(session.id)
        return session
    }

    /// Whether the tool has its first words. Otherwise it still needs them.
    func hasBegun(_ session: CloudSession) -> Bool { session.nativeID != nil && unsent(session) == nil }

    /// Asks the tool once more, because the owner says so: it did not begin, or
    /// their words did not arrive in it. `text`: these words, where this list
    /// does not have them any more.
    func again(_ id: String, _ text: String? = nil) {
        guard let session = self[id], session.state == .failed || session.state == .unclear, !beginning.contains(id), !waiting.contains(where: { $0.id == id }), let text = unsent(session) ?? text else { return }
        change(id, atOnce: true) { $0.again() }
        queue(id, text)
    }

    private func queue(_ id: String, _ text: String) {
        talk(id) { $0.entries = [.init(id: UUID().uuidString, date: Date(), content: .asked(ReadableText.shown(text)))]; $0.problem = nil; $0.progress = "" }
        waiting.append((id, text))
        goOn()
    }

    private func goOn() {
        while beginning.count < Self.startsAtOnce, !waiting.isEmpty {
            let next = waiting.removeFirst()
            beginning.insert(next.id)
            Task { await begin(next.id, next.prompt); beginning.remove(next.id); withdrawn.remove(next.id); goOn() }
        }
    }

    private func begin(_ id: String, _ text: String) async {
        // Before anything goes out, so that a crash forgets nothing.
        await written()
        guard let session = self[id] else { return }
        let project = center.project(of: session.folder), context = project.flatMap { SessionBrief.words(project: model.projectName($0), context: center.context(of: $0), isInCloud: true) }
        let prompt = CloudBrief.prompt(text, branch: session.branch, from: session.startBranch.map { "origin/" + $0 }, context: context), configuration = await center.configuration(session.provider)
        if withdrawn.remove(id) != nil { return change(id, atOnce: true) { $0.change(to: .failed, "You stopped it before it began.") } }
        if let refusal = refusal(session.provider) { return change(id, atOnce: true) { $0.change(to: .failed, refusal) } }
        let outcome: CloudStart
        if session.provider == .claude {
            let start = ClaudeCloudStart(prompt, in: session.folder, configuration: configuration, maySendRepository: maySendRepository, quiet: patience.quiet, farewell: patience.farewell)
            starts[id] = start
            outcome = await start.begin { [weak self] line in Task { @MainActor in self?.talk(id) { $0.progress = line } } }
            starts[id] = nil
        } else {
            let end = await follow(id, prompt, thread: session.nativeID, configuration)
            outcome = switch end {
            case nil: self[id]?.nativeID.map { .began(id: $0, notes: []) } ?? .unclear("Codex named no session.")
            case let .needsSignIn(words): .needsSignIn(words)
            case let .refused(words), let .failed(words), let .waits(words): .refused(words)
            case let .lost(words, _): .unclear(words)
            case .finished, .stopped: .unclear("Codex ended before it began.")
            }
        }
        began(id, outcome)
    }

    private func began(_ id: String, _ outcome: CloudStart) {
        guard let session = self[id] else { return }
        talk(id) { $0.progress = "" }
        switch outcome {
        case let .began(native, notes):
            signedIn(session.provider)
            forgetUnsent(id)
            change(id, atOnce: true) { $0.began(as: native, notes: notes) }
        case let .needsSignIn(words):
            refusedSignIn(session.provider)
            change(id, atOnce: true) { $0.change(to: .failed, words) }
            // It never went out. After the sign-in it does.
            center.openSignIn(session.provider, asksFirst: true) { [weak self] in self?.again(id) }
        case let .refused(words): change(id, atOnce: true) { $0.change(to: .failed, words) }
        case let .unclear(words): change(id, atOnce: true) { $0.change(to: .unclear, words) }
        }
    }

    /// The cloud does not take the sign-in. How it stands on this Mac, the tool
    /// says itself: what works here goes on.
    private func refusedSignIn(_ tool: AgentProvider) {
        guard refusedSignIns.insert(tool).inserted, center.isOn else { return }
        Task { await workspace.checkSignIn(tool, isNew: false) }
    }
    /// The owner has signed in, or the cloud has just taken something.
    func signedIn(_ tool: AgentProvider) { if refusedSignIns.contains(tool) { refusedSignIns.remove(tool) } }

    /// Lets Codex send a prompt and tell what comes of it, for as long as this
    /// app runs. Returns nil once the prompt has arrived, or why it did not.
    /// `askedAt`: when it was sent to a session that is there already.
    private func follow(_ id: String, _ prompt: String, thread: String?, askedAt: Date? = nil, _ configuration: AgentRuntimeConfiguration) async -> CodexCloudRun.End? {
        guard let session = self[id], runs[id] == nil else { return .refused("Codex is still at work on it.") }
        let run = CodexCloudRun(prompt, in: session.folder, thread: thread, configuration: configuration), turn = UUID().uuidString.prefix(8)
        runs[id] = run; lastWords[id] = nil
        let events = listen(run)
        return await withCheckedContinuation { continuation in
            Task {
                var arriving: CheckedContinuation<CodexCloudRun.End?, Never>? = continuation
                for await event in events {
                    switch event {
                    // Without this ID nobody finds it again.
                    case let .began(native): change(id, atOnce: true) { if $0.nativeID == nil { $0.nativeID = native } }
                    case .took:
                        // Here, because a short turn is over before whoever sent
                        // it hears of that.
                        if let askedAt { change(id, atOnce: true) { $0.asked(now: askedAt) } }
                        arriving?.resume(returning: nil); arriving = nil
                    case let .step(step): add(step, to: id, turn: String(turn))
                    case let .ended(end):
                        runs[id] = nil
                        if let waits = arriving { waits.resume(returning: end) } else { over(id, end) }
                        // The next turn may begin right away, before this
                        // stream is closed. What is there then is that one.
                        return
                    }
                }
                runs[id] = nil
                arriving?.resume(returning: .lost("The connection to it ended.", hadBegun: false))
            }
        }
    }

    private func add(_ step: CloudStep, to id: String, turn: String) {
        // Codex counts its steps anew in every turn.
        let place = turn + step.id
        if case let .said(words) = step.content, !step.isRunning { lastWords[id] = words }
        talk(id) { talk in
            if let index = talk.entries.lastIndex(where: { $0.id == place }) { talk.entries[index].content = .step(step) }
            else { talk.entries = talk.entries.suffix(799) + [.init(id: place, date: Date(), content: .step(step))] }
        }
    }

    /// A turn that Codex has told about is over.
    private func over(_ id: String, _ end: CodexCloudRun.End) {
        switch end {
        case .finished:
            let words = lastWords[id] ?? ""
            change(id, atOnce: true) { $0.told(WorkReport.read(words), else: CloudBrief.line(words, 300), over: true) }
        case .stopped: change(id, atOnce: true) { $0.change(to: .stopped, "It was stopped.") }
        case let .failed(words), let .refused(words): change(id, atOnce: true) { $0.change(to: .failed, words) }
        case .waits: change(id, atOnce: true) { $0.change(to: .needsOwner, "It asks for something that can only be answered in Codex itself.") }
        case let .lost(words, _), let .needsSignIn(words):
            talk(id) { $0.problem = "Codex no longer tells what goes on there. \(words) It may go on all the same, and Project Control reads along through GitHub." }
        }
        Task { await look([id]) }
    }

    /// The owner has found it on its page: this is its address or its ID.
    /// Returns why that is not one.
    func found(_ address: String, for id: String) -> String? {
        guard let session = self[id] else { return nil }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let native = session.provider == .claude ? CloudAddress.session(from: text) : text.split(separator: "/").last.map(String.init).flatMap { CodexCloudRun.isThread($0) ? $0.lowercased() : nil }
        guard let native else { return session.provider == .claude ? "This is not the address of a session. It looks like https://claude.ai/code/session_…" : "This is not the ID of a session of Codex." }
        forgetUnsent(id)
        change(id, atOnce: true) { $0.began(as: native) }
        return nil
    }

    /// The owner has seen it at work.
    func confirm(_ id: String) {
        guard let native = self[id]?.nativeID else { return }
        forgetUnsent(id)
        change(id, atOnce: true) { $0.began(as: native) }
    }

    // MARK: Reading along

    private func due(_ session: CloudSession) -> Date? {
        guard looking[session.folder] == nil, let pause = pause(session, Date()) else { return nil }
        return (lookedAt[session.id] ?? session.askedAt).addingTimeInterval(pause)
    }

    /// Wakes up when the next one is to be looked at.
    private func wind() {
        clock?.cancel(); clock = nil
        guard center.isOn, let next = sessions.compactMap(due).min() else { return }
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            await self?.look()
        }
    }

    /// Looks on GitHub for what they have pushed: those whose time has come, or
    /// these. A project is asked for once, however many work on it.
    func look(_ ids: Set<String>? = nil) async {
        // In a task of its own: a page that is left, or a clock that is wound
        // again, does not break it off.
        await Task { await lookNow(ids) }.value
    }

    /// The owner comes back to this app, perhaps from the page of a session:
    /// what was said there is not known here yet.
    func cameBack(after limit: TimeInterval = 15) {
        let now = Date(), ids = sessions.filter { session in
            (session.pause(now: now) != nil || session.id == model.openCloudSession?.id) && now.timeIntervalSince(lookedAt[session.id] ?? .distantPast) > limit
        }.map(\.id)
        if !ids.isEmpty { Task { await look(Set(ids)) } }
    }

    private func lookNow(_ ids: Set<String>?) async {
        let now = Date(), wanted = sessions.filter { session in ids?.contains(session.id) ?? (due(session).map { $0 <= now } ?? false) }
        // Their turn comes: the clock, which is wound again with every change,
        // does not send a second round after those that still wait here.
        for session in wanted { lookedAt[session.id] = now }
        var folders = Dictionary(grouping: wanted, by: \.folder).mapValues { $0.map(\.id) }.sorted { $0.key < $1.key }[...]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.foldersAtOnce { if let next = folders.popFirst() { group.addTask { await self.look(in: next.key, for: next.value) } } }
            while await group.next() != nil { if let next = folders.popFirst() { group.addTask { await self.look(in: next.key, for: next.value) } } }
        }
        // Some have been silent for too long by now.
        model.sessions.rebuild()
        wind()
    }

    /// One at a time in a folder. Whoever asks meanwhile waits for the next
    /// one: something may have come since that one began.
    private func look(in folder: String, for ids: [String]) async {
        if let running = looking[folder] {
            if nextLook[folder] == nil {
                nextLook[folder] = ([], Task {
                    await running.value
                    if let next = nextLook.removeValue(forKey: folder) { await look(in: folder, for: Array(next.ids)) }
                })
            }
            nextLook[folder]?.ids.formUnion(ids)
            await nextLook[folder]?.task.value
            return
        }
        let task = Task { await read(folder, for: ids); looking[folder] = nil }
        looking[folder] = task
        await task.value
    }

    private func read(_ folder: String, for ids: [String]) async {
        guard center.isOn else { return }
        for id in ids { lookedAt[id] = Date(); talk(id) { $0.isLooking = true } }
        do {
            let git = try await git(folder), branches = try await git.branches()
            for id in ids {
                guard let session = self[id], let news = try await git.news(of: session, in: branches, known: talks[id]?.news) else { continue }
                talk(id) { $0.news = news }
                change(id) { $0.take(news, isWatched: isWatched(id)) }
                if self[id]?.state != .unclear, !beginning.contains(id) { forgetUnsent(id) }
            }
            problems[folder] = nil
        } catch { problems[folder] = error.localizedDescription }
        for id in ids { talk(id) { $0.isLooking = false } }
    }

    /// The owner's own Git, where they still trust the folder.
    func git(_ folder: String) async throws -> CloudGit {
        guard await center.trust(of: folder) == true else { throw AgentRuntimeError.unavailable("You do not trust this project's folder any more, so Git does not run there.") }
        return CloudGit(folder: folder, environment: await center.configuration(.claude).environment)
    }

    /// The owner looks at it, so they know what there is to know.
    func seen(_ id: String) {
        guard let session = self[id] else { return }
        model.sessions.markSeen(session.record())
        if session.isSilent() { change(id) { $0.silenceKnownAt = Date() } }
    }

    // MARK: Answering and stopping

    /// Why nothing can be sent to it now.
    func obstacle(toAnswering session: CloudSession) -> String? {
        if !center.isOn { return "Allow Project Control to run Codex and Claude Code first." }
        if session.state == .starting { return "It is only beginning." }
        if session.nativeID == nil { return "Project Control does not know which session it is." }
        if session.provider == .codex, isWatched(session.id) { return "Codex takes the next words when it is done with this turn." }
        return nil
    }

    /// Sends something to it. Returns nil when it went out, or why not.
    func answer(_ text: String, to id: String) async -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, self[id] != nil else { return nil }
        return switch await deliver(text, to: id) {
        case .sent: nil
        case let .needsSignIn(words): words + " Then send it again."
        case let .refused(words): words
        case let .unclear(words): words + " It may have arrived all the same: look there before you send it again."
        }
    }

    /// The same, for whoever has to know how it went.
    func deliver(_ text: String, to id: String, isOwners: Bool = true) async -> CloudDelivery {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let session = self[id] else { return .refused("This session is not in the list any more.") }
        guard text.utf8.count <= Self.longestPrompt else { return .refused("This is too long for the cloud. Put the long part into a file of the project, push it, and name it here.") }
        if let obstacle = obstacle(toAnswering: session) { return .refused(obstacle) }
        guard let native = session.nativeID, !talk(id).isSending else { return .refused("Something is on its way there already.") }
        talk(id) { $0.isSending = true; $0.problem = nil }
        defer { talk(id) { $0.isSending = false } }
        let configuration = await center.configuration(session.provider), sentAt = Date()
        // To stop may always be said.
        func refused() -> CloudDelivery? { text == CloudBrief.stop ? nil : refusal(session.provider).map(CloudDelivery.refused) }
        let delivery: CloudDelivery
        if session.provider == .claude {
            // This way needs no project, so it gets none.
            let folder = (try? workspace.madePlanningFolder()) ?? session.folder
            if sending < Self.startsAtOnce { sending += 1 } else { await withCheckedContinuation { nextToSend.append($0) } }
            delivery = if let refused = refused() { refused } else { await ClaudeCloud.send(CloudBrief.answer(text), to: native, in: folder, configuration: configuration) }
            // The next one takes over this place.
            if nextToSend.isEmpty { sending -= 1 } else { nextToSend.removeFirst().resume() }
            if delivery == .sent { change(id, atOnce: true) { $0.asked(now: sentAt) } }
        } else if let refused = refused() { delivery = refused } else {
            delivery = switch await follow(id, CloudBrief.answer(text), thread: native, askedAt: sentAt, configuration) {
            case nil: .sent
            case let .needsSignIn(words): .needsSignIn(words)
            case let .refused(words), let .failed(words), let .waits(words): .refused(words)
            case let .lost(words, _): .unclear(words)
            case .finished, .stopped: .unclear("Codex ended before it took it.")
            }
        }
        switch delivery {
        case .sent:
            signedIn(session.provider)
            talk(id) { $0.entries.append(.init(id: UUID().uuidString, date: sentAt, content: .asked(ReadableText.shown(text)))) }
            if isOwners { center.typed(text, in: session.folder); model.pulls.ownerWrote(to: id) }
        case .needsSignIn:
            refusedSignIn(session.provider)
            center.openSignIn(session.provider, asksFirst: true)
        case .refused, .unclear: break
        }
        return delivery
    }

    /// Whether "stop" ends it from here.
    func canStop(_ session: CloudSession) -> Bool { waiting.contains { $0.id == session.id } || beginning.contains(session.id) || runs[session.id] != nil }

    /// Stops it where the tool has a way for that. Returns nil when it stops,
    /// or what the owner can do.
    func stop(_ id: String) async -> String? {
        guard let session = self[id] else { return nil }
        if waiting.contains(where: { $0.id == id }) {
            waiting.removeAll { $0.id == id }
            change(id, atOnce: true) { $0.change(to: .failed, "You stopped it before it began.") }
            return nil
        }
        if let start = starts[id] { await start.cancel(); return nil }
        if let run = runs[id] { run.stop(); return nil }
        if beginning.contains(id) { withdrawn.insert(id); return nil }
        return session.provider == .claude ? "Claude Code lets no other program stop a session in the cloud. Stop it on its page."
            : "Project Control has no line to this turn any more. Open it in Terminal, and press Escape there."
    }

    /// The owner says that it is over: nobody tells it to this app.
    func settle(_ id: String, _ words: String = "You marked it as over.") { change(id, atOnce: true) { $0.change(to: .stopped, words) } }

    // MARK: Bringing it home

    /// Makes its branch one of the project here, and opens it where nothing can
    /// get lost.
    func bringHome(_ id: String, opens: Bool = true) async throws -> CloudHome {
        await look([id])
        guard let session = self[id] else { throw AgentRuntimeError.unavailable("This session is not in the list any more.") }
        guard session.hasWork else { throw AgentRuntimeError.unavailable(problems[session.folder] ?? "GitHub has nothing of it yet.") }
        let isBusy = center.sessions.contains { $0.folder == session.folder && ($0.isBusy || $0.needsOwner) }
            || model.sessions.today.working.contains { !$0.isInCloud && SessionListingState.canonicalFolder($0.folder) == session.folder }
        let git = try await git(session.folder)
        // In a task of its own: nothing may break Git off while it changes files.
        var home = try await Task { try await git.bringHome(session, opens: opens && !isBusy) }.value
        if opens, isBusy, case let .beside(branch, "") = home { home = .beside(branch: branch, reason: "Another session works in this project now, so its files stay as they are.") }
        change(id, atOnce: true) { $0.homeTip = $0.tip; $0.homeAt = Date() }
        workspace.recordAudit("Work from the cloud brought home", target: session.branch)
        Task { await model.refreshRepositories() }
        return home
    }

    /// A new session on this Mac that goes on with it. The owner reads what it
    /// is told, and sends it.
    func goOnHere(_ session: CloudSession) -> LiveSession {
        let local = center.new(session.provider, in: session.folder, title: session.title)
        local.draft.text = "Go on with the work on the branch `\(session.branch)`. It was begun in the cloud: \(session.title)."
            + (session.words.isEmpty ? "" : "\n\nIts last words there: \(session.words)")
        return local
    }

    // MARK: Elsewhere

    func openPage(of session: CloudSession) { center.openPage(CloudAddress.page(session.provider, session.nativeID)) }
    func openPullRequest(for session: CloudSession) { if let page = session.repository.pullRequestPage(for: session.branch) { center.openPage(page) } }

    /// Opens it in its tool in Terminal. Returns why that did not work.
    func openInTerminal(_ session: CloudSession) -> String? {
        guard let command = CloudTerminal.open(session, executable: center.executable(of: session.provider)) else { return "Project Control does not know which session it is." }
        return openTerminal(command) ? nil : "Terminal could not be opened."
    }
    /// Opens Claude Code itself, so that it can ask what only it can ask.
    func openTool(in folder: String) -> Bool { CloudTerminal.plain(in: folder, executable: center.executable(of: .claude)).map(openTerminal) ?? false }

    /// Only this list forgets it. What runs in the cloud goes on there.
    func putAway(_ id: String) {
        guard let session = self[id] else { return }
        if model.openCloudSession?.id == id { if case let .project(project) = model.place { model.show(project) } else { model.goBack() } }
        forgetUnsent(id)
        waiting.removeAll { $0.id == id }
        runs[id]?.letGo()
        if let start = starts[id] { Task { await start.cancel() } }
        sessions.removeAll { $0.id == id }
        talks[id] = nil; lookedAt[id] = nil; lastWords[id] = nil
        if !sessions.contains(where: { $0.folder == session.folder }) { problems[session.folder] = nil }
        save()
        onForget(id)
        model.sessions.rebuild()
        wind()
    }

    /// The app quits, or may run the tools no more. Whatever has begun goes on
    /// in the cloud. One that is just beginning gets a moment for it.
    func letGo(within limit: Duration = .seconds(10)) async {
        model.fleet.interrupted()
        for next in waiting { change(next.id) { $0.change(to: .failed, "Project Control was closed before it began.") } }
        waiting = []
        let deadline = ContinuousClock.now + limit
        while !beginning.isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        for start in starts.values { await start.cancel() }
        for run in runs.values { run.letGo() }
        clock?.cancel(); clock = nil
        save()
        // What has come of the last ones is written down there as well.
        model.fleet.interrupted()
    }
}

extension AgentProvider {
    /// Whose computers its cloud runs on.
    var maker: String { self == .claude ? "Anthropic" : "OpenAI" }
}
