import ProjectControlCore
import SwiftUI

/// Where one piece of a plan is worked on.
enum FleetPlace: Equatable {
    /// In the project's folder, or where the session that goes on already is.
    case mac
    /// The owner wants the cloud, or a branch of its own, and this one works in
    /// the project's folder for this reason.
    case kept(String, CloudCheck.Fix?)
    /// Nobody has looked yet.
    case looking
    /// On this Mac, on a branch of its own that begins like this.
    case copy(String)
    /// `missing`: what the cloud does not get, because it is only on this Mac.
    case cloud(missing: String?)

    var isInCloud: Bool { if case .cloud = self { true } else { false } }
    var isInCopy: Bool { if case .copy = self { true } else { false } }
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
        /// Parts on this Mac whose branch and folder are being made.
        var making: Set<LiveSession.Part> = []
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
        switch order.place {
        case .folder: return .mac
        case .copy:
            guard let check = order.copies[work.folder] else { return .looking }
            guard let obstacle = check.obstacle, !(check.fix == .trust && order.trustsFolders && order.unknownFolders.contains(work.folder)) else { return .copy(check.place.start) }
            return .kept(obstacle, check.fix.map { $0 == .trust ? .trust : .settings })
        case .cloud: break
        }
        guard let found = order.checks[work.id], found.tool == tool(for: work, in: order.project) else { return .looking }
        // For a sign-in it waits, there as here.
        if let obstacle = found.check.obstacle, found.check.fix != .signIn { return .kept(obstacle, found.check.fix) }
        if order.untrustedFolders.contains(work.folder), !(order.trustsFolders && order.unknownFolders.contains(work.folder)) {
            return .kept("Git and \(tool(for: work, in: order.project).displayName) follow the settings that lie in this project, so you have to trust its folder first.", .trust)
        }
        return .cloud(missing: found.check.place.missing)
    }

    /// In a plan. What is chosen for this Mac stays for the next command.
    func choose(_ place: WorkPlace, for id: String) {
        guard let order = self[order: id], place != .cloud || order.pictures.isEmpty else { return }
        edit(id) { $0.place = place }
        if let folder = order.project.flatMap(folder) { model.copies.remember(place, in: [folder]) } else if place != .cloud { change { $0.place = place } }
        Task { await look(id) }
    }

    /// The tools that a command would use as it is set now.
    var tools: [AgentProvider] {
        if let tool = settings.tool { return [tool] }
        let used = Set(model.sessions.today.projects.compactMap { ProjectFolders.main($0, model) }.map { center.preferredTool(in: $0) })
        return used.isEmpty ? [thinker] : AgentProvider.allCases.filter(used.contains)
    }

    /// In a line that speaks to the Manager, for the next command. What leaves
    /// this Mac is read now, and not when the plan is there: the owner may be
    /// gone by then.
    func choose(_ place: WorkPlace, for desk: StartDesk) {
        guard place == .cloud else {
            guard desk.isForAll else { desk.choose(place: place); return desk.focus() }
            // On this Mac it stays as chosen, until the owner chooses again.
            desk.choose(place: nil)
            return change { $0.place = place }
        }
        cloud.allow(desk.isForAll ? tools : desk.shownTools) { [weak desk] in desk?.choose(place: .cloud); desk?.focus() }
    }

    /// Finds out which projects of a plan can run in the cloud, each with the
    /// tool it has there, or can have a branch for each session. It asks nobody
    /// outside this Mac.
    func look(_ id: String) async {
        // One after the other: what the one before has found is known then.
        let before = away.looks[id], task = Task { await before?.value; await lookNow(id) }
        away.looks[id] = task
        await task.value
        if away.looks[id] == task { away.looks[id] = nil }
    }

    private func lookNow(_ id: String) async {
        guard let order = self[order: id], order.place != .folder else { return }
        if order.place == .copy { return await lookForBranches(id, order) }
        var rest = (order.plan?.work ?? []).map { (piece: $0.id, folder: $0.folder, tool: tool(for: $0, in: order.project), isNew: $0.session == nil) }
            .filter { $0.isNew && order.checks[$0.piece]?.tool != $0.tool }[...]
        guard !rest.isEmpty else { return }
        let claude = await cloud.claudeFolders()
        await withTaskGroup(of: (WorkPiece, AgentProvider, CloudCheck).self) { group in
            func next() {
                guard let next = rest.popFirst() else { return }
                group.addTask { (next.piece, next.tool, await self.cloud.check(next.folder, with: next.tool, evenUntrusted: true, claude: claude)) }
            }
            for _ in 0..<8 { next() }
            while let (piece, tool, check) = await group.next() {
                edit(id) { $0.checks[piece] = (tool, check) }
                next()
            }
        }
    }

    private func lookForBranches(_ id: String, _ order: Order) async {
        let folders = Set((order.plan?.work ?? []).filter { $0.session == nil && order.copies[$0.folder] == nil }.map(\.folder))
        var rest = folders.sorted()[...]
        await withTaskGroup(of: (String, CopyCheck).self) { group in
            func next() { if let folder = rest.popFirst() { group.addTask { (folder, await self.model.copies.check(folder)) } } }
            for _ in 0..<8 { next() }
            while let (folder, check) = await group.next() {
                edit(id) { $0.copies[folder] = check }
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
            let part = LiveSession.Part(mission: mission.id, piece: item.id)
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
              let mission = self[mission: part.mission], mission[part.piece]?.isOpen == true else { return record }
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
            change(mission: part.mission) { $0.sent(part.piece) }
            away.leaving.insert(part)
            Task { await begin(part, item, prompt); away.leaving.remove(part); stepSoon() }
            return
        }
        guard let session = cloud[id] else { return forgotten(id) }
        switch session.state {
        case .starting where WorkReport.isOwn(prompt), .working where WorkReport.isOwn(prompt), .done where WorkReport.isOwn(prompt) && session.saysHowFar:
            // The owner had only let go of it, and it went on without them.
            change(mission: part.mission) { $0.follow(part.piece) }
            take(session)
        case .failed where !cloud.hasBegun(session):
            change(mission: part.mission) { $0.sent(part.piece) }
            // It never began, so it is asked for once more.
            away.sending.insert(id); cloud.again(id, WorkReport.isOwn(prompt) ? nil : prompt); away.sending.remove(id)
            if let session = cloud[id], session.state != .failed { take(session) }
            else { change(mission: part.mission) { $0.ended(part.piece, .init(TimelineTurnEnd(.failed, message: session.words), isFinal: true)) } }
        default:
            change(mission: part.mission) { $0.sent(part.piece) }
            Task { await deliver(part, id, prompt) }
        }
    }

    /// What this app has just sent there is under way, however it stands by now.
    private func take(_ session: CloudSession) { away.signs[session.id] = nil; changed(session) }

    private func begin(_ part: LiveSession.Part, _ item: Mission.Item, _ prompt: String) async {
        do {
            let session = try await cloud.start(prompt, in: item.folder, with: item.provider, title: item.title, isOwners: false)
            change(mission: part.mission) { $0.identified(part.piece, as: session.id) }
            if self[part]?.state == .working { cloud[session.id].map(take) } else if let item = self[part] { letGo(item) }
        } catch {
            // The owner took their permission back just now, or nobody is
            // signed in any more, so it waits.
            let isSignedOut = if case AgentRuntimeError.signedOut = error { true } else { false }
            guard cloud.hasAgreed(to: item.provider), !isSignedOut else { return change(mission: part.mission) { $0.returned(part.piece, prompt) } }
            // Something on this Mac stands in the way, and would again.
            change(mission: part.mission) { $0.ended(part.piece, .init(TimelineTurnEnd(.failed, message: error.localizedDescription), isFinal: true)) }
        }
    }

    private func deliver(_ part: LiveSession.Part, _ id: String, _ prompt: String) async {
        away.sending.insert(id)
        let delivery = await cloud.deliver(WorkReport.short(prompt), to: id, isOwners: false)
        away.sending.remove(id)
        switch delivery {
        case .sent:
            change(mission: part.mission) { $0.arrived(part.piece) }
            if self[part]?.state == .working { cloud[id].map(take) } else if let item = self[part] { letGo(item) }
        case .needsSignIn: change(mission: part.mission) { $0.returned(part.piece, prompt) }
        case let .refused(words):
            let isAllowed = self[part].map { cloud.hasAgreed(to: $0.provider) } ?? true
            change(mission: part.mission) { $0.returned(part.piece, prompt, isAllowed ? words : nil) }
        // It may have arrived, so it does not go out again by itself.
        case let .unclear(words): change(mission: part.mission) { $0.ended(part.piece, .init(TimelineTurnEnd(.finished), report: WorkReport(.needsOwner, "Perhaps the last words did not arrive. " + words))) }
        }
        model.sessions.rebuildSoon()
        stepSoon()
    }

    /// The owner has looked, and its last words did not arrive.
    func sendAgain(_ part: LiveSession.Part) {
        change(mission: part.mission) { $0.goOn(part.piece) }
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
        case .working: if wrote { change(mission: part.mission) { $0.ownerWrote(part.piece) } }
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
            change(mission: part.mission) { $0.ownerWrote(part.piece) }
        }
        switch session.state {
        case .starting: break
        case .working: change(mission: part.mission) { $0.arrived(part.piece) }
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
            change(mission: part.mission) { $0.returned(part.piece, $0[part.piece]?.prompt ?? WorkReport.resume) }
            return
        // Where it did not begin, the tool said so, and it is asked again.
        case .failed: ending = .init(TimelineTurnEnd(.failed, message: session.words), reopensAt: center.closedUntil(session.provider))
        case .starting, .working: return
        }
        if hasBegun, session.state != .unclear { change(mission: part.mission) { $0.arrived(part.piece) } }
        change(mission: part.mission) { $0.ended(part.piece, ending) }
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
        if let part = part(of: id) { change(mission: part.mission) { $0.stop(part.piece) } }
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
        if let part = part(of: session.id) { change(mission: part.mission) { $0.stop(part.piece) } }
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

    /// Those of a command whose work is on branches of their own on this Mac, and
    /// not in the project yet. What is on GitHub goes its own way.
    func readyBranches(_ mission: Mission) -> [(item: Mission.Item, copy: WorkCopy)] {
        mission.items.compactMap { item in
            guard item.hasOwnBranch, !item.isOpen, let copy = model.copies.copy(in: item.folder), copy.request?.state != .open, model.copies.hasOpenWork(copy), !model.copies.isAtWork(copy) else { return nil }
            return (item, copy)
        }
    }

    /// Puts the work of all of them into their projects, one after the other:
    /// several may go into the same one.
    func takeAllIn(_ id: String) async {
        guard let mission = self[mission: id], homecomings[id].map({ $0.words != nil }) ?? true else { return }
        let ready = readyBranches(mission)
        guard !ready.isEmpty else { return }
        homecomings[id] = Homecoming(count: ready.count)
        var isIn = 0, reasons: [String] = []
        for (item, copy) in ready {
            if await model.copies.takeIn(copy.id, copy.title, asOne: false) { isIn += 1 }
            else { reasons.append("\(mission.project == nil ? item.name : item.title): " + (model.copies.sight(copy.id).problem?.localizedDescription ?? "It did not go in.")) }
            homecomings[id]?.done += 1
        }
        let what = mission.project == nil ? "project" : "session", first = isIn == 0 ? nil : "The work of \(isIn) \(what)\(isIn == 1 ? "" : "s") is in. Nothing was pushed."
        homecomings[id]?.words = ([first].compactMap { $0 } + Self.few(reasons)).joined(separator: "\n")
    }

    private static func few(_ reasons: [String]) -> [String] { Array(reasons.prefix(6)) + (reasons.count > 6 ? ["and \(reasons.count - 6) more"] : []) }

    static func words(opened: Int, beside: Int, opens: Bool, reasons: [String]) -> String {
        func projects(_ count: Int) -> String { count == 1 ? "One project has" : "\(count) projects have" }
        let first = opened == 0 ? nil : projects(opened) + " the new branch open now."
        let second = beside == 0 ? nil : projects(beside) + " the new branch, and \(beside == 1 ? "its" : "their") files stay as they were."
        return ([first, second].compactMap { $0 } + few(reasons)).joined(separator: "\n")
    }
}

// MARK: - What is seen of it

/// In a row of the plan: where this project runs, while that is not simply here.
struct FleetPlaceSign: View {
    let place: FleetPlace
    /// What the owner chose for all of them.
    let wanted: WorkPlace

    var body: some View {
        switch place {
        case .mac: EmptyView()
        case .looking: ProgressView().controlSize(.mini).help(wanted == .copy ? "Finds out whether it can have a branch of its own" : "Finds out whether it can run in the cloud")
        case let .kept(reason, _):
            let words = wanted == .copy ? "In its folder" : "On this Mac"
            HStack(spacing: 4) { Image(systemName: wanted == .copy ? "folder" : "desktopcomputer").font(.system(size: 10, weight: .semibold)); Text(words) }
                .font(.caption).foregroundStyle(.secondary).fixedSize().help(reason).accessibilityElement(children: .ignore).accessibilityLabel("\(words): \(reason)")
        case let .copy(start):
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).help(start).accessibilityLabel("On a branch of its own. \(start)")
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
                Text((order.place == .copy ? "Works in its folder. " : "Runs on this Mac. ") + reason).fixedSize(horizontal: false, vertical: true)
                switch fix {
                case .trust: if !order.unknownFolders.contains(work.folder) { Button("Trust it") { fleet.center.decideTrust(work.folder, true); fleet.edit(order.id) { $0.untrustedFolders.remove(work.folder) } } }
                case .openTool: Button("Open in Terminal") { _ = fleet.cloud.openTool(in: work.folder) }
                case .settings: Button("Settings…") { fleet.model.open(.settings) }
                case .signIn, nil: EmptyView()
                }
            }.font(.callout).foregroundStyle(.secondary).controlSize(.small)
        case let .cloud(missing?): Text(missing).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case let .copy(start): Text(start).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .mac, .looking, .cloud(nil): EmptyView()
        }
    }
}

/// Below the projects of a plan: how many of them run where.
struct FleetPlaceSummary: View {
    let order: FleetCenter.Order
    let fleet: FleetCenter

    var body: some View {
        let places = order.chosen.map { (work: $0, place: fleet.place(of: $0, in: order)) }, kept = places.filter { if case .kept = $0.place { true } else { false } }
        let looking = places.count { $0.place == .looking }, crowded = crowded(places.filter { $0.place == .mac }.map(\.work))
        Group {
            if !places.isEmpty, order.isForCloud || places.contains(where: { $0.place.isInCloud }) {
                line("cloud", Self.words(places.count { $0.place.isInCloud }, names(kept.map(\.work)), looking: looking))
            } else if order.place == .copy, !places.isEmpty {
                line("arrow.triangle.branch", Self.words(branches: places.count { $0.place.isInCopy }, names(kept.map(\.work)), looking: looking))
            } else if !crowded.isEmpty {
                HStack(spacing: 10) {
                    line("folder", (order.project == nil ? "\(Self.list(crowded, most: 3)) \(crowded.count == 1 ? "gets" : "get") several sessions" : "These sessions work") + " in one folder, so each waits for the one before it.")
                    Spacer(minLength: 4)
                    Button("Give each its own branch") { fleet.choose(.copy, for: order.id) }.controlSize(.small)
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.fleet.places")
        .task(id: looking > 0) { if looking > 0 { await fleet.look(order.id) } }
    }

    private func names(_ work: [FleetPlan.Work]) -> [String] { work.map { order.project == nil ? $0.name : "“\($0.title)”" } }
    /// Projects in which several new sessions would change the same files.
    private func crowded(_ work: [FleetPlan.Work]) -> [String] {
        let new = Dictionary(grouping: work.filter { $0.session == nil }, by: \.project).filter { $0.value.count > 1 }
        return work.filter { $0.number == 1 && new[$0.project] != nil }.map(\.name)
    }

    private func line(_ symbol: String, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.font(.callout).padding(.horizontal, 4).accessibilityElement(children: .combine)
    }

    static func words(branches: Int, _ kept: [String], looking: Int) -> String {
        if looking > 0 { return "Finds out which of them can have a branch of their own…" }
        let first = branches == 0 ? "None of them can have a branch of its own." : branches == 1 ? "One works on a branch and in a folder of its own. You take its work in when it is good."
            : "\(branches) work on branches of their own, each in its own folder, all at the same time. You take their work in when it is good."
        guard !kept.isEmpty else { return first }
        return first + (branches == 0 ? " They work in the folders of their projects." : " \(list(kept, most: 4)) work\(kept.count == 1 ? "s" : "") in the project's folder.") + " Open a row to see why."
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

/// In the panel of a command: what its sessions have done in the cloud or on
/// branches of their own, and the way into the project for it.
struct FleetHomeBar: View {
    let mission: Mission
    let fleet: FleetCenter
    @State private var showsBranches = false

    var body: some View {
        let ready = fleet.ready(mission), homecoming = fleet.homecomings[mission.id], branches = fleet.readyBranches(mission)
        if let homecoming, let words = homecoming.words {
            Notice(text: words, kind: .information) { Button("OK") { fleet.homecomings[mission.id] = nil } }.accessibilityIdentifier("project-control.fleet.home")
        }
        if let homecoming, homecoming.words == nil {
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("\(homecoming.done) of \(homecoming.count) done…").foregroundStyle(.secondary).monospacedDigit() }.padding(.horizontal, 4)
        } else {
            if !ready.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.to.line").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ready.count == 1 ? "One session has its work on GitHub" : "\(ready.count) sessions have their work on GitHub").fontWeight(.medium)
                        Text("Each on a branch of its own. Nothing is merged.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Only fetch the branches") { bring(opens: false) }.help("Makes the branches, and leaves the files of the projects as they are")
                    Button("Open them here") { bring(opens: true) }.help("Fetches the branches and opens each in its project. Work that is not committed is never touched.")
                        .accessibilityIdentifier("project-control.fleet.bring-home")
                }.padding(12).background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if !branches.isEmpty { self.branches(branches) }
        }
    }

    private func branches(_ branches: [(item: Mission.Item, copy: WorkCopy)]) -> some View {
        let copies = fleet.model.copies!, isOne = branches.count == 1
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isOne ? "One session has work on its own branch" : "\(branches.count) sessions have work on their own branches").fontWeight(.medium)
                    Text("Open one to look at it first, or take \(isOne ? "it" : "all of them") in.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(showsBranches ? "Not now" : "Take \(isOne ? "it" : "all") in…") { showsBranches.toggle() }.accessibilityIdentifier("project-control.fleet.take-in")
            }
            if showsBranches {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(branches, id: \.copy.id) { item, copy in
                        let work = copies.sight(copy.id).work
                        HStack(spacing: 8) {
                            Text(mission.project == nil ? item.name : item.title).fontWeight(.medium).lineLimit(1)
                            Text(work.map(CopyText.summary) ?? "").foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 6)
                            Text("into \(work?.target.map { ApplicationVisibleText.shown($0) } ?? "the project")").foregroundStyle(.secondary).lineLimit(1)
                        }.font(.callout)
                    }
                    HStack(spacing: 10) {
                        Text("Their commits go into the branch that is open in the project's folder. What is not committed yet becomes a commit first. Nothing is pushed.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(isOne ? "Take it in" : "Take \(branches.count) in") { showsBranches = false; Task { await fleet.takeAllIn(mission.id) } }.buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("project-control.fleet.take-in-now")
                    }.padding(.top, 4)
                }.padding(.leading, 26)
            }
        }.padding(12).background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        if let fleet = model.fleet, let part = fleet.part(of: session.id), let mission = fleet[mission: part.mission], !mission.isClosed, let item = mission[part.piece] {
            HStack(spacing: 8) {
                Image(systemName: item.state == .needsOwner ? PartLook.needsYou.symbol : "square.stack.3d.up")
                    .foregroundStyle(item.state == .needsOwner ? AnyShapeStyle(Palette.needsYou) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
                Text(Self.words(item, mission)).lineLimit(2)
                Spacer(minLength: 8)
                if session.state != .unclear {
                    if item.isUnsure { Button("Send them again") { fleet.sendAgain(part) }.help("Look on its page first whether they arrived") }
                    else if [.failed, .stopped, .needsOwner].contains(item.state) { Button("Go on") { fleet.goOn(mission.id, item.id) } }
                }
                Button("Show all") { mission.project.map { model.show($0) } ?? model.open(.home) }.help("Shows all of this command")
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
