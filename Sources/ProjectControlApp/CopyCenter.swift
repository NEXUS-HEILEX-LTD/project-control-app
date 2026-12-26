import AppKit
import Observation
import ProjectControlCore

/// Whether the next session of a project can have a branch of its own, and if
/// not, why, and what helps.
struct CopyCheck: Equatable, Sendable {
    enum Fix: Equatable, Sendable { case trust, settings }
    var place = CopyPlace()
    var obstacle: String?
    var fix: Fix?
    var canRun: Bool { obstacle == nil }
}

/// What is known about the work on a branch. It is only in memory: Git has it.
struct CopySight: Equatable {
    fileprivate(set) var work: CopyWork?
    /// Why it could not be read.
    fileprivate(set) var failure: String?
    /// What is being done with it right now, in words.
    fileprivate(set) var doing: String?
    /// Why the last click could not do what its button says.
    var problem: CopyProblem?
    /// What the last click did.
    var done: String?
}

/// Does one thing at a time for each name. Whoever asks while it is under way
/// waits for one more round: something may have changed since that one began.
@MainActor
final class Rounds {
    private var running: [String: Task<Void, Never>] = [:]
    private var next: [String: Task<Void, Never>] = [:]

    func run(_ name: String, _ work: @escaping @MainActor () async -> Void) async {
        if let next = next[name] { return await next.value }
        let task: Task<Void, Never>
        if let now = running[name] {
            task = Task { await now.value; next[name] = nil; await run(name, work) }
            next[name] = task
        } else {
            task = Task { await work(); running[name] = nil }
            running[name] = task
        }
        await task.value
    }
}

/// What came of something that was done in a task of its own.
@MainActor
final class Found<Value> { var value: Value? }

/// Every session on this Mac that works on a branch of its own, in a folder of
/// its own. It makes both, reads what is done there, and brings that into the
/// project when the owner says so. Nothing is committed or merged without their
/// click, and work is thrown away only after they were asked.
@MainActor @Observable
final class CopyCenter {
    private(set) var state = CopyState() { didSet { if state.copies != oldValue.copies { origins = CopyOrigins(state.copies) } } }
    private(set) var origins = CopyOrigins()
    private(set) var sights: [String: CopySight] = [:]

    /// What stands in the way where a command line is to begin on a branch of
    /// its own, by folder.
    var checks: [String: CopyCheck] = [:]
    /// Why nothing began from a command line.
    var refusals: [ObjectIdentifier: String] = [:]
    /// How many sessions of a command line wait for their branch.
    var making: [ObjectIdentifier: Int] = [:]
    /// The window in which the owner says how work goes into the project.
    var takingIn: TakeIn?
    struct TakeIn: Identifiable {
        let copy: WorkCopy
        let work: CopyWork
        /// Git does not know who the commit is by.
        let needsAuthor: Bool
        let title: String
        var id: String { copy.id }
    }

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored let workspace: WorkspaceModel
    /// Where the folders lie. Tests have a place of their own.
    @ObservationIgnored var home = CopyGit.home()
    @ObservationIgnored private let rounds = Rounds()
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var keeper: Task<Void, Never>?
    /// What the owner wrote for a commit that did not come about. It stands
    /// there when they try once more.
    @ObservationIgnored private var messages: [String: String] = [:]

    /// So long a folder stays whose work is in the project.
    static let rest: TimeInterval = 7 * 86_400

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        center.copies = self
        model.sessions.copies = self
        let before = workspace.activated
        workspace.activated = { [weak self] in before(); self?.load() }
    }

    // MARK: What there is

    /// The branch whose folder this is, or lies above it.
    func copy(in folder: String) -> WorkCopy? {
        guard !state.copies.isEmpty else { return nil }
        return (origins.root(of: folder) ?? origins.root(of: SessionListingState.canonicalFolder(folder))).flatMap { root in state.copies.first { $0.root == root } }
    }
    /// The folder of the project that a folder stands for.
    func origin(of folder: String) -> String { origins.root(of: folder) == nil ? origins.origin(of: SessionListingState.canonicalFolder(folder)) : origins.origin(of: folder) }

    func sight(_ id: String) -> CopySight { sights[id] ?? CopySight() }
    func sight(_ id: String, _ change: (inout CopySight) -> Void) {
        guard state[id] != nil else { return }
        var sight = sight(id)
        change(&sight)
        if sight != sights[id] { sights[id] = sight }
    }

    /// Those of a project, newest first.
    func copies(of project: ProjectID) -> [WorkCopy] {
        let folders = workspace.paths(for: project)
        return state.copies.filter { copy in folders.contains { SessionProjectMatcher.contains(copy.origin, in: $0) } }
    }

    /// The sessions that are open here and work in its folder.
    func sessions(in copy: WorkCopy) -> [LiveSession] { center.sessions.filter { origins.root(of: $0.folder) == copy.root } }

    /// Somebody works in a folder now, here or in another app.
    private func isAtWork(where fits: (String) -> Bool) -> Bool {
        center.sessions.contains { ($0.isBusy || $0.hasRequest) && fits($0.folder) }
            || model.sessions.today.working.contains { !$0.isInCloud && center.session($0.id) == nil && fits(SessionListingState.canonicalFolder($0.folder)) }
    }
    func isAtWork(_ copy: WorkCopy) -> Bool { isAtWork { origins.root(of: $0) == copy.root } }
    /// The same for a project's own folder.
    func isAtWork(in folder: String) -> Bool { let folder = SessionListingState.canonicalFolder(folder); return isAtWork { $0 == folder } }

    /// The one that a session of the lists has, without a look at the disk.
    func copy(of record: AgentSessionRecord) -> WorkCopy? {
        guard !record.isInCloud, let root = origins.root(of: record.folder), let copy = state.copies.first(where: { $0.root == root }) else { return nil }
        return copy.recordID == nil || copy.recordID == record.id ? copy : nil
    }

    /// Its branch has something that is not in the project's yet.
    func hasOpenWork(_ copy: WorkCopy) -> Bool { copy.isThere && sight(copy.id).work.map { $0.hasWork && !$0.isHome && !isMerged(copy, $0) } ?? false }

    /// Something was done there, and all of it is in the project's branch.
    func isTaken(_ copy: WorkCopy, _ work: CopyWork) -> Bool { work.isHome && (work.hasWork || copy.homeAt != nil) }

    /// GitHub has merged exactly what is there.
    func isMerged(_ copy: WorkCopy, _ work: CopyWork) -> Bool { copy.request?.state == .merged && copy.request?.tip == work.tip && work.uncommitted == 0 }

    /// How far the work of a session is that has a branch of its own, for the
    /// Manager of its project.
    func words(about record: AgentSessionRecord) -> String? {
        if record.isInCloud {
            guard let session = model.cloud[record.id] else { return nil }
            return "branch \(CloudBrief.line(session.branch, 100)) on GitHub, \(session.commits.of("commit"))" + (session.isHome ? ", fetched to this Mac" : "")
                + pullWords(.cloud(session.id))
        }
        guard let copy = copy(in: record.folder), copy.recordID == nil || copy.recordID == record.id else { return nil }
        let branch = "branch \(CloudBrief.line(copy.branch, 100))", request = pullWords(.copy(copy.id))
        guard copy.isThere, let work = sight(copy.id).work else { return branch + (copy.homeBranch.map { ", taken into \(CloudBrief.line($0, 100))" } ?? "") + request }
        return branch + (isTaken(copy, work) ? ", all of it is in \(CloudBrief.line(work.home ?? work.target ?? "the project", 100))" : !work.hasWork ? ", nothing changed yet" : ", \(CopyText.summary(work)) not taken in yet") + request
    }

    private func pullWords(_ owner: PullOwner) -> String {
        guard let request = model.pulls.request(of: owner), let words = model.pulls.words(owner) else { return "" }
        return ", pull request #\(request.number): \(CloudBrief.line(words, 160))"
    }

    // MARK: What is stored

    private func load() {
        state = workspace.state.command.copies
        sights = [:]
        model.sessions.rebuild()
        guard state.copies.contains(where: \.isThere) else { return }
        Task { await lookAtAll() }
        keep()
    }

    private func save() {
        saving?.cancel(); saving = nil
        let state = state
        center.update { $0.copies = state }
    }
    /// Every save writes the whole encrypted checkpoint, so many changes at once
    /// share one.
    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// `atOnce`: what no crash may take, because nothing else on this Mac says it.
    func change(_ id: String, atOnce: Bool = false, _ change: (inout WorkCopy) -> Void) {
        let before = state
        state.change(id, change)
        guard state != before else { return }
        if atOnce { save() } else { saveSoon() }
        model.sessions.rebuildSoon()
    }

    /// Who commits are by, where Git does not know it.
    func sign(as author: GitAuthor) { state.author = author; save() }

    /// What the owner chose for the last pull request is offered for the next.
    func prefer(repairs: Bool) { if state.repairs != repairs { state.repairs = repairs; saveSoon() } }

    // MARK: Making one

    /// Whether a session of this project can have a branch of its own. It asks
    /// nobody outside of this Mac, and changes nothing.
    func check(_ folder: String) async -> CopyCheck {
        guard center.isOn else { return CopyCheck(obstacle: "Allow Project Control to run Codex and Claude Code first.", fix: .settings) }
        let origin = origin(of: folder), isTrusted = await center.trust(of: folder) == true
        var check = CopyCheck(place: await CopyPlace.read(origin, ignoring: await center.ignoreList(in: origin)))
        check.obstacle = check.place.obstacle
        // A new folder runs what the project's Git settings name.
        if check.canRun, !isTrusted {
            check.obstacle = "Git and the tools follow the settings that lie in this project. Do you trust its folder?"; check.fix = .trust
        }
        return check
    }

    /// Makes a branch with a folder for one session. Whoever writes to it next
    /// begins the session there.
    func make(in folder: String, for text: String, _ tool: AgentProvider) async throws -> WorkCopy {
        let check = await check(folder)
        if let obstacle = check.obstacle { throw CopyProblem.refused(obstacle) }
        let title = AgentSessionRecord.displayTitle(text, fallback: "Work of a session"), environment = await center.configuration(tool).environment, origin = origin(of: folder), home = home
        // In a task of its own: nothing may break Git off in the middle.
        let (copy, missing) = try await Task.detached { try await CopyGit.make(from: origin, title: title, provider: tool, home: home, environment: environment) }.value
        state.add(copy)
        save()
        sight(copy.id) { if !missing.isEmpty { $0.problem = .refused("These files could not be copied to the folder of this branch: \(CloudBrief.line(missing.joined(separator: ", "), 300))") } }
        workspace.recordAudit("Branch made for a session", target: copy.branch)
        return copy
    }

    /// Starts a session with this prompt on a branch of its own.
    func start(_ text: String, _ pictures: [Draft.Picture] = [], in folder: String, with tool: AgentProvider, _ settings: SessionSettings? = nil, title: String? = nil) async throws -> LiveSession {
        let copy = try await make(in: folder, for: title ?? text, tool)
        let session = center.new(tool, in: copy.folder, settings: settings, title: title)
        session.send(text: text, pictures: pictures)
        return session
    }

    // MARK: What its sessions report

    /// The tool has given a session its own name, or something was sent to it.
    func identified(_ session: LiveSession) {
        guard let native = session.nativeID, let copy = copy(in: session.folder), copy.session != native else { return }
        change(copy.id, atOnce: copy.session == nil) { $0.session = native }
    }
    /// A turn is over, so there may be something new.
    func worked(_ session: LiveSession) {
        if let copy = copy(in: session.folder) { Task { await look(copy.id) } }
    }

    // MARK: Reading its work

    func look(_ id: String) async { await rounds.run(id) { [weak self] in await self?.read(id) } }

    /// At the start, and when the owner comes back: a few at the same time.
    func lookAtAll() async {
        var ids = state.copies.filter(\.isThere).map(\.id)[...]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { if let id = ids.popFirst() { group.addTask { await self.look(id) } } }
            while await group.next() != nil { if let id = ids.popFirst() { group.addTask { await self.look(id) } } }
        }
    }

    func git(_ copy: WorkCopy) async throws -> CopyGit {
        guard center.isOn else { throw CopyProblem.refused("Allow Project Control to run Codex and Claude Code first.") }
        guard await center.trust(of: copy.origin) == true else { throw CopyProblem.refused("You do not trust this project's folder any more, so Git does not run there.") }
        return CopyGit(copy, environment: await center.configuration(copy.provider).environment)
    }

    private func read(_ id: String) async {
        guard let copy = state[id], copy.isThere, center.isOn else { return }
        do {
            guard FileManager.default.fileExists(atPath: copy.root) else {
                // Somebody took it away. Its session can have it again.
                return change(id) { $0.removedAt = Date() }
            }
            let work = try await git(copy).work()
            sight(id) { $0.work = work; $0.failure = nil }
            // The session may have opened another branch in it.
            if let branch = work.branch, branch != copy.branch, CloudGit.isBranch(branch) { change(id) { $0.branch = branch } }
        } catch { sight(id) { $0.failure = error.localizedDescription } }
        model.sessions.rebuildSoon()
    }

    // MARK: What the owner does with it

    /// Does one thing with a branch, and then reads it again, unless it changes
    /// nothing there. `work` returns what the owner reads afterwards.
    @discardableResult
    func act(_ id: String, _ words: String, looks: Bool = true, _ work: @escaping @MainActor (WorkCopy, CopyGit) async throws -> String?) async -> Bool {
        guard let before = state[id], sight(id).doing == nil else { return false }
        guard !isAtWork(before) else {
            sight(id) { $0.problem = .refused("A session works on this branch now. Wait until it is done, or stop it.") }
            return false
        }
        sight(id) { $0.doing = words; $0.problem = nil; $0.done = nil }
        // In a task of its own: a page that is left does not break Git off.
        let end = await Task { () -> Result<String?, any Error> in
            // Its session may have opened another branch since the last look, and
            // nothing is done with a branch that is not the one it is on now.
            await look(id)
            guard let copy = state[id] else { return .failure(CopyProblem.refused("This branch is not in Project Control any more.")) }
            do { return .success(try await work(copy, try await git(copy))) } catch { return .failure(error) }
        }.value
        sight(id) { sight in
            sight.doing = nil
            switch end {
            case let .success(done): sight.done = done
            case let .failure(error): sight.problem = error as? CopyProblem ?? .refused(error.localizedDescription)
            }
        }
        if looks { await look(id) }
        if case .success = end { return true }
        return false
    }

    /// Opens the window that says what is taken in, and how.
    func askToTakeIn(_ id: String) {
        Task {
            await look(id)
            guard let copy = state[id], let work = sight(id).work, work.hasWork, let git = try? await git(copy) else { return }
            let isKnown = (try? await git.knowsAuthor()) ?? true
            takingIn = TakeIn(copy: copy, work: work, needsAuthor: !isKnown && state.author?.isUsable != true, title: messages[id] ?? sessions(in: copy).first { !$0.isBlank }?.title ?? copy.title)
        }
    }

    /// Puts its work into the branch that is open in the project's folder.
    /// `target`: the one that the owner read in the window.
    @discardableResult
    func takeIn(_ id: String, _ message: String, into target: String? = nil, asOne: Bool) async -> Bool {
        let isDone = await act(id, "Takes it into the project…") { [self] copy, git in
            let (branch, tip, commit) = try await git.takeIn(message, into: target, asOne: asOne, by: state.author)
            change(id, atOnce: true) { $0.homeTip = tip; $0.homeBranch = branch; $0.homeCommit = commit; $0.homeAt = Date() }
            workspace.recordAudit("Work of a session taken into \(branch)", target: "\(copy.branch) at \(tip.prefix(10))")
            return "It is in “\(ApplicationVisibleText.shown(branch))” now. Nothing was pushed."
        }
        messages[id] = isDone || message.isEmpty ? nil : message
        if isDone { Task { await model.refreshRepositories() } }
        return isDone
    }

    /// Brings the project's branch into its own, because both have changed the
    /// same places, and gives its session what Git cannot put together alone.
    @discardableResult
    func solve(with target: String, _ session: LiveSession) async -> Bool {
        guard let id = copy(in: session.folder)?.id else { return false }
        let found = Found<[CopyConflict]>()
        await act(id, "Brings “\(ApplicationVisibleText.shown(target))” into its branch…") { [self] copy, git in
            let open = try await git.bringIn(target, isOnGitHub: false, copy.title, by: state.author)
            found.value = open
            return open.isEmpty ? "“\(ApplicationVisibleText.shown(target))” is in its branch now, and nothing was left to solve. Take the work in once more." : nil
        }
        guard let open = found.value else { return false }
        if !open.isEmpty {
            session.order(PullBrief.solve(open, with: target)) { [weak self] reason in
                self?.sight(id) { $0.problem = .refused("Its session did not get it. \(reason ?? "")".trimmingCharacters(in: .whitespaces)) }
            }
        }
        return true
    }

    enum Farewell: Equatable {
        /// The branch stays in the project, with everything in it committed.
        case keepsBranch
        /// All of it goes. The owner was asked.
        case throwsAway
        /// Its work is in the project, so nothing is lost with it.
        case tidies
    }

    /// Takes its folder away. The sessions that worked there stay with their
    /// tools, and can have it again.
    @discardableResult
    func putAway(_ id: String, _ way: Farewell) async -> Bool {
        guard let copy = state[id], !isAtWork(copy) else { return await act(id, "") { _, _ in nil } }
        let open = sessions(in: copy), shown = model.openSession.flatMap { session in open.contains { $0 === session } ? session : nil }
        let record = shown.flatMap { session in session.nativeID.map { AgentSessionRecord(provider: session.provider, nativeID: $0, title: session.title, folder: session.folder, activity: .past) } }
        for session in open { await center.release(session) }
        let isDone = await act(id, "Puts its folder away…") { [self] copy, git in
            if way == .keepsBranch { try await git.commitRest(copy.title, by: state.author) }
            let tip = try await git.remove(evenWork: way == .throwsAway, keepsBranch: way == .keepsBranch)
            change(id, atOnce: true) { $0.removedAt = Date() }
            workspace.recordAudit(way == .throwsAway ? "Work of a session thrown away" : "Folder of a branch put away", target: copy.ownBranch + (tip.map { " at \($0.prefix(10))" } ?? ""))
            return nil
        }
        // The conversation can still be read.
        if let record { model.sessions.open(record) } else if shown != nil { model.leavePage() }
        return isDone
    }

    /// Makes its folder once more, so that a session can go on there.
    @discardableResult
    func restore(_ id: String) async -> Bool {
        await act(id, "Makes its folder again…") { [self] _, git in
            let branch = try await git.restore()
            change(id, atOnce: true) { $0.removedAt = nil; $0.branch = branch }
            return nil
        }
    }

    /// The same for a session that goes on by itself.
    func bringBack(_ id: String) async throws {
        guard state[id]?.isThere == false else { return }
        guard await restore(id) else { throw sight(id).problem ?? .refused("Its folder could not be made again.") }
    }

    // MARK: Tidying up

    /// Looks a few times a day. The first time it waits until the lists of the
    /// tools have told which sessions are open elsewhere.
    private func keep() {
        guard keeper == nil else { return }
        keeper = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled, let self {
                await tidy()
                try? await Task.sleep(for: .seconds(6 * 3_600))
            }
        }
    }

    /// Takes away the folders whose work is all in the project, or that never
    /// got any, once nobody has used them for a week.
    func tidy(now: Date = Date()) async {
        for copy in state.copies where copy.isThere {
            let last = model.sessions.today.projects.flatMap(\.sessions).filter { origins.root(of: $0.folder) == copy.root }.compactMap(\.lastActivityAt).max()
            let since = [copy.homeAt, copy.request?.mergedAt, last, copy.madeAt].compactMap { $0 }.max() ?? now
            guard now.timeIntervalSince(since) > Self.rest, sessions(in: copy).isEmpty, !isAtWork(copy) else { continue }
            await look(copy.id)
            guard let work = sight(copy.id).work, work.uncommitted == 0 else { continue }
            // A pull request that is still open needs its session.
            if !work.hasWork && copy.request?.state != .open || isMerged(copy, work) {
                // Nobody has asked for it, so where it cannot be there is nothing to say.
                if await !putAway(copy.id, .tidies) { sight(copy.id) { $0.problem = nil } }
            }
        }
    }
}
