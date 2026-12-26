import ProjectControlCore
import SwiftUI

/// Where one project of a plan runs.
enum FleetPlace: Equatable {
    case mac
    /// The owner wants the cloud, and this project stays here for this reason.
    case kept(String, CloudCheck.Fix?)
    /// Nobody has looked yet.
    case looking
    /// `missing`: what the cloud does not get, because it is only on this Mac.
    case cloud(missing: String?)

    var isInCloud: Bool { if case .cloud = self { true } else { false } }
}

/// The parts of a command to all projects that run in the cloud. A session
/// there says in its last commit how far it is, as the others do in their last
/// answer, and is let go on in the same way. No limit of this Mac counts for
/// them, and they work while it sleeps.
extension FleetCenter {
    /// What tells that something about a session is new.
    struct Sign: Equatable {
        var state: CloudSession.State, askedAt: Date, newsAt: Date?
        init(_ session: CloudSession) { state = session.state; askedAt = session.askedAt; newsAt = session.newsAt }
    }

    /// What is known about these sessions, by this app's ID.
    struct Away {
        /// What was taken note of last.
        var signs: [String: Sign] = [:]
        /// Something of this app is on its way there.
        var sending: Set<String> = []
        /// Parts that are looked at once more before they begin there.
        var leaving: Set<LiveSession.Part> = []
        /// How large their work was when they came to rest last.
        var work: [String: [Int]] = [:]
        /// By command: the look at its projects that is under way.
        var looks: [String: Task<Void, Never>] = [:]
    }

    /// The way home for the work of a command.
    struct Homecoming: Equatable {
        var count: Int
        var done = 0
        /// What came of it, once it is over.
        var words: String?
    }

    var cloud: CloudCenter { model.cloud }

    // MARK: Where a project of a plan runs

    func place(of work: FleetPlan.Work, in order: Order) -> FleetPlace {
        // What goes on with a session stays where that one is.
        if let session = work.session { return session.isInCloud ? .cloud(missing: nil) : order.isForCloud ? .kept("The session it goes on with is on this Mac.", nil) : .mac }
        guard order.isForCloud else { return .mac }
        guard let found = order.checks[work.project], found.tool == tool(for: work) else { return .looking }
        // For a sign-in it waits, there as here.
        if let obstacle = found.check.obstacle, found.check.fix != .signIn { return .kept(obstacle, found.check.fix) }
        if order.untrustedFolders.contains(work.folder), !(order.trustsFolders && order.unknownFolders.contains(work.folder)) {
            return .kept("Git and \(tool(for: work).displayName) follow the settings that lie in this project, so you have to trust its folder first.", .trust)
        }
        return .cloud(missing: found.check.place.missing)
    }

    func choose(inCloud: Bool, for id: String) {
        guard let order = self[order: id], !inCloud || order.pictures.isEmpty else { return }
        edit(id) { $0.isForCloud = inCloud }
        Task { await look(id) }
    }

    /// The tools that a command would use as it is set now.
    var tools: [AgentProvider] {
        if let tool = settings.tool { return [tool] }
        let used = Set(model.sessions.today.projects.compactMap { ProjectFolders.main($0, model) }.map { center.preferredTool(in: $0) })
        return used.isEmpty ? [thinker] : AgentProvider.allCases.filter(used.contains)
    }

    /// In Home's line, for the next command. What leaves this Mac is read now,
    /// and not when the plan is there: the owner may be gone by then.
    func choose(inCloud: Bool, for desk: StartDesk) {
        guard inCloud else { desk.isForCloud = false; return }
        cloud.allow(tools) { [weak desk] in desk?.isForCloud = true; desk?.focus() }
    }

    /// Finds out which projects of a plan can run in the cloud, each with the
    /// tool it has there. It asks nobody outside this Mac.
    func look(_ id: String) async {
        // One after the other: what the one before has found is known then.
        let before = away.looks[id], task = Task { await before?.value; await lookNow(id) }
        away.looks[id] = task
        await task.value
        if away.looks[id] == task { away.looks[id] = nil }
    }

    private func lookNow(_ id: String) async {
        guard let order = self[order: id], order.isForCloud else { return }
        var rest = (order.plan?.work ?? []).map { (project: $0.project, folder: $0.folder, tool: tool(for: $0), isNew: $0.session == nil) }
            .filter { $0.isNew && order.checks[$0.project]?.tool != $0.tool }[...]
        guard !rest.isEmpty else { return }
        let claude = await cloud.claudeFolders()
        await withTaskGroup(of: (ProjectID, AgentProvider, CloudCheck).self) { group in
            func next() {
                guard let next = rest.popFirst() else { return }
                group.addTask { (next.project, next.tool, await self.cloud.check(next.folder, with: next.tool, evenUntrusted: true, claude: claude)) }
            }
            for _ in 0..<8 { next() }
            while let (project, tool, check) = await group.next() {
                edit(id) { $0.checks[project] = (tool, check) }
                next()
            }
        }
    }

    // MARK: Which session belongs to what

    /// The part of a command that a session in the cloud works on. Two commands
    /// may use one session after the other: then it is the one at work, or the
    /// newest.
    func part(of id: String) -> LiveSession.Part? {
        var newest: LiveSession.Part?
        for mission in missions {
            guard let item = mission.items.first(where: { $0.isInCloud && $0.session == id }) else { continue }
            let part = LiveSession.Part(mission: mission.id, project: item.project)
            if item.state == .working { return part }
            newest = newest ?? part
        }
        return newest
    }

    /// Whether Home shows this one as a part of its command.
    func shows(_ record: AgentSessionRecord) -> Bool {
        if let session = center.session(record.id) { return shows(session) }
        return cloud[record.id].flatMap { part(of: $0.id) }.flatMap { self[mission: $0.mission] }.map { !$0.isClosed } ?? false
    }

    /// How one stands in the lists. What its command lets go on by itself does
    /// not wait for the owner, and is no news.
    func record(_ session: CloudSession) -> AgentSessionRecord {
        var record = session.record()
        guard session.state == .paused || session.state == .failed || session.state == .done && !session.saysHowFar, let part = part(of: session.id),
              let mission = self[mission: part.mission], mission[part.project]?.isOpen == true else { return record }
        record.activity = mission.isPaused ? .past : .working
        record.isOpen = !mission.isPaused; record.waitingFor = nil; record.workingSince = mission.isPaused ? nil : session.askedAt
        return record
    }

    /// Whether nobody here knows if it began, or if its last words arrived. The
    /// owner finds that out on its page, and nothing goes out twice before.
    func isUnclear(_ item: Mission.Item) -> Bool { item.isInCloud && (item.isUnsure || cloud[item.session]?.state == .unclear) }

    // MARK: What goes there

    /// Those that are only beginning there. Until then they need this Mac.
    var leaving: Int { away.leaving.count + cloud.sessions.count { $0.state == .starting } }
    var isLeaving: Bool { !away.leaving.isEmpty || cloud.sessions.contains { $0.state == .starting && part(of: $0.id) != nil } }
    /// Whether it has begun there, so that only words go out.
    func isThere(_ item: Mission.Item) -> Bool { cloud[item.session].map(cloud.hasBegun) ?? false }

    /// The tools whose cloud some of these wait for, though the owner has not
    /// allowed it, or not any more.
    func unallowed(_ items: [Mission.Item]) -> [AgentProvider] {
        AgentProvider.allCases.filter { tool in !cloud.hasAgreed(to: tool) && items.contains { $0.isInCloud && $0.provider == tool && $0.state == .waiting } }
    }

    /// Why a session cannot take the next words now.
    func busy(_ part: LiveSession.Part, _ item: Mission.Item) -> String? {
        guard let session = cloud[item.session] else { return nil }
        // What an earlier command wants of it comes first.
        if missions.contains(where: { mission in
            mission.id != part.mission && mission.items.contains { $0.isInCloud && $0.session == item.session && ($0.state == .working || $0.state == .waiting && !mission.isPaused) && (mission.startedAt < self[mission: part.mission]?.startedAt ?? .distantPast) }
        }) { return "Waits for an earlier command in this session" }
        guard session.state == .working || session.state == .starting, !WorkReport.isOwn(item.prompt ?? WorkReport.resume) else { return nil }
        return cloud.obstacle(toAnswering: session)
    }

    func sendAway(_ part: LiveSession.Part, _ item: Mission.Item) {
        let prompt = item.prompt ?? WorkReport.resume
        guard let id = item.session else {
            change(mission: part.mission) { $0.sent(part.project) }
            away.leaving.insert(part)
            Task { await begin(part, item, prompt); away.leaving.remove(part); stepSoon() }
            return
        }
        guard let session = cloud[id] else { return forgotten(id) }
        switch session.state {
        case .starting where WorkReport.isOwn(prompt), .working where WorkReport.isOwn(prompt), .done where WorkReport.isOwn(prompt) && session.saysHowFar:
            // The owner had only let go of it, and it went on without them.
            change(mission: part.mission) { $0.follow(part.project) }
            take(session)
        case .failed where !cloud.hasBegun(session):
            change(mission: part.mission) { $0.sent(part.project) }
            // It never began, so it is asked for once more.
            away.sending.insert(id); cloud.again(id, WorkReport.isOwn(prompt) ? nil : prompt); away.sending.remove(id)
            if let session = cloud[id], session.state != .failed { take(session) }
            else { change(mission: part.mission) { $0.ended(part.project, .init(TimelineTurnEnd(.failed, message: session.words), isFinal: true)) } }
        default:
            change(mission: part.mission) { $0.sent(part.project) }
            Task { await deliver(part, id, prompt) }
        }
    }

    /// What this app has just sent there is under way, however it stands by now.
    private func take(_ session: CloudSession) { away.signs[session.id] = nil; changed(session) }

    private func begin(_ part: LiveSession.Part, _ item: Mission.Item, _ prompt: String) async {
        do {
            let session = try await cloud.start(prompt, in: item.folder, with: item.provider, title: item.title, isOwners: false)
            change(mission: part.mission) { $0.identified(part.project, as: session.id) }
            if self[part]?.state == .working { cloud[session.id].map(take) } else if let item = self[part] { letGo(item) }
        } catch {
            // The owner took their permission back just now, or nobody is
            // signed in any more, so it waits.
            let isSignedOut = if case AgentRuntimeError.signedOut = error { true } else { false }
            guard cloud.hasAgreed(to: item.provider), !isSignedOut else { return change(mission: part.mission) { $0.returned(part.project, prompt) } }
            // Something on this Mac stands in the way, and would again.
            change(mission: part.mission) { $0.ended(part.project, .init(TimelineTurnEnd(.failed, message: error.localizedDescription), isFinal: true)) }
        }
    }

    private func deliver(_ part: LiveSession.Part, _ id: String, _ prompt: String) async {
        away.sending.insert(id)
        let delivery = await cloud.deliver(WorkReport.short(prompt), to: id, isOwners: false)
        away.sending.remove(id)
        switch delivery {
        case .sent:
            change(mission: part.mission) { $0.arrived(part.project) }
            if self[part]?.state == .working { cloud[id].map(take) } else if let item = self[part] { letGo(item) }
        case .needsSignIn: change(mission: part.mission) { $0.returned(part.project, prompt) }
        case let .refused(words):
            let isAllowed = self[part].map { cloud.hasAgreed(to: $0.provider) } ?? true
            change(mission: part.mission) { $0.returned(part.project, prompt, isAllowed ? words : nil) }
        // It may have arrived, so it does not go out again by itself.
        case let .unclear(words): change(mission: part.mission) { $0.ended(part.project, .init(TimelineTurnEnd(.finished), report: WorkReport(.needsOwner, "Perhaps the last words did not arrive. " + words))) }
        }
        model.sessions.rebuildSoon()
        stepSoon()
    }

    /// The owner has looked, and its last words did not arrive.
    func sendAgain(_ part: LiveSession.Part) {
        change(mission: part.mission) { $0.goOn(part.project) }
        carryOn(part.mission)
    }

    // MARK: What comes from there

    /// Something about a session in the cloud is new: it said something, or the
    /// owner wrote to it on its page.
    func changed(_ session: CloudSession) {
        guard let part = part(of: session.id), let item = self[part] else { return }
        let sign = Sign(session), before = away.signs.updateValue(sign, forKey: session.id)
        guard before != sign, !away.sending.contains(session.id) else { return }
        let wrote = before.map { $0.askedAt != sign.askedAt } ?? false
        switch item.state {
        case .working: if wrote { change(mission: part.mission) { $0.ownerWrote(part.project) } }
        // What they do with it from now on is no part of the command.
        case .done: return
        // The owner let go of it, and only their own words bring it back.
        case .stopped where !wrote:
            // It began after all.
            if before?.state == .starting, session.state == .working { end(session) }
            if session.state == .paused || session.state == .needsOwner { cloud.settle(session.id, "You stopped it.") }
            if !session.state.isOpen { cloud.seen(session.id) }
            return
        // Something new waits for it, so this is about what was before.
        case .waiting where !wrote && !WorkReport.isOwn(item.prompt ?? WorkReport.resume): return
        case .waiting, .needsOwner, .failed, .stopped:
            guard before != nil else { return }
            // It went on without this app: the owner answered it, here or on
            // its page at the tool.
            change(mission: part.mission) { $0.ownerWrote(part.project) }
        }
        switch session.state {
        case .starting: break
        case .working: change(mission: part.mission) { $0.arrived(part.project) }
        case .paused, .needsOwner, .done, .failed, .stopped, .unclear: ended(part, session)
        }
        stepSoon()
    }

    private func ended(_ part: LiveSession.Part, _ session: CloudSession) {
        let didWork = didWork(session), hasBegun = cloud.hasBegun(session)
        func said(_ state: WorkReport.State, _ words: String) -> Mission.Ending { .init(TimelineTurnEnd(.finished), report: WorkReport(state, words), didWork: didWork) }
        let ending: Mission.Ending
        switch session.state {
        case .paused: ending = said(.goOn, session.words)
        case .needsOwner: ending = said(.needsOwner, session.words)
        // Codex tells that a turn is over, and not always how far it came.
        case .done: ending = session.saysHowFar ? said(.done, session.words) : .init(TimelineTurnEnd(.finished), didWork: didWork)
        case .unclear: ending = said(.needsOwner, "Perhaps it did not begin. Look at its page first")
        case .stopped: ending = .init(TimelineTurnEnd(.stopped))
        case .failed where !hasBegun && (self[mission: part.mission]?.isPaused == true || lacksSignIn(session.provider, inCloud: true) || !cloud.hasAgreed(to: session.provider)):
            // Nothing went out. It does after the sign-in, or when the owner
            // allows it or lets their command go on.
            change(mission: part.mission) { $0.returned(part.project, $0[part.project]?.prompt ?? WorkReport.resume) }
            return
        // Where it did not begin, the tool said so, and it is asked again.
        case .failed: ending = .init(TimelineTurnEnd(.failed, message: session.words), reopensAt: center.closedUntil(session.provider))
        case .starting, .working: return
        }
        if hasBegun, session.state != .unclear { change(mission: part.mission) { $0.arrived(part.project) } }
        change(mission: part.mission) { $0.ended(part.project, ending) }
        // Its command tells how it went, so it is no news of its own.
        if [.waiting, .done].contains(self[part]?.state) { cloud.seen(session.id) }
    }

    /// Whether something came of its last turn.
    private func didWork(_ session: CloudSession) -> Bool {
        let now = [session.files, session.added, session.removed]
        if away.work.updateValue(now, forKey: session.id) ?? [0, 0, 0] != now { return true }
        // Codex tells its steps before their commits are on GitHub.
        for entry in cloud.talk(session.id).entries.reversed() {
            switch entry.content {
            case .asked: return false
            case let .step(step): switch step.content { case .ran, .changed: return true; default: continue }
            case .commit: continue
            }
        }
        return false
    }

    /// The app has just started. What came of these sessions meanwhile is taken
    /// up, and nothing new goes out by itself.
    func catchUp() {
        for mission in missions {
            for item in mission.items where item.isInCloud {
                guard let id = item.session else { continue }
                guard let session = cloud[id] else { forgotten(id); continue }
                if item.state == .working { changed(session) } else { away.signs[id] = Sign(session) }
            }
        }
    }

    /// The owner took it off the list, so nobody here knows how far it is.
    func forgotten(_ id: String) {
        if let part = part(of: id) { change(mission: part.mission) { $0.stop(part.project) } }
        away.signs[id] = nil; away.work[id] = nil
        stepSoon()
    }

    // MARK: What the owner does with them

    /// The owner has stopped a part, so its session ends as well.
    func letGo(_ item: Mission.Item) {
        guard item.isInCloud, let session = cloud[item.session] else { return }
        switch session.state {
        case .paused, .needsOwner: cloud.settle(session.id, "You stopped it."); cloud.seen(session.id)
        case .starting, .working: end(session)
        case .done, .failed, .stopped, .unclear: break
        }
    }

    /// Whether "stop" does something from here.
    func canEnd(_ session: CloudSession) -> Bool { cloud.canStop(session) || session.provider == .claude && session.state == .working }

    /// Ends what one does, as far as its tool lets another program do that.
    /// Claude Code does not, so the session is told to stop.
    func end(_ session: CloudSession) {
        Task {
            guard await cloud.stop(session.id) != nil, session.provider == .claude, cloud[session.id]?.state == .working else { return }
            away.sending.insert(session.id)
            _ = await cloud.deliver(CloudBrief.stop, to: session.id, isOwners: false)
            away.sending.remove(session.id)
        }
    }

    /// The owner leaves one that asked for them as it is.
    func leave(_ session: CloudSession) {
        if let part = part(of: session.id) { change(mission: part.mission) { $0.stop(part.project) } }
        cloud.settle(session.id, "You left it as it is.")
        cloud.seen(session.id)
    }

    // MARK: Bringing home what they did

    /// Those of a command whose work is on GitHub, and not here yet.
    func ready(_ mission: Mission) -> [CloudSession] {
        mission.items.compactMap { $0.isInCloud ? cloud[$0.session] : nil }.filter { $0.hasWork && !$0.isHome && !$0.state.isOpen }
    }

    /// Makes their branches ones of this Mac, and opens them where nothing can
    /// get lost.
    func bringHome(_ id: String, opens: Bool) async {
        guard let mission = self[mission: id], homecomings[id].map({ $0.words != nil }) ?? true else { return }
        var rest = ready(mission)[...], opened = 0, beside: [String] = [], reasons: [String] = []
        guard !rest.isEmpty else { return }
        homecomings[id] = Homecoming(count: rest.count)
        await withTaskGroup(of: (String, CloudHome?, String).self) { group in
            func bring(_ session: CloudSession) -> @Sendable () async -> (String, CloudHome?, String) {
                { do { return (session.id, try await self.cloud.bringHome(session.id, opens: opens), "") } catch { return (session.id, nil, error.localizedDescription) } }
            }
            for _ in 0..<CloudCenter.foldersAtOnce { if let next = rest.popFirst() { group.addTask(operation: bring(next)) } }
            while let (session, home, problem) = await group.next() {
                let name = mission.items.first { $0.session == session }?.name ?? "One project"
                switch home {
                case .open: opened += 1
                case let .beside(_, reason): beside.append(name); if !reason.isEmpty { reasons.append("\(name): \(reason)") }
                case nil: reasons.append("\(name): \(problem)")
                }
                homecomings[id]?.done += 1
                if let next = rest.popFirst() { group.addTask(operation: bring(next)) }
            }
        }
        homecomings[id]?.words = Self.words(opened: opened, beside: beside.count, opens: opens, reasons: reasons.sorted())
    }

    static func words(opened: Int, beside: Int, opens: Bool, reasons: [String]) -> String {
        func projects(_ count: Int) -> String { count == 1 ? "One project has" : "\(count) projects have" }
        let first = opened == 0 ? nil : projects(opened) + " the new branch open now."
        let second = beside == 0 ? nil : projects(beside) + " the new branch, and \(beside == 1 ? "its" : "their") files stay as they were."
        let shown = reasons.prefix(6).joined(separator: "\n") + (reasons.count > 6 ? "\nand \(reasons.count - 6) more" : "")
        return [first, second, shown.isEmpty ? nil : shown].compactMap { $0 }.joined(separator: "\n")
    }
}

// MARK: - What is seen of it

extension CloudChip {
    /// In the line that speaks to all projects.
    init(fleet: FleetCenter, desk: StartDesk) {
        isInCloud = desk.isForCloud
        choose = { fleet.choose(inCloud: $0, for: desk) }
        explain = { fleet.cloud.explain(fleet.tools) }
        rest = " A project that cannot run there runs on this Mac, and the plan shows which."
    }
}

/// In a row of the plan: where this project runs, while that is not simply here.
struct FleetPlaceSign: View {
    let place: FleetPlace

    var body: some View {
        switch place {
        case .mac: EmptyView()
        case .looking: ProgressView().controlSize(.mini).help("Finds out whether it can run in the cloud")
        case let .kept(reason, _):
            HStack(spacing: 4) { Image(systemName: "desktopcomputer").font(.system(size: 10, weight: .semibold)); Text("On this Mac") }
                .font(.caption).foregroundStyle(.secondary).fixedSize().help(reason).accessibilityElement(children: .ignore).accessibilityLabel("Runs on this Mac: \(reason)")
        case let .cloud(missing):
            HStack(spacing: 4) { Image(systemName: "cloud").font(.system(size: 10, weight: .semibold)); if missing != nil { Text("Without your last changes") } }
                .font(.caption).foregroundStyle(.secondary).fixedSize().help(missing ?? "It runs in the cloud").accessibilityElement(children: .ignore)
                .accessibilityLabel("Runs in the cloud." + (missing.map { " " + $0 } ?? ""))
        }
    }
}

/// The same in full, with what helps, where the row is open.
struct FleetPlaceNote: View {
    let work: FleetPlan.Work
    let place: FleetPlace
    let order: FleetCenter.Order
    let fleet: FleetCenter

    var body: some View {
        switch place {
        case let .kept(reason, fix):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Runs on this Mac. \(reason)").fixedSize(horizontal: false, vertical: true)
                switch fix {
                case .trust: if !order.unknownFolders.contains(work.folder) { Button("Trust it") { fleet.center.decideTrust(work.folder, true); fleet.edit(order.id) { $0.untrustedFolders.remove(work.folder) } } }
                case .openTool: Button("Open in Terminal") { _ = fleet.cloud.openTool(in: work.folder) }
                case .settings: Button("Settings…") { fleet.model.open(.settings) }
                case .signIn, nil: EmptyView()
                }
            }.font(.callout).foregroundStyle(.secondary).controlSize(.small)
        case let .cloud(missing?): Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .mac, .looking, .cloud(nil): EmptyView()
        }
    }
}

/// Below the projects of a plan: how many of them run where.
struct FleetPlaceSummary: View {
    let order: FleetCenter.Order
    let fleet: FleetCenter

    var body: some View {
        let places = order.chosen.map { (name: $0.name, place: fleet.place(of: $0, in: order)) }, kept = places.filter { if case .kept = $0.place { true } else { false } }
        if !places.isEmpty, order.isForCloud || places.contains(where: { $0.place.isInCloud }) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "cloud").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(Self.words(places.count { $0.place.isInCloud }, kept.map(\.name), looking: places.count { $0.place == .looking })).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(.horizontal, 4).accessibilityElement(children: .combine).accessibilityIdentifier("project-control.fleet.places")
            .task(id: places.contains { $0.place == .looking }) { await fleet.look(order.id) }
        }
    }

    static func words(_ cloud: Int, _ kept: [String], looking: Int) -> String {
        if looking > 0 { return "Finds out which of them can run in the cloud…" }
        let first = cloud == 0 ? "None of them can run in the cloud."
            : "\(cloud) run\(cloud == 1 ? "s" : "") in the cloud, on a branch of \(cloud == 1 ? "its" : "their") own that comes back through GitHub. What they may do there without asking follows the rules of that cloud."
        guard !kept.isEmpty else { return first }
        return first + (cloud == 0 ? " They run on this Mac." : " \(list(kept, most: 4)) stay\(kept.count == 1 ? "s" : "") on this Mac.") + " Open a row to see why."
    }

    /// "a", "a and b", "a, b, and 3 more"
    static func list(_ names: [String], most: Int) -> String {
        let shown = Array(names.prefix(most)) + (names.count > most ? ["\(names.count - most) more"] : [])
        return shown.count < 3 ? shown.joined(separator: " and ") : shown.dropLast().joined(separator: ", ") + ", and " + shown[shown.count - 1]
    }
}

/// In the panel of a command: what its sessions in the cloud have done, and the
/// way home for it.
struct FleetHomeBar: View {
    let mission: Mission
    let fleet: FleetCenter

    var body: some View {
        let ready = fleet.ready(mission), homecoming = fleet.homecomings[mission.id]
        if let homecoming, let words = homecoming.words {
            Notice(text: words, kind: .information) { Button("OK") { fleet.homecomings[mission.id] = nil } }.accessibilityIdentifier("project-control.fleet.home")
        }
        if let homecoming, homecoming.words == nil {
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Fetches \(homecoming.done) of \(homecoming.count)…").foregroundStyle(.secondary).monospacedDigit() }.padding(.horizontal, 4)
        } else if !ready.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.to.line").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ready.count == 1 ? "One project has its work on GitHub" : "\(ready.count) projects have their work on GitHub").fontWeight(.medium)
                    Text("Each on a branch of its own. Nothing is merged.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Only fetch the branches") { bring(opens: false) }.help("Makes the branches, and leaves the files of the projects as they are")
                Button("Open them here") { bring(opens: true) }.help("Fetches the branches and opens each in its project. Work that is not committed is never touched.")
                    .accessibilityIdentifier("project-control.fleet.bring-home")
            }.padding(12).background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func bring(opens: Bool) { Task { await fleet.bringHome(mission.id, opens: opens) } }
}

extension PartLook {
    /// How one stands that runs in the cloud. Nil: as any other.
    init?(away session: CloudSession?, _ item: Mission.Item) {
        guard item.isInCloud, item.state == .working, let session, session.state == .working, session.record().activity == .needsAnswer else { return nil }
        self = .needsYou
    }

    static func words(away session: CloudSession?, _ item: Mission.Item, progress: String = "") -> String? {
        guard item.isInCloud else { return nil }
        switch item.state {
        case .working:
            guard let session, session.state != .starting else { return progress.isEmpty ? "Begins in the cloud" : progress }
            if session.isSilent() { return "No news for hours" }
            return "Works in the cloud" + (session.hasWork ? ", \(session.commits) commit\(session.commits == 1 ? "" : "s") so far" : "")
        // Claude Code cannot be stopped from here for sure.
        case .stopped where session?.state == .working: return "May still work in the cloud"
        default: return nil
        }
    }
}

/// A session in the cloud that does not go on without the owner. They answer it
/// right here.
struct CloudRequest: View {
    let session: CloudSession
    let model: PortfolioModel
    let sessions: SessionCenter

    var body: some View {
        let talk = model.cloud.talk(session.id), said = talk.news?.commits.first.map { [$0.subject, $0.words].filter { !$0.isEmpty }.joined(separator: "\n\n") } ?? ""
        let part = model.fleet.part(of: session.id), item = part.flatMap { model.fleet[$0] }.flatMap { $0.state == .needsOwner ? $0 : nil }
        // Its command may have a reason of its own.
        let words = item.flatMap { $0.words.isEmpty ? nil : $0.words } ?? session.words
        VStack(alignment: .leading, spacing: 8) {
            RequestHead(project: sessions.project(in: session.folder, id: session.recordID), folder: session.folder, title: session.title, provider: session.provider, isInCloud: true, model: model) { model.show(session) }
            AskFrame(title: words.isEmpty ? session.state == .paused ? "It can go on" : "It needs you" : words.capitalizedFirst, symbol: "questionmark.bubble.fill") {
                if !said.isEmpty {
                    ScrollView { AnswerText(text: said, size: 13.5).padding(14) }
                        .defaultScrollAnchor(.bottom).frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let problem = talk.problem { Notice(text: problem) { Button("Open") { model.show(session) } } }
                if talk.isSending { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Sends it to the cloud…").foregroundStyle(.secondary) } }
                else { ReplyField(prompt: "Answer it") { model.cloud.reply($0, to: session.id) } }
            } actions: {
                Gap()
                Button("Leave it") { model.fleet.leave(session) }.help("Takes it off the list. It does not go on.")
                if let part, let item, item.isUnsure {
                    Button("Open its page") { model.cloud.openPage(of: session) }.help("There you see whether the last words arrived")
                    Button("Send them again") { model.fleet.sendAgain(part) }.disabled(talk.isSending)
                } else {
                    Button("Go on") { model.cloud.reply(CloudBrief.goOn, to: session.id, isWritten: false) }.buttonStyle(.borderedProminent).disabled(talk.isSending).help("Lets it go on without an answer")
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("project-control.home.cloud-request")
    }
}

/// On the page of a session in the cloud that works on a command to all
/// projects: what it is a part of.
struct CloudPartStrip: View {
    let session: CloudSession
    let model: PortfolioModel

    var body: some View {
        if let fleet = model.fleet, let part = fleet.part(of: session.id), let mission = fleet[mission: part.mission], !mission.isClosed, let item = mission[part.project] {
            HStack(spacing: 8) {
                Image(systemName: item.state == .needsOwner ? PartLook.needsYou.symbol : "square.stack.3d.up")
                    .foregroundStyle(item.state == .needsOwner ? AnyShapeStyle(Palette.needsYou) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
                Text(Self.words(item, mission)).lineLimit(2)
                Spacer(minLength: 8)
                if session.state != .unclear {
                    if item.isUnsure { Button("Send them again") { fleet.sendAgain(part) }.help("Look on its page first whether they arrived") }
                    else if [.failed, .stopped, .needsOwner].contains(item.state) { Button("Go on") { fleet.goOn(mission.id, item.project) } }
                }
                Button("Show all") { model.open(.home) }.help("Shows every project of this command")
            }
            .font(.callout).controlSize(.small).padding(.horizontal, 10)
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.part")
        }
    }

    static func words(_ item: Mission.Item, _ mission: Mission) -> String {
        let command = "“\(FleetBrief.shownCommand(mission.command))”"
        switch item.state {
        case .needsOwner where !item.words.isEmpty: return "It needs you: " + item.words
        case .working where mission.settings.rounds > 1: return "Round \(item.rounds) of at most \(mission.settings.rounds) for " + command
        case .waiting: return (mission.isPaused ? "Paused: " : item.hold.map { $0 + ": " } ?? "Goes on in a moment: ") + command
        case .done: return "A part of \(command): done"
        default: return "A part of " + command
        }
    }
}
