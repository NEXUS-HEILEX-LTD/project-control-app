import Foundation
import Observation
import ProjectControlCore

/// The conversations with the Manager: one for all projects, and one for each
/// of them. Every one is a session of Claude Code or Codex that can look into
/// the projects and change nothing. What the owner says to the Manager, on any
/// page, is the next message in one of them. What it wants to have done comes
/// out as a plan, which `FleetCenter` carries out.
@MainActor @Observable
final class ManagerCenter {
    /// What went along with one message.
    struct Told {
        let brief: FleetBrief
        let left: [FleetPlan.Left]
        /// Exactly what the tool got beside the owner's words.
        let text: String
        let date: Date
        /// The words that the answer is about, where the app asks once more.
        var words: String?
    }

    /// Those that are open here, the newest first.
    private(set) var sessions: [LiveSession] = []
    private(set) var conversations: [ManagerConversation] = []
    /// The one that each page shows.
    private var shown: [ProjectID?: String] = [:]
    /// What was told last, by conversation.
    private(set) var last: [String: Told] = [:]
    /// By message, until its answer is there.
    @ObservationIgnored private var told: [String: Told] = [:]
    /// Messages that the owner took back on the page where they wrote them.
    @ObservationIgnored private var takenBack: Set<String> = []
    /// Messages from other pages that wait behind one that the owner stops there.
    /// A stop brings back all that waits, but these were not meant.
    @ObservationIgnored private var behind: Set<String> = []
    /// Those of them that came back, until the stopped one is over.
    @ObservationIgnored private var goOut: [String] = []
    /// New conversations that go on from one that cannot, and are told what was
    /// said there.
    @ObservationIgnored private var heirs: Set<String> = []
    /// Those that their tool does not have any more.
    @ObservationIgnored private var lost: Set<String> = []
    /// Those in which something came that the owner has not looked at.
    private var unseen: Set<String> = []
    @ObservationIgnored private unowned let fleet: FleetCenter
    private var center: CommandCenter { fleet.center }
    var model: PortfolioModel { fleet.model }
    private var workspace: WorkspaceModel { fleet.model.workspace }

    /// Quiet ones that stay open, so that they are there at once.
    private static let keptSessions = 6
    /// A larger command has a panel to say what is done.
    private static let saidPieces = 12

    init(_ fleet: FleetCenter) { self.fleet = fleet }

    subscript(id: String) -> ManagerConversation? { conversations.first { $0.id == id } }
    subscript(session: LiveSession) -> ManagerConversation? { session.manages.flatMap { self[$0.conversation] } }
    func session(_ id: String) -> LiveSession? { sessions.first { $0.manages?.conversation == id } }
    /// Those in which something was said, the last one first.
    func earlier(about project: ProjectID?) -> [ManagerConversation] {
        conversations.filter { $0.project == project && $0.session != nil }.sorted { $0.usedAt > $1.usedAt }
    }
    var isWorking: Bool { sessions.contains(where: \.isWorking) }

    /// What the sidebar shows beside the Manager of all projects.
    var sign: AgentSessionActivity? {
        let own = sessions.filter { $0.manages?.project == nil }, orders = fleet.orders.filter { $0.project == nil }
        if own.contains(where: \.needsOwner) || orders.contains(where: { $0.step == .planned && $0.plan?.isAnswer == false }) { return .needsAnswer }
        if own.contains(where: \.isWorking) { return .working }
        if orders.contains(where: { if case .failed = $0.step { true } else { false } }) { return .failed }
        return conversations.contains { $0.project == nil && unseen.contains($0.id) } ? .finished : nil
    }

    // MARK: Which conversation

    /// The one that a page shows, if it is open.
    func current(about project: ProjectID?) -> LiveSession? { shown[project].flatMap(session) }

    /// What a page opens with: the one it showed, the one that was used last, or
    /// a new one.
    @discardableResult
    func show(about project: ProjectID?) -> LiveSession {
        if let known = shown[project].flatMap({ self[$0] }) { return open(known) }
        // What was written in a new one before the app ended is there again.
        if let last = earlier(about: project).first, center.choices.drafts[Self.key(project)] == nil { return open(last) }
        return begin(about: project, isHeir: true)
    }

    @discardableResult
    func open(_ conversation: ManagerConversation) -> LiveSession {
        shown[conversation.project] = conversation.id
        if let known = session(conversation.id) { return known }
        let provider = conversation.provider
        let session = LiveSession(center: center, provider: provider, folder: (try? workspace.madePlanningFolder()) ?? workspace.planningFolder.path,
            start: conversation.session.map { .resume($0) } ?? .new, settings: SessionSettings(model: fleet.settings.managerModels[provider.rawValue]),
            title: conversation.title.isEmpty ? nil : conversation.title, manages: .init(conversation: conversation.id, project: conversation.project))
        // Of several that have not begun, the first one has what was written.
        let hasDraft = conversation.session != nil || !sessions.contains { $0.isBlank && $0.manages?.project == conversation.project }
        if hasDraft { session.draft.text = session.draftKey.flatMap { center.choices.drafts[$0] } ?? "" }
        sessions.insert(session, at: 0)
        letGoOfQuiet()
        return session
    }

    /// Begins a new one. The others stay, and can be opened again. `isHeir`: it
    /// goes on from the one before.
    @discardableResult
    func begin(about project: ProjectID?, with provider: AgentProvider? = nil, isHeir: Bool = false) -> LiveSession {
        let provider = provider ?? fleet.thinker, before = current(about: project)
        if let before, before.isBlank, before.provider == provider { return before }
        let conversation = ManagerConversation(project: project, provider: provider), blank = sessions.filter { $0.isBlank && $0.manages?.project == project }
        conversations.insert(conversation, at: 0)
        if isHeir { heirs.insert(conversation.id) }
        let session = open(conversation)
        // What is being written goes along, and one in which nothing was said has
        // no use any more.
        for old in blank + (before.map { $0.isBlank ? [] : [$0] } ?? []) { session.draft.take(over: old.draft) }
        for old in blank { forget(old) }
        return session
    }

    /// The owner chooses which tool the Manager thinks with. The other one does
    /// not know what was said, so a new conversation goes on from the last one.
    func use(_ tool: AgentProvider, about project: ProjectID?) {
        fleet.change { $0.manager = tool }
        if current(about: project)?.provider != tool { begin(about: project, with: tool, isHeir: true) }
    }

    /// A new one that is told what was said before it.
    func isHeir(_ session: LiveSession) -> Bool {
        session.manages.map { heirs.contains($0.conversation) && !center.choices.fleet.talks(about: $0.project).isEmpty } ?? false
    }

    /// Sends what stands in the line of a conversation. Where its tool does not
    /// have it any more, it goes on in a new one.
    func send(_ session: LiveSession, _ timing: SessionPrompt.Timing) {
        guard center.isOn, isLost(session) else { return session.send(timing) }
        begin(about: session.manages?.project, with: fleet.isUsable(session.provider) ? session.provider : nil, isHeir: true).send(timing)
    }

    /// Words that only start a plan are for the app.
    func starts(_ words: String, in session: LiveSession) -> Bool {
        session.manages.map { fleet.starts(with: words, about: $0.project, in: $0.conversation) } ?? false
    }

    /// The owner looks at it, or has read its answer somewhere else.
    func seen(_ session: LiveSession) {
        guard let id = session.manages?.conversation else { return }
        saw(id)
        fleet.seenAnswers(in: id)
    }
    func saw(_ id: String) { if unseen.contains(id) { unseen.remove(id) } }

    /// A model that was chosen in Settings counts for what is open as well.
    func apply(_ settings: Mission.Settings) {
        for session in sessions where session.settings.model != settings.managerModels[session.provider.rawValue] {
            var next = session.settings
            next.model = settings.managerModels[session.provider.rawValue]; next.effort = nil
            session.change(next)
        }
    }

    /// The one that the owner's words from another page go to. It is a new one
    /// where the last one cannot go on: its tool is not the one to ask now, or
    /// does not have it any more.
    func next(about project: ProjectID?) -> LiveSession {
        let session = show(about: project)
        guard session.provider == fleet.thinker, !isLost(session) else { return begin(about: project, isHeir: true) }
        return session
    }

    private func isLost(_ session: LiveSession) -> Bool {
        if session.manages.map({ lost.contains($0.conversation) }) == true { return true }
        guard session.provider == .claude, session.madeAt == nil, session.result == nil, !session.isWorking, let native = session.nativeID else { return false }
        return ClaudeTranscript.file(sessionID: native, home: center.claudeHome) == nil
    }

    /// One in which nothing was ever said.
    private func forget(_ session: LiveSession) {
        guard let id = session.manages?.conversation else { return }
        conversations.removeAll { $0.id == id }
        release(session)
    }

    private func release(_ session: LiveSession) {
        center.keepDraft(of: session)
        sessions.removeAll { $0 === session }
        Task { await session.close() }
    }

    private func letGoOfQuiet() {
        let quiet = sessions.dropFirst().filter { !$0.isBusy && !$0.needsOwner && !$0.isOnScreen && $0.draft.isEmpty && $0.manages?.conversation != shown[$0.manages?.project] }
        for old in quiet.dropFirst(Self.keptSessions) { release(old) }
    }

    // MARK: What is stored

    func load(_ stored: [ManagerConversation]) {
        conversations = stored; sessions = []; shown = [:]; told = [:]; last = [:]; takenBack = []; behind = []; goOut = []; heirs = []; lost = []; unseen = []
        for conversation in stored where conversation.plan != nil {
            change(conversation.id) {
                $0.plan = nil
                $0.say(.init(.note, "Project Control was closed before this plan was started. Say “start it” to get it again.", told: "The app was closed before your last plan was started. The owner does not see it any more."))
            }
        }
    }

    private func change(_ id: String, _ edit: (inout ManagerConversation) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        var next = conversations[index]
        edit(&next)
        guard next != conversations[index] else { return }
        conversations[index] = next
        fleet.saveSoon()
    }

    /// The owner may have called it something else.
    func changed(_ session: LiveSession) {
        if let id = session.manages?.conversation, self[id]?.session != nil { change(id) { $0.title = session.title } }
    }

    /// Its tool has given it a name, under which it is found again.
    func identified(_ session: LiveSession, as native: String) {
        guard let scope = session.manages else { return }
        change(scope.conversation) { $0.session = native; $0.title = session.title }
        // From now on its draft is kept under its own name.
        let key = Self.key(scope.project)
        if center.choices.drafts[key] != nil { center.update { $0.keepDraft("", for: key) } }
        fleet.save()
    }

    /// What the page of a conversation is called: for the draft of one that has
    /// not begun, and for a notification that opens it.
    static func key(_ project: ProjectID?) -> String { "manager" + (project.map { "/" + $0.rawValue } ?? "") }

    /// What the Manager of one project uses is counted with that project.
    func count(_ use: SessionUse, of session: LiveSession) {
        guard let scope = session.manages, let known = self[session], known.use != use else { return }
        change(scope.conversation) { $0.use = use }
        guard let project = scope.project else { return }
        let id = CountedUse.manager(of: project), new = use.since(known.use ?? SessionUse())
        center.update { $0.count(CountedUse(($0.uses[id]?.use ?? SessionUse()) + new, provider: session.provider, project: project, title: "The Manager"), of: id) }
    }

    // MARK: What it is told

    /// Where the owner's words are remembered for the up arrow.
    func place(of session: LiveSession) -> String { session.manages?.project.flatMap(fleet.folder) ?? "" }

    /// Where it may read, by the names that the system itself uses.
    func folders(of session: LiveSession) async throws -> [String] { try await fleet.reads(about: session.manages?.project) }

    /// How everything stands, for the message that goes out now.
    func told(with prompt: SessionPrompt, in session: LiveSession) async throws -> (text: String, folders: [String]) {
        guard let scope = session.manages, let conversation = self[session] else { throw AgentRuntimeError.unavailable("This conversation was closed.") }
        let isFirst = session.nativeID == nil
        let (brief, left, strangers) = try await fleet.brief(about: scope.project, bytes: isFirst ? FleetBrief.maximumBytes : FleetBrief.laterBytes)
        let text = brief.facts(news: conversation.news, after: isFirst && heirs.contains(scope.conversation) ? center.choices.fleet.talks(about: scope.project) : [])
        let told = Told(brief: brief, left: left, text: text, date: Date())
        self.told[prompt.id] = told; last[scope.conversation] = told
        fleet.told(prompt.id, whatWasTold(in: session) ?? text)
        change(scope.conversation) { conversation in conversation.strangers += strangers.filter { !conversation.strangers.contains($0) } }
        return (text, brief.reads)
    }

    /// Everything that the Manager was told with the last message, and once at
    /// the beginning, for the owner to read.
    func whatWasTold(in session: LiveSession) -> String? {
        guard let scope = session.manages, let told = last[scope.conversation] else { return nil }
        return ManagerBrief.instructions(isForOne: scope.project != nil, with: session.provider) + "\n\n" + told.text
    }

    // MARK: What becomes of a message

    /// The tool has not read these, and nothing sends them again by itself. What
    /// the owner wrote on another page goes back there. Returns the others.
    func returned(_ session: LiveSession, _ prompts: [SessionPrompt], _ reason: String?) -> [SessionPrompt] {
        prompts.filter { prompt in
            told[prompt.id] = nil
            if takenBack.remove(prompt.id) != nil { return false }
            if behind.remove(prompt.id) != nil, reason == nil { goOut.append(prompt.id); goOn(session); return false }
            if prompt.text == ManagerBrief.again { fleet.failed([prompt.id], reason ?? "The Manager was stopped before its plan could be read. Send the command once more."); return false }
            return !fleet.returned(prompt.id, reason, staysHere: session.isOnScreen)
        }
    }

    /// The tool did not take it. It stands in the conversation with the reason.
    func refused(_ session: LiveSession, _ message: String, _ reason: String) {
        // Whatever else went wrong, it goes on in the same conversation.
        if let id = session.manages?.conversation, Self.isGone(reason) { lost.insert(id) }
        fleet.failed([message], reason)
    }

    /// Whether a tool says that it does not have the conversation any more.
    static func isGone(_ reason: String) -> Bool {
        ["no longer has this session", "no conversation found", "no rollout found", "thread not found"].contains { reason.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// Nobody is signed in to the tool.
    func waitsForSignIn(_ session: LiveSession) { if let id = session.manages?.conversation { fleet.waitsForSignIn(in: id, session.provider) } }

    /// The owner takes back what they sent from another page, or stops the work
    /// on it. Its words are there again already.
    func takeBack(_ message: String, in conversation: String) {
        guard let session = session(conversation) else { return }
        if session.isUnread(message) {
            takenBack.insert(message)
            session.withdraw(message)
        } else if session.isWorking, session.lastPromptID == message {
            // The answer may be faster than the stop.
            takenBack.insert(message)
            behind = Set(fleet.thinking(in: conversation)).subtracting([message])
            session.stop()
        }
    }

    /// What waited behind a message that the owner stopped goes out once more, as
    /// soon as that one is over.
    private func goOn(_ session: LiveSession) {
        guard !goOut.isEmpty, !session.isWorking else { return }
        let messages = goOut
        goOut = []
        Task { fleet.sayAgain(messages) }
    }

    /// A turn is over.
    func ended(_ session: LiveSession, _ turn: LiveSession.Turn) {
        guard let scope = session.manages else { return }
        let messages = turn.heard.map(\.id), isTakenBack = !messages.isEmpty && messages.allSatisfy(takenBack.contains)
        takenBack.subtract(messages)
        fleet.saidMore(in: scope.conversation, than: messages)
        let known = messages.compactMap { told.removeValue(forKey: $0) }.last
        if let known { change(scope.conversation) { $0.usedAt = max($0.usedAt, known.date) } }
        guard !isTakenBack else { behind = []; return goOn(session) }
        if session.isOnScreen { seen(session) } else if turn.end.outcome != .stopped, !messages.isEmpty { unseen.insert(scope.conversation) }
        let words = known?.words ?? turn.heard.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        switch turn.end.outcome {
        case .stopped: fleet.stopped(messages)
        case .failed: fleet.failed(messages, turn.end.message ?? "The Manager did not answer. Try again.")
        case .finished:
            guard let known else {
                // It was told nothing, as with "/usage", so it can have planned nothing.
                return fleet.answered(messages, FleetPlan(command: words, project: scope.project, answer: turn.answer.shown), nil, in: scope)
            }
            do { fleet.answered(messages, try FleetPlan(turn.answer, command: words, brief: known.brief), known, in: scope) } catch {
                // Once, and only while the answer is still the last one.
                guard known.words == nil, session.waiting.isEmpty else { return give(up: messages, error, scope) }
                let again = SessionPrompt(text: ManagerBrief.again)
                var once = known; once.words = words
                told[again.id] = once
                fleet.follow(messages, with: again.id)
                session.give(again)
            }
        }
    }

    private func give(up messages: [String], _ error: any Error, _ scope: LiveSession.Managing) {
        fleet.failed(messages, error.localizedDescription)
        say(.init(.note, "The plan at the end of this answer cannot be read, so nothing is started. Say it once more in other words.", told: "The app could not read your last plan, also not the second time. Nothing was started."), in: scope.conversation)
    }

    // MARK: What the app says there

    func say(_ line: ManagerConversation.Line, in id: String?) {
        guard let id, self[id] != nil else { return }
        change(id) { $0.say(line) }
        session(id)?.say(line)
    }

    /// Whether a plan waits there for the owner.
    func waits(_ id: String, plan: String?) { change(id) { $0.plan = plan } }

    /// What became of the parts of a command, by the reports of its sessions.
    func report(_ next: Mission, after before: Mission) {
        guard let id = next.conversation, self[id] != nil else { return }
        for item in next.items where before[item.id].map({ $0.state != item.state }) == true {
            guard let line = line(for: item, in: next) else { continue }
            say(line, in: id)
        }
        guard next.isOver, !before.isOver, next.items.count > 1 else { return }
        say(.init(.over, "Your command is over: \(next.summary).", told: "The last command is over: \(next.summary.replacingOccurrences(of: "needs you", with: "needs the owner").replacingOccurrences(of: "need you", with: "need the owner")).", mission: next.id), in: id)
    }

    private func line(for item: Mission.Item, in mission: Mission) -> ManagerConversation.Line? {
        let hasPieces = mission.items.contains { $0.project == item.project && $0.id != item.id }
        let name = ApplicationVisibleText.shown(mission.project != nil ? "“\(item.title)”" : item.name + (hasPieces ? ", “\(item.title)”," : ""))
        let words = item.words.isEmpty ? "" : ": " + item.words
        func line(_ kind: ManagerConversation.Line.Kind, _ verb: String, _ told: String? = nil) -> ManagerConversation.Line {
            .init(kind, "\(name) \(verb)\(words)", told: told.map { "\(name) \($0)\(words)" }, mission: mission.id, piece: item.id)
        }
        return switch item.state {
        case .done: mission.items.count > Self.saidPieces ? nil : line(.done, "is done")
        case .needsOwner: line(.needsOwner, "needs you", "needs the owner")
        case .failed: line(.failed, "failed")
        case .waiting, .working, .stopped: nil
        }
    }

    // MARK: The end

    /// The app ends, or runs the tools no more.
    func interrupted() {
        for session in sessions where session.isWorking {
            guard let id = session.manages?.conversation, let message = session.lastPromptID, !session.isUnread(message) else { continue }
            say(.init(id: "closed-" + message, .note, "This was broken off before the Manager had answered. Say “go on” to let it.", told: "The app was closed before you had answered."), in: id)
        }
    }
    func letGo() { sessions = [] }

    // MARK: Names

    /// "atlas/README.md" instead of the whole path, because it looks into many
    /// folders.
    nonisolated static func short(_ step: TimelineStep, in folders: [String]) -> String {
        func short(_ path: String) -> String {
            guard let folder = folders.filter({ path == $0 || path.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return path }
            return URL(fileURLWithPath: folder).lastPathComponent + path.dropFirst(folder.count)
        }
        switch step.kind {
        case .read: return short(step.subject)
        case .search:
            guard let place = step.subject.range(of: " in /", options: .backwards) else { return step.subject }
            return step.subject[..<place.lowerBound] + " in " + short(String(step.subject[place.lowerBound...].dropFirst(4)))
        default: return step.subject
        }
    }

    /// What the projects are called, to find them in an answer.
    var names: [(id: ProjectID, name: String)] { fleet.model.sessions.today.projects.map { ($0.id, fleet.model.projectName($0.id)) } }
}
