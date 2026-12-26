import AppKit
import Observation
import ProjectControlCore

/// Whose work a pull request carries: a session with a branch of its own on
/// this Mac, or one in the cloud.
enum PullOwner: Hashable, Sendable { case copy(String), cloud(String) }

/// What is known about a pull request beside what is stored. It is only in
/// memory: GitHub has it.
struct PullSight: Equatable {
    fileprivate(set) var news: PullNews?
    /// Commits on this Mac that GitHub does not have. Nil: nobody knows.
    fileprivate(set) var unpushed: Int?
    /// Why GitHub could not be read.
    fileprivate(set) var failure: String?
    /// What is being done with it right now, in words.
    fileprivate(set) var doing: String?
    /// Why the last click could not do what its button says.
    var problem: String?
    /// What the last click did.
    var done: String?
}

/// The pull requests of sessions that work on a branch of their own, here or in
/// the cloud. A branch goes to GitHub with the owner's own Git, and all else
/// with GitHub's own program and their sign-in there. Nothing gets to GitHub
/// without their click, except the commits for a pull request that they told to
/// repair itself. Nothing is ever merged without it, although that can be later:
/// once GitHub's rules allow it, or once the checks have passed. And nothing is
/// written there in their name.
@MainActor @Observable
final class PullCenter {
    private(set) var sights: [PullOwner: PullSight] = [:]
    /// The window for a new one, the one for merging, and the one to read what
    /// others wrote.
    var asking: Ask?
    var merging: Merge?
    var reading: PullOwner?

    struct Ask: Identifiable {
        /// Whether GitHub's program can do it, or the owner on GitHub's page.
        enum Way: Equatable { case tool, signIn, page }
        let owner: PullOwner
        let repository: CloudRepository
        let branch: String
        /// Where it can go, the likely ones first.
        let targets: [String]
        let title: String
        let text: String
        /// Nil in the cloud: there everything is on GitHub already.
        let work: CopyWork?
        /// Commits that go along though its session did not make them: the
        /// project's own branch has them, and GitHub does not.
        let others: Int
        /// Git does not know who a commit is by.
        let needsAuthor: Bool
        var way: Way
        /// What the owner wrote before, where it could not be opened then.
        var written: Form?
        var id: PullOwner { owner }
    }
    struct Form {
        var title: String, text: String, base: String
        var isDraft = false, repairs = false
    }
    struct Merge: Identifiable {
        let owner: PullOwner
        let request: PullRequest
        let methods: [GitHubTool.Method]
        /// Commits that are only here, and would be left out.
        let unpushed: Int
        var id: PullOwner { owner }
    }

    @ObservationIgnored unowned let model: PortfolioModel
    @ObservationIgnored let center: CommandCenter
    @ObservationIgnored let workspace: WorkspaceModel
    /// Finds GitHub's program where the owner's terminal would. Tests have a
    /// stand-in, and never the owner's own.
    @ObservationIgnored var findTool: ([String: String]) -> String? = { GitHubTool.find(environment: $0) }
    @ObservationIgnored var openTerminal: (String) -> Bool
    @ObservationIgnored private let rounds = Rounds()
    @ObservationIgnored private var lookedAt: [PullOwner: Date] = [:]
    @ObservationIgnored private var looking: Set<PullOwner> = []
    @ObservationIgnored private var clock: Task<Void, Never>?
    /// Those whose session works on what failed right now. What it leaves
    /// uncommitted belongs to that.
    @ObservationIgnored private var repairing: Set<PullOwner> = []
    /// Where something did not work, it is not tried again at once.
    @ObservationIgnored private var restsUntil: [PullOwner: Date] = [:]
    /// Why each one waited for the owner when they were told last.
    @ObservationIgnored private var told: [PullOwner: PullRequest.Rest] = [:]
    /// What the owner wrote for one that could not be opened.
    @ObservationIgnored private var unsent: [PullOwner: Form] = [:]
    @ObservationIgnored private var isOver = false

    static let looksAtOnce = 4
    /// So many are asked for as often as each one wants. More share the time,
    /// so that GitHub does not turn the owner away.
    static let crowd = 20

    init(model: PortfolioModel) {
        self.model = model; center = model.center; workspace = model.workspace
        openTerminal = { [workspace = model.workspace] in workspace.openInTerminal(command: $0) }
        center.pulls = self
        let before = workspace.activated
        workspace.activated = { [weak self] in before(); self?.load() }
    }

    private var copies: CopyCenter { model.copies }
    private var cloud: CloudCenter { model.cloud }

    // MARK: What there is

    func request(of owner: PullOwner) -> PullRequest? {
        switch owner {
        case let .copy(id): copies.state[id]?.request
        case let .cloud(id): cloud[id]?.request
        }
    }

    /// Whose work a session of the lists does. Nil: it has no branch of its own.
    func owner(of record: AgentSessionRecord) -> PullOwner? {
        record.isInCloud ? cloud[record.id].map { .cloud($0.id) } : copies.copy(of: record).map { .copy($0.id) }
    }
    func request(of record: AgentSessionRecord) -> PullRequest? { owner(of: record).flatMap(request(of:)) }

    private var owners: [PullOwner] {
        copies.state.copies.filter { $0.request != nil }.map { .copy($0.id) } + cloud.sessions.filter { $0.request != nil }.map { .cloud($0.id) }
    }

    func sight(_ owner: PullOwner) -> PullSight { sights[owner] ?? PullSight() }
    func sight(_ owner: PullOwner, _ change: (inout PullSight) -> Void) {
        guard place(of: owner) != nil else { return }
        var sight = sight(owner)
        change(&sight)
        if sight != sights[owner] { sights[owner] = sight }
    }

    /// What is being done with it or with its branch right now, in words. Until
    /// that is over, nothing else begins.
    func doing(_ owner: PullOwner) -> String? {
        if let doing = sight(owner).doing { return doing }
        if case let .copy(id) = owner { return copies.sight(id).doing }
        return nil
    }

    /// The project's folder, the tool, and the ID that the lists use.
    private func place(of owner: PullOwner) -> (folder: String, tool: AgentProvider, record: String?)? {
        switch owner {
        case let .copy(id): copies.state[id].map { ($0.isThere ? $0.folder : $0.origin, $0.provider, $0.recordID) }
        case let .cloud(id): cloud[id].map { ($0.folder, $0.provider, $0.recordID) }
        }
    }

    /// Its session works, or waits for the owner in the middle of its work.
    func isAtWork(_ owner: PullOwner) -> Bool {
        switch owner {
        case let .copy(id): copies.state[id].map { copy in copies.isAtWork(copy) || copies.sessions(in: copy).contains { $0.needsOwner } } ?? false
        case let .cloud(id): cloud[id].map { $0.state.isOpen && !$0.isSilent() } ?? false
        }
    }

    /// Why it waits for the owner though it may repair itself. Nil while its
    /// session is at it, or has commits that GitHub does not have yet.
    func rest(_ owner: PullOwner) -> PullRequest.Rest? {
        guard let rest = request(of: owner)?.rest, !repairing.contains(owner), !isAtWork(owner), sight(owner).unpushed ?? 0 == 0 else { return nil }
        return rest
    }

    /// How it stands, in a few words.
    func words(_ owner: PullOwner) -> String? { request(of: owner).map { PullText.words($0, rest(owner)) } }

    // MARK: What is stored

    private func load() {
        sights = [:]; lookedAt = [:]; repairing = []; restsUntil = [:]
        told = owners.reduce(into: [:]) { $0[$1] = rest($1) }
        wind()
    }

    private func store(_ owner: PullOwner, _ request: PullRequest?, atOnce: Bool) {
        switch owner {
        case let .copy(id): copies.change(id, atOnce: atOnce) { $0.request = request }
        case let .cloud(id): cloud.keep(request, for: id, atOnce: atOnce)
        }
        model.sessions.rebuildSoon()
    }

    /// Changes what the owner chose, or what they and their session have read.
    private func change(_ owner: PullOwner, _ change: (inout PullRequest) -> Void) {
        guard var request = request(of: owner) else { return }
        let before = request
        change(&request)
        guard request != before else { return }
        if var news = sight(owner).news {
            news.follow(request)
            request.remarks = news.request.remarks; request.foreignRemarks = news.request.foreignRemarks
            sight(owner) { $0.news = news }
        }
        store(owner, request, atOnce: true)
    }

    // MARK: Reading along

    private func due(_ owner: PullOwner) -> Date? {
        guard !looking.contains(owner), let request = request(of: owner), let pause = request.pause() else { return nil }
        let share = max(1, Double(owners.count) / Double(Self.crowd))
        return max((lookedAt[owner] ?? request.lookedAt ?? .distantPast).addingTimeInterval(pause * share), restsUntil[owner] ?? .distantPast)
    }

    /// Wakes up when the next one is to be looked at.
    private func wind() {
        clock?.cancel(); clock = nil
        guard !isOver, center.isOn, let next = owners.compactMap(due).min() else { return }
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.5, next.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            let now = Date(), wanted = owners.filter { due($0).map { $0 <= now } ?? false }
            if wanted.isEmpty { wind() } else { Task { await self.look(at: wanted) } }
        }
    }

    private func look(at owners: [PullOwner]) async {
        var owners = owners[...]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.looksAtOnce { if let next = owners.popFirst() { group.addTask { await self.look(next) } } }
            while await group.next() != nil { if let next = owners.popFirst() { group.addTask { await self.look(next) } } }
        }
    }

    /// The owner comes back to this app, perhaps from GitHub's page.
    func cameBack(after limit: TimeInterval = 15) {
        let now = Date(), wanted = owners.filter { request(of: $0)?.state == .open && now.timeIntervalSince(lookedAt[$0] ?? .distantPast) > limit }
        if !wanted.isEmpty { Task { await look(at: wanted) } }
    }

    func look(_ owner: PullOwner) async { await rounds.run("\(owner)") { [weak self] in await self?.read(owner) } }

    private func read(_ owner: PullOwner) async {
        guard let before = request(of: owner), center.isOn else { return }
        looking.insert(owner); lookedAt[owner] = Date()
        await count(owner)
        do {
            var news = try await tool(for: owner, before.repository).look(at: before)
            // What the owner chose meanwhile stays as it is.
            if let now = request(of: owner), now.number == before.number {
                news.follow(now)
                sight(owner) { $0.news = news; $0.failure = nil }
                store(owner, news.request, atOnce: news.request.state != now.state)
                tell(owner, now, news.request)
            }
        } catch { sight(owner) { $0.failure = error.localizedDescription } }
        looking.remove(owner)
        wind()
        // In a task of its own: whoever waits for this look does not wait for that.
        Task { await land(owner); await goOn(owner) }
    }

    /// Counts the commits that are only on this Mac.
    private func count(_ owner: PullOwner) async {
        guard case let .copy(id) = owner, let copy = copies.state[id], copy.isThere, let git = try? await copies.git(copy) else { return }
        let count = try? await git.unpushed()
        sight(owner) { $0.unpushed = count }
    }

    private func tool(for owner: PullOwner, _ repository: CloudRepository) async throws -> GitHubTool {
        guard center.isOn, let tool = place(of: owner)?.tool else { throw CopyProblem.refused("Allow Project Control to run Codex and Claude Code first.") }
        let environment = await center.configuration(tool).environment
        guard let executable = findTool(environment) else { throw CopyProblem.refused("GitHub's program “gh” is not on this Mac, so Project Control cannot read what is on GitHub.") }
        return GitHubTool(executable: executable, repository: repository, environment: environment)
    }

    // MARK: Telling the owner

    private func tell(_ owner: PullOwner, _ before: PullRequest, _ now: PullRequest) {
        let rest = rest(owner), isNew = rest != nil && rest != told[owner]
        told[owner] = rest
        guard let words = isNew ? "#\(now.number) needs you" : PullText.news(before, now), let place = place(of: owner) else { return }
        let project = model.sessions.project(in: copies.origin(of: place.folder)).map { model.projectName($0.id) }
        model.sessions.tell((project.map { $0 + ": " } ?? "") + words, ApplicationVisibleText.shown(now.title), session: place.record)
    }

    // MARK: Opening one

    /// Does one thing that only GitHub sees, and then looks at it again.
    @discardableResult
    private func act(_ owner: PullOwner, _ words: String, looks: Bool = true, _ work: @escaping @MainActor () async throws -> String?) async -> Bool {
        guard place(of: owner) != nil, sight(owner).doing == nil else { return false }
        sight(owner) { $0.doing = words; $0.problem = nil; $0.done = nil }
        // In a task of its own: a page that is left does not break it off.
        let end = await Task { () -> Result<String?, any Error> in do { return .success(try await work()) } catch { return .failure(error) } }.value
        sight(owner) { sight in
            sight.doing = nil
            switch end {
            case let .success(done): sight.done = done
            case let .failure(error): sight.problem = error.localizedDescription
            }
        }
        if looks { await look(owner) }
        if case .success = end { return true }
        return false
    }

    /// Opens the window for a new one.
    func ask(_ owner: PullOwner) {
        Task {
            // The window opens after the look: before that its button would do nothing.
            let found = Found<Ask>()
            if case let .copy(id) = owner {
                await copies.act(id, "Looks at GitHub…", looks: false) { [self] copy, git in found.value = try await question(copy, git); return nil }
            } else { await act(owner, "Looks at GitHub…", looks: false) { [self] in found.value = try await question(owner); return nil } }
            if let ask = found.value { asking = ask }
        }
    }

    private func question(_ copy: WorkCopy, _ git: CopyGit) async throws -> Ask {
        let work = try await git.work()
        guard work.hasWork else { throw CopyProblem.refused("Nothing has been changed on this branch yet.") }
        guard let repository = work.repository else { throw CopyProblem.refused("This project has no “origin” on github.com, so a pull request has no place to go to.") }
        guard let branch = work.branch else { throw CopyProblem.refused("No branch is open in the folder of this session. Ask it to open one.") }
        let isKnown = try await git.knowsAuthor(), session = copies.sessions(in: copy).first { !$0.isBlank }
        return try await question(.copy(copy.id), repository, branch, from: copy.startBranch, in: copy.folder, title: session?.title ?? copy.title, text: PullBrief.draft(from: session?.lastAnswer),
            work: work, others: max(0, try await git.outgoing() - work.count), needsAuthor: work.uncommitted > 0 && !isKnown && copies.state.author?.isUsable != true)
    }

    private func question(_ owner: PullOwner) async throws -> Ask {
        guard case let .cloud(id) = owner, let session = cloud[id], session.hasWork else { throw CopyProblem.refused("GitHub has nothing of this session yet.") }
        return try await question(owner, session.repository, session.branch, from: session.startBranch, in: session.folder, title: session.title, text: PullBrief.draft(from: session.words), work: nil, others: 0, needsAuthor: false)
    }

    private func question(_ owner: PullOwner, _ repository: CloudRepository, _ branch: String, from start: String?, in folder: String, title: String, text: String, work: CopyWork?,
                          others: Int, needsAuthor: Bool) async throws -> Ask {
        let there = try await cloud.git(folder).targets().filter { $0 != branch }
        guard !there.isEmpty else { throw CopyProblem.refused("GitHub has no branch yet that this could go into. Push the project's own branch first.") }
        let targets = there.filter { $0 == start } + there.filter { $0 != start }
        var written = unsent[owner]
        if let base = written?.base, !targets.contains(base) { written?.base = targets[0] }
        return Ask(owner: owner, repository: repository, branch: branch, targets: targets, title: title, text: text, work: work, others: others, needsAuthor: needsAuthor,
            way: await way(owner, repository), written: written)
    }

    private func way(_ owner: PullOwner, _ repository: CloudRepository) async -> Ask.Way {
        guard let tool = try? await tool(for: owner, repository) else { return .page }
        return await tool.isSignedIn() ? .tool : .signIn
    }

    /// The owner has signed in to GitHub's program meanwhile, or says so.
    func lookForTool() async {
        guard let ask = asking else { return }
        let way = await way(ask.owner, ask.repository)
        if asking?.owner == ask.owner { asking?.way = way }
    }

    /// Opens Terminal, where GitHub's own program asks who they are.
    func signIn(for owner: PullOwner) async -> Bool {
        guard let tool = place(of: owner)?.tool, let executable = findTool(await center.configuration(tool).environment) else { return false }
        return CloudTerminal.signIn(to: executable).map(openTerminal) ?? false
    }

    /// Sends the branch to GitHub, and opens the pull request there: with
    /// GitHub's program, or the page on which the owner finishes it.
    func open(_ ask: Ask, _ form: Form) async {
        asking = nil
        copies.prefer(repairs: form.repairs)
        let isDone: Bool
        if case let .copy(id) = ask.owner {
            isDone = await copies.act(id, ask.way == .tool ? "Opens the pull request…" : "Sends its branch to GitHub…") { [self] copy, git in
                guard copy.branch == ask.branch else { throw CopyProblem.refused("Its session has opened the branch “\(ApplicationVisibleText.shown(copy.branch))” meanwhile. Look at its work once more, and then ask again.") }
                try await prepare(copy, git, for: form)
                return try await finish(ask, form)
            }
        } else { isDone = await act(ask.owner, "Opens the pull request…", looks: false) { [self] in try await finish(ask, form) } }
        unsent[ask.owner] = isDone ? nil : form
        await look(ask.owner)
    }

    /// Only the branch that a session works on ever goes to GitHub, and never
    /// one that others work with.
    private func prepare(_ copy: WorkCopy, _ git: CopyGit, for form: Form) async throws {
        let isOwn = copy.branch == copy.ownBranch || copy.request?.branch == copy.branch
        guard copy.branch != form.base, copy.branch != copy.startBranch else { throw CopyProblem.refused("Its session has opened “\(ApplicationVisibleText.shown(copy.branch))” itself. A pull request needs a branch of its own.") }
        if !isOwn {
            let isThere = try await cloud.git(copy.folder).targets().contains(copy.branch)
            guard !isThere, try await git.hasMade(copy.branch) else {
                throw CopyProblem.refused("Its session has opened the branch “\(ApplicationVisibleText.shown(copy.branch))”, which \(isThere ? "is on GitHub already" : "it did not make, as far as Git knows"). Project Control only sends branches there that a session of its own has made.")
            }
        }
        try await git.commitRest(form.title, by: copies.state.author)
        try await git.push()
    }

    private func finish(_ ask: Ask, _ form: Form) async throws -> String? {
        guard ask.way == .tool else {
            guard let page = ask.repository.pullRequestPage(for: ask.branch, into: form.base, title: form.title, text: form.text) else { throw CopyProblem.refused("GitHub's page has no address for this branch.") }
            center.openPage(page)
            return "The branch is on GitHub. Finish the pull request on the page that opened."
        }
        var request = try await tool(for: ask.owner, ask.repository).open(ask.branch, into: form.base, title: form.title, text: form.text, isDraft: form.isDraft)
        request.repairs = form.repairs
        store(ask.owner, request, atOnce: true)
        sights[ask.owner] = nil
        workspace.recordAudit("Pull request #\(request.number) opened in \(ask.repository.shown)", target: "\(ask.branch) into \(form.base)")
        return nil
    }

    /// Looks whether there is one that was opened elsewhere, for example on
    /// GitHub's page.
    func search(_ owner: PullOwner) async {
        await act(owner, "Looks at GitHub…") { [self] in
            let known: (CloudRepository, String, String)?
            switch owner {
            case let .copy(id):
                guard let copy = copies.state[id] else { return nil }
                known = try await copies.git(copy).work().repository.map { ($0, copy.branch, copy.startBranch ?? "main") }
            case let .cloud(id): known = cloud[id].map { ($0.repository, $0.branch, $0.startBranch ?? "main") }
            }
            guard let (repository, branch, base) = known else { return nil }
            guard let request = try await tool(for: owner, repository).find(branch, into: base) else { return "GitHub has no open pull request for this branch." }
            store(owner, request, atOnce: true)
            return nil
        }
    }

    // MARK: What the owner does with it

    /// Sends the new commits of its branch to GitHub. `all`: what is not
    /// committed yet becomes a commit first.
    @discardableResult
    func push(_ id: String, all: Bool = true) async -> Bool {
        guard let request = copies.state[id]?.request, request.state == .open else { return false }
        let isDone = await copies.act(id, "Sends its commits to GitHub…") { [self] copy, git in
            guard copy.branch == request.branch else { throw Self.isElsewhere(copy, request) }
            if all { try await git.commitRest(copy.title, by: copies.state.author) }
            try await git.push()
            workspace.recordAudit("Commits sent to GitHub for pull request #\(request.number)", target: copy.branch)
            return nil
        }
        if isDone { await count(.copy(id)) }
        // Where it did not work, or this Mac does not see that it did, it is not
        // sent again at once.
        if !isDone || sight(.copy(id)).unpushed ?? 0 > 0 { restsUntil[.copy(id)] = Date().addingTimeInterval(600) }
        if isDone { await look(.copy(id)) }
        return isDone
    }

    private static func isElsewhere(_ copy: WorkCopy, _ request: PullRequest) -> CopyProblem {
        .refused("Its session has opened the branch “\(ApplicationVisibleText.shown(copy.branch))”, but the pull request belongs to “\(ApplicationVisibleText.shown(request.branch))”.")
    }

    func setRepairs(_ owner: PullOwner, _ isOn: Bool) {
        change(owner) { $0.repairs = isOn; $0.rounds = 0 }
        copies.prefer(repairs: isOn)
        workspace.recordAudit(isOn ? "Pull request may repair itself" : "Pull request does not repair itself any more", target: request(of: owner).map { "#\($0.number)" } ?? "")
        restsUntil[owner] = nil
        Task { await look(owner) }
    }

    func markReady(_ owner: PullOwner) async {
        guard let request = request(of: owner) else { return }
        await act(owner, "Marks it as ready…") { [self] in try await tool(for: owner, request.repository).markReady(request); return nil }
    }

    /// Opens the window that says what is merged, and how.
    func askToMerge(_ owner: PullOwner) {
        Task {
            await look(owner)
            guard let request = request(of: owner), request.state == .open else { return }
            let found = Found<Merge>()
            await act(owner, "Looks at GitHub…", looks: false) { [self] in
                let methods = try await tool(for: owner, request.repository).methods()
                guard !methods.isEmpty else { throw CopyProblem.refused("This repository allows no way to merge.") }
                found.value = Merge(owner: owner, request: request, methods: methods, unpushed: sight(owner).unpushed ?? 0)
                return nil
            }
            if let merge = found.value { merging = merge }
        }
    }

    /// Does what the window said: at once, or as soon as nothing stands in the
    /// way any more.
    func merge(_ merge: Merge, _ method: GitHubTool.Method) async {
        merging = nil
        switch merge.request.way {
        case .notYet: return
        case .afterChecks:
            guard let tip = merge.request.tip else { return }
            change(merge.owner) { $0.landing = PullRequest.Landing(tip: tip, method: method, until: Date().addingTimeInterval(PullRequest.Landing.longest)) }
            workspace.recordAudit("Pull request #\(merge.request.number) is merged when its checks have passed", target: String(tip.prefix(10)))
            await look(merge.owner)
        case .now, .anyway: await self.merge(merge.owner, merge.request, method, whenReady: false)
        case .byRules: await self.merge(merge.owner, merge.request, method, whenReady: true)
        }
    }

    @discardableResult
    private func merge(_ owner: PullOwner, _ request: PullRequest, _ method: GitHubTool.Method, whenReady: Bool) async -> Bool {
        await act(owner, whenReady ? "Tells GitHub to merge it…" : "Merges it…") { [self] in
            try await tool(for: owner, request.repository).merge(request, method, whenReady: whenReady)
            workspace.recordAudit("Pull request #\(request.number) \(whenReady ? "is merged as soon as GitHub allows it" : "merged into \(request.base)")", target: request.tip.map { String($0.prefix(10)) } ?? "")
            return nil
        }
    }

    /// Merges what the owner wanted merged once its checks have passed, or tells
    /// them why it was not.
    private func land(_ owner: PullOwner) async {
        guard !isOver, center.isOn, let request = request(of: owner), let landing = request.landing, let step = request.landingStep(), sight(owner).news?.request.tip == request.tip,
              doing(owner) == nil, let place = place(of: owner), !center.isPaused(center.project(of: place.folder)) else { return }
        func end(_ reason: String?) {
            guard let reason else { return }
            sight(owner) { $0.problem = reason }
            model.sessions.tell("#\(request.number) was not merged", reason, session: place.record)
        }
        switch step {
        case .wait: return
        case let .end(reason):
            change(owner) { $0.landing = nil }
            end(reason)
        case .merge:
            // Gone before it is merged, so that it is never tried twice.
            change(owner) { $0.landing = nil }
            if await !merge(owner, request, landing.method, whenReady: false) { end(sight(owner).problem ?? "GitHub did not merge it.") }
        }
    }

    func stopLanding(_ owner: PullOwner) async {
        guard let request = request(of: owner) else { return }
        if request.landing != nil { return change(owner) { $0.landing = nil } }
        await act(owner, "Tells GitHub not to merge it…") { [self] in try await tool(for: owner, request.repository).stopLanding(request); return nil }
    }

    /// Moves the branch of the project on this Mac forward to the one on GitHub.
    func catchUp(_ owner: PullOwner) async {
        guard let request = request(of: owner), let place = place(of: owner) else { return }
        let folder = copies.origin(of: place.folder)
        guard !copies.isAtWork(in: folder) else { return sight(owner) { $0.problem = "A session works in the project's folder now. Wait until it is done, or stop it." } }
        let isDone = await act(owner, "Brings “\(ApplicationVisibleText.shown(request.base))” up to date…", looks: false) { [self] in
            try await cloud.git(folder).catchUp(with: request.base)
            workspace.recordAudit("Branch \(request.base) brought up to date from GitHub")
            return "“\(ApplicationVisibleText.shown(request.base))” is up to date on this Mac."
        }
        if isDone {
            if case let .copy(id) = owner { await copies.look(id) }
            await model.refreshRepositories()
        }
    }

    func showPage(_ owner: PullOwner, _ remark: PullRemark? = nil) {
        guard let page = request(of: owner)?.page else { return }
        center.openPage(remark.flatMap { $0.anchor.isEmpty ? nil : URL(string: page.absoluteString + "#" + $0.anchor) } ?? page)
    }

    /// The owner has read what others wrote.
    func read(_ owner: PullOwner, _ remarks: [PullRemark]) { change(owner) { $0.read(remarks.map(\.id)) } }

    // MARK: Repairing it

    /// What comes next by itself, where the owner wants that: its new commits go
    /// to GitHub, and its session gets what failed and what reviewers wrote.
    private func goOn(_ owner: PullOwner) async {
        guard let request = request(of: owner), request.repairs, request.state == .open, !isAtWork(owner), doing(owner) == nil, Date() > restsUntil[owner] ?? .distantPast,
              let place = place(of: owner), !center.isPaused(center.project(of: place.folder)) else { return }
        // What its session has committed goes there first. Only then it shows
        // whether that was enough.
        if case let .copy(id) = owner, sight(owner).unpushed ?? 0 > 0 { await push(id, all: false); return }
        guard request.rest == nil, request.checks != .running, !request.isFresh, let news = sight(owner).news, news.request.tip == request.tip,
              workspace.readiness[place.tool]?.needsSignIn != true, center.closedUntil(place.tool) == nil else { return }
        let isNew = request.repairedTip != request.tip
        if isNew && (request.checks == .failed || request.merging == .conflicts) || request.remarks > 0 { await repair(owner, isByItself: true) }
    }

    /// Gives its session what failed, what does not fit, and what reviewers
    /// wrote. `foreign`: words of somebody else, which only the owner's own
    /// click brings there.
    @discardableResult
    func repair(_ owner: PullOwner, isByItself: Bool = false, foreign: PullRemark? = nil) async -> Bool {
        guard let request = request(of: owner), let news = sight(owner).news else { return false }
        func isFree() -> Bool {
            guard isAtWork(owner) else { return true }
            sight(owner) { $0.problem = "Its session works or waits for you now. Wait until it is done." }
            return false
        }
        guard doing(owner) == nil else {
            if !isByItself { sight(owner) { $0.problem = "Something else is being done with this branch right now. Try again in a moment." } }
            return false
        }
        guard isFree() else { return false }
        let failed = foreign == nil ? news.checks.filter { $0.state == .failed } : [], remarks = foreign.map { [$0] } ?? news.unread.filter(\.isByColleague)
        // Until it has gone out: a second click would send it twice.
        sight(owner) { $0.doing = failed.isEmpty ? "Gives it to its session…" : "Reads what failed…"; $0.problem = nil; $0.done = nil }
        defer { sight(owner) { $0.doing = nil } }
        var logs: [(name: String, log: String)] = []
        if let tool = try? await tool(for: owner, request.repository) {
            for (index, check) in failed.enumerated() { logs.append((check.name, index < 3 ? await tool.log(of: check) : "")) }
        }
        guard isFree() else { return false }
        let fits = foreign != nil || request.merging != .conflicts, isAll = logs.isEmpty && remarks.isEmpty
        var session: LiveSession?, conflicts: [CopyConflict] = []
        if case let .copy(id) = owner {
            do { session = try await self.session(of: id) } catch {
                restsUntil[owner] = Date().addingTimeInterval(600)
                sight(owner) { $0.problem = "Its session did not get it. \(error.localizedDescription)" }
                return false
            }
            if !fits {
                // The sandbox of a session can keep Git's own folder and the
                // network from it, so this app does that much itself.
                guard let open = await bringIn(request, id) else { restsUntil[owner] = Date().addingTimeInterval(600); return false }
                conflicts = open
                if open.isEmpty, isAll {
                    // Git could put the two together alone.
                    change(owner) { $0.repairedTip = request.tip; $0.rounds = isByItself ? $0.rounds + 1 : 0 }
                    if request.repairs { await push(id) } else { await count(owner) }
                    return true
                }
            }
        }
        let text = !isAll || fits ? PullBrief.repair(request, logs: logs, remarks: remarks, conflicts: conflicts, fits: fits, pushes: session == nil)
            : session == nil ? PullBrief.together(with: request.base) : PullBrief.solve(conflicts, with: request.base)
        // Written down before it goes out, so that it never goes out twice.
        change(owner) { now in
            if foreign == nil { now.repairedTip = request.tip }
            now.rounds = isByItself ? now.rounds + 1 : 0
            now.read(remarks.map(\.id))
        }
        /// It did not get there, so it is as if nothing had been sent.
        func takeBack(_ reason: String?) {
            repairing.remove(owner); restsUntil[owner] = Date().addingTimeInterval(600)
            change(owner) { $0.repairedTip = request.repairedTip; $0.rounds = request.rounds; $0.readRemarks.subtract(Set(remarks.map(\.id)).subtracting(request.readRemarks)) }
            if let reason { sight(owner) { $0.problem = "Its session did not get it. \(reason)" } }
        }
        switch owner {
        case .copy:
            repairing.insert(owner)
            session?.order(text) { takeBack($0) }
        case let .cloud(id):
            switch await cloud.deliver(text, to: id, isOwners: false) {
            case .sent: break
            case let .needsSignIn(words), let .refused(words): takeBack(words); return false
            // It may have arrived, so it is not sent once more.
            case let .unclear(words): sight(owner) { $0.problem = "Perhaps its session did not get it. \(words)" }
            }
        }
        workspace.recordAudit(isByItself ? "Pull request #\(request.number) repairs itself" : "Session told to work on pull request #\(request.number)", target: (logs.map(\.name) + remarks.map(\.author)).prefix(4).joined(separator: ", "))
        return true
    }

    /// Brings the branch that it goes into into its own, as far as Git can do
    /// that alone. Returns what waits for its session. Nil: it did not work, and
    /// the page says why.
    private func bringIn(_ request: PullRequest, _ id: String) async -> [CopyConflict]? {
        let found = Found<[CopyConflict]>()
        await copies.act(id, "Brings “\(ApplicationVisibleText.shown(request.base))” into its branch…") { [self] copy, git in
            guard copy.branch == request.branch else { throw Self.isElsewhere(copy, request) }
            found.value = try await git.bringIn(request.base, isOnGitHub: true, copy.title, by: copies.state.author)
            return nil
        }
        return found.value
    }

    /// The session that works on a branch, opened again where that is needed.
    private func session(of id: String) async throws -> LiveSession {
        try await copies.bringBack(id)
        guard let copy = copies.state[id] else { throw CopyProblem.refused("This branch is not known any more.") }
        if let open = copies.sessions(in: copy).first(where: { !$0.isBlank }) ?? copies.sessions(in: copy).first { return open }
        guard let native = copy.session else { return center.new(copy.provider, in: copy.folder, title: copy.title) }
        let record = model.sessions.catalog.sessions.first { $0.id == copy.recordID } ?? AgentSessionRecord(provider: copy.provider, nativeID: native, title: copy.title, folder: copy.folder, activity: .past)
        let session = center.open(record)
        guard !center.isElsewhere(session, record, checkedAt: model.sessions.catalog.sources[copy.provider]?.checkedAt) else {
            throw CopyProblem.refused("It is open in another app now. End it there, or give it the work yourself.")
        }
        return session
    }

    /// A turn of its session is over.
    func worked(_ session: LiveSession, _ end: TimelineTurnEnd) {
        guard let copy = copies.copy(in: session.folder), copy.request?.state == .open else { return }
        let owner = PullOwner.copy(copy.id), wasRepairing = repairing.contains(owner)
        Task {
            await copies.look(copy.id)
            await count(owner)
            repairing.remove(owner)
            // What it did not commit after a repair belongs to that. Else the
            // owner decides about it.
            if end.outcome == .finished, wasRepairing, request(of: owner)?.repairs == true, !isAtWork(owner), copies.sight(copy.id).work?.uncommitted ?? 0 > 0 { await push(copy.id) }
            else { await look(owner) }
        }
    }

    /// The owner says themselves how it goes on, so the rounds count anew.
    func ownerWrote(_ session: LiveSession) {
        if let copy = copies.copy(in: session.folder), copy.request?.rounds ?? 0 > 0 { change(.copy(copy.id)) { $0.rounds = 0 } }
    }
    func ownerWrote(to id: String) { if cloud[id]?.request?.rounds ?? 0 > 0 { change(.cloud(id)) { $0.rounds = 0 } } }

    /// The app ends.
    func letGo() { isOver = true; clock?.cancel(); clock = nil }
}

/// A pull request in a few words.
enum PullText {
    static func words(_ request: PullRequest, _ rest: PullRequest.Rest? = nil) -> String {
        let base = "“\(ApplicationVisibleText.shown(request.base))”"
        switch rest {
        case .nothingCame: return "Its session has worked on this, and no new commit came of it. Read what it says"
        case .tooOften: return "It was repaired \(PullRequest.maximumRounds) times in a row. Look at it before it goes on"
        case nil: break
        }
        return switch request.standing {
        case .merged: "Merged into \(base)"
        case .closed: "Closed without being merged"
        case .conflicts: "It does not fit \(base) any more"
        case .failed: request.failed.isEmpty ? "A check failed" : "\(request.failed.count.of("check")) failed: \(request.failed.prefix(3).map(ApplicationVisibleText.shown).joined(separator: ", "))"
        case .changesRequested: "A reviewer asks for changes"
        case .landing: request.landing == nil ? "GitHub merges it as soon as its rules allow that" : "It is merged as soon as its checks have passed, while this app is open"
        case .running: request.isFresh ? "Waits for its checks to begin" : "Its checks run"
        case .draft: "A draft" + (request.checks == .passed ? ", and its checks passed" : "")
        case .ready: request.checks == .passed ? "Its checks passed, and it can be merged" : "It can be merged"
        case .waits: switch (request.review, request.merging) {
            case (.required, _): "Waits for a review"
            case (_, .behind): "\(base) has gone on since"
            case (_, .blocked): "The rules of the repository do not allow it yet"
            default: "GitHub has not said yet whether it can be merged"
            }
        }
    }

    static func symbol(_ standing: PullRequest.Standing) -> String {
        switch standing {
        case .running: "circle.dotted"
        case .failed: "xmark.circle.fill"
        case .changesRequested: "exclamationmark.bubble.fill"
        case .conflicts: "arrow.triangle.merge"
        case .ready: "checkmark.circle.fill"
        case .waits: "clock"
        case .landing: "arrow.down.to.line.circle.fill"
        case .draft: "pencil.circle"
        case .merged: "checkmark.circle.fill"
        case .closed: "minus.circle"
        }
    }

    /// What is worth a notification.
    static func news(_ before: PullRequest, _ now: PullRequest) -> String? {
        let name = "#\(now.number)"
        if now.state != before.state { return now.state == .merged ? "\(name) is merged" : now.state == .closed ? "\(name) was closed" : nil }
        if now.standing != before.standing {
            switch now.standing {
            case .ready: return "\(name) can be merged"
            case .failed where !now.repairs: return "\(now.failed.count.of("check")) failed in \(name)"
            case .conflicts where !now.repairs: return "\(name) does not fit “\(ApplicationVisibleText.shown(now.base))” any more"
            case .changesRequested where !now.repairs: return "A reviewer asks for changes in \(name)"
            default: break
            }
        }
        return now.remarks > before.remarks && !now.repairs || now.foreignRemarks > before.foreignRemarks ? "Somebody wrote about \(name)" : nil
    }
}
