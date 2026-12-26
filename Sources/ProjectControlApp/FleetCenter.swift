import Foundation
import Observation
import ProjectControlCore

/// Commands to all projects, or to the Manager of one. Each is a message in the
/// conversation with the Manager (`ManagerCenter`), who looks into the projects
/// and answers, or says which projects it is meant for, what it means in each,
/// and how many sessions do it. The owner starts that, and from then on every
/// piece has a session of its own, which goes on until it is done, needs the
/// owner, or is stopped.
@MainActor @Observable
final class FleetCenter {
    /// A command that has not begun: the Manager thinks about it, or its plan
    /// waits for the owner.
    struct Order: Identifiable {
        enum Step: Equatable { case thinking, planned, failed(String) }
        let id = UUID().uuidString.lowercased()
        let command: String
        let pictures: [Draft.Picture]
        /// Whose Manager was asked. Nil: that of all projects.
        let project: ProjectID?
        /// The owner wrote it on the Manager's own page.
        var isFromPage = false
        let askedAt = Date()
        /// The tool the Manager thinks with.
        fileprivate(set) var provider: AgentProvider
        /// The conversation it stands in, and the message there that the answer
        /// is waited for.
        fileprivate(set) var conversation = "", message = ""
        /// It goes out by itself as soon as somebody has signed in to the tool.
        fileprivate(set) var waitsForSignIn = false
        /// Why the plan waits for the owner where plans start at once.
        fileprivate(set) var hold: String?
        /// Why the owner's word alone did not start it.
        fileprivate(set) var asks: String?
        /// Nothing was said after it in its conversation, so "yes" means it.
        fileprivate(set) var isLast = true
        /// Exactly what the Manager is told with it.
        fileprivate(set) var prompt = ""
        fileprivate(set) var step = Step.thinking
        fileprivate(set) var plan: FleetPlan?
        /// Folders of the plan of which nobody has said whether they trust them.
        fileprivate(set) var unknownFolders: Set<String> = []
        /// These, and those that the owner said they do not trust.
        var untrustedFolders: Set<String> = []
        /// The owner's changes to the plan.
        var skipped: Set<WorkPiece> = []
        var trustsFolders = false
        /// Where new sessions work, as far as each project can. Only the owner
        /// says that it runs in the cloud: beside the command, in it, or in the
        /// plan.
        var place = WorkPlace.folder
        var isForCloud: Bool { place == .cloud }
        /// The owner said so for this command, and not as a rule.
        fileprivate(set) var isPlaceChosen = false
        /// Whether each can run in the cloud, and the tool this was found out for.
        var checks: [WorkPiece: (tool: AgentProvider, check: CloudCheck)] = [:]
        /// Whether a session can have a branch of its own, by project folder.
        var copies: [String: CopyCheck] = [:]

        var chosen: [FleetPlan.Work] { plan?.work.filter { !skipped.contains($0.id) } ?? [] }
    }

    /// Newest first, as the missions are.
    private(set) var orders: [Order] = []
    /// What runs or ran, with those that the owner has put away.
    private(set) var missions: [Mission] = []
    private(set) var settings = Mission.Settings()
    /// Whether Home's line speaks to all projects. Nil: not chosen yet.
    private(set) var asksAll: Bool?

    /// The conversations with the Manager.
    private(set) var managers: ManagerCenter!

    /// What came of bringing the work of a command home, by its ID.
    var homecomings: [String: Homecoming] = [:]
    @ObservationIgnored var away = Away()

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored private let workspace: WorkspaceModel
    /// They go along with the first prompt, and are not stored.
    @ObservationIgnored private var pictures: [String: [Draft.Picture]] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// The last answer of a Manager that is being taken in.
    @ObservationIgnored private var arrival: Task<Void, Never>?
    /// How many turns a conversation with a Manager has had since the app began.
    @ObservationIgnored private var turns: [String: Int] = [:]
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
        managers = ManagerCenter(self)
        center.fleet = self
        workspace.activated = { [weak self] in self?.load() }
    }

    /// Those that Home shows.
    var shown: [Mission] { missions.filter { !$0.isClosed } }
    /// Those that were given to the Manager of one project.
    func shown(about project: ProjectID) -> [Mission] { shown.filter { $0.project.map(workspace.canonicalProjectID) == project } }
    func orders(about project: ProjectID) -> [Order] { orders.filter { $0.project == project } }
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
        managers.load(stored.conversations)
    }

    func save() {
        saving?.cancel(); saving = nil
        center.update { $0.fleet.keep(missions); $0.fleet.keep(managers.conversations) }
    }

    /// Every save writes the whole encrypted checkpoint, so many changes at
    /// once share one.
    func saveSoon() {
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
        managers.apply(next)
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

    /// The tool that the Manager thinks with: the one that the owner chose for it
    /// or uses first, or the other one where that cannot work now.
    var thinker: AgentProvider {
        let first = settings.manager ?? workspace.state.preferences.preferredProvider
        return isUsable(first) || !isUsable(first.other) ? first : first.other
    }

    /// "/login" in a line that speaks to all: the tools that lack a sign-in, or
    /// another account for the one that the Manager thinks with.
    func signIn() {
        let missing = AgentProvider.allCases.filter { lacksSignIn($0, inCloud: true) }
        for provider in missing.isEmpty ? [thinker] : missing { center.openSignIn(provider) }
    }

    func isUsable(_ provider: AgentProvider) -> Bool { obstacle(provider) == nil }

    /// Whether the owner has to sign in to a tool first. Its cloud can turn down
    /// a sign-in that is good on this Mac.
    func lacksSignIn(_ provider: AgentProvider, inCloud: Bool) -> Bool { workspace.signInProblem(provider) != nil || inCloud && cloud.refusedSignIns.contains(provider) }
    /// They have signed in, so what waited for it goes out.
    func signedIn(_ provider: AgentProvider) {
        cloud.signedIn(provider)
        for order in orders where order.waitsForSignIn && order.provider == provider {
            // It may still stand in its conversation, which sends it itself.
            if managers.session(order.conversation)?.isUnread(order.message) == true { change(order.id) { $0.step = .thinking; $0.waitsForSignIn = false } } else { again(order.id) }
        }
        step()
    }

    /// Why a tool cannot work right now, here or in its maker's cloud.
    private func obstacle(_ provider: AgentProvider, inCloud: Bool = false) -> String? {
        if workspace.configuration(provider).executablePath.isEmpty { return "\(provider.displayName) was not found on this Mac" }
        if lacksSignIn(provider, inCloud: inCloud) { return "Waits until you are signed in to \(provider.displayName)" }
        if workspace.readiness[provider]?.authenticated == false { return "\(provider.displayName) cannot work here yet" }
        return center.closedUntil(provider).map { "The plan of \(provider.displayName) is used up until \(TimeText.time($0))" }
    }

    /// Takes a command to all projects, or to the Manager of one, in the owner's
    /// own words: they are the next message of the conversation with it.
    /// `isChosen`: they said for this command where it runs. Returns why it was
    /// not taken.
    @discardableResult
    func give(_ command: String, _ pictures: [Draft.Picture] = [], in place: WorkPlace = .folder, isChosen: Bool = false, about project: ProjectID? = nil) -> String? {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return "Say what should be done." }
        guard center.isOn else { return "Allow Project Control to run Codex and Claude Code first." }
        if pictures.isEmpty, starts(with: command, about: project) { return nil }
        center.typed(command, in: project.flatMap(folder) ?? "")
        var order = Order(command: command, pictures: pictures, project: project, provider: thinker)
        order.place = place == .cloud && !pictures.isEmpty ? .folder : place
        order.isPlaceChosen = isChosen
        // The answer before it stands in the conversation.
        orders.removeAll { $0.project == project && $0.step == .planned && $0.plan?.isAnswer == true }
        orders.insert(order, at: 0)
        say(order.id)
        return nil
    }

    /// Sends the command to the Manager.
    private func say(_ id: String) {
        guard let order = self[order: id] else { return }
        let session = managers.next(about: order.project)
        // Each command is a turn of its own, so that it is clear which answer
        // belongs to it.
        let prompt = SessionPrompt(text: order.command, pictures: order.pictures.map(\.prompt), timing: session.isWorking ? .later : .next)
        change(id) { $0.provider = session.provider; $0.conversation = session.manages?.conversation ?? ""; $0.message = prompt.id }
        session.give(prompt)
    }

    /// Messages of a conversation that wait for their answer.
    func thinking(in conversation: String) -> [String] { orders.filter { $0.conversation == conversation && $0.step == .thinking }.map(\.message) }

    /// The tool gave these back unread, because another one was stopped. They go
    /// out again in their order.
    func sayAgain(_ messages: [String]) {
        guard center.isOn else { return }
        for order in orders.reversed() where order.step == .thinking && messages.contains(order.message) { say(order.id) }
    }

    /// Asks the Manager once more.
    func again(_ id: String) {
        guard let order = self[order: id], order.step != .thinking else { return }
        managers.session(order.conversation)?.forget(order.message)
        change(id) { $0.step = .thinking; $0.plan = nil; $0.hold = nil; $0.asks = nil; $0.isLast = true; $0.skipped = []; $0.checks = [:]; $0.copies = [:]; $0.waitsForSignIn = false }
        say(id)
    }

    /// Takes a command back before it has begun, or puts an answer away.
    func drop(_ id: String) {
        guard let order = self[order: id] else { return }
        orders.removeAll { $0.id == id }
        if order.step == .thinking || order.waitsForSignIn { managers.takeBack(order.message, in: order.conversation) } else { managers.saw(order.conversation) }
        guard order.step == .planned, order.plan?.isAnswer == false else { return }
        managers.waits(order.conversation, plan: nil)
        managers.say(.init(.note, "You discarded this plan.", told: "The owner discarded your last plan."), in: order.conversation)
    }

    private func change(_ id: String, _ change: (inout Order) -> Void) {
        if let index = orders.firstIndex(where: { $0.id == id }) { change(&orders[index]) }
    }

    // MARK: What the Manager answers

    /// What it was told with a message, for the owner to read.
    func told(_ message: String, _ words: String) {
        for order in orders where order.message == message { change(order.id) { $0.prompt = words + "\n\n" + order.command } }
    }

    /// The app asks once more by itself, and its answer counts for these.
    func follow(_ messages: [String], with next: String) {
        for order in orders where order.step == .thinking && messages.contains(order.message) { change(order.id) { $0.message = next } }
    }

    func failed(_ messages: [String], _ reason: String) {
        for order in orders where order.step == .thinking && messages.contains(order.message) { change(order.id) { $0.step = .failed(reason) } }
    }

    /// The owner stopped it in the conversation, where the words stand.
    func stopped(_ messages: [String]) { orders.removeAll { $0.step == .thinking && messages.contains($0.message) } }

    /// Nobody is signed in to the tool of a conversation. What stands in it goes
    /// out as soon as somebody is.
    func waitsForSignIn(in conversation: String, _ provider: AgentProvider) {
        for order in orders where order.step == .thinking && order.conversation == conversation {
            change(order.id) { $0.step = .failed("Sign in to \(provider.displayName) first. This goes out as soon as you have."); $0.waitsForSignIn = true }
        }
    }

    /// The tool did not read a message. Returns whether it came from here, and
    /// not from the page of the conversation.
    func returned(_ message: String, _ reason: String?, staysHere: Bool) -> Bool {
        guard let order = orders.first(where: { $0.message == message }) else { return false }
        if order.waitsForSignIn { return true }
        if let reason { change(order.id) { $0.step = .failed(reason) }; return true }
        orders.removeAll { $0.id == order.id }
        // The owner is on that page and has just taken it back there.
        guard !staysHere else { return false }
        putBack(order)
        return true
    }

    /// The Manager has answered. `told`: what it knew. What it wants to have done
    /// waits for the owner as a plan.
    func answered(_ messages: [String], _ found: FleetPlan, _ told: ManagerCenter.Told?, in scope: LiveSession.Managing) {
        // The answer can be read by now. A plan in it is there only when it is
        // known whom the owner trusts.
        let session = found.isAnswer ? nil : managers.session(scope.conversation), before = arrival, turn = turns[scope.conversation]
        session?.plansToCome += 1
        arrival = Task { [self] in
            // One after the other, so that the last plan comes last here too.
            await before?.value
            defer { session?.plansToCome -= 1 }
            var plan = found
            if !plan.isAnswer { plan.left += told?.left ?? [] }
            // Only what runs here can be stopped here.
            let elsewhere = plan.stop.filter { center.session($0.id)?.canStop != true && cloud[$0.id].map(canEnd) != true }
            if !elsewhere.isEmpty {
                plan.stop.removeAll { elsewhere.contains($0) }
                let words = elsewhere.count == 1 ? "“\(ApplicationVisibleText.shown(elsewhere[0].title))” runs outside Project Control, so stop it there."
                    : "\(elsewhere.count) of these sessions run outside Project Control, so stop them there."
                plan.answer += "\n\n" + words
                managers.say(.init(.note, words), in: scope.conversation)
            }
            // One that never began has nothing to go on with.
            for index in plan.work.indices where plan.work[index].session.map({ $0.isInCloud && cloud[$0.id].map(cloud.hasBegun) != true }) == true { plan.work[index].session = nil }
            let folders = plan.work.map(\.folder), strangers = plan.isAnswer ? [] : managers[scope.conversation]?.strangers ?? []
            let trust: (trusted: Set<String>, unknown: Set<String>) = if plan.isAnswer { ([], []) } else { await center.trust(of: folders + strangers) }
            // Commands that came together have one answer, and the last one keeps
            // it. The owner may have taken them back meanwhile.
            let asked = orders.filter { messages.contains($0.message) }
            var id = asked.first { $0.step == .thinking }?.id
            orders.removeAll { order in order.id != id && order.step == .thinking && messages.contains(order.message) }
            if id == nil, asked.isEmpty, !plan.isAnswer { id = insert(plan, messages.last ?? "", told, in: scope) }
            if told != nil, !plan.command.isEmpty { keep(plan) }
            guard let id else {
                // They asked it on the page of the conversation, and may have left it.
                if told != nil, asked.isEmpty { model.sessions.tell(plan) }
                return
            }
            change(id) {
                $0.plan = plan; $0.unknownFolders = trust.unknown.intersection(folders); $0.untrustedFolders = Set(folders).subtracting(trust.trusted); $0.step = .planned
                $0.isLast = turns[scope.conversation] == turn
                if !trust.trusted.isSuperset(of: strangers) { $0.hold = "In this conversation the Manager could read in folders that you do not trust, so this plan waits for you." }
            }
            planned(id, plan)
        }
    }

    /// A turn of a conversation is over, whatever came of it. What was planned
    /// there before is not what was said last any more.
    func saidMore(in conversation: String, than messages: [String]) {
        turns[conversation, default: 0] += 1
        for order in orders where order.conversation == conversation && order.isLast && !messages.contains(order.message) { change(order.id) { $0.isLast = false } }
    }

    /// A plan for something that the owner wrote on the page of the conversation.
    private func insert(_ plan: FleetPlan, _ message: String, _ told: ManagerCenter.Told?, in scope: LiveSession.Managing) -> String {
        var order = Order(command: plan.command, pictures: [], project: scope.project, provider: managers[scope.conversation]?.provider ?? thinker)
        order.isFromPage = true; order.conversation = scope.conversation; order.message = message
        order.prompt = [managers.session(scope.conversation).flatMap(managers.whatWasTold), plan.command].compactMap(\.self).joined(separator: "\n\n")
        order.place = scope.project == nil ? settings.place : scope.project.flatMap(folder).map { model.copies.usualPlace(in: $0) } ?? .folder
        orders.insert(order, at: 0)
        return order.id
    }

    /// The owner looks at a conversation, where the answers stand.
    func seenAnswers(in conversation: String) { orders.removeAll { $0.conversation == conversation && $0.step == .planned && $0.plan?.isAnswer == true } }

    /// What was said is there for a conversation that goes on from this one.
    private func keep(_ plan: FleetPlan) {
        let names = plan.work.prefix(60).map { plan.project == nil ? $0.name : "“\($0.title)”" }.joined(separator: ", ")
        center.update { $0.fleet.add(FleetTalk(command: plan.command, answer: plan.answer + (names.isEmpty ? "" : " I chose: \(names)."), date: Date(), project: plan.project)) }
    }

    private func planned(_ id: String, _ plan: FleetPlan) {
        guard !plan.isAnswer else {
            // Who has the conversation before them has read it there.
            if self[order: id].flatMap({ managers.session($0.conversation) })?.isOnScreen == true { orders.removeAll { $0.id == id } }
            return model.sessions.tell(plan)
        }
        // The last plan counts: a new command may correct the one before it.
        orders.removeAll { $0.id != id && $0.step == .planned && $0.plan?.isAnswer == false && $0.project == plan.project }
        if let order = self[order: id] { managers.waits(order.conversation, plan: id) }
        // The owner can also say in the command where it runs. That is only what
        // the Manager understood, so nothing goes to the cloud before they have
        // read the plan.
        let before = self[order: id]?.place ?? .folder, isHeard = plan.place == .cloud && before != .cloud
        var place = plan.place ?? before
        // On this Mac it is with a branch of its own as well.
        if plan.place == .folder, before == .copy { place = .copy }
        // Several sessions in one folder would have to wait for each other.
        if plan.project != nil, plan.place == nil, place == .folder, self[order: id]?.isPlaceChosen == false, plan.work.count(where: { $0.session == nil }) > 1 { place = .copy }
        if place != .cloud || self[order: id]?.pictures.isEmpty == true { change(id) { $0.place = place } }
        Task { await look(id) }
        if settings.startsAtOnce, !isHeard, self[order: id]?.hold == nil { start(id) } else { model.sessions.tell(plan) }
    }

    // MARK: What the Manager is told

    /// Where projects lie, and which of these folders the Manager may look into.
    /// Where nobody reads the plan first, words that others wrote in a project
    /// have no say in what happens in the rest, so only trusted ones count.
    private func open(_ folders: [String]) async -> (reads: [String: String], strangers: [String]) {
        let trusted = await center.trust(of: folders).trusted, open = settings.startsAtOnce ? folders.filter(trusted.contains) : folders
        let real = open.compactMap { folder in FolderTrust.real(folder).map { (folder, $0) } }
        return (Dictionary(real, uniquingKeysWith: { first, _ in first }), open.filter { !trusted.contains($0) })
    }

    /// Every project that the owner sees and that has a folder here, or this one
    /// alone, and those left out. `others`: what the Manager hears of the latter,
    /// each with its folder. Of a hidden one it hears nothing.
    private func known(about project: ProjectID?) throws -> (found: [(item: ProjectToday, folder: String)], left: [FleetPlan.Left], others: [FleetBrief.Other]) {
        if let project {
            guard let item = model.sessions.today.projects.first(where: { $0.id == project }), let folder = folder(of: project) else {
                throw AgentRuntimeError.unavailable("This project has no folder on this Mac.")
            }
            return ([(item, folder)], [], [])
        }
        var left: [FleetPlan.Left] = [], found: [(item: ProjectToday, folder: String)] = [], others: [FleetBrief.Other] = []
        for item in model.sessions.today.projects {
            let name = model.projectName(item.id)
            func leave(_ reason: String) { left.append(.init(project: item.id, name: name, reason: reason)) }
            if center.choices.hiddenProjects.contains(item.id.rawValue) { leave("You have hidden it"); continue }
            let folder = ProjectFolders.main(item, model).flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            if center.isPaused(item.id) { leave("You have paused it"); others.append(.init(name: name, reason: "the owner has paused it", reads: folder)); continue }
            guard let folder else { leave("Its folder is not on this Mac"); others.append(.init(name: name, reason: "its folder is not on this Mac")); continue }
            found.append((item, folder))
        }
        guard !found.isEmpty || others.contains(where: { $0.reads != nil }) else { throw AgentRuntimeError.unavailable("There is no project with a folder on this Mac yet. Add your project folders first.") }
        return (found, left, others)
    }

    /// The folders that the Manager may look into, by their real names.
    func reads(about project: ProjectID?) async throws -> [String] {
        let known = try known(about: project), folders = known.found.map(\.folder) + known.others.compactMap(\.reads), reads = await open(folders).reads
        return folders.compactMap { reads[$0] }
    }

    /// The facts about every project that the owner sees, or about one as many as
    /// are known, with those left out and the folders that the owner does not
    /// trust and that the Manager can read all the same.
    func brief(about project: ProjectID?, bytes: Int) async throws -> (brief: FleetBrief, left: [FleetPlan.Left], strangers: [String]) {
        // Versions and commits come from Git.
        while model.isReadingRepositories { try await Task.sleep(for: .milliseconds(50)) }
        if project == nil, (model.repositoriesReadAt ?? .distantPast).timeIntervalSinceNow < -120 { await model.refreshRepositories() }
        let (found, left, others) = try known(about: project), folders = found.map(\.folder), (reads, strangers) = await open(folders + others.compactMap(\.reads))
        let names = await Task.detached { folders.map(FleetProject.files) }.value, plans = workspace.planning.plans
        var work = FleetState.work(missions)
        for record in project == nil ? [] : found[0].item.sessions.prefix(60) {
            if let words = model.copies.words(about: record) { work[record.id] = [work[record.id], words].compactMap(\.self).joined(separator: "; ") }
        }
        let projects = zip(found, names).map { found, files in
            let id = found.item.id, context = project == nil ? nil : center.choices.contexts[id.rawValue]
            return FleetProject(today: found.item, name: model.projectName(id), folder: found.folder, goal: plans.first { workspace.canonicalProjectID($0.id) == id }?.goal ?? "",
                files: files, showsWords: reads[found.folder] != nil, instructions: context?.instructions ?? "", notes: context?.kept.map(\.text) ?? [],
                work: work.filter { id, _ in found.item.sessions.contains { $0.id == id } }, reads: reads[found.folder])
        }
        let last = FleetState.outcomes(missions)
        if let project { return (FleetBrief(about: projects[0], last: last[project], bytes: bytes), left, strangers) }
        var brief = FleetBrief(projects, last: last, bytes: bytes)
        brief.others = others.map { .init(name: $0.name, reason: $0.reason, reads: $0.reads.flatMap { reads[$0] }) }
        let roots = model.approvedRoots.map(\.path), places = model.sessions.today.projects.flatMap { item in item.repositories.map(\.path) + [ProjectFolders.main(item, model)].compactMap(\.self) }
        brief.strays = await Task.detached { FleetProject.strays(in: roots, beside: places) }.value
        return (brief, left, strangers)
    }

    // MARK: The owner starts it, and may change it

    func edit(_ id: String, _ change: (inout Order) -> Void) { self.change(id, change) }
    func write(_ instruction: String, for id: String) { change(id) { $0.plan?.instruction = instruction } }
    func use(_ tool: AgentProvider, for piece: WorkPiece, in id: String) {
        change(id) { order in
            guard let index = order.plan?.work.firstIndex(where: { $0.id == piece }) else { return }
            order.plan?.work[index].tool = tool
            // Only its own tool can go on with a session.
            if order.plan?.work[index].session?.provider != tool { order.plan?.work[index].session = nil }
        }
        Task { await look(id) }
    }

    /// The tool a project of a plan gets: the one that was named, or the one
    /// used there last. The one for all projects is not for the Manager of one.
    func tool(for work: FleetPlan.Work, in project: ProjectID? = nil) -> AgentProvider { work.tool ?? (project == nil ? settings.tool : nil) ?? center.preferredTool(in: work.folder) }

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
        drop(id)
        putBack(order)
        if !order.isFromPage { center.desk(for: order.project).focus() }
    }

    /// Puts the owner's words back where they wrote them.
    private func putBack(_ order: Order) {
        let page = order.isFromPage ? managers.session(order.conversation) : nil, desk = center.desk(for: order.project)
        if page == nil {
            desk.recall()
            if order.project == nil { desk.chooseAll() } else { desk.choose(manager: true) }
        }
        // What is being written there meanwhile stays behind it.
        let draft = page?.draft ?? desk.draft
        draft.show([order.command, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")); draft.pictures = order.pictures + draft.pictures
    }

    /// "Start it", to a plan that waits: the app does what the plan's button does,
    /// and no model is asked what that means. `conversation`: where the owner
    /// said it. Nil: on Home or on the project's page, where the plan stands as
    /// well. Returns whether the words were that and no more.
    func starts(with words: String, about project: ProjectID?, in conversation: String? = nil) -> Bool {
        guard center.isOn else { return false }
        // The answer can be read, and its plan is there in a moment. They mean
        // that one, and not one from before.
        if let session = conversation.map(managers.session) ?? managers.current(about: project), session.isGettingPlan, ManagerBrief.isStart(words, after: "") {
            Task {
                while session.isGettingPlan { try? await Task.sleep(for: .milliseconds(20)) }
                if conversation == nil { give(words, about: project) } else { session.send(text: words) }
            }
            return true
        }
        guard let order = orders.first(where: { order in
            order.step == .planned && order.plan?.isAnswer == false && order.project == project && (conversation.map { $0 == order.conversation } ?? true)
        }), let plan = order.plan else { return false }
        // While the Manager writes, the words may be about what it is going to say.
        if let session = managers.session(order.conversation), session.isWorking || !session.waiting.isEmpty { return false }
        // "Yes" means what was said last, there and on the page with the plan.
        let isLast = order.isLast && (conversation != nil || orders.first { $0.project == project }?.id == order.id)
        guard ManagerBrief.isStart(words, after: isLast ? plan.answer : nil) else { return false }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        center.typed(words, in: project.flatMap(folder) ?? "")
        managers.say(.init(.owner, words, told: "The owner said to the app: “\(FleetBrief.shownCommand(words))”."), in: order.conversation)
        startByWord(order.id)
        return true
    }

    /// What the button would ask first is for the owner's eyes, so then a word
    /// does not start it.
    private func startByWord(_ id: String) {
        guard let order = self[order: id], order.step == .planned, let plan = order.plan else { return }
        let chosen = order.chosen, places = chosen.map { place(of: $0, in: order) }
        if places.contains(.looking) { Task { await look(id); startByWord(id) }; return }
        let unknown = order.trustsFolders ? [] : Set(chosen.filter { order.unknownFolders.contains($0.folder) }.map(\.name))
        let clouds = Set(zip(chosen, places).filter { $1.isInCloud }.map { tool(for: $0.0, in: order.project) }).filter { !cloud.hasAgreed(to: $0) }
        let reason: String? = if chosen.isEmpty, plan.stop.isEmpty { "Nothing in this plan is checked." }
            else if let hold = order.hold { hold }
            else if let name = unknown.first { "You have not said yet whether you trust " + (unknown.count == 1 ? "the folder of \(name)." : "\(unknown.count) of these folders.") }
            else if !clouds.isEmpty { "You have not allowed the cloud of \(clouds.map(\.maker).sorted().joined(separator: " and ")) yet." }
            else { nil }
        guard let reason else { return start(id) }
        let words = reason + " Look at the plan and start it with its button."
        change(id) { $0.asks = words }
        managers.say(.init(.note, "Not started yet. " + words, told: "That plan has not started yet. The app told the owner: “\(words)”"), in: order.conversation)
    }

    /// Starts what the Manager planned, as the owner has changed it.
    func start(_ id: String) {
        guard let order = self[order: id], order.step == .planned, let plan = order.plan, !plan.isAnswer, center.isOn else { return }
        let chosen = order.chosen, places = chosen.map { place(of: $0, in: order) }
        // What each project has for the cloud is read before anything begins.
        if places.contains(.looking) { Task { await look(id); start(id) }; return }
        let away = zip(chosen, places).filter { $1.isInCloud }, unknown = Set(away.map { tool(for: $0.0, in: order.project) }).filter { !cloud.hasAgreed(to: $0) }
        guard unknown.isEmpty else {
            // They may have gone away and expect it to run by now.
            if settings.startsAtOnce { model.sessions.tell(plan) }
            return cloud.allow(unknown.sorted { $0.rawValue < $1.rawValue }) { [weak self] in self?.start(id) }
        }
        orders.removeAll { $0.id == id }
        managers.waits(order.conversation, plan: nil)
        if order.trustsFolders { for work in chosen where order.unknownFolders.contains(work.folder) { center.decideTrust(work.folder, true) } }
        for record in plan.stop { if let session = center.session(record.id) { session.stop() } else if let session = cloud[record.id] { end(session) } }
        guard !chosen.isEmpty else { return }
        // Of what nobody does, nobody is told that others do it.
        var told = plan; told.work = chosen
        let items = zip(chosen, places).map { work, place in
            // An earlier session goes on where it ran.
            let folder = place.isInCloud ? work.folder : work.session?.folder ?? work.folder
            return Mission.Item(project: work.project, number: work.number, name: work.name, folder: folder, provider: tool(for: work, in: order.project),
                keepsTool: work.tool != nil || order.project == nil && settings.tool != nil, isInCloud: place.isInCloud, hasOwnBranch: place.isInCopy || !place.isInCloud && model.copies.copy(in: folder) != nil,
                title: work.title, prompt: told.prompt(for: work, inCloud: place.isInCloud), session: work.session?.nativeID)
        }
        // A project of which other pieces begin is not left out.
        let begun = Set(chosen.map(\.project)), skipped = order.project == nil ? plan.work.filter { !begun.contains($0.project) && $0.number == 1 } : []
        var mission = Mission(command: plan.command, project: order.project, answer: plan.answer, left: skipped.map { FleetPlan.Left(project: $0.project, name: $0.name, reason: "You left it out") } + plan.left,
            settings: settings, items: items)
        mission.conversation = order.conversation
        missions.insert(mission, at: 0)
        if !order.pictures.isEmpty { pictures[mission.id] = order.pictures }
        let begins = "\(items.count) session\(items.count == 1 ? "" : "s")" + (order.project == nil ? " in \(mission.projects) project\(mission.projects == 1 ? "" : "s")" : "")
        managers.say(.init(id: "mission-" + mission.id, .note, "Started \(begins).",
            told: "The owner started your plan: \(begins)." + (skipped.isEmpty ? "" : " They left out " + skipped.map(\.name).joined(separator: ", ") + "."), mission: mission.id), in: order.conversation)
        // Before anything goes out, so that a crash forgets nothing.
        save()
        let size = order.project == nil ? "Command to \(mission.projects) project\(mission.projects == 1 ? "" : "s")" : "Command for one project, \(items.count) session\(items.count == 1 ? "" : "s"),"
        workspace.recordAudit(size + " started" + (away.isEmpty ? "" : ", \(away.count) of them in the cloud"), target: FleetBrief.shownCommand(plan.command))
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
        // One whose branch is being made has no session yet.
        var working = center.sessions.count(where: works) + self.away.making.count, places = places(where: works)
        var starting = center.sessions.count { $0.hasBeenStarting(at: now).map { $0 < Self.start } ?? false } + self.away.making.count
        // They take no room here. A number that the owner chose counts them too.
        // Only until they have begun there do they need this Mac.
        var away = missions.reduce(0) { $0 + $1.items.count { $0.isInCloud && $0.state == .working } }, leaving = leaving
        // The oldest command goes first.
        for mission in missions.reversed() where !mission.isPaused {
            for item in mission.items where item.state == .waiting && item.notBefore ?? .distantPast <= now {
                let part = LiveSession.Part(mission: mission.id, piece: item.id), folder = SessionListingState.canonicalFolder(item.folder), needsFolder = needsFolder(item)
                var reason = obstacle(item.provider, inCloud: item.isInCloud), provider = item.provider
                let limit = mission.settings.parallel, all = working + (limit == nil ? 0 : away)
                if center.isPaused(workspace.canonicalProjectID(item.project)) { wait(part, "You have paused this project"); continue }
                if item.isInCloud {
                    if !cloud.hasAgreed(to: provider) { reason = "Waits for your permission" }
                    if reason == nil { reason = busy(part, item) }
                    if reason == nil, let limit, all >= limit { reason = MacRoom.Obstacle.enough.words }
                    if reason == nil, !isThere(item) { reason = mac.obstacle(working: leaving, starting: leaving, limit: nil)?.words; if reason == nil { leaving += 1 } }
                    if let reason { wait(part, reason) } else { away += 1; sendAway(part, item) }
                    continue
                }
                if reason != nil, !item.keepsTool, !item.hasBegun, isUsable(provider.other) { reason = nil; provider = provider.other }
                if reason == nil, !needsFolder, let other = places[folder], other != part { reason = "Waits for another session in this project" }
                if reason == nil { reason = mac.obstacle(working: all, starting: starting, limit: limit)?.words }
                if let reason { wait(part, reason); continue }
                if provider != item.provider { change(mission: mission.id) { $0.move(item.id, to: provider) } }
                working += 1; starting += 1
                if needsFolder { prepare(part) } else { places[folder] = part; send(part) }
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
        Set(missions.flatMap { mission in mission.items.filter { $0.state == .working && !$0.isInCloud }.map { LiveSession.Part(mission: mission.id, piece: $0.id) } })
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
        change(mission: part.mission) { $0.wait(part.piece, reason) }
        if let session = session(part), session.resting != nil { session.rest(reason) }
    }

    private func send(_ part: LiveSession.Part) {
        guard let mission = self[mission: part.mission], let item = mission[part.piece] else { return }
        let session = session(part) ?? open(item, part, mission)
        change(mission: part.mission) { $0.sent(part.piece) }
        session.order(item.prompt ?? WorkReport.resume, item.hasBegun ? [] : pictures[part.mission] ?? [])
    }

    /// Whether its branch has to be made first, or its folder once more.
    private func needsFolder(_ item: Mission.Item) -> Bool {
        guard item.hasOwnBranch, !item.isInCloud else { return false }
        return model.copies.copy(in: item.folder).map { !$0.isThere } ?? (item.session == nil)
    }

    /// Makes the branch and the folder of one piece, and then lets it begin.
    private func prepare(_ part: LiveSession.Part) {
        guard let item = self[part] else { return }
        let prompt = item.prompt ?? WorkReport.resume, begins = !item.hasBegun
        change(mission: part.mission) { $0.sent(part.piece) }
        away.making.insert(part)
        Task {
            defer { away.making.remove(part); stepSoon() }
            do {
                let copies = model.copies!, before = copies.copy(in: item.folder)
                if let before { try await copies.bringBack(before.id) }
                else {
                    let copy = try await copies.make(in: item.folder, for: item.title, item.provider)
                    change(mission: part.mission) { $0.moved(part.piece, to: copy.folder) }
                }
                guard let mission = self[mission: part.mission], let item = mission[part.piece], item.state == .working else {
                    // The owner stopped it meanwhile, and nothing was done there.
                    if before == nil, let copy = self[part].flatMap({ copies.copy(in: $0.folder) }) { await copies.putAway(copy.id, .tidies) }
                    return
                }
                (session(part) ?? open(item, part, mission)).order(prompt, begins ? pictures[part.mission] ?? [] : [])
            } catch { change(mission: part.mission) { $0.ended(part.piece, .init(TimelineTurnEnd(.failed, message: error.localizedDescription), isFinal: true)) } }
        }
    }

    private func open(_ item: Mission.Item, _ part: LiveSession.Part, _ mission: Mission) -> LiveSession {
        var settings = center.startSettings(item.provider, in: item.folder)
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
    subscript(part: LiveSession.Part) -> Mission.Item? { self[mission: part.mission]?[part.piece] }

    func change(mission id: String, _ change: (inout Mission) -> Void) {
        guard let index = missions.firstIndex(where: { $0.id == id }) else { return }
        let before = missions[index]
        var next = before
        change(&next)
        guard next != before else { return }
        missions[index] = next
        managers.report(next, after: before)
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
    var isAwake: Bool { awake != nil }
    func stayAwake() {
        let isAtWork = isAtWork, always = center.choices.keepsAwake
        let works = center.sessions.contains { (always || $0.isOnOrder || isAtWork && $0.part != nil) && $0.isWorking && !$0.needsOwner } || isLeaving
            || (always || settings.startsAtOnce) && managers.sessions.contains { $0.isWorking && !$0.needsOwner }
        if works, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sessions work on what they were given") }
        else if !works, let token = awake { ProcessInfo.processInfo.endActivity(token); awake = nil }
    }

    // MARK: What its sessions report

    func identified(_ session: LiveSession, as native: String) {
        guard let part = session.part else { return }
        change(mission: part.mission) { mission in
            mission.identified(part.piece, as: native)
            if session.hasReadOrder { mission.arrived(part.piece) }
        }
    }

    func arrived(_ session: LiveSession) {
        guard let part = session.part else { return }
        change(mission: part.mission) { mission in
            if let native = session.nativeID { mission.identified(part.piece, as: native) }
            mission.arrived(part.piece)
        }
        // It works now, so the next ones may begin.
        if self[mission: part.mission]?.items.contains(where: { $0.state == .waiting }) == true { stepSoon() }
    }

    /// The tool did not take what was sent.
    func returned(_ session: LiveSession, _ prompt: String, _ reason: String?) {
        guard let part = session.part, self[part]?.state == .working else { return }
        change(mission: part.mission) { $0.returned(part.piece, prompt, reason) }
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
        change(mission: part.mission) { $0.ended(part.piece, ending) }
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
            session.part = LiveSession.Part(mission: mission.id, piece: item.id)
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
        if let part = session.part { change(mission: part.mission) { $0.stop(part.piece) } }
        session.ask(nil)
        center.seen(session)
    }

    func ownerWrote(_ session: LiveSession) {
        guard let part = session.part else { return }
        change(mission: part.mission) { $0.ownerWrote(part.piece) }
    }

    func stopped(_ session: LiveSession) {
        guard let part = session.part, self[part]?.isOpen == true else { return }
        change(mission: part.mission) { $0.stop(part.piece) }
        stepSoon()
    }

    /// The app ends, or runs the tools no more.
    func interrupted() {
        managers.interrupted()
        for order in orders {
            switch order.step {
            case .planned: continue
            // What the Manager has read stands in the conversation. The rest
            // is where it was written.
            case .thinking where managers.session(order.conversation)?.isUnread(order.message) == false: orders.removeAll { $0.id == order.id }
            case .thinking, .failed: drop(order.id); putBack(order)
            }
        }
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

    /// Ends one piece.
    func stop(_ part: LiveSession.Part) {
        let item = self[part]
        change(mission: part.mission) { $0.stop(part.piece) }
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

    /// Lets one piece go on, or all that is not done.
    func goOn(_ id: String, _ piece: WorkPiece? = nil) {
        // Where nobody knows what has arrived, its own page comes first.
        let unclear = self[mission: id]?.items.filter(isUnclear).map(\.id) ?? []
        if let piece, unclear.contains(piece) { return show(LiveSession.Part(mission: id, piece: piece)) }
        change(mission: id) { $0.goOn(piece, except: Set(unclear)) }
        carryOn(id)
    }

    /// Lets one go on without an answer to what it asked.
    func goOn(_ session: LiveSession) {
        guard let part = session.part else { return }
        session.ask(nil)
        goOn(part.mission, part.piece)
    }

    /// Puts it away. Its sessions stay where they are.
    func close(_ id: String) {
        stop(id)
        change(mission: id) { $0.isClosed = true }
    }

    /// Goes to the session of one part.
    func show(_ part: LiveSession.Part) {
        if let session = session(part) { return model.show(session) }
        guard let item = self[part], let native = item.session else { return model.show(part.piece.project) }
        if item.isInCloud { if let session = cloud[native] { model.show(session) } else { model.show(part.piece.project) }; return }
        let id = AgentSessionRecord.identifier(provider: item.provider, nativeID: native)
        model.sessions.open(model.sessions.catalog.sessions.first { $0.id == id }
            ?? AgentSessionRecord(provider: item.provider, nativeID: native, title: item.title, folder: item.folder, activity: .past))
    }
}
