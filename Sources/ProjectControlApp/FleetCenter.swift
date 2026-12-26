import Foundation
import Observation
import ProjectControlCore

/// Commands to all projects. The Manager says which projects a command is meant
/// for and what it means in each. The owner starts that, and from then on every
/// one of them has a session of its own, which goes on until it is done, needs
/// the owner, or is stopped.
@MainActor @Observable
final class FleetCenter {
    /// A command that has not begun: the Manager thinks about it, or its plan
    /// waits for the owner.
    struct Order: Identifiable {
        enum Step: Equatable { case thinking, planned, failed(String) }
        let id = UUID().uuidString.lowercased()
        let command: String
        let pictures: [Draft.Picture]
        let askedAt = Date()
        /// The tool the Manager thinks with.
        fileprivate(set) var provider: AgentProvider
        /// Exactly what it is told.
        fileprivate(set) var prompt = ""
        fileprivate(set) var step = Step.thinking
        fileprivate(set) var plan: FleetPlan?
        /// Folders of the plan of which nobody has said whether they trust them.
        fileprivate(set) var unknownFolders: Set<String> = []
        /// These, and those that the owner said they do not trust.
        var untrustedFolders: Set<String> = []
        /// The owner's changes to the plan.
        var skipped: Set<ProjectID> = []
        var trustsFolders = false
        /// It runs in the cloud, in every project that can. Only the owner says
        /// so: beside the command, in it, or in the plan.
        var isForCloud = false
        /// Whether each project can, and the tool this was found out for.
        var checks: [ProjectID: (tool: AgentProvider, check: CloudCheck)] = [:]

        var chosen: [FleetPlan.Work] { plan?.work.filter { !skipped.contains($0.project) } ?? [] }
    }

    /// Newest first, as the missions are.
    private(set) var orders: [Order] = []
    /// What runs or ran, with those that the owner has put away.
    private(set) var missions: [Mission] = []
    private(set) var settings = Mission.Settings()
    /// Whether Home's line speaks to all projects. Nil: not chosen yet.
    private(set) var asksAll: Bool?

    /// What came of bringing the work of a command home, by its ID.
    var homecomings: [String: Homecoming] = [:]
    @ObservationIgnored var away = Away()

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored private let workspace: WorkspaceModel
    @ObservationIgnored private var planners: [String: NativeAgentRuntime] = [:]
    /// They go along with the first prompt, and are not stored.
    @ObservationIgnored private var pictures: [String: [Draft.Picture]] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var isSteppingSoon = false
    /// When a tool that could not work was last asked how it stands.
    @ObservationIgnored private var askedAgain = Date.distantPast
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    /// How often it looks whether something that waits can go on.
    @ObservationIgnored var pace = Duration.seconds(2)
    /// A session that starts keeps the Mac busy for some seconds. One that takes
    /// longer waits for something else, such as a server that does not answer,
    /// and holds nobody up.
    private static let start: TimeInterval = 10
    @ObservationIgnored var room: () -> MacRoom = MacRoom.now

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        center.fleet = self
        workspace.activated = { [weak self] in self?.load() }
    }

    /// Those that Home shows.
    var shown: [Mission] { missions.filter { !$0.isClosed } }
    /// Whether Home's line speaks to all projects: what the owner chose last,
    /// and before that as soon as there are several.
    var speaksToAll: Bool { model.sessions.today.projects.count > 1 && asksAll ?? true }
    /// Whether Home shows this session as a part of its command.
    func shows(_ session: LiveSession?) -> Bool { session?.part.flatMap { self[mission: $0.mission] }.map { !$0.isClosed } ?? false }
    subscript(order id: String) -> Order? { orders.first { $0.id == id } }
    subscript(mission id: String) -> Mission? { missions.first { $0.id == id } }

    /// What works or waits only as long as the app runs. The cloud needs neither
    /// the app nor this Mac.
    var isAtWork: Bool { missions.contains { mission in !mission.isPaused && mission.items.contains { $0.isOpen && !($0.isInCloud && $0.state == .working) } } }

    // MARK: What is stored

    private func load() {
        let stored = workspace.state.command.fleet
        settings = stored.settings; asksAll = stored.asksAll
        // Nothing goes on by itself after a restart.
        missions = stored.missions.map { var mission = $0; mission.interrupted(); return mission }
        orders = []; pictures = [:]
    }

    private func save() {
        saving?.cancel(); saving = nil
        center.update { $0.fleet.keep(missions) }
    }

    /// Every save writes the whole encrypted checkpoint, so many changes at
    /// once share one.
    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func change(_ next: Mission.Settings) {
        guard next != settings else { return }
        settings = next
        center.update { $0.fleet.settings = next }
        // Another tool may not be able to do what the last one could.
        for order in orders where order.isForCloud { Task { await look(order.id) } }
    }

    func change(_ edit: (inout Mission.Settings) -> Void) {
        var next = settings
        edit(&next)
        change(next)
    }

    func ask(all: Bool) {
        guard all != asksAll else { return }
        asksAll = all
        center.update { $0.fleet.asksAll = all }
    }

    // MARK: The Manager

    /// The tool that the Manager thinks with: the owner's first choice, or the
    /// other one where that cannot work now.
    var thinker: AgentProvider {
        let first = workspace.state.preferences.preferredProvider
        return isUsable(first) || !isUsable(first.other) ? first : first.other
    }

    /// "/login" in a line that speaks to all: the tools that lack a sign-in, or
    /// another account for the one that the Manager thinks with.
    func signIn() {
        let missing = AgentProvider.allCases.filter { lacksSignIn($0, inCloud: true) }
        for provider in missing.isEmpty ? [thinker] : missing { center.openSignIn(provider) }
    }

    private func isUsable(_ provider: AgentProvider) -> Bool { obstacle(provider) == nil }

    /// Whether the owner has to sign in to a tool first. Its cloud can turn down
    /// a sign-in that is good on this Mac.
    func lacksSignIn(_ provider: AgentProvider, inCloud: Bool) -> Bool { workspace.signInProblem(provider) != nil || inCloud && cloud.refusedSignIns.contains(provider) }
    /// They have signed in, so what waited for it goes out.
    func signedIn(_ provider: AgentProvider) { cloud.signedIn(provider); step() }

    /// Why a tool cannot work right now, here or in its maker's cloud.
    private func obstacle(_ provider: AgentProvider, inCloud: Bool = false) -> String? {
        if workspace.configuration(provider).executablePath.isEmpty { return "\(provider.displayName) was not found on this Mac" }
        if lacksSignIn(provider, inCloud: inCloud) { return "Waits until you are signed in to \(provider.displayName)" }
        if workspace.readiness[provider]?.authenticated == false { return "\(provider.displayName) cannot work here yet" }
        return center.closedUntil(provider).map { "The plan of \(provider.displayName) is used up until \(TimeText.time($0))" }
    }

    /// Takes a command to all projects in the owner's own words.
    func give(_ command: String, _ pictures: [Draft.Picture] = [], inCloud: Bool = false) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, center.isOn else { return }
        center.typed(command, in: "")
        var order = Order(command: command, pictures: pictures, provider: thinker)
        order.isForCloud = inCloud && pictures.isEmpty
        orders.insert(order, at: 0)
        think(order.id)
    }

    /// Asks the Manager once more.
    func again(_ id: String) {
        guard let order = self[order: id], order.step != .thinking else { return }
        change(id) { $0.step = .thinking; $0.plan = nil; $0.skipped = []; $0.checks = [:]; $0.provider = thinker }
        think(id)
    }

    /// Takes a command back before it has begun, or puts an answer away.
    func drop(_ id: String) {
        orders.removeAll { $0.id == id }
        if let planner = planners.removeValue(forKey: id) { Task { await planner.shutdown() } }
    }

    private func change(_ id: String, _ change: (inout Order) -> Void) {
        if let index = orders.firstIndex(where: { $0.id == id }) { change(&orders[index]) }
    }

    private func think(_ id: String) {
        Task { [self] in
            guard let order = self[order: id] else { return }
            do {
                let (brief, left) = try await brief()
                let prompt = brief.prompt(for: order.command, after: workspace.state.command.fleet.talks)
                change(id) { $0.prompt = prompt }
                guard self[order: id] != nil else { return }
                var plan = try FleetPlan(try await answer(to: prompt, id, order.provider), command: order.command, brief: brief)
                if !plan.isAnswer { plan.left += left }
                // Only what runs here can be stopped here.
                let elsewhere = plan.stop.filter { center.session($0.id)?.canStop != true && cloud[$0.id].map(canEnd) != true }
                if !elsewhere.isEmpty {
                    plan.stop.removeAll { elsewhere.contains($0) }
                    plan.answer += "\n\n" + (elsewhere.count == 1 ? "“\(ApplicationVisibleText.shown(elsewhere[0].title))” runs outside Project Control, so stop it there."
                        : "\(elsewhere.count) of these sessions run outside Project Control, so stop them there.")
                }
                // One that never began has nothing to go on with.
                for index in plan.work.indices where plan.work[index].session.map({ $0.isInCloud && cloud[$0.id].map(cloud.hasBegun) != true }) == true { plan.work[index].session = nil }
                let folders = plan.work.map(\.folder), trust = await center.trust(of: folders)
                // The owner may have taken it back meanwhile.
                guard self[order: id]?.step == .thinking else { return }
                change(id) { $0.plan = plan; $0.unknownFolders = trust.unknown; $0.untrustedFolders = Set(folders).subtracting(trust.trusted); $0.step = .planned }
                planned(id, plan)
            } catch {
                change(id) { $0.step = .failed(error.localizedDescription) }
                guard case AgentRuntimeError.signedOut = error, self[order: id] != nil else { return }
                workspace.foundSignedOut(order.provider)
                center.openSignIn(order.provider, asksFirst: true) { [weak self] in self?.again(id) }
            }
        }
    }

    private func planned(_ id: String, _ plan: FleetPlan) {
        let names = plan.work.prefix(60).map(\.name).joined(separator: ", ")
        center.update { $0.fleet.add(FleetTalk(command: plan.command, answer: plan.answer + (names.isEmpty ? "" : " I chose: \(names)."), date: Date())) }
        guard !plan.isAnswer else { return }
        // The last plan counts: a new command may correct the one before it.
        orders.removeAll { $0.id != id && $0.step == .planned && $0.plan?.isAnswer == false }
        // The owner can also say in the command where it runs. That is only what
        // the Manager understood, so nothing goes to the cloud before they have
        // read the plan.
        let isHeard = plan.isInCloud == true && self[order: id]?.isForCloud == false
        if let place = plan.isInCloud { choose(inCloud: place, for: id) } else { Task { await look(id) } }
        if settings.startsAtOnce, !isHeard { start(id) } else { model.sessions.tell(plan) }
    }

    /// The facts about every project that the owner sees, and those left out.
    private func brief() async throws -> (FleetBrief, [FleetPlan.Left]) {
        // Versions and commits come from Git.
        while model.isReadingRepositories { try await Task.sleep(for: .milliseconds(50)) }
        if (model.repositoriesReadAt ?? .distantPast).timeIntervalSinceNow < -120 { await model.refreshRepositories() }
        var left: [FleetPlan.Left] = [], found: [(item: ProjectToday, folder: String)] = []
        for item in model.sessions.today.projects {
            func leave(_ reason: String) { left.append(.init(project: item.id, name: model.projectName(item.id), reason: reason)) }
            if center.choices.hiddenProjects.contains(item.id.rawValue) { leave("You have hidden it"); continue }
            guard let folder = ProjectFolders.main(item, model), FileManager.default.fileExists(atPath: folder) else { leave("Its folder is not on this Mac"); continue }
            found.append((item, folder))
        }
        guard !found.isEmpty else { throw AgentRuntimeError.unavailable("There is no project with a folder on this Mac yet. Add your project folders first.") }
        let folders = found.map(\.folder), names = await Task.detached { folders.map(FleetProject.files) }.value
        // Where nobody reads the plan first, words that others wrote in a
        // project have no say in what happens in the rest.
        let trusted = settings.startsAtOnce ? await center.trust(of: folders).trusted : Set(folders)
        let plans = workspace.planning.plans
        let projects = zip(found, names).map { found, files in
            FleetProject(today: found.item, name: model.projectName(found.item.id), folder: found.folder,
                goal: plans.first { workspace.canonicalProjectID($0.id) == found.item.id }?.goal ?? "", files: files, showsWords: trusted.contains(found.folder))
        }
        return (FleetBrief(projects, last: FleetState.outcomes(missions)), left)
    }

    /// One turn of the Manager, in a conversation of its own: it runs in Project
    /// Control's empty folder and has no tools.
    private func answer(to prompt: String, _ id: String, _ provider: AgentProvider) async throws -> RuntimeJSON {
        let planner = NativeAgentRuntime(configuration: workspace.configuration(provider))
        planners[id] = planner
        defer { planners[id] = nil; Task { await planner.shutdown() } }
        let events = await planner.events(), schema = try RuntimeJSON.parse(Data(FleetBrief.answerSchemaJSON.utf8))
        _ = try await planner.start(AgentSessionRequest(conversationID: "fleet-" + id, workspacePath: try workspace.madePlanningFolder(), outputSchema: schema, nativeSessionConfirmed: false))
        _ = try await planner.send(AgentTurnRequest(prompt: prompt, runID: id))
        var said: String?
        for await event in events {
            switch event {
            case let .binding(binding): workspace.keep(binding)
            case let .diagnostic(text): said = TerminalText.plain(String(text.suffix(600)))
            case .signedOut: throw AgentRuntimeError.signedOut(provider)
            case let .completed(_, status, result, structured):
                guard status == .succeeded else {
                    throw AgentRuntimeError.unavailable([result, said].compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? "The Manager did not answer. Try again.")
                }
                workspace.signInWasTaken(by: provider)
                return structured ?? .null
            default: continue
            }
        }
        throw AgentRuntimeError.unavailable("The Manager stopped before it answered. Try again.")
    }

    // MARK: The owner starts it, and may change it

    func edit(_ id: String, _ change: (inout Order) -> Void) { self.change(id, change) }
    func write(_ instruction: String, for id: String) { change(id) { $0.plan?.instruction = instruction } }
    func use(_ tool: AgentProvider, for project: ProjectID, in id: String) {
        change(id) { order in
            guard let index = order.plan?.work.firstIndex(where: { $0.project == project }) else { return }
            order.plan?.work[index].tool = tool
            // Only its own tool can go on with a session.
            if order.plan?.work[index].session?.provider != tool { order.plan?.work[index].session = nil }
        }
        Task { await look(id) }
    }

    /// The tool a project of a plan gets: the one that was named, or the one
    /// used there last.
    func tool(for work: FleetPlan.Work) -> AgentProvider { work.tool ?? settings.tool ?? center.preferredTool(in: work.folder) }

    /// The owner wants a project in it that the Manager left out.
    func include(_ project: ProjectID, in id: String) {
        guard let folder = folder(of: project) else { return }
        change(id) { $0.plan?.include(project, folder: folder) }
        Task {
            let trust = await center.trust(of: [folder])
            change(id) { $0.unknownFolders.formUnion(trust.unknown); if !trust.trusted.contains(folder) { $0.untrustedFolders.insert(folder) } }
            await look(id)
        }
    }

    /// Where a project's sessions run, if that is on this Mac.
    func folder(of project: ProjectID) -> String? {
        model.sessions.today.projects.first { $0.id == project }.flatMap { ProjectFolders.main($0, model) }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    /// Back to the line, to be said in other words.
    func rewrite(_ id: String) {
        guard let order = self[order: id] else { return }
        let desk = center.desk, draft = desk.draft
        drop(id)
        desk.chooseAll()
        // What is being written there meanwhile stays behind it.
        draft.show([order.command, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")); draft.pictures = order.pictures + draft.pictures
        desk.focus()
    }

    /// Starts what the Manager planned, as the owner has changed it.
    func start(_ id: String) {
        guard let order = self[order: id], order.step == .planned, let plan = order.plan, !plan.isAnswer, center.isOn else { return }
        let chosen = order.chosen, places = chosen.map { place(of: $0, in: order) }
        // What each project has for the cloud is read before anything begins.
        if places.contains(.looking) { Task { await look(id); start(id) }; return }
        let away = zip(chosen, places).filter { $1.isInCloud }, unknown = Set(away.map { tool(for: $0.0) }).filter { !cloud.hasAgreed(to: $0) }
        guard unknown.isEmpty else {
            // They may have gone away and expect it to run by now.
            if settings.startsAtOnce { model.sessions.tell(plan) }
            return cloud.allow(unknown.sorted { $0.rawValue < $1.rawValue }) { [weak self] in self?.start(id) }
        }
        orders.removeAll { $0.id == id }
        if order.trustsFolders { for work in chosen where order.unknownFolders.contains(work.folder) { center.decideTrust(work.folder, true) } }
        for record in plan.stop { if let session = center.session(record.id) { session.stop() } else if let session = cloud[record.id] { end(session) } }
        guard !chosen.isEmpty else { return }
        let items = zip(chosen, places).map { work, place in
            Mission.Item(project: work.project, name: work.name, folder: work.folder, provider: tool(for: work), keepsTool: work.tool != nil || settings.tool != nil,
                isInCloud: place.isInCloud, title: work.title, prompt: plan.prompt(for: work, inCloud: place.isInCloud), session: work.session?.nativeID)
        }
        let skipped = plan.work.filter { order.skipped.contains($0.project) }.map { FleetPlan.Left(project: $0.project, name: $0.name, reason: "You left it out") }
        let mission = Mission(command: plan.command, answer: plan.answer, left: skipped + plan.left, settings: settings, items: items)
        missions.insert(mission, at: 0)
        if !order.pictures.isEmpty { pictures[mission.id] = order.pictures }
        // Before anything goes out, so that a crash forgets nothing.
        save()
        workspace.recordAudit("Command to \(items.count) project\(items.count == 1 ? "" : "s") started" + (away.isEmpty ? "" : ", \(away.count) of them in the cloud"), target: FleetBrief.shownCommand(plan.command))
        carryOn(mission.id)
    }

    /// The owner has just started it or lets it go on, so they are asked for
    /// what it needs: first whether it may use a cloud, and then a sign-in.
    func carryOn(_ id: String) {
        step()
        let waiting = self[mission: id]?.items.filter { $0.state == .waiting } ?? [], unallowed = unallowed(waiting)
        guard unallowed.isEmpty else { return cloud.allow(unallowed) { [weak self] in self?.carryOn(id) } }
        for provider in AgentProvider.allCases where waiting.contains(where: { $0.provider == provider && lacksSignIn(provider, inCloud: $0.isInCloud) }) { center.openSignIn(provider, asksFirst: true) }
    }

    // MARK: Running it

    /// Starts what waits, as much as there is room for.
    func step(now: Date = Date()) {
        defer { wind(); stayAwake() }
        guard center.isOn, isAtWork else { return }
        askAgain(now)
        let mac = room(), underway = underway
        func works(_ session: LiveSession) -> Bool { session.isWorking || session.part.map(underway.contains) ?? false }
        var working = center.sessions.count(where: works), places = places(where: works)
        var starting = center.sessions.count { $0.hasBeenStarting(at: now).map { $0 < Self.start } ?? false }
        // They take no room here. A number that the owner chose counts them too.
        // Only until they have begun there do they need this Mac.
        var away = missions.reduce(0) { $0 + $1.items.count { $0.isInCloud && $0.state == .working } }, leaving = leaving
        // The oldest command goes first.
        for mission in missions.reversed() where !mission.isPaused {
            for item in mission.items where item.state == .waiting && item.notBefore ?? .distantPast <= now {
                let part = LiveSession.Part(mission: mission.id, project: item.project), folder = SessionListingState.canonicalFolder(item.folder)
                var reason = obstacle(item.provider, inCloud: item.isInCloud), provider = item.provider
                let limit = mission.settings.parallel, all = working + (limit == nil ? 0 : away)
                if item.isInCloud {
                    if !cloud.hasAgreed(to: provider) { reason = "Waits for your permission" }
                    if reason == nil { reason = busy(part, item) }
                    if reason == nil, let limit, all >= limit { reason = MacRoom.Obstacle.enough.words }
                    if reason == nil, !isThere(item) { reason = mac.obstacle(working: leaving, starting: leaving, limit: nil)?.words; if reason == nil { leaving += 1 } }
                    if let reason { wait(part, reason) } else { away += 1; sendAway(part, item) }
                    continue
                }
                if reason != nil, !item.keepsTool, !item.hasBegun, isUsable(provider.other) { reason = nil; provider = provider.other }
                if reason == nil, let other = places[folder], other != part { reason = "Waits for another session in this project" }
                if reason == nil { reason = mac.obstacle(working: all, starting: starting, limit: limit)?.words }
                if let reason { wait(part, reason); continue }
                if provider != item.provider { change(mission: mission.id) { $0.move(item.project, to: provider) } }
                working += 1; starting += 1; places[folder] = part
                send(part)
            }
        }
    }

    /// A tool that cannot work may only have been too slow to say how it stands,
    /// or its owner has repaired it. It is asked again while something waits.
    private func askAgain(_ now: Date) {
        let tools = AgentProvider.allCases.filter { tool in
            workspace.readiness[tool].map { !$0.authenticated && !$0.needsSignIn } ?? false
                && missions.contains { !$0.isPaused && $0.items.contains { $0.state == .waiting && $0.provider == tool } }
        }
        guard !tools.isEmpty, !workspace.isCheckingEngines, now.timeIntervalSince(askedAgain) > 30 else { return }
        askedAgain = now
        Task { await workspace.checkEngines(tools) }
    }

    /// The parts that sessions on this Mac work on. One that was just sent
    /// something may not show yet that it works.
    private var underway: Set<LiveSession.Part> {
        Set(missions.flatMap { mission in mission.items.filter { $0.state == .working && !$0.isInCloud }.map { LiveSession.Part(mission: mission.id, project: $0.project) } })
    }

    /// Where somebody works now, and on what: two sessions at once would change
    /// the same files.
    private func places(where works: (LiveSession) -> Bool) -> [String: LiveSession.Part?] {
        var places: [String: LiveSession.Part?] = [:]
        for record in model.sessions.today.working where center.session(record.id) == nil && !record.isInCloud { places[SessionListingState.canonicalFolder(record.folder)] = .some(nil) }
        for session in center.sessions where works(session) || session.resting != nil { places[session.folder] = .some(session.part) }
        return places
    }

    private func wait(_ part: LiveSession.Part, _ reason: String) {
        guard self[part]?.hold != reason else { return }
        change(mission: part.mission) { $0.wait(part.project, reason) }
        if let session = session(part), session.resting != nil { session.rest(reason) }
    }

    private func send(_ part: LiveSession.Part) {
        guard let mission = self[mission: part.mission], let item = mission[part.project] else { return }
        let session = session(part) ?? open(item, part, mission)
        change(mission: part.mission) { $0.sent(part.project) }
        session.order(item.prompt ?? WorkReport.resume, item.hasBegun ? [] : pictures[part.mission] ?? [])
    }

    private func open(_ item: Mission.Item, _ part: LiveSession.Part, _ mission: Mission) -> LiveSession {
        var settings = center.choices.startSettings(item.provider)
        settings.level = mission.settings.level
        if let native = item.session {
            let session = center.open(AgentSessionRecord(provider: item.provider, nativeID: native, title: item.title, folder: item.folder, activity: .past))
            session.part = part
            session.setLevel(settings.level)
            return session
        }
        let session = center.new(item.provider, in: item.folder, settings: settings, title: item.title)
        session.part = part
        return session
    }

    /// The session of one part, while it is open here.
    func session(_ part: LiveSession.Part) -> LiveSession? { center.sessions.first { $0.part == part } }
    subscript(part: LiveSession.Part) -> Mission.Item? { self[mission: part.mission]?[part.project] }

    func change(mission id: String, _ change: (inout Mission) -> Void) {
        guard let index = missions.firstIndex(where: { $0.id == id }) else { return }
        let before = missions[index]
        var next = before
        change(&next)
        guard next != before else { return }
        missions[index] = next
        saveSoon()
        if next.isOver, !before.isOver { pictures[id] = nil; model.sessions.tell(next) }
    }

    func stepSoon() {
        guard !isSteppingSoon else { return }
        isSteppingSoon = true
        Task { isSteppingSoon = false; step() }
    }

    /// As long as something waits, it looks again and again.
    private func wind() {
        guard clock == nil, isAtWork else { return }
        clock = Task { [weak self] in
            while let pace = self?.pace {
                try? await Task.sleep(for: pace)
                guard !Task.isCancelled, let self else { return }
                guard isAtWork else { clock = nil; return stayAwake() }
                step()
            }
        }
    }

    /// The Mac does not go to sleep by itself in the middle of the work.
    private func stayAwake() {
        let works = isAtWork && center.sessions.contains { $0.part != nil && $0.isWorking && !$0.needsOwner } || isLeaving
        if works, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sessions work on a command to all projects") }
        else if !works, let token = awake { ProcessInfo.processInfo.endActivity(token); awake = nil }
    }

    // MARK: What its sessions report

    func identified(_ session: LiveSession, as native: String) {
        guard let part = session.part else { return }
        change(mission: part.mission) { mission in
            mission.identified(part.project, as: native)
            if session.hasReadOrder { mission.arrived(part.project) }
        }
    }

    func arrived(_ session: LiveSession) {
        guard let part = session.part else { return }
        change(mission: part.mission) { mission in
            if let native = session.nativeID { mission.identified(part.project, as: native) }
            mission.arrived(part.project)
        }
        // It works now, so the next ones may begin.
        if self[mission: part.mission]?.items.contains(where: { $0.state == .waiting }) == true { stepSoon() }
    }

    /// The tool did not take what was sent.
    func returned(_ session: LiveSession, _ prompt: String, _ reason: String?) {
        guard let part = session.part, self[part]?.state == .working else { return }
        change(mission: part.mission) { $0.returned(part.project, prompt, reason) }
        if self[part]?.state == .waiting { session.rest(reason == nil ? "Waits for a moment" : "Tries again in a moment") }
        stepSoon()
    }

    /// A turn is over, and the session has come to rest.
    func ended(_ session: LiveSession, _ end: TimelineTurnEnd) {
        guard let part = session.part else { return }
        let turn = session.lastTurn, reopens = end.outcome == .failed ? center.closedUntil(session.provider) : nil
        // Codex ends its turn with a plan, and the owner decides about that.
        let report = turn.hasPlan ? WorkReport(.needsOwner, "Its plan waits for you") : turn.answer.flatMap(WorkReport.read)
        let ending = Mission.Ending(end, report: report, didWork: turn.didWork, isOwners: turn.isOwners, reopensAt: reopens)
        change(mission: part.mission) { $0.ended(part.project, ending) }
        switch self[part]?.state {
        case .waiting where reopens == nil && self[mission: part.mission]?.isPaused == false: session.rest("Goes on in a moment")
        case .needsOwner: ask(session, self[part])
        // Its command tells how it went, so it is no news of its own.
        case .waiting, .done: center.seen(session)
        default: break
        }
        stepSoon()
    }

    /// The owner opened a session, perhaps one of a command from before.
    func opened(_ session: LiveSession) {
        guard session.part == nil, let native = session.nativeID else { return }
        for mission in missions where !mission.isClosed {
            guard let item = mission.items.first(where: { $0.session == native && $0.provider == session.provider }) else { continue }
            session.part = LiveSession.Part(mission: mission.id, project: item.project)
            if item.state == .needsOwner { ask(session, item) }
            return
        }
    }

    /// Where it says nothing, the owner talks with it and knows.
    private func ask(_ session: LiveSession, _ item: Mission.Item?) {
        session.ask(item.flatMap { $0.words.isEmpty ? nil : $0.words })
    }

    /// The owner leaves a session that asked for them as it is.
    func leave(_ session: LiveSession) {
        if let part = session.part { change(mission: part.mission) { $0.stop(part.project) } }
        session.ask(nil)
        center.seen(session)
    }

    func ownerWrote(_ session: LiveSession) {
        guard let part = session.part else { return }
        change(mission: part.mission) { $0.ownerWrote(part.project) }
    }

    func stopped(_ session: LiveSession) {
        guard let part = session.part, self[part]?.isOpen == true else { return }
        change(mission: part.mission) { $0.stop(part.project) }
        stepSoon()
    }

    /// The app ends, or runs the tools no more.
    func interrupted() {
        for order in orders where order.step == .thinking { drop(order.id) }
        clock?.cancel(); clock = nil
        for mission in missions { change(mission: mission.id) { $0.interrupted() } }
        save()
        stayAwake()
    }

    // MARK: What the owner does with one that runs

    private func sessions(of id: String) -> [LiveSession] { center.sessions.filter { $0.part?.mission == id } }

    /// Ends what runs, starts nothing more, and lets go of what asked.
    func stop(_ id: String) {
        let items = self[mission: id]?.items.filter { $0.isOpen || $0.state == .needsOwner } ?? []
        change(mission: id) { $0.stop() }
        for session in sessions(of: id) { stop(session) }
        for item in items { letGo(item) }
        stepSoon()
    }

    /// Ends the part of one project.
    func stop(_ part: LiveSession.Part) {
        let item = self[part]
        change(mission: part.mission) { $0.stop(part.project) }
        if let session = session(part) { stop(session) }
        if let item, item.isOpen || item.state == .needsOwner { letGo(item) }
        stepSoon()
    }

    private func stop(_ session: LiveSession) {
        if session.canStop { session.stop() } else if session.asking != nil { leave(session) }
    }

    /// What runs goes on to the end of its turn.
    func pause(_ id: String) {
        change(mission: id) { $0.isPaused = true }
        for session in sessions(of: id) where session.resting != nil { session.rest(nil); center.seen(session) }
        stayAwake()
    }

    /// Lets one project's part go on, or all that is not done.
    func goOn(_ id: String, _ project: ProjectID? = nil) {
        // Where nobody knows what has arrived, its own page comes first.
        let unclear = self[mission: id]?.items.filter(isUnclear).map(\.project) ?? []
        if let project, unclear.contains(project) { return show(LiveSession.Part(mission: id, project: project)) }
        change(mission: id) { $0.goOn(project, except: Set(unclear)) }
        carryOn(id)
    }

    /// Lets one go on without an answer to what it asked.
    func goOn(_ session: LiveSession) {
        guard let part = session.part else { return }
        session.ask(nil)
        goOn(part.mission, part.project)
    }

    /// Puts it away. Its sessions stay where they are.
    func close(_ id: String) {
        stop(id)
        change(mission: id) { $0.isClosed = true }
    }

    /// Goes to the session of one part.
    func show(_ part: LiveSession.Part) {
        if let session = session(part) { return model.show(session) }
        guard let item = self[part], let native = item.session else { return model.show(part.project) }
        if item.isInCloud { if let session = cloud[native] { model.show(session) } else { model.show(part.project) }; return }
        let id = AgentSessionRecord.identifier(provider: item.provider, nativeID: native)
        model.sessions.open(model.sessions.catalog.sessions.first { $0.id == id }
            ?? AgentSessionRecord(provider: item.provider, nativeID: native, title: item.title, folder: item.folder, activity: .past))
    }
}
