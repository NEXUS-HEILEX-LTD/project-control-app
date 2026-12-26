import AppKit
import Observation
import ProjectControlCore

/// What the owner is writing and has not sent: a prompt, a command for their
/// own shell, or a word they look for in what they wrote before. Each has a
/// line of its own, and none ever becomes another one. A prompt that comes back
/// waits below a command, and a text that is put here for a tool never runs.
@MainActor @Observable
final class Draft {
    struct Picture: Identifiable, Equatable {
        let id = UUID()
        let type: String
        let data: Data
        var prompt: SessionPrompt.Picture { SessionPrompt.Picture(type: type, data: data) }
    }
    /// The prompt. Only this is kept over a restart.
    var text = ""
    var pictures: [Picture] = []
    /// A command for the owner's own shell. Only the owner's key begins one, in
    /// an empty field.
    private(set) var command: String?
    /// What is looked for with Control-R.
    private(set) var search: String?

    /// What stands in the field.
    var line: String { search ?? command ?? text }
    var isShell: Bool { command != nil }
    var isSearching: Bool { search != nil }

    var hasPrompt: Bool { !pictures.isEmpty || hasWords }
    var hasWords: Bool { Self.says(text) }
    /// Nothing was begun, neither a prompt nor a command.
    var isEmpty: Bool { !hasPrompt && !Self.says(command ?? "") }
    /// There is something for Return to take.
    var isReady: Bool { !isSearching && command.map(Self.says) ?? hasPrompt }
    private static func says(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What the owner types, or chooses to stand in the field.
    func type(_ line: String) {
        guard line != self.line else { return }
        if search != nil { search = line } else if command != nil { command = line } else { text = line }
    }

    /// Puts a prompt there by the owner's wish. They see it, unless they are in
    /// the middle of a command: that stays.
    func show(_ text: String) {
        search = nil; self.text = text
        if let command, !Self.says(command) { self.command = nil }
    }

    /// Returns whether the next thing written is a command.
    func beginShell() -> Bool {
        guard !hasPrompt, command == nil, search == nil else { return false }
        command = ""
        return true
    }
    func endShell() { command = nil }

    /// It begins with what stands in the field, which stays what it is.
    func beginSearch() { if search == nil { search = line } }
    func endSearch() { search = nil }

    /// The command that was written, if it is one. The field is the prompt's
    /// again.
    func takeCommand() -> String? {
        guard search == nil else { return nil }
        defer { command = nil }
        return command
    }

    func take(_ timing: SessionPrompt.Timing) -> SessionPrompt {
        defer { text = ""; pictures = [] }
        return SessionPrompt(text: text.trimmingCharacters(in: .whitespacesAndNewlines), pictures: pictures.map(\.prompt), timing: timing)
    }

    /// Codex skills count only when they are named to it, not only in the text.
    static func skills(in text: String, of commands: [SessionCommand]) -> [SessionCommand] {
        let words = Set(text.split { $0.isWhitespace })
        return commands.filter { $0.skillPath != nil && words.contains(Substring($0.id)) }
    }

    /// What stands in another place to write goes on here, before what is here.
    func take(over other: Draft) {
        show([other.text, text].filter { !$0.isEmpty }.joined(separator: "\n\n")); pictures = other.pictures + pictures
        other.show(""); other.pictures = []
    }

    /// What was not sent after all comes back before what is written now.
    func putBack(_ prompts: [SessionPrompt]) {
        guard !prompts.isEmpty else { return }
        text = (prompts.map(\.text) + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        pictures = prompts.flatMap(\.pictures).map { Picture(type: $0.type, data: $0.data) } + pictures
    }
}

/// One session of Codex or Claude Code as this app shows and commands it. The
/// session itself is the tool's: its past is read from the tool's own store,
/// and a connection is made only when the owner writes something.
@MainActor @Observable
final class LiveSession: Identifiable {
    enum History: Equatable { case none, loading, loaded, failed(String) }
    struct Result: Equatable { var outcome: TimelineTurnEnd.Outcome; var date: Date }

    /// What a conversation with the Manager has beyond other sessions: its name
    /// in this app, and the project it is about. Nil: all of them.
    struct Managing: Equatable { let conversation: String; let project: ProjectID? }
    /// Nil for every other session.
    let manages: Managing?
    /// One turn of the Manager: what it read, and what it said at the end.
    struct Turn { let end: TimelineTurnEnd; let heard: [SessionPrompt]; let answer: ManagerAnswer }

    /// Stays the same when the tool gives a new session its own ID.
    let id: String
    let provider: AgentProvider
    let folder: String
    /// When it began here. Nil for one that the tool had already.
    let madeAt: Date?
    private(set) var nativeID: String?
    private(set) var title: String
    private(set) var rows: [TimelineRow] = []
    /// What it does right now, for tiles and lists.
    private(set) var currentStep: TimelineStep?
    /// Prompts the tool has not read yet, and those that have not gone out.
    private(set) var waiting: [TimelineEntry] = []
    private(set) var hasEarlier = false
    private(set) var phase = SessionPhase.idle
    private(set) var plan: [SessionPlanItem] = []
    private(set) var background: [SessionBackgroundTask] = []
    private(set) var requests: [SessionRequest] = []
    /// Requests whose answer is on its way.
    private(set) var answering: Set<String> = []
    private(set) var commands: [SessionCommand] = []
    private(set) var context: SessionContextUse?
    private var counted: SessionUse?
    @ObservationIgnored private var useCount = SessionUseCount()
    private(set) var settings: SessionSettings
    /// What the tool says it uses, where the owner left the choice to it.
    private(set) var toolModel: String?
    private(set) var toolEffort: String?
    private(set) var history = History.none
    private(set) var startedAt: Date?
    /// How the last turn ended while this app watched.
    private(set) var result: Result?
    /// The last thing that did not work, in plain words.
    var problem: String?
    /// The owner has to say whether they trust the folder before anything
    /// starts in it.
    private(set) var asksTrust = false
    /// The owner has to sign in to the tool before it goes on here. What they
    /// sent meanwhile stands in the conversation and waits.
    private(set) var lacksSignIn = false
    /// What the tool turned down for that is back in the place to write.
    private(set) var hasPromptBack = false
    private(set) var isSending = false { didSet { if isSending, !oldValue { sendsSince = Date() } } }
    @ObservationIgnored private var sendsSince = Date.distantPast
    /// The files changed; the list of changes looks again.
    private(set) var changeCount = 0
    /// Why it rests between two turns of a command to all projects. It goes on
    /// by itself, so it still counts as at work.
    private(set) var resting: String?
    /// What it needs before it can go on with such a command, in its own words.
    private(set) var asking: String?
    /// The app reads how the projects stand, to tell the Manager.
    private(set) var isReadingFacts = false
    /// While the Manager writes a plan, which is not shown before it is whole:
    /// how many projects stand in it so far.
    private(set) var planSize: Int?
    /// Answers that are there and whose plan is not yet.
    var plansToCome = 0
    var isGettingPlan: Bool { plansToCome > 0 }
    let draft = Draft()
    /// What the owner runs in between, in their own shell.
    let shell: OwnerShell
    let search = ConversationSearch()

    @ObservationIgnored var isOnScreen = false {
        didSet {
            guard isOnScreen else { return }
            // Out of sight it gathers for longer what it is told.
            if flushing != nil { flushing?.cancel(); flush() }
            seen()
        }
    }
    @ObservationIgnored private(set) var timeline = SessionTimeline()
    @ObservationIgnored private var layout = TimelineLayout()
    @ObservationIgnored private unowned let center: CommandCenter
    /// The session this one is a copy of.
    @ObservationIgnored private let origin: String?
    @ObservationIgnored private var start: SessionTarget.Start
    @ObservationIgnored private var connection: (any SessionConnection)?
    /// Where the tool was when the connection was made.
    @ObservationIgnored private var executable = ""
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var buffer: [SessionUpdate] = []
    @ObservationIgnored private var flushing: Task<Void, Never>?
    @ObservationIgnored private var line: Task<Void, Never>?
    /// Sent by the owner and not with the tool yet, in their order.
    @ObservationIgnored private var pending: [SessionPrompt] = []
    /// Prompts shown before the tool's side has said anything about them.
    @ObservationIgnored private var echoes: Set<String> = []
    /// Sent but not confirmed, so that nothing is lost when it fails.
    @ObservationIgnored private var unconfirmed: [String: SessionPrompt] = [:]
    /// Those that the tool was just asked to give back.
    @ObservationIgnored private var withdrawing: Set<String> = []
    /// Written after a command that is not done yet. As in a terminal it goes
    /// when that is, so that the tool hears how it ended.
    private struct Held {
        let prompt: SessionPrompt
        /// The commands written before it. It takes along those that ran.
        var runs: Set<String>
        /// The same prompt went to a second session, which has the commands that
        /// still ran then.
        var other: (shell: OwnerShell, runs: Set<String>)?
    }
    /// What waits like that, in its order.
    private var held: [Held] = []
    @ObservationIgnored private var isGoingOn = false
    /// What waits for the owner's word about the folder: that, and the place to
    /// write as it was before it came back there, and after.
    @ObservationIgnored private var asked: (sent: [Held], text: String, pictures: [Draft.Picture], shown: String)?
    /// The commands of the owner that went along with each prompt, in order.
    @ObservationIgnored private(set) var companions: [String: [String]] = [:]
    /// Commands the tool has for good, and those of them whose prompt came back.
    @ObservationIgnored private var told: Set<String> = []
    @ObservationIgnored private var orphans: [String] = []
    /// What the tool read in the turn that runs, and in the one before it.
    @ObservationIgnored private var heard: [SessionPrompt] = []
    @ObservationIgnored private var heardBefore: [SessionPrompt] = []
    @ObservationIgnored private var depth = 1
    @ObservationIgnored private var cursor: String?
    /// As the tool's store told it last.
    @ObservationIgnored private var stored: SessionTimeline?
    @ObservationIgnored private var signature: ClaudeTranscript.Signature?
    @ObservationIgnored private var hasOwnTitle: Bool
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var isPrepared = false
    /// A turn that ended, until the session has come to rest.
    @ObservationIgnored private var ended: TimelineTurnEnd?

    /// What the Manager wrote, with the plans in it, by the name of the entry.
    @ObservationIgnored private var written: [String: String] = [:]
    /// The folders that it may read in.
    @ObservationIgnored private var reads: [String] = []
    /// Turns of the Manager that ended since the last look.
    @ObservationIgnored private var turns: [(id: String, end: TimelineTurnEnd, heard: [SessionPrompt])] = []
    var managers: ManagerCenter? { manages == nil ? nil : center.fleet?.managers }

    struct Part: Hashable { let mission: String, piece: WorkPiece }
    /// Nil until its tool has given it an ID.
    var address: SessionAddress? { nativeID.map { SessionAddress(provider: provider, nativeID: $0, folder: folder, title: title) } }
    /// Its part in a command to all projects, or to the Manager of one.
    @ObservationIgnored var part: Part?
    /// This app began it, for a schedule or for a question of another project.
    @ObservationIgnored var isByItself = false
    /// What it works on came from this app and not from the owner's hand, so
    /// perhaps nobody is there to keep the Mac awake.
    @ObservationIgnored private(set) var isOnOrder = false
    /// The prompts that came from there. One that the tool does not take goes
    /// back there, and never to where the owner writes.
    @ObservationIgnored private var ordered: Set<String> = []
    /// Who wants to know when one of them was not taken, and why. They have no
    /// command that would hear of it.
    @ObservationIgnored private var returns: [String: @MainActor (String?) -> Void] = [:]
    /// Whether the tool has read the last of them.
    @ObservationIgnored private(set) var hasReadOrder = false

    init(center: CommandCenter, provider: AgentProvider, folder: String, start: SessionTarget.Start, settings: SessionSettings, title: String? = nil, manages: Managing? = nil) {
        self.center = center; self.provider = provider; self.folder = folder; self.start = start; self.settings = settings; self.manages = manages
        shell = OwnerShell(center: center)
        hasOwnTitle = title != nil
        if case let .copy(original, _) = start { origin = original } else { origin = nil }
        self.title = title ?? (manages == nil ? "New session" : "New conversation")
        let name = manages.map { "manager-" + $0.conversation }
        if case let .resume(native) = start {
            madeAt = nil; nativeID = native; id = name ?? AgentSessionRecord.identifier(provider: provider, nativeID: native)
        } else { madeAt = Date(); id = name ?? "new-" + UUID().uuidString.lowercased() }
        shell.onChange = { [weak self] in self?.show($0) }
    }

    // MARK: How it stands

    /// The ID the lists use.
    var recordID: String { AgentSessionRecord.identifier(provider: provider, nativeID: nativeID ?? id) }
    /// The name under which its draft is kept. A conversation with the Manager
    /// that has not begun has one by what it is about, and no other session has
    /// one before its tool knows it.
    var draftKey: String? { nativeID != nil ? recordID : manages.map { ManagerCenter.key($0.project) } }
    var isWorking: Bool { phase.isWorking || isSending }
    /// Whether the tool's side has not said yet what becomes of something that
    /// was sent. Once the tool works on it, the phase says so.
    private var isOnItsWay: Bool { !isClosed && !phase.isWorking && (!pending.isEmpty || timeline.isAwaitingRead) }
    /// The tool gets ready for what was sent.
    var isStarting: Bool { isSending && !phase.isWorking }
    /// How long it has been getting ready.
    func hasBeenStarting(at now: Date) -> TimeInterval? { isStarting ? now.timeIntervalSince(sendsSince) : nil }
    var needsOwner: Bool { hasRequest || asking != nil }
    /// It waits in the middle of its work, for a choice.
    var hasRequest: Bool { !requests.isEmpty || asksTrust || lacksSignIn }
    /// Something would end if it were put away.
    var isBusy: Bool { isWorking || resting != nil || !held.isEmpty || !background.isEmpty || shell.isRunning }
    /// There is something for Control-C.
    var canStop: Bool { isWorking || resting != nil || !held.isEmpty || shell.isInFront }
    /// Since when it works, or the command that a prompt waits for.
    var since: Date? { phase.since ?? (isWorking ? nil : held.first.flatMap(awaited)?.startedAt) }
    /// Whether nothing was ever said in it. Its page then shows only the place
    /// to write.
    var isBlank: Bool { rows.isEmpty && isUntold }
    /// The tool was told nothing yet, so either tool can still have it.
    var isUntold: Bool { waiting.isEmpty && nativeID == nil && !isSending && prompts.isEmpty }
    /// The owner sent something here, even if it has not arrived: it waits for
    /// their word about the folder, or could not start.
    var isListed: Bool { !isBlank && startedAt != nil || nativeID != nil || asksTrust || isUnsent }
    /// What the owner sent last did not reach the tool, or the tool did not
    /// start at all.
    private var isUnsent: Bool {
        guard startedAt != nil, result == nil, !isWorking else { return false }
        if case let .prompt(prompt)? = rows.last?.content, case .failed = prompt.delivery { return true }
        return problem != nil && nativeID == nil
    }

    var activity: AgentSessionActivity {
        if needsOwner { return .needsAnswer }
        if isWorking || resting != nil || !held.isEmpty { return .working }
        if isUnsent { return .failed }
        return switch result?.outcome { case .finished: .finished; case .failed: .failed; case .stopped, nil: .past }
    }

    /// How its work stands, for the records of its project. Nil while nothing
    /// was done in it here, or its tool has not given it an ID.
    var run: SessionLifecycle? {
        guard startedAt != nil, nativeID != nil else { return nil }
        if phase.isWorking || !requests.isEmpty { return .running }
        return switch result?.outcome { case .finished: .succeeded; case .failed: .failed; case .stopped: .cancelled; case nil: nil }
    }

    var waitingFor: String? {
        asksTrust ? "Asks if you trust this folder" : lacksSignIn ? "Needs you to sign in" : requests.first?.summary ?? asking
    }

    /// The newest step that runs. What has gone on behind so many others is not
    /// what it does now.
    private var runningStep: TimelineStep? {
        if !isWorking, let run = held.first.flatMap(awaited) { return TimelineStep(kind: .command, tool: "", subject: run.command, startedAt: run.startedAt) }
        for entry in timeline.entries.suffix(200).reversed() {
            switch entry.content {
            case let .step(step) where step.status == .running:
                // Its output is on the session's page.
                var step = step; step.output = ""
                return step
            case let .prompt(prompt) where prompt.delivery != .waiting: return nil
            default: continue
            }
        }
        return nil
    }

    /// Tokens so far, also of earlier runs of it here.
    var use: SessionUse? { counted ?? (manages == nil ? center.choices.uses[recordID]?.use : managers?[self]?.use) }
    var lastAnswer: String? { timeline.lastAnswer }
    var prompts: [String] { manages == nil ? timeline.prompts : timeline.prompts.filter { $0 != ManagerBrief.again } }
    /// Goes up when the owner sends or runs something.
    var writtenCount: Int { prompts.count + held.count + shell.runs.count }

    // MARK: The past

    /// Reads the conversation from the tool's own store.
    func load() async {
        guard let nativeID, history != .loading, history != .loaded else { return }
        history = .loading
        if manages != nil, reads.isEmpty { reads = (try? await managers?.folders(of: self)) ?? [] }
        do {
            let past = try await read(nativeID)
            if timeline.entries.isEmpty { timeline = past.timeline }
            else { timeline.prepend(past.timeline.entries, hasEarlier: past.timeline.hasEarlier) }
            take(past)
            history = .loaded
            showRuns(); showLines()
        } catch { history = .failed(error.localizedDescription) }
        layOut()
    }

    /// Commands the owner ran are known only here until the tool is told of
    /// them, and Codex never lists them. What the tool's store has of the others
    /// is cut short, and is there twice where the tool heard of one twice.
    private func showRuns() {
        var shown = Set<String>()
        for id in timeline.entries.map(\.id) {
            guard let cut = id.range(of: "/run-", options: .backwards), let place = Int(id[cut.upperBound...]),
                  let runs = companions[String(id[..<cut.lowerBound])], runs.indices.contains(place), let run = shell[runs[place]] else { continue }
            if shown.insert(run.id).inserted { timeline.replace(id, with: Self.entry(run)) } else { timeline.apply(.remove(id: id)) }
        }
        for run in shell.runs where run.status != .waiting && (provider == .codex || run.sharing != .told) { timeline.place(Self.entry(run)) }
    }

    /// What the app itself said in a conversation with the Manager is known only
    /// here. Lines that are older than what was read of it come with the rest.
    private func showLines() {
        guard let lines = managers?[self]?.lines else { return }
        let first = timeline.hasEarlier ? timeline.entries.first?.date : nil
        for line in lines where first.map({ line.date >= $0 }) ?? true { timeline.place(line.entry) }
    }

    /// The app says something in a conversation with the Manager.
    func say(_ line: ManagerConversation.Line) {
        timeline.place(line.entry)
        layOut()
    }

    private static func entry(_ run: ShellRun) -> TimelineEntry { TimelineEntry(id: run.id, date: run.startedAt ?? run.endedAt, content: .shell(run)) }

    private func show(_ run: ShellRun) {
        // As long as it waits it stands at the end, whatever comes meanwhile.
        if run.status != .waiting {
            let isNew = timeline[run.id] == nil
            timeline.place(Self.entry(run))
            layOut()
            if isNew || run.isOver { center.changed(self) }
        }
        // A prompt may wait for it, here or in another session.
        center.goOn()
    }

    /// What was run here before the session was put away.
    func restore(_ runs: [ShellRun], _ companions: [String: [String]]) {
        shell.restore(runs)
        self.companions = companions
    }

    private func read(_ nativeID: String) async throws -> SessionHistory {
        var past = try await readStore(nativeID)
        past.timeline = divided(past.timeline)
        return past
    }

    private func readStore(_ nativeID: String) async throws -> SessionHistory {
        switch provider {
        case .claude:
            guard let file = ClaudeTranscript.file(sessionID: nativeID, home: center.claudeHome) else {
                // A session that never got a prompt has no file yet.
                if connection != nil { return SessionHistory() }
                throw AgentRuntimeError.unavailable("Claude Code no longer has this session's transcript.")
            }
            signature = ClaudeTranscript.signature(of: file)
            let depth = depth
            return try await Task.detached(priority: .userInitiated) { try ClaudeTranscript.history(of: file, depth: depth) }.value
        case .codex:
            let part = try await center.hub().history(of: nativeID)
            cursor = part.cursor
            return part.history
        }
    }

    private func take(_ past: SessionHistory) {
        if plan.isEmpty { plan = past.plan }
        if context == nil { context = past.context }
        if toolModel == nil { toolModel = past.model }
        if toolEffort == nil { toolEffort = past.effort }
        // Full access is never taken over from the past.
        if connection == nil, let level = past.level { settings.level = level == .full ? .ask : level }
    }

    func loadEarlier() async {
        guard hasEarlier, history == .loaded, let nativeID else { return }
        history = .loading
        defer { history = .loaded; layOut() }
        do {
            switch provider {
            case .claude:
                depth += 1
                let past = try await read(nativeID)
                timeline.prepend(past.timeline.entries, hasEarlier: past.timeline.hasEarlier)
            case .codex:
                guard let cursor else { return }
                let part = try await center.hub().history(of: nativeID, before: cursor)
                self.cursor = part.cursor
                timeline.prepend(divided(part.history.timeline).entries, hasEarlier: part.cursor != nil)
            }
            showLines()
        } catch { problem = "The earlier part could not be read. " + error.localizedDescription }
    }

    /// Follows a session that runs in another app. Returns whether anything
    /// was new.
    @discardableResult
    func follow() async -> Bool {
        guard let nativeID, history == .loaded, !isWorking, waiting.isEmpty else { return false }
        if provider == .claude {
            guard let file = ClaudeTranscript.file(sessionID: nativeID, home: center.claudeHome),
                  let now = ClaudeTranscript.signature(of: file), now != signature else { return false }
        }
        guard let past = try? await read(nativeID), !isWorking, past.timeline != timeline, past.timeline != stored else { return false }
        stored = past.timeline
        timeline = past.timeline; plan = past.plan
        showRuns(); showLines()
        context = past.context ?? context; toolModel = past.model ?? toolModel
        layOut()
        changeCount += 1
        return true
    }

    /// A copy begins with the conversation it was copied from.
    func show(_ timeline: SessionTimeline) {
        self.timeline = timeline
        history = .loaded
        layOut()
    }

    /// The newest prompt the tool has read.
    var lastPromptID: String? {
        let own = Set((managers?[self]?.lines ?? []).filter { $0.kind == .owner }.map(\.id))
        return rows.last { row in if case let .prompt(prompt) = row.content { prompt.delivery == .sent && !own.contains(row.id) } else { false } }?.id
    }

    /// What went along with a prompt: the tool has it only together with that.
    func runs(toldWith promptID: String) -> [ShellRun] {
        timeline.entries.compactMap { entry in
            guard case let .shell(run) = entry.content, companions[promptID]?.contains(run.id) == true || run.id.hasPrefix(promptID + "/") else { return nil }
            return run
        }
    }

    /// Where a copy has to end to leave out a prompt and all that followed, as
    /// the tool's own store tells it, and the session to copy. What a copy
    /// began with may be known only to its original.
    func cut(before promptID: String) async throws -> (session: String, cut: SessionCut) {
        var failure: any Error = SessionCut.missing(provider)
        for native in [nativeID, origin].compactMap(\.self) {
            do {
                switch provider {
                case .codex: return (native, try await center.hub().cut(before: promptID, in: native))
                case .claude:
                    guard let file = ClaudeTranscript.file(sessionID: native, home: center.claudeHome) else { continue }
                    let depth = depth
                    return (native, try await Task.detached(priority: .userInitiated) { try ClaudeTranscript.cut(before: promptID, in: file, depth: depth) }.value)
                }
            } catch { failure = error }
        }
        throw failure
    }

    // MARK: Commanding it

    /// Gets the tool ready as the owner begins to write. Nothing is sent and
    /// nothing is stored.
    func prepare() {
        guard !isPrepared, !isClosed, center.isOn else { return }
        isPrepared = true
        enqueue { session in
            if session.manages == nil, await session.center.trust(of: session.folder) == nil { session.isPrepared = false; return }
            do { try await session.connect().prepare() } catch {
                // Without a sign-in there is no use in trying at every key.
                if case AgentRuntimeError.signedOut = error { session.center.foundSignedOut(session.provider) }
                else { session.isPrepared = false }
            }
        }
    }

    /// Runs the command that stands in the field, or sends the prompt. It
    /// leaves the place to write at once and stands in the conversation, so what
    /// is typed next is a prompt of its own.
    func send(_ timing: SessionPrompt.Timing = .next) {
        guard draft.isReady, !isClosed else { return }
        if let command = draft.takeCommand() { run(command) } else { sendPrompt(timing) }
    }

    private func sendPrompt(_ timing: SessionPrompt.Timing = .next) {
        guard center.isOn else { problem = isOff; return }
        if draft.pictures.isEmpty, SignIn.isCommand(draft.text) { draft.text = ""; return center.openSignIn(provider) }
        if draft.pictures.isEmpty, managers?.starts(draft.text, in: self) == true { draft.text = ""; return }
        center.typed(draft.text, in: place)
        takeOver()
        send(draft.take(timing))
    }

    /// Sends exactly this, for a button or a command. What the owner is writing
    /// stays where it is and does not go along. Where the same prompt went to
    /// another session with the commands that still run, it waits for those too.
    func send(text: String, pictures: [Draft.Picture] = [], beside other: LiveSession? = nil) {
        let prompt = SessionPrompt(text: text.trimmingCharacters(in: .whitespacesAndNewlines), pictures: pictures.map(\.prompt))
        guard !prompt.text.isEmpty || !pictures.isEmpty, !isClosed else { return }
        guard center.isOn else { problem = isOff; draft.putBack([prompt]); return }
        if pictures.isEmpty, SignIn.isCommand(prompt.text) { return center.openSignIn(provider) }
        if pictures.isEmpty, managers?.starts(prompt.text, in: self) == true { return }
        center.typed(prompt.text, in: place)
        takeOver()
        send(prompt, beside: other)
    }

    /// Sends what the owner wrote to the Manager in another place of the app.
    func give(_ prompt: SessionPrompt) {
        guard !isClosed else { return }
        takeOver()
        send(prompt)
    }

    /// Where the owner's words are remembered for the up arrow. Those for the
    /// Manager stand with the project they are about.
    private var place: String { manages == nil ? folder : managers?.place(of: self) ?? "" }

    /// The owner says how it goes on, also where a command to all projects had
    /// the next word.
    private func takeOver() {
        resting = nil; asking = nil; isOnOrder = false
        if part != nil { center.fleet?.ownerWrote(self) }
        center.pulls?.ownerWrote(self)
        center.routines?.forget(self)
    }

    /// Sends what this app has for the session and the owner has not typed: what
    /// a command to all projects says, or what failed in its pull request.
    /// `onReturn` hears where the tool did not take it.
    func order(_ text: String, _ pictures: [Draft.Picture] = [], onReturn: (@MainActor (String?) -> Void)? = nil) {
        guard !isClosed else { onReturn?("It was closed."); return }
        let prompt = SessionPrompt(text: text, pictures: pictures.map(\.prompt))
        resting = nil; asking = nil; hasReadOrder = false; isOnOrder = true
        ordered.insert(prompt.id)
        returns[prompt.id] = onReturn
        send(prompt)
    }

    /// It rests until the next turn of such a command, or no longer.
    func rest(_ reason: String?) {
        guard reason != resting, !isClosed else { return }
        resting = reason
        center.changed(self)
    }

    /// It cannot go on without the owner. Nil: they leave it as it is.
    func ask(_ words: String?) {
        guard words != asking, !isClosed else { return }
        asking = words
        center.changed(self)
    }

    /// The plan that Codex ended its last turn with. It asks nothing by itself.
    var openPlan: String? {
        guard provider == .codex, settings.level == .plan, !isWorking else { return nil }
        for row in rows.reversed() {
            switch row.content {
            case let .proposal(text): return text
            case .prompt: return nil
            default: continue
            }
        }
        return nil
    }

    /// What came of the last turn: its last words, whether it did anything,
    /// whether it ended with a plan, and whether the owner wrote what it answers.
    var lastTurn: (answer: String?, didWork: Bool, hasPlan: Bool, isOwners: Bool) {
        var answer: String?, didWork = false, hasPlan = false
        for entry in timeline.entries.reversed() {
            switch entry.content {
            case let .answer(text): answer = answer ?? text
            case .step: didWork = true
            case .proposal: hasPlan = true
            case let .prompt(prompt) where prompt.delivery == .sent: return (answer, didWork, hasPlan, !ordered.contains(entry.id))
            default: continue
            }
        }
        return (answer, didWork, hasPlan, true)
    }

    private var isOff: String { "Project Control may not run \(provider.displayName) yet. Turn it on in Settings." }

    /// Runs a command in the owner's own shell. No tool takes part in it.
    func run(_ command: String) {
        center.ran(command)
        guard OwnerShell.clears(command) else { return shell.run(command, in: folder) }
        // The conversation itself stays, and so does what goes along with a
        // prompt that waits.
        let taken = taken
        for id in shell.clear(except: { $0.sharing == .told || $0.tellings > 0 || taken.contains($0.id) }) { timeline.apply(.remove(id: id)) }
        layOut()
    }

    /// Once more, and where it ran.
    func runAgain(_ run: ShellRun) {
        center.ran(run.command)
        shell.again(run, in: folder)
    }

    private func send(_ prompt: SessionPrompt, beside other: LiveSession? = nil) {
        let listens = SessionPrompt.listens(provider, to: prompt.text)
        func ids(_ shell: OwnerShell, _ isMeant: (ShellRun) -> Bool) -> Set<String> {
            listens ? Set(shell.runs.filter { $0.sharing == .next && isMeant($0) }.map(\.id)) : []
        }
        send(Held(prompt: prompt, runs: ids(shell) { $0.status != .withdrawn }, other: other.map { ($0.shell, ids($0.shell) { !$0.isOver }) }))
    }

    /// It goes at once, or as soon as the commands before it are done.
    private func send(_ next: Held) {
        let id = next.prompt.id
        problem = nil
        nameAfter(next.prompt)
        if startedAt == nil { startedAt = Date() }
        held.append(next)
        goOn()
        guard isHeld(id) else { return }
        layOut()
        center.changed(self)
        // The owner is still here to say whether they trust the folder.
        enqueue { session in if session.isHeld(id) { _ = await session.mayWork() } }
    }

    /// Sends what waited for a command that is done now, in the order it was
    /// written. With an ID it sends all up to that one, whatever still runs.
    func goOn(through id: String? = nil) {
        guard !isGoingOn, id.map(isHeld) ?? true else { return }
        isGoingOn = true; defer { isGoingOn = false }
        var id = id
        while let next = held.first, id != nil || awaited(next) == nil {
            held.removeFirst()
            pass(next)
            if next.prompt.id == id { id = nil }
        }
    }

    private func pass(_ next: Held) {
        var prompt = next.prompt, runs = next.runs, others: [ShellRun] = []
        if let other = next.other {
            others = other.shell.runs.filter { other.runs.contains($0.id) && $0.hasRun && $0.sharing != .never }
            runs.formUnion(shell.add(others, root: folder))
        }
        // One that goes on in the other session is only spoken of here.
        prompt.runs = ShellRun.fitting(shell.next.filter { runs.contains($0.id) } + others.filter { !$0.isOver })
        shell.told(prompt.runs)
        companions[prompt.id] = orphans + prompt.runs.map(\.id); orphans = []
        // The tool is asked again, and says so if nobody is signed in still.
        lacksSignIn = false
        if !phase.isWorking { isSending = true; result = nil }
        pending.append(prompt); echoes.insert(prompt.id)
        show(prompt, phase.isWorking ? .waiting : .sending)
        layOut()
        center.changed(self)
        enqueue { session in if session.isPending(prompt.id), await session.mayWork() { await session.deliver(through: prompt.id) } }
    }

    /// Whether anything may begin in the folder. If the owner has not said if
    /// they trust it, they are asked, and what they sent is back where they
    /// wrote it until then.
    private func mayWork() async -> Bool {
        // A command to all projects does not ask a hundred times. Where nobody
        // has said that they trust the folder, its own settings stay off.
        // The Manager works in a folder of this app.
        guard part == nil, manages == nil, await center.trust(of: folder) == nil else { return true }
        let sent = pending.map { Held(prompt: $0, runs: Set($0.runs.map(\.id))) } + held, text = draft.text, pictures = draft.pictures
        asksTrust = true
        returnPending()
        asked = (sent, text, pictures, draft.text)
        return false
    }

    private func isPending(_ id: String) -> Bool { pending.contains { $0.id == id } }
    /// Whether the tool has not read it yet.
    func isUnread(_ id: String) -> Bool { isPending(id) || isHeld(id) || unconfirmed[id] != nil }
    /// Whether it waits for a command, or for a prompt that does.
    func isHeld(_ id: String) -> Bool { held.contains { $0.prompt.id == id } }

    /// What it waits for. A command that the owner leaves out, or that the tool
    /// was told of as it runs, keeps nobody.
    private func awaited(_ next: Held) -> ShellRun? {
        shell.runs.first { next.runs.contains($0.id) && $0.isAwaited && $0.sharing == .next }
            ?? next.other.flatMap { other in other.shell.runs.first { other.runs.contains($0.id) && $0.isAwaited } }
    }
    func awaited(by promptID: String) -> ShellRun? { held.first { $0.prompt.id == promptID }.flatMap(awaited) }

    /// When the tool reads a prompt that waits for nothing else, in words.
    func reading(of promptID: String) -> String {
        guard phase.isWorking, let prompt = pending.first(where: { $0.id == promptID }) ?? unconfirmed[promptID] else { return "Waits to be read" }
        return waitsForTurn(prompt) ? "Read after this turn" : "Read after this step"
    }

    /// A turn that makes room or reviews takes no words on the way.
    private func waitsForTurn(_ prompt: SessionPrompt) -> Bool {
        let now = lastPromptID.flatMap { timeline[$0] }.map { if case let .prompt(now) = $0.content { now.text } else { "" } } ?? ""
        return prompt.waitsForTurn(provider) || !SessionPrompt.listens(provider, to: now)
    }

    /// Commands that go along with a prompt which waits.
    private var taken: Set<String> { held.reduce(into: []) { $0.formUnion($1.runs) } }
    /// What no tool has heard of, for the next prompt.
    var untold: [ShellRun] { let taken = taken; return shell.untold.filter { !taken.contains($0.id) } }

    enum Queued: Identifiable {
        case command(ShellRun), prompt(TimelineEntry)
        var id: String { switch self { case let .command(run): run.id; case let .prompt(entry): entry.id } }
    }
    /// What has not begun, in the order it was written.
    var queue: [Queued] {
        var commands = shell.waiting, queue: [Queued] = []
        for entry in waiting {
            if let next = held.first(where: { $0.prompt.id == entry.id }) {
                queue += commands.filter { next.runs.contains($0.id) }.map(Queued.command)
                commands.removeAll { next.runs.contains($0.id) }
            }
            queue.append(.prompt(entry))
        }
        return queue + commands.map(Queued.command)
    }

    private func show(_ prompt: SessionPrompt, _ delivery: TimelinePrompt.Delivery) {
        timeline.apply(.entry(TimelineEntry(id: prompt.id, date: Date(),
            content: .prompt(TimelinePrompt(text: prompt.text, attachments: prompt.pictures.count, delivery: delivery)))))
    }

    /// Gives back what the tool does not have yet: all of it, or these. A
    /// session that got nothing is a blank one again, unless it failed.
    private func returnPending(_ ids: [String]? = nil, failure: String? = nil) {
        let returned = (pending + held.map(\.prompt)).filter { ids?.contains($0.id) ?? true }
        if let failure { problem = failure }
        guard !returned.isEmpty else { return }
        for prompt in returned {
            pending.removeAll { $0.id == prompt.id }; held.removeAll { $0.prompt.id == prompt.id }
            if echoes.remove(prompt.id) != nil { timeline.apply(.remove(id: prompt.id)) }
        }
        putBack(returned, because: failure)
        isSending = isSending && isOnItsWay
        if pending.isEmpty { lacksSignIn = false }
        if failure == nil, nativeID == nil, prompts.isEmpty { startedAt = nil }
        layOut()
        center.changed(self)
        // One behind it may have waited only for its turn.
        goOn()
    }

    /// A prompt that failed stays where it stands. What went along with it goes
    /// with the next one, whichever that is.
    private func untold(_ promptID: String) {
        guard let runs = unconfirmed[promptID]?.runs, !runs.isEmpty else { return }
        unconfirmed[promptID]?.runs = []
        takeBack(runs)
    }

    /// What was not sent after all is where it was written again.
    private func putBack(_ prompts: [SessionPrompt], because reason: String? = nil) {
        // What the owner wrote to the Manager in another place goes back there.
        let prompts = managers?.returned(self, prompts, reason) ?? prompts
        draft.putBack(prompts.filter { !ordered.contains($0.id) })
        takeBack(prompts.flatMap(\.runs))
        var last: SessionPrompt?
        for prompt in prompts where ordered.contains(prompt.id) {
            if let hear = returns.removeValue(forKey: prompt.id) { hear(reason) } else { last = prompt }
        }
        if let last { center.fleet?.returned(self, last.text, reason) }
    }

    /// Codex keeps what it was told of, also without the prompt.
    private func takeBack(_ runs: [ShellRun]) {
        orphans += runs.filter { told.contains($0.tellingID) }.map(\.id).filter { !orphans.contains($0) }
        shell.takeBack(runs.filter { !told.contains($0.tellingID) })
    }

    /// Gives the tool what was sent up to and with this prompt. Earlier ones
    /// are still here only after they had to wait for a sign-in.
    private func deliver(through id: String) async {
        do {
            let connection = try await connect()
            do { try await connection.ready() } catch AgentRuntimeError.signedOut { return waitForSignIn() }
            catch { return refuse(through: id, error.localizedDescription) }
            // The owner may have taken it back meanwhile.
            while isPending(id) {
                let next = pending[0], facts = try await facts(for: next, connection)
                guard pending.first?.id == next.id else { continue }
                var prompt = pending.removeFirst()
                prompt.skills = Draft.skills(in: prompt.text, of: commands)
                prompt.facts = facts
                unconfirmed[prompt.id] = prompt
                center.sent(self)
                await connection.send(prompt)
            }
        } catch {
            returnPending(failure: error.localizedDescription)
        }
        // What the tool's side says of it may still be on its way here.
        isSending = isOnItsWay
        center.changed(self)
    }

    /// What the Manager is told together with the owner's words.
    private func facts(for prompt: SessionPrompt, _ connection: any SessionConnection) async throws -> String? {
        guard let managers, needsFacts(prompt) else { return nil }
        isReadingFacts = true; defer { isReadingFacts = false }
        let told = try await managers.told(with: prompt, in: self)
        reads = told.folders
        await connection.read(in: told.folders)
        return told.text
    }

    /// The Manager is asked something, and not the tool itself, as by "/usage".
    private func needsFacts(_ prompt: SessionPrompt) -> Bool {
        prompt.text != ManagerBrief.again && SessionPrompt.listens(provider, to: prompt.text) && !commands.contains { prompt.text == $0.id || prompt.text.hasPrefix($0.id + " ") }
    }

    /// The tool could not start. What was sent stays in the conversation, with
    /// the reason and the way to change it.
    private func refuse(through id: String, _ reason: String) {
        while isPending(id) {
            let prompt = pending.removeFirst()
            echoes.remove(prompt.id)
            if ordered.contains(prompt.id) { problem = reason; giveBack(prompt, reason); continue }
            unconfirmed[prompt.id] = prompt
            show(prompt, .failed(reason))
            untold(prompt.id)
            managers?.refused(self, prompt.id, reason)
        }
        isSending = isOnItsWay
        layOut()
        center.changed(self)
        if isUnsent { seen() }
    }

    /// A command to all projects tries again by itself.
    private func giveBack(_ prompt: SessionPrompt, _ reason: String) {
        timeline.apply(.remove(id: prompt.id))
        putBack([prompt], because: reason)
    }

    // MARK: Signing in

    private func waitForSignIn() {
        guard !pending.isEmpty else { return }
        // Such a command waits for all of its sessions at once.
        guard !pending.allSatisfy({ ordered.contains($0.id) }) else { returnPending(); return center.turnedDown(self) }
        lacksSignIn = true; isSending = false
        for prompt in pending { show(prompt, .waiting) }
        layOut()
        managers?.waitsForSignIn(self)
        center.changed(self)
        center.turnedDown(self)
    }

    /// The owner signed in to the tool: what waited for that goes out.
    func signedIn() {
        let waiting = lacksSignIn ? pending : []
        lacksSignIn = false; isPrepared = false
        enqueue { await $0.connection?.renew() }
        if let last = waiting.last {
            isSending = !phase.isWorking
            for prompt in waiting { show(prompt, .sending) }
            layOut()
            enqueue { session in if session.isPending(last.id) { await session.deliver(through: last.id) } }
        }
        center.changed(self)
    }

    /// Goes back to writing without signing in. What was sent comes back too.
    func postponeSignIn() {
        returnPending()
        lacksSignIn = false
        center.changed(self)
    }

    /// The prompts of the turn that just ended, if nothing came of them.
    private var unanswered: [SessionPrompt] {
        let all = Set(heardBefore.map(\.id))
        var found = Set<String>()
        for entry in timeline.entries.reversed() {
            switch entry.content {
            case .turnEnd, .notice, .shell: continue
            case let .prompt(prompt) where prompt.delivery != .sent: continue
            case .prompt where all.contains(entry.id): found.insert(entry.id)
            // An earlier turn, or work that was done in this one.
            default: return found == all ? heardBefore : []
            }
        }
        return found == all ? heardBefore : []
    }

    /// The first prompt names a session until its tool finds a better title.
    private func nameAfter(_ prompt: SessionPrompt) {
        guard !hasOwnTitle, startedAt == nil else { return }
        title = AgentSessionRecord.displayTitle(prompt.text, fallback: prompt.pictures.isEmpty ? "New session" : "A picture")
    }

    /// The owner's decision about the folder. What they sent goes out now: that
    /// alone, or all that stands there if they changed it since.
    func decideTrust(_ isTrusted: Bool) {
        asksTrust = false
        center.decideTrust(folder, isTrusted)
        if let asked, draft.text == asked.shown {
            draft.text = asked.text; draft.pictures = asked.pictures
            for next in asked.sent { send(next) }
        } else if draft.hasPrompt { sendPrompt() } else { prepare() }
        asked = nil
        center.changed(self)
    }

    /// Goes back to writing without deciding about the folder.
    func postponeTrust() { asksTrust = false; asked = nil; center.changed(self) }

    private func connect() async throws -> any SessionConnection {
        let path = center.executable(of: provider)
        if manages != nil { reads = try await managers?.folders(of: self) ?? [] }
        if let connection {
            guard path != executable, !phase.isWorking, background.isEmpty else {
                if manages != nil { await connection.read(in: reads) }
                return connection
            }
            // The owner chose another executable in Settings.
            self.connection = nil
            listening?.cancel()
            await connection.close()
        }
        let made = try await center.connection(to: await target())
        guard !isClosed else { await made.close(); throw AgentRuntimeError.unavailable("This session was closed.") }
        connection = made; executable = path; useCount = SessionUseCount()
        listening = Task { [weak self] in
            for await update in made.updates { self?.receive(update) }
        }
        return made
    }

    private func target() async -> SessionTarget {
        if let manages {
            return SessionTarget(provider: provider, folder: folder, start: start, settings: settings,
                instructions: ManagerBrief.instructions(isForOne: manages.project != nil, with: provider), reading: reads)
        }
        let told = center.told(in: folder)
        return SessionTarget(provider: provider, folder: folder, start: start, settings: settings,
            isTrusted: await center.trust(of: folder) == true, allowsFullAccess: center.allowsFullAccess, instructions: told.words, folders: told.folders)
    }

    /// Stops what runs, the owner's own command before the tool's work. A prompt
    /// that waited for the command comes back to be sent or changed.
    @discardableResult
    func interrupt() -> Bool {
        let isHolding = !held.isEmpty
        if isHolding { returnPending(held.map(\.prompt.id)) }
        if shell.interrupt() || isHolding { return true }
        guard isWorking || resting != nil else { return false }
        stop()
        return true
    }

    func stop() {
        let rested = resting != nil
        asking = nil
        if part != nil { center.fleet?.stopped(self) }
        center.routines?.forget(self)
        // Who stops it knows how its last turn ended.
        if rested, !isWorking { rest(nil); return center.seen(self) }
        resting = nil
        returnPending()
        guard let connection else { return }
        Task { await connection.stop() }
    }

    /// Whether a prompt that waits can still come back. Codex keeps what it
    /// takes into its turn, until that is stopped.
    func canWithdraw(_ promptID: String) -> Bool {
        if ordered.contains(promptID) { return false }
        if isHeld(promptID) { return true }
        guard let prompt = pending.first(where: { $0.id == promptID }) ?? unconfirmed[promptID] else { return false }
        return provider == .claude || !phase.isWorking || lacksSignIn || waitsForTurn(prompt)
    }
    var canWithdraw: Bool { waiting.contains { canWithdraw($0.id) } }

    /// Takes back all that waits, to change it, as the up arrow does in Claude
    /// Code. Returns whether there was any.
    func withdrawAll() -> Bool {
        let ids = waiting.map(\.id).filter(canWithdraw), given = ids.compactMap { unconfirmed[$0] }
        if ids.contains(where: { isPending($0) || isHeld($0) }) { returnPending(ids) }
        guard let connection, !given.isEmpty else { return !ids.isEmpty }
        Task {
            // The last one first: each stands before the others at once, and the
            // tool reads none without those that were written before it.
            for prompt in given.reversed() where withdrawing.insert(prompt.id).inserted {
                if await !connection.withdraw(prompt.id) { withdrawing.remove(prompt.id) }
            }
        }
        return true
    }

    /// Takes back a prompt that waits, to change it.
    func withdraw(_ promptID: String) {
        if isPending(promptID) || isHeld(promptID) { return returnPending([promptID]) }
        guard let connection, unconfirmed[promptID] != nil, withdrawing.insert(promptID).inserted else { return }
        Task {
            // The tool's side brings it back.
            if await connection.withdraw(promptID) { return }
            withdrawing.remove(promptID)
            // Codex cannot give one back once it has taken it into its turn.
            problem = provider == .codex && unconfirmed[promptID] != nil
                ? "Codex has it already and reads it after its current step. If you stop Codex before that, the text comes back." : "It was already read."
        }
    }

    /// Puts a prompt that never arrived back into the composer.
    func takeBack(_ promptID: String) {
        guard case let .prompt(prompt)? = timeline[promptID]?.content, case .failed = prompt.delivery else { return }
        putBack([unconfirmed.removeValue(forKey: promptID) ?? SessionPrompt(text: prompt.text)])
        timeline.apply(.remove(id: promptID))
        layOut()
    }

    /// Takes a prompt that never arrived out of the conversation: the same words
    /// are sent once more.
    func forget(_ promptID: String) {
        guard case let .prompt(prompt)? = timeline[promptID]?.content, case .failed = prompt.delivery else { return }
        unconfirmed[promptID] = nil
        timeline.apply(.remove(id: promptID))
        layOut()
    }

    func answer(_ request: SessionRequest, _ answer: SessionAnswer) {
        guard let connection, answering.insert(request.id).inserted else { return }
        Task {
            defer { answering.remove(request.id) }
            do {
                try await connection.answer(request.id, answer)
                center.answered(self, request, answer)
            } catch { problem = "The answer did not arrive. " + error.localizedDescription }
        }
    }

    /// Codex writes a plan and ends its turn. Saying yes to it is a choice of
    /// how freely it works, and then a prompt like any other.
    func startPlan(_ level: PermissionLevel) {
        var next = settings; next.level = level
        change(next)
        send(text: "Implement the plan.")
    }

    func change(_ next: SessionSettings) {
        guard next != settings else { return }
        let old = settings
        settings = next
        center.remember(next, for: self)
        guard connection != nil else { return }
        enqueue { session in
            do { try await session.connection?.change(next) } catch {
                // Only what was refused goes back.
                if session.settings == next { session.settings = old }
                session.problem = error.localizedDescription
            }
        }
    }

    func setLevel(_ level: PermissionLevel) { var next = settings; next.level = level; change(next) }

    /// The next everyday level, for one key.
    func nextLevel() {
        let levels = PermissionLevel.everyday
        setLevel(levels[((levels.firstIndex(of: settings.level) ?? -1) + 1) % levels.count])
    }

    func rename(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != title else { return }
        let old = title
        title = name; hasOwnTitle = true
        center.changed(self)
        // What a conversation with the Manager is called is known only here.
        guard manages == nil, let nativeID else { return }
        enqueue { session in
            do {
                if session.provider == .codex { try await session.center.hub().rename(nativeID, name) }
                else { try await session.connect().rename(name) }
            } catch { session.title = old; session.problem = "The name could not be changed. " + error.localizedDescription }
        }
    }

    func stopBackground(_ taskID: String) {
        Task { do { try await connection?.stopBackground(taskID) } catch { problem = error.localizedDescription } }
    }

    /// Settings that apply to every session changed.
    func apply(fullAccess: Bool) {
        if !fullAccess, settings.level == .full { settings.level = .ask }
        Task { await connection?.allow(fullAccess: fullAccess, trust: await center.trust(of: folder) == true) }
    }

    /// Ends the connection. The session stays with its tool, and what the tool
    /// has not read is back in the draft.
    func close() async {
        isClosed = true; resting = nil
        returnPending()
        await shell.end()
        await connection?.close()
        await listening?.value
        flushing?.cancel()
        flush()
        isSending = false
        center.closed(self)
    }

    /// What the owner does is carried out in the order they did it.
    private func enqueue(_ work: @escaping @MainActor (LiveSession) async -> Void) {
        let before = line
        line = Task { [weak self] in
            await before?.value
            guard let self else { return }
            await work(self)
        }
    }

    // MARK: What it reports

    /// How long new text is gathered before it shows.
    static let pause = Duration.milliseconds(45)

    func receive(_ update: SessionUpdate) {
        buffer.append(update)
        switch update {
        case .text, .entry, .read, .remove, .context, .limits, .plan:
            // Text streams in many small pieces; drawing each one is waste. And
            // what is taken away stands somewhere else in the next moment.
            guard flushing == nil else { return }
            let pause = isOnScreen ? Self.pause : center.pause
            flushing = Task { [weak self] in
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        default: flush()
        }
    }

    private func flush() {
        flushing = nil
        guard !buffer.isEmpty else { return }
        let updates = buffer; buffer = []
        let before = (activity, waitingFor, title, nativeID, run)
        var isChanged = false
        for update in updates {
            let update = divided(update)
            // From here on the tool's side says where a prompt belongs.
            if let id = update.newEntry?.id, echoes.contains(id) { timeline.putLast(echoes); echoes.remove(id) }
            if timeline.apply(update) {
                isChanged = true; note(update)
                if update == .cleared {
                    let taken = taken
                    shell.clear { taken.contains($0.id) }; showRuns()
                    for prompt in pending { show(prompt, .waiting) }
                }
                continue
            }
            switch update {
            case let .request(request):
                requests.removeAll { $0.id == request.id }
                requests.append(request)
            case let .requestGone(id): requests.removeAll { $0.id == id }
            case let .phase(next):
                if phase != next { phase = next }
                if !next.isWorking { heardBefore = [] }
                // What is on its way to the tool begins the next turn, so this is no
                // rest, also when the tool has it and has not read it yet.
                if isOnItsWay, !lacksSignIn { isSending = true }
            case let .plan(items): plan = items
            case let .background(tasks): if background != tasks { background = tasks }
            case let .identity(native): identify(native)
            // The Manager's tool sees the facts first, and would name it after them.
            case let .title(name): if manages == nil { title = AgentSessionRecord.displayTitle(name, fallback: title); hasOwnTitle = true }
            case let .model(name): toolModel = name
            case let .effort(name): toolEffort = name
            case let .level(level): if settings.level != level { settings.level = level }
            // The rest of what a tool can do has no use there.
            case let .commands(list): commands = manages == nil ? list : list.filter { ["compact", "context", "usage"].contains($0.name) }
            case let .models(list): center.offered(list, by: provider)
            case let .context(use): context = use
            case let .used(report): counted = useCount.add(report, to: use ?? SessionUse(), isCopy: origin != nil)
            case let .limits(list): center.limited(list, provider)
            case let .returned(prompts):
                // It leaves the conversation and stands in the line in the same
                // moment, whoever looks.
                for prompt in prompts { unconfirmed[prompt.id] = nil; withdrawing.remove(prompt.id) }
                isChanged = true
                // The Manager gives one back only where the owner wanted it so.
                putBack(prompts, because: manages == nil ? "\(provider.displayName) did not take it." : nil)
            case let .signedOut(prompts):
                for prompt in prompts { unconfirmed[prompt.id] = nil }
                isChanged = true
                // Nothing goes out twice by itself. What the tool did nothing
                // for is where it was written, for the owner to send again.
                let back = unanswered + prompts
                heardBefore = []
                managers?.waitsForSignIn(self)
                putBack(back)
                // Such a command waits for all of its sessions at once.
                let isOrdered = part != nil && back.allSatisfy { ordered.contains($0.id) }
                hasPromptBack = !isOrdered && (!back.isEmpty || (lacksSignIn && hasPromptBack))
                lacksSignIn = !isOrdered
                center.brokeOff(self)
            case let .told(ids): told.formUnion(ids)
            case let .closed(message):
                timeline.settle(); isChanged = true
                requests = []; background = []; isPrepared = false
                if let message { problem = message }
            default: break
            }
        }
        // It works on it now, or nothing waits for that any more, even if the tool
        // is still starting.
        if isSending, !isOnItsWay { isSending = false }
        if isChanged {
            // What it has not mentioned yet comes after all that it has.
            timeline.putLast(echoes)
            layOut()
        }
        if !phase.isWorking, planSize != nil { planSize = nil }
        if !phase.isWorking, let counted { center.count(counted, of: self) }
        // Now it is known what follows, before the lists say how it ended.
        if let end = ended, !phase.isWorking {
            ended = nil
            if pending.isEmpty, !isOnItsWay { center.finished(self, end) }
            if part != nil { center.fleet?.ended(self, end) }
        }
        let over = turns; turns = []
        for turn in over { managers?.ended(self, Turn(end: turn.end, heard: turn.heard, answer: answer(before: turn.id))) }
        if before != (activity, waitingFor, title, nativeID, run) { center.changed(self) }
        if isUnsent { seen() }
    }

    private func note(_ update: SessionUpdate) {
        guard let entry = update.newEntry else { return }
        switch entry.content {
        case let .prompt(prompt):
            if prompt.delivery == .sent, let given = unconfirmed.removeValue(forKey: entry.id) { heard.append(given) }
            if prompt.delivery == .sent, ordered.contains(entry.id), !hasReadOrder { hasReadOrder = true; center.fleet?.arrived(self) }
            if case let .failed(reason) = prompt.delivery {
                if ordered.contains(entry.id), let given = unconfirmed.removeValue(forKey: entry.id) { giveBack(given, reason) } else { untold(entry.id) }
                managers?.refused(self, entry.id, reason)
            }
        case let .turnEnd(end):
            if manages != nil { turns.append((entry.id, end, heard)) }
            heardBefore = heard; heard = []; returns = [:]
            result = Result(outcome: end.outcome, date: entry.date ?? Date())
            ended = end
            changeCount += 1
            seen()
        case let .step(step): if step.kind == .edit, step.status == .succeeded { changeCount += 1 }
        default: break
        }
    }

    // MARK: What the Manager writes

    /// What the owner reads of it is without the plan: that is for the app. And
    /// files in the projects have short names, because it looks into many.
    private func divided(_ update: SessionUpdate) -> SessionUpdate {
        guard manages != nil else { return update }
        switch update {
        case let .entry(entry):
            if case let .answer(text) = entry.content { grows(entry.isStreaming ? ManagerAnswer(text, isStreaming: true).planned : nil) }
            return .entry(divided(entry))
        case let .text(id, text):
            guard let before = written[id], var entry = timeline[id] else { return update }
            let all = before + text, answer = ManagerAnswer(all, isStreaming: true)
            written[id] = all
            entry.content = .answer(answer.shown)
            grows(answer.planned)
            return .entry(entry)
        default: return update
        }
    }

    private func grows(_ size: Int?) { if planSize != size { planSize = size } }

    private func divided(_ past: SessionTimeline) -> SessionTimeline {
        manages == nil ? past : SessionTimeline(past.entries.map(divided), hasEarlier: past.hasEarlier)
    }

    private func divided(_ entry: TimelineEntry) -> TimelineEntry {
        var entry = entry
        switch entry.content {
        case let .answer(text):
            written[entry.id] = text
            entry.content = .answer(ManagerAnswer(text, isStreaming: entry.isStreaming).shown)
        case var .step(step):
            step.subject = ManagerCenter.short(step, in: reads)
            entry.content = .step(step)
        default: break
        }
        return entry
    }

    /// The last words of the turn that ended there, and the last plan in it.
    private func answer(before id: String) -> ManagerAnswer {
        var shown: String?, plan: String?
        for entry in timeline.before(id).entries.reversed() {
            if case .turnEnd = entry.content { break }
            guard case let .answer(text) = entry.content else { continue }
            let whole = ManagerAnswer(written[entry.id] ?? text)
            plan = plan ?? whole.plan
            if shown == nil, !whole.shown.isEmpty { shown = whole.shown }
        }
        return ManagerAnswer(shown: shown ?? "", plan: plan)
    }

    private func identify(_ native: String) {
        guard nativeID != native else { return }
        nativeID = native; start = .resume(native)
        // `/clear` goes on under a new ID, and a new session gets its first.
        if history == .none { history = .loaded }
        center.identified(self)
    }

    private func layOut() {
        var next = layout.rows(of: &timeline)
        if manages != nil {
            // The app asked this, and not the owner.
            next.waiting.removeAll { if case let .prompt(prompt) = $0.content { prompt.text == ManagerBrief.again } else { false } }
            for index in next.rows.indices {
                guard case let .prompt(prompt) = next.rows[index].content, prompt.text == ManagerBrief.again else { continue }
                next.rows[index].content = .notice(TimelineNotice("The plan could not be read, so the Manager was asked once to write it again."))
            }
        }
        if rows != next.rows { rows = next.rows }
        let step = runningStep
        if currentStep != step { currentStep = step }
        let waits = next.waiting + held.map { TimelineEntry(id: $0.prompt.id, content: .prompt(TimelinePrompt(text: $0.prompt.text, attachments: $0.prompt.pictures.count, delivery: .waiting))) }
        if waiting != waits { waiting = waits }
        if hasEarlier != timeline.hasEarlier { hasEarlier = timeline.hasEarlier }
    }

    /// A result the owner looks at is no news.
    func seen() {
        guard isOnScreen, NSApp?.isActive == true else { return }
        center.seen(self)
    }
}
