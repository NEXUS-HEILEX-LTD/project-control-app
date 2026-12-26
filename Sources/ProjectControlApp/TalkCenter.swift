import Foundation
import Observation
import ProjectControlCore

/// What sessions say to this app at the end of an answer: something worth
/// remembering about their project, what could be done next, and questions to
/// another project. Nothing of it goes anywhere without the owner, unless they
/// said so once and for all.
@MainActor @Observable
final class TalkCenter {
    /// Oldest first.
    private(set) var talks: [ProjectTalk] = []
    private(set) var steps: [ProjectStep] = []
    /// Why the last step could not begin.
    var stepProblems: [ProjectID: String] = [:]
    /// Sessions that look at a project to say what comes next, by their own ID.
    private var lookers: [String: ProjectID] = [:]

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored let workspace: WorkspaceModel
    /// When a question went out without a click, for each pair of projects.
    @ObservationIgnored private var passed: [String: [Date]] = [:]
    /// Who answered a session's last question to a project: the next one goes
    /// there too.
    @ObservationIgnored private var answerers: [String: String] = [:]

    /// So many in an hour go from one project to another by themselves. More
    /// wait for the owner: two sessions could talk to each other for ever.
    static let mostByThemselves = 5

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        center.talks = self
        let before = workspace.activated
        workspace.activated = { [weak self] in before(); self?.load() }
    }

    // MARK: What is stored

    private func load() {
        talks = center.choices.talks; steps = center.choices.steps
        // A session that was to answer has ended with the app, unless it goes on
        // when its plan opens.
        for talk in talks where talk.stage == .sent && !center.choices.rests.contains(where: { $0.id == talk.answerer }) {
            change(talk.id) { $0.stage = .asked; $0.answerer = nil; $0.problem = "Project Control was closed before an answer came." }
        }
    }

    private func keep() { center.update { $0.talks = talks; $0.steps = steps }; model.sessions.rebuildSoon() }

    subscript(_ id: String) -> ProjectTalk? { talks.first { $0.id == id } }

    private func change(_ id: String, _ change: (inout ProjectTalk) -> Void) {
        guard let index = talks.firstIndex(where: { $0.id == id }) else { return }
        let before = talks[index]
        change(&talks[index])
        if talks[index] != before { keep() }
    }

    /// Those that wait for the owner. `project`: that asks or is asked.
    func waiting(in project: ProjectID? = nil) -> [ProjectTalk] { talks.filter { $0.stage != .sent && isOf(project, $0) } }
    /// Those that a session is at.
    func underway(in project: ProjectID? = nil) -> [ProjectTalk] { talks.filter { $0.stage == .sent && isOf(project, $0) } }
    private func isOf(_ project: ProjectID?, _ talk: ProjectTalk) -> Bool { project == nil || talk.from == project || talk.to == project }

    /// How the other project is called.
    func name(_ talk: ProjectTalk) -> String { talk.to.map(model.projectName) ?? ApplicationVisibleText.shown(talk.name) }

    // MARK: What a session says

    /// Its turn is over, and this app watched it.
    func finished(_ session: LiveSession, _ end: TimelineTurnEnd) {
        if let talk = talks.first(where: { $0.stage == .sent && $0.answerer == session.recordID }) { answered(talk, by: session, end) }
        guard end.outcome == .finished, let address = session.address, let project = model.sessions.project(in: session.folder, id: session.recordID)?.id, let answer = session.lastTurn.answer else { return }
        let context = center.context(of: project)
        if context.takesNotes {
            let notes = SessionLines.notes(in: answer)
            if !notes.isEmpty { center.setUp(project) { context in for note in notes { context.add(note, from: session.title, isProposed: !context.keepsNotes) } } }
        }
        if context.takesSteps || lookers[session.id] != nil {
            let new = SessionLines.steps(in: answer).map { ProjectStep(project: project, text: $0, from: address) }.filter { step in
                !step.text.isEmpty && !steps.contains { $0.project == project && $0.text.caseInsensitiveCompare(step.text) == .orderedSame }
            }
            if !new.isEmpty { steps = (steps + new).suffix(CommandState.maximumSteps); keep() }
        }
        guard context.talks else { return }
        for question in SessionLines.questions(in: answer) {
            let talk = ProjectTalk(from: project, to: self.project(named: question.project, except: project), name: question.project, asker: address, text: question.text)
            guard !talks.contains(where: talk.repeats), talks.count < CommandState.maximumTalks else { continue }
            talks.append(talk)
            keep()
            if let to = talk.to, center.context(of: to).friends.contains(project.rawValue), mayPass(from: project, to: to) { Task { await send(talk.id) } }
            else { model.sessions.tell("\(model.projectName(project)) wants to ask “\(name(talk))” something", CloudBrief.line(talk.text, 160), session: session.recordID, of: project) }
        }
    }

    // MARK: What could be done next

    /// The newest answer first, and in it the order of the session.
    func steps(of project: ProjectID) -> [ProjectStep] {
        let own = steps.filter { $0.project == project }, answers = own.reduce(into: [String]()) { if !$0.contains($1.from.id) { $0.insert($1.from.id, at: 0) } }
        return answers.flatMap { id in own.filter { $0.from.id == id } }
    }
    func steps(from session: LiveSession) -> [ProjectStep] { steps.filter { $0.from.id == session.recordID } }

    /// The session that looks at a project right now to say what comes next.
    func looker(at project: ProjectID) -> LiveSession? { center.sessions.first { lookers[$0.id] == project && $0.isBusy } }

    /// Lets a session look at the project. It changes nothing.
    @discardableResult
    func suggest(in project: ProjectID) -> LiveSession? {
        if let known = looker(at: project) { return known }
        guard center.isOn, let folder = model.fleet.folder(of: project) else { return nil }
        let provider = center.preferredTool(in: folder)
        var settings = center.startSettings(provider, in: folder)
        settings.level = .ask
        let session = center.new(provider, in: folder, settings: settings, title: "What comes next")
        session.isByItself = true
        lookers[session.id] = project
        session.send(text: ProjectStep.question)
        return session
    }

    /// Starts a session with these words, where the project's sessions start.
    /// `isApart`: on a branch of its own if that can be, because others begin at
    /// the same time.
    @discardableResult
    func begin(step id: String, isApart: Bool = false) async -> LiveSession? {
        // Gone before anything begins: the owner may click twice.
        guard center.isOn, let index = steps.firstIndex(where: { $0.id == id }) else { return nil }
        let step = steps.remove(at: index)
        stepProblems[step.project] = nil
        keep()
        do {
            guard let folder = model.fleet.folder(of: step.project) else { throw CopyProblem.refused("This project has no folder on this Mac.") }
            let provider = center.preferredTool(in: folder), usual = model.copies.usualPlace(in: folder)
            var hasBranch = usual == .copy
            if isApart, !hasBranch { hasBranch = await model.copies.check(folder).canRun }
            if hasBranch { return try await model.copies.start(step.text, in: folder, with: provider) }
            let session = center.new(provider, in: folder)
            session.send(text: step.text)
            return session
        } catch {
            stepProblems[step.project] = error.localizedDescription
            steps.insert(step, at: min(index, steps.count))
            keep()
            return nil
        }
    }

    func beginAll(of project: ProjectID) async {
        let all = steps(of: project)
        for step in all { await begin(step: step.id, isApart: all.count > 1) }
    }

    /// Puts it among the tasks of the project.
    func keepAsTask(step id: String) {
        guard let step = steps.first(where: { $0.id == id }) else { return }
        workspace.change([.upsertTask(PlanningTask(projectID: step.project, title: step.title, details: step.title == step.text ? "" : step.text, status: .todo))])
        if workspace.error == nil { drop(step: id) }
    }

    func drop(step id: String) { steps.removeAll { $0.id == id }; keep() }

    /// The project that somebody means by a name: its own, or its folder's.
    private func project(named name: String, except asking: ProjectID) -> ProjectID? {
        let all = model.sessions.today.projects.filter { $0.id != asking }
        func fits(_ other: String) -> Bool { other.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return (all.first { fits(model.projectName($0.id)) } ?? all.first { item in model.workspace.paths(for: item.id).contains { fits(AgentSessionRecord.folderName($0)) } })?.id
    }

    private func mayPass(from: ProjectID, to: ProjectID) -> Bool {
        let key = Self.key(from.rawValue, to), now = Date(), recent = (passed[key] ?? []).filter { now.timeIntervalSince($0) < 3_600 }
        guard recent.count < Self.mostByThemselves, center.context(of: to).talks, !center.isPaused(from), !center.isPaused(to) else { return false }
        passed[key] = recent + [now]
        return true
    }
    private static func key(_ from: String, _ to: ProjectID) -> String { from + "\n" + to.rawValue }

    // MARK: What the owner says to it

    /// Names the project that is meant, where the session's word for it fits none.
    func choose(_ project: ProjectID, for id: String) { change(id) { $0.to = project; $0.problem = nil } }

    /// `always`: from now on the two projects may write to each other.
    func allow(_ id: String, always: Bool = false) async {
        guard let talk = self[id], let to = talk.to else { return }
        if always {
            center.setUp(to) { $0.friends.insert(talk.from.rawValue) }
            center.setUp(talk.from) { $0.friends.insert(to.rawValue) }
            workspace.recordAudit("Two projects may write to each other", target: "\(model.projectName(talk.from)) and \(model.projectName(to))")
        }
        await send(id)
    }

    func drop(_ id: String) { talks.removeAll { $0.id == id }; keep() }

    // MARK: There and back

    /// Gives it to a session of the other project: the one that answered this
    /// session before, or else a new one.
    private func send(_ id: String) async {
        guard let talk = self[id], talk.stage == .asked, let to = talk.to else { return }
        guard center.isOn, let folder = model.fleet.folder(of: to) else { return change(id) { $0.problem = "“\(model.projectName(to))” has no folder on this Mac." } }
        guard await center.trust(of: folder) != nil else { return change(id) { $0.problem = "You have not said yet whether you trust the folder of “\(model.projectName(to))”. Start a session there once." } }
        // The owner may have clicked twice.
        guard self[id]?.stage == .asked else { return }
        let key = Self.key(talk.asker.id, to), from = model.projectName(talk.from)
        change(id) { $0.stage = .sent; $0.problem = nil }
        do {
            let session: LiveSession
            if let known = center.session(answerers[key]), !known.isBusy, !known.needsOwner { session = known }
            else {
                let provider = center.preferredTool(in: folder), title = "Question from \(from)"
                let place = model.copies.usualPlace(in: folder) == .copy ? try await model.copies.make(in: folder, for: title, provider).folder : folder
                session = center.new(provider, in: place, title: title)
                session.isByItself = true
            }
            answerers[key] = session.recordID
            change(id) { $0.answerer = session.recordID }
            session.order(talk.question(from: from)) { [weak self] reason in
                self?.change(id) { $0.stage = .asked; $0.answerer = nil; $0.problem = "\(session.provider.displayName) did not take it. \(reason ?? "")".trimmingCharacters(in: .whitespaces) }
            }
            workspace.recordAudit("Question of a session given to another project", target: "\(from) to \(model.projectName(to))")
        } catch { change(id) { $0.stage = .asked; $0.problem = error.localizedDescription } }
    }

    /// A tool has given a session its own ID.
    func identified(_ session: LiveSession, before: String) {
        for talk in talks where talk.answerer == before { change(talk.id) { $0.answerer = session.recordID } }
        for (key, id) in answerers where id == before { answerers[key] = session.recordID }
    }

    private func answered(_ talk: ProjectTalk, by session: LiveSession, _ end: TimelineTurnEnd) {
        // It answers after that.
        if model.routines.rest(of: session) != nil { return }
        guard end.outcome == .finished, let answer = session.lastTurn.answer.map(SessionLines.without), !answer.isEmpty else {
            return change(talk.id) { $0.stage = .asked; $0.answerer = nil; $0.problem = end.outcome == .stopped ? "Its session was stopped before it answered." : "No answer came. Look into its session." }
        }
        change(talk.id) { $0.stage = .answered; $0.answer = answer }
        // Where the owner has paused the project that asked, nothing begins there.
        if !center.isPaused(talk.from) { Task { await deliver(talk.id) } }
    }

    /// The project goes on, and gets the answers that came meanwhile.
    func resumed(_ project: ProjectID) {
        for talk in talks where talk.stage == .answered && talk.from == project && talk.problem == nil { Task { await deliver(talk.id) } }
    }

    /// Brings an answer to the session that asked.
    func deliver(_ id: String) async {
        guard let talk = self[id], talk.stage == .answered, let answer = talk.answer else { return }
        let asker = center.session(talk.asker.id) ?? center.open(talk.asker.record), listed = model.sessions.catalog.sessions.first { $0.id == talk.asker.id }
        guard !center.isElsewhere(asker, listed, checkedAt: model.sessions.catalog.sources[asker.provider]?.checkedAt) else {
            return change(id) { $0.problem = "The session that asked is open in another app now." }
        }
        // It is gone before it goes out, so that it never arrives twice.
        drop(id)
        await asker.load()
        asker.order(talk.reply(answer, from: name(talk))) { [weak self] reason in
            guard let self else { return }
            var talk = talk
            talk.problem = "\(asker.provider.displayName) did not take the answer. \(reason ?? "")".trimmingCharacters(in: .whitespaces)
            talks.append(talk)
            keep()
        }
    }
}
