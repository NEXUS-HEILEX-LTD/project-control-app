import AppKit
import Foundation
import Observation
import ProjectControlCore

/// What goes on without a click: prompts at the times that the owner chose, and
/// sessions that wait for a plan to open again. All of it runs only while this
/// app is open and the Mac is awake, and none of it in a project that is paused.
@MainActor @Observable
final class RoutineCenter {
    private(set) var schedules: [Schedule] = []
    private(set) var rests: [LimitRest] = []
    /// The one that the owner writes down in a window.
    var editing: Schedule?

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored let workspace: WorkspaceModel
    /// Tests have a clock of their own.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private let rounds = Rounds()
    @ObservationIgnored private var isOver = false
    /// Those that begin right now.
    @ObservationIgnored private var beginning: Set<String> = []

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        center.routines = self
        let before = workspace.activated
        workspace.activated = { [weak self] in before(); self?.load() }
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wind() }
        }
        _ = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }

    // MARK: What is stored

    private func load() {
        schedules = center.choices.schedules; rests = center.choices.rests
        // They are in the lists again, with when they go on.
        if center.isOn { for rest in rests where rest.at > now() { center.open(rest.session.record).rest(Self.words(rest)) } }
        wind()
    }

    private func keep() { center.update { $0.schedules = schedules; $0.rests = rests } }

    subscript(_ id: String) -> Schedule? { schedules.first { $0.id == id } }
    /// Those of a project, the next one first. Nil: those of all projects.
    func schedules(of project: ProjectID?) -> [Schedule] {
        let known = project.map(workspace.canonicalProjectID)
        return schedules.filter { known == nil || $0.project.map(workspace.canonicalProjectID) == known }
            .sorted { ($0.nextAt ?? .distantFuture, $0.id) < ($1.nextAt ?? .distantFuture, $1.id) }
    }

    private func change(_ id: String, _ change: (inout Schedule) -> Void) {
        guard let index = schedules.firstIndex(where: { $0.id == id }) else { return }
        let before = schedules[index]
        change(&schedules[index])
        if schedules[index] != before { keep() }
    }

    // MARK: What the owner does with them

    /// A new one to be written down, on the hour that comes next.
    func draft(for project: ProjectID?, _ prompt: String = "") -> Schedule {
        let hour = Calendar.current.component(.hour, from: now().addingTimeInterval(3_600))
        return Schedule(prompt: prompt, project: project, rhythm: .daily, minute: hour * 60, now: now())
    }

    /// Puts in a new one, or the one that was changed.
    func save(_ schedule: Schedule) {
        if let index = schedules.firstIndex(where: { $0.id == schedule.id }) {
            var schedule = schedule
            schedule.lastAt = schedules[index].lastAt; schedule.session = schedules[index].session
            schedules[index] = schedule
        }
        else if schedules.count < CommandState.maximumSchedules { schedules.append(schedule) }
        else { workspace.error = "There are \(CommandState.maximumSchedules) scheduled prompts already. Remove one first."; return }
        keep()
        workspace.recordAudit("Prompt scheduled: \(schedule.when())", target: name(schedule))
        wind()
    }

    func remove(_ id: String) {
        guard let schedule = self[id] else { return }
        schedules.removeAll { $0.id == id }
        keep()
        workspace.recordAudit("Scheduled prompt removed", target: name(schedule))
        wind()
    }

    func turn(_ id: String, on isOn: Bool) {
        change(id) { schedule in
            schedule.isOn = isOn; schedule.problem = nil; schedule.missedAt = nil
            // What has gone by meanwhile is not made up for.
            if isOn, schedule.rhythm != .once { schedule.nextAt = schedule.next(after: now()) }
        }
        wind()
    }

    /// The owner has read why it did not run.
    func forgetProblem(_ id: String) { change(id) { $0.missedAt = nil; $0.problem = nil } }

    /// Opens a session that one has started.
    func show(_ id: String) {
        if let session = center.session(id) { model.show(session) } else if let session = model.cloud[id] { model.show(session) }
        else if let record = model.sessions.catalog.sessions.first(where: { $0.id == id }) { model.sessions.open(record) }
    }

    func name(_ schedule: Schedule) -> String { schedule.project.map(model.projectName) ?? "All projects" }
    /// What it started last still works.
    func isAtWork(_ schedule: Schedule) -> Bool { schedule.session.map { center.session($0)?.isBusy == true || model.cloud[$0]?.state.isOpen == true } ?? false }

    /// "Nine o'clock" is nine where the owner is now.
    private func moved() {
        for schedule in schedules where schedule.isOn && schedule.rhythm != .once { change(schedule.id) { if $0.nextAt ?? .distantPast > now() { $0.nextAt = $0.next(after: now()) } } }
        wind()
    }

    // MARK: The clock

    /// Wakes up when the next thing is to be done, and at least every hour: the
    /// clock of the Mac can be set.
    func wind() {
        clock?.cancel(); clock = nil
        guard !isOver, let next = (schedules.filter(\.isOn).compactMap(\.nextAt) + rests.map(\.at)).min() else { return }
        let wait = min(max(0.1, next.timeIntervalSince(now())), 3_600)
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            // In a task of its own: whoever winds the clock anew ends only the
            // waiting, and not what has begun.
            Task { await self.tick() }
        }
    }

    /// Does what is due. Two of these at once would do the same twice.
    func tick() async { await rounds.run("tick") { [weak self] in await self?.look() } }

    private func look() async {
        // A schedule needs its project, and the lists are read a moment after
        // the start.
        for _ in 0..<50 where model.sessions.isEnabled && model.sessions.today.projects.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        // The one before can take a while, and the owner can have changed the
        // next one since. So each is looked at right before it begins.
        for id in schedules.map(\.id) {
            guard !isOver, let schedule = self[id] else { continue }
            let now = now()
            switch schedule.due(now: now) {
            case .notYet: continue
            case .now: await run(id)
            case let .missed(date):
                if schedule.catchesUp { await run(id) }
                else { change(id) { $0.moveOn(ran: false, missed: date, now: now); $0.problem = "Project Control was not open, or the Mac slept." } }
            }
        }
        for id in rests.map(\.id) { if !isOver, let rest = rests.first(where: { $0.id == id }), rest.at <= now() { await goOn(rest) } }
        wind()
    }

    // MARK: Prompts at their time

    /// Starts what a schedule says. `isOwners`: they clicked, and its times stay
    /// as they are.
    @discardableResult
    func run(_ id: String, isOwners: Bool = false) async -> Bool {
        guard let schedule = self[id], beginning.insert(id).inserted else { return false }
        defer { beginning.remove(id) }
        let now = now()
        func skip(_ reason: String) -> Bool {
            change(id) { if !isOwners { $0.moveOn(ran: false, missed: schedule.nextAt, now: now) }; $0.problem = reason }
            if !isOwners { model.sessions.tell("\(name(schedule)): a scheduled prompt did not run", reason, session: nil, of: schedule.project) }
            return false
        }
        /// Written down before anything begins, so that no crash runs it twice.
        func began() { change(id) { if isOwners { $0.lastAt = now; $0.missedAt = nil } else { $0.moveOn(ran: true, now: now) }; $0.problem = nil } }
        guard center.isOn else { return skip("Project Control may not run Codex and Claude Code.") }
        if !isOwners, isAtWork(schedule) { return skip("What it started last was still at work.") }
        guard let project = schedule.project else {
            began()
            model.fleet.give(schedule.prompt, in: schedule.place, isChosen: true)
            return true
        }
        guard let folder = model.fleet.folder(of: workspace.canonicalProjectID(project)) else { return skip("Its project has no folder on this Mac any more.") }
        if !isOwners, center.isPaused(workspace.canonicalProjectID(project)) { return skip("The project was paused.") }
        let provider = schedule.provider ?? center.preferredTool(in: folder)
        if !isOwners, let opens = center.closedUntil(provider, now: now) {
            change(id) { $0.nextAt = opens.addingTimeInterval(LimitRest.margin); $0.problem = "The plan of \(provider.displayName) is used up until \(TimeText.time(opens)). It runs then." }
            return false
        }
        // It would wait for that answer in a window that nobody looks at.
        guard await center.trust(of: folder) != nil else { return skip("You have not said yet whether you trust its folder. Start a session there once.") }
        var settings = center.startSettings(provider, in: folder)
        settings.level = schedule.level == .full ? .ask : schedule.level
        began()
        do {
            switch schedule.place {
            case .folder: order(center.new(provider, in: folder, settings: settings), id, schedule.prompt)
            case .copy:
                let copy = try await model.copies.make(in: folder, for: schedule.prompt, provider)
                order(center.new(provider, in: copy.folder, settings: settings), id, schedule.prompt)
            case .cloud:
                let session = try await model.cloud.start(schedule.prompt, in: folder, with: provider, isOwners: false)
                change(id) { $0.session = session.recordID }
            }
            workspace.recordAudit("Scheduled prompt began", target: name(schedule))
            return true
        } catch {
            change(id) { $0.problem = error.localizedDescription }
            model.sessions.tell("\(name(schedule)): a scheduled prompt did not run", error.localizedDescription, session: nil, of: project)
            return false
        }
    }

    private func order(_ session: LiveSession, _ id: String, _ prompt: String) {
        session.isByItself = true
        change(id) { $0.session = session.recordID }
        session.order(prompt) { [weak self] reason in self?.change(id) { $0.problem = "\(session.provider.displayName) did not take it. \(reason ?? "")".trimmingCharacters(in: .whitespaces) } }
    }

    /// A tool has given a session its own ID.
    func identified(_ session: LiveSession, before: String) {
        for schedule in schedules where schedule.session == before { change(schedule.id) { $0.session = session.recordID } }
    }

    // MARK: Plans that are used up

    func rest(of session: LiveSession) -> LimitRest? { rests.first { $0.id == session.recordID } }
    private static func words(_ rest: LimitRest) -> String { "Goes on at \(TimeText.time(rest.at)), when the plan of \(rest.session.provider.displayName) opens again" }

    /// A turn is over. Where only the plan's limit has ended it, the session goes
    /// on by itself when that opens again, if its project may.
    func finished(_ session: LiveSession, _ end: TimelineTurnEnd) {
        guard end.outcome == .failed, session.part == nil, let address = session.address, let opens = center.closedUntil(session.provider, now: now()) else { return forget(session) }
        let context = center.context(of: project(of: session.folder, session.recordID))
        guard context.goesOn, !context.isPaused else { return forget(session) }
        let rest = LimitRest(address, opensAt: opens)
        rests.removeAll { $0.id == rest.id }
        rests.append(rest)
        keep()
        session.rest(Self.words(rest))
        wind()
    }

    private func project(of folder: String, _ id: String) -> ProjectID? { model.sessions.project(in: folder, id: id)?.id }

    /// The owner says themselves how it goes on, or that it does not.
    func forget(_ session: LiveSession) {
        guard rest(of: session) != nil else { return }
        rests.removeAll { $0.id == session.recordID }
        keep()
        wind()
    }

    /// The owner does not want to wait.
    func goOnNow(_ session: LiveSession) { if let rest = rest(of: session) { Task { await goOn(rest, isOwners: true) } } }

    private func goOn(_ rest: LimitRest, isOwners: Bool = false) async {
        let now = now(), reopens = center.isOn ? center.closedUntil(rest.session.provider, now: now) : now.addingTimeInterval(600)
        if !isOwners, let reopens {
            if let index = rests.firstIndex(where: { $0.id == rest.id }) {
                rests[index].at = reopens.addingTimeInterval(LimitRest.margin)
                keep()
                center.session(rest.id)?.rest(Self.words(rests[index]))
            }
            return
        }
        // Written down before it goes out, so that it never goes out twice.
        rests.removeAll { $0.id == rest.id }
        keep()
        guard isOwners || now.timeIntervalSince(rest.at) < LimitRest.longest && !center.isPaused(project(of: rest.session.folder, rest.id)) else { center.session(rest.id)?.rest(nil); return }
        let session = center.open(rest.session.record)
        guard !session.isWorking, !session.hasRequest else { return }
        await session.load()
        session.order(LimitRest.prompt) { [weak session] reason in session?.ask("The plan is open again, but it could not go on. \(reason ?? "")".trimmingCharacters(in: .whitespaces)) }
    }

    // MARK: A project that is paused

    /// Stops what works there, and nothing begins by itself until the owner says
    /// so. What they write themselves still goes out.
    func pause(_ project: ProjectID) {
        center.setUp(project) { $0.isPaused = true }
        workspace.recordAudit("Project paused", target: model.projectName(project))
        for mission in model.fleet.missions where mission.project.map(workspace.canonicalProjectID) == project && !mission.isOver { model.fleet.pause(mission.id) }
        for session in center.sessions where session.canStop && self.project(of: session.folder, session.recordID) == project { session.stop() }
        for session in model.cloud.sessions where model.cloud.canStop(session) && self.project(of: session.folder, session.recordID) == project { Task { await model.cloud.stop(session.id) } }
    }

    func resume(_ project: ProjectID) {
        center.setUp(project) { $0.isPaused = false }
        workspace.recordAudit("Project goes on", target: model.projectName(project))
        for mission in model.fleet.missions where mission.project.map(workspace.canonicalProjectID) == project && mission.isPaused && !mission.isOver { model.fleet.goOn(mission.id) }
        model.fleet.stepSoon()
        model.talks.resumed(project)
        model.pulls.cameBack(after: 0)
    }

    /// The app ends.
    func letGo() { isOver = true; clock?.cancel(); clock = nil }
}
