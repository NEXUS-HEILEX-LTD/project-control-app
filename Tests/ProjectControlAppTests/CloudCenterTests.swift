import AppKit
import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Two projects: "atlas" has a repository that plays GitHub, "harbor" has none.
/// The stand-in plays both clouds, and Terminal and the browser stay closed.
@MainActor
final class CloudRig {
    let place: TestPlace
    private(set) var commands: [String] = []
    /// What a session does may outlive the app that started it.
    private var old: [PortfolioModel] = []
    var cloud: CloudCenter { place.model.cloud }
    var atlas: String { place.root.appendingPathComponent("atlas").path }
    var harbor: String { place.root.appendingPathComponent("harbor").path }
    private var github: URL { place.folder.appendingPathComponent("github", isDirectory: true) }
    /// What plays the repository on GitHub.
    var bare: String { bare("atlas") }
    private func bare(_ name: String) -> String { github.appendingPathComponent(name + ".git").path }

    /// `more`: other projects that are on GitHub as well.
    init(agreed: [AgentProvider] = AgentProvider.allCases, trusted: Bool = true, more: [String] = [], _ wishes: [String: String] = [:]) async throws {
        place = try await TestPlace(.sessions)
        place.executable = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RuntimeFixtures/cloud-engine.py").path
        try FileManager.default.createDirectory(at: github, withIntermediateDirectories: true)
        for name in more { try await place.repository(name) }
        for name in ["atlas"] + more {
            let address = "https://github.com/example/\(name).git"
            for arguments in [["init", "-q", "--bare", "-b", "main", bare(name)], ["config", "url.\(bare(name)).insteadOf", address],
                              ["remote", "add", "origin", address], ["push", "-q", "-u", "origin", "main"]] { try await place.git(arguments, in: name) }
        }
        place.environment = ["FIXTURE_GITHUB": github.path].merging(wishes) { $1 }
        // Claude Code's own list of the folders that its owner trusts.
        let folders = [atlas, harbor] + more.map { place.root.appendingPathComponent($0).path }
        let projects = Dictionary(uniqueKeysWithValues: folders.map { ($0, ["hasTrustDialogAccepted": true]) })
        if trusted { try JSONSerialization.data(withJSONObject: ["projects": projects]).write(to: place.claudeHome.appendingPathComponent(".claude.json")) }
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        prepare()
        if !agreed.isEmpty { cloud.agree(to: agreed) }
        place.forgetLog()
    }

    func prepare() {
        cloud.openTerminal = { self.commands.append($0); return true }
        cloud.pause = { session, _ in session.state == .working || session.state == .unclear ? 0.15 : nil }
        cloud.patience = (.seconds(60), .milliseconds(400))
    }
    /// The app as it starts again.
    func restart() async throws {
        old.append(place.model)
        let model = place.restart()
        prepare()
        try await model.open(place.store)
    }

    func start(_ text: String = "Fix the login page", with tool: AgentProvider = .claude) async throws -> String { try await cloud.start(text, in: atlas, with: tool).id }
    func state(_ id: String) -> CloudSession.State? { cloud[id]?.state }
    /// Waits until it is so far, and this Mac has as many commits of it.
    func wait(_ id: String, _ state: CloudSession.State, commits: Int = 0) async -> Bool {
        await place.waitUntil { self.cloud[id].map { $0.state == state && $0.commits >= commits } ?? false }
    }
    func told() -> [String] { place.heard("cloud").compactMap { $0["text"].stringValue } }
    var starts: Int { place.heard("start").count { $0["args"].arrayValue?.contains { $0.stringValue == "--cloud" } == true } }
    func output(_ arguments: [String], in name: String = "atlas") async throws -> String { try await place.git(arguments, in: name) }
    /// Something that a session did without this app: the owner talked with it on
    /// its page at the tool.
    func push(_ message: String, to session: CloudSession) async throws {
        let name = URL(fileURLWithPath: session.folder).lastPathComponent, tree = try await output(["rev-parse", "main^{tree}"], in: name)
        try await place.git(["fetch", "-q", "origin", session.branch + ":refs/elsewhere"], in: name)
        let commit = try await output(["-c", "user.name=Cloud", "-c", "user.email=cloud@example.invalid", "commit-tree", tree, "-p", "refs/elsewhere", "-m", message], in: name)
        try await place.git(["push", "-q", "origin", commit + ":refs/heads/" + session.branch], in: name)
    }
    func close() async { await cloud.letGo(within: .milliseconds(100)); await place.model.center.shutdown(); place.remove() }
}

@Suite("Sessions in the cloud", .timeLimit(.minutes(10)))
@MainActor
struct CloudCenterTests {
    @Test("One begins, stands in its project beside the others, and says when it is done", arguments: AgentProvider.allCases)
    func begins(tool: AgentProvider) async throws {
        let rig = try await CloudRig(), model = rig.place.model, cloud = rig.cloud
        let id = try await rig.start(with: tool), first = try #require(cloud[id])
        // At once, and before the tool has said anything.
        let record = try #require(model.sessions.today.working.first)
        #expect(record.isInCloud && record.id == first.recordID && SessionText.state(record) == "Works in the cloud")
        #expect(model.sessions.project(for: record).map(model.projectName) == "atlas" && model.sessions.today.working.count == 1)
        #expect(cloud.unsent(first) == "Fix the login page" && model.workspace.state.command.cloud.sessions.map(\.id) == [id])
        #expect(await rig.wait(id, .done, commits: 1))
        let done = try #require(cloud[id])
        #expect(done.words == "all of it is there" && done.commits == 1 && done.files == 1 && done.nativeID != nil && cloud.unsent(done) == nil)
        #expect(first.branch.hasPrefix("\(tool.rawValue)/fix-the-login-page-") && done.branch == first.branch)
        #expect(model.sessions.today.news.map(\.id) == [first.recordID] && model.sessions.today.working.isEmpty)
        #expect(rig.starts == 1 && model.center.sessions.isEmpty)
        #expect((model.workspace.state.auditLog ?? []).contains { $0.action == "Session sent to the cloud of \(tool.maker)" })
        // What was said, in order: the prompt, what Codex told, and the commit.
        let talk = cloud.talk(id).shown
        #expect(talk.first?.content == .asked("Fix the login page"))
        #expect(talk.contains { if case let .commit(commit) = $0.content { commit.subject == "Do what was asked" } else { false } })
        #expect(talk.contains { if case .step = $0.content { true } else { false } } == (tool == .codex))
        // Nothing in the project has changed.
        #expect(try await rig.output(["status", "--porcelain"]).isEmpty)
        #expect(try await rig.output(["branch", "--show-current"]) == "main")
        // Its page is a page of its project, and once it is seen it is no news.
        model.sessions.open(done.record())
        #expect(model.openCloudSession?.id == id && model.openSession == nil && model.place == record.projectPlace(in: model))
        #expect(model.sessions.today.news.isEmpty && model.tabs(in: model.place).map(\.id) == [first.recordID])
        model.goBack()
        #expect(model.openCloudSession == nil)
        await rig.close()
    }

    @Test("The owner chooses the cloud each time, and is told first what leaves this Mac")
    func choosing() async throws {
        let rig = try await CloudRig(agreed: []), cloud = rig.cloud, model = rig.place.model, desk = model.center.desk
        desk.choose(folders: [rig.atlas]); desk.choose(tools: [.claude]); desk.draft.text = "Do it"
        #expect(!cloud.isChosen(for: desk) && !cloud.send(desk))
        await #expect(throws: AgentRuntimeError.self) { try await cloud.start("Do it", in: rig.atlas, with: .claude) }
        cloud.choose(true, for: desk)
        // Only a yes counts.
        #expect(cloud.question?.tools == [.claude] && !cloud.isChosen(for: desk))
        cloud.question?.agreed?()
        #expect(cloud.isChosen(for: desk) && cloud.hasAgreed(to: .claude) && !cloud.hasAgreed(to: .codex))
        // Another tool is another maker.
        desk.choose(tools: [.codex]); cloud.question = nil
        #expect(cloud.send(desk) && cloud.question?.tools == [.codex] && desk.draft.text == "Do it" && cloud.sessions.isEmpty)
        desk.choose(tools: [.claude])
        #expect(cloud.send(desk) && desk.draft.text.isEmpty)
        #expect(await rig.place.waitUntil { cloud.sessions.count == 1 && model.openCloudSession != nil })
        #expect(!cloud.isChosen(for: desk) && model.center.sessions.isEmpty)
        #expect(await rig.wait(cloud.sessions[0].id, .done))
        // A command for the shell never goes there.
        cloud.choose(true, for: desk)
        #expect(cloud.isChosen(for: desk) && desk.draft.beginShell() && !cloud.isChosen(for: desk))
        // Claude Code sends no repository unless the owner allows it.
        let facts = CloudSheet.facts([.claude]).map(\.text).joined()
        #expect(facts.contains("stays here") && !cloud.maySendRepository)
        #expect(rig.place.heard("start").compactMap { $0["maySend"].boolValue } == [false])
        cloud.maySendRepository = true
        let next = try await rig.start()
        #expect(await rig.wait(next, .done))
        #expect(rig.place.heard("start").compactMap { $0["maySend"].boolValue } == [false, true])
        try await rig.restart()
        #expect(rig.cloud.maySendRepository && rig.cloud.hasAgreed(to: .claude) && rig.cloud.sessions.count == 2)
        await rig.close()
    }

    @Test("A new session that was told nothing yet can go to the cloud, with what is written in it")
    func moving() async throws {
        let rig = try await CloudRig(), cloud = rig.cloud, model = rig.place.model, center = model.center
        let session = center.new(.codex, in: rig.atlas), project = try #require(model.sessions.project(in: rig.atlas))
        model.show(session)
        session.draft.text = "Fix it"
        let desk = center.desk(for: project.id)
        desk.recall(); desk.draft.text = "Begun before"
        PlaceChip(model: model, session: session).choose(.cloud)
        #expect(model.openSession == nil && model.place == .project(project.id))
        #expect(await rig.place.waitUntil { center.sessions.isEmpty })
        #expect(desk.draft.text == "Begun before\n\nFix it" && desk.shownTools == [.codex] && cloud.isChosen(for: desk))
        desk.draft.text = "Fix it"
        #expect(cloud.send(desk) && desk.draft.text.isEmpty)
        #expect(await rig.place.waitUntil { cloud.sessions.first?.state == .done })
        // The owner no longer wants it: the next one asks again.
        cloud.withdraw(from: [.codex])
        cloud.choose(true, for: desk)
        #expect(!cloud.isChosen(for: desk) && cloud.question?.tools == [.codex] && cloud.sessions.count == 1)
        #expect(cloud.hasAgreed(to: .claude))
        await #expect(throws: AgentRuntimeError.self) { try await cloud.start(String(repeating: "word ", count: 30_000), in: rig.atlas, with: .claude) }
        // One that was told something stays where it is.
        let told = center.new(.claude, in: rig.atlas)
        told.send(text: "say hello")
        PlaceChip(model: model, session: told).choose(.cloud)
        #expect(center.sessions.contains { $0 === told })
        await rig.close()
    }

    @Test("What stands in the way is said with what helps, and the words come back")
    func obstacles() async throws {
        let rig = try await CloudRig(trusted: false), cloud = rig.cloud, center = rig.place.model.center, desk = center.desk
        #expect(await cloud.check(rig.harbor, with: .claude).obstacle?.contains("no “origin” on github.com") == true)
        #expect(await cloud.check(rig.atlas, with: .claude).fix == .trust)
        center.decideTrust(rig.atlas, true)
        // Codex asks nothing more. Claude Code has a list of its own.
        #expect(await cloud.check(rig.atlas, with: .codex).canRun)
        let check = await cloud.check(rig.atlas, with: .claude)
        #expect(check.fix == .openTool && check.place.repository?.shown == "example/atlas")
        #expect(cloud.openTool(in: rig.atlas) && rig.commands.count == 1 && rig.commands[0].hasPrefix("cd '\(rig.atlas)' && '/"))
        rig.place.model.workspace.foundSignedOut(.codex)
        #expect(await cloud.check(rig.atlas, with: .codex).fix == .signIn)

        cloud.choose(true, for: desk); desk.choose(folders: [rig.harbor]); desk.draft.text = "Do it"
        #expect(cloud.send(desk))
        #expect(await rig.place.waitUntil { cloud.refusals[ObjectIdentifier(desk)] != nil })
        #expect(desk.draft.text == "Do it" && cloud.isChosen(for: desk) && cloud.sessions.isEmpty && rig.starts == 0)
        await cloud.renewChecks(for: desk)
        let context = cloud.context(ComposerContext(provider: .claude, settings: SessionSettings(), placeholder: "", change: { _ in }, send: { _ in }), for: desk)
        #expect(context.isInCloud && context.blocked?.contains("github.com") == true)
        await rig.place.model.workspace.setEngineAccess(false)
        #expect(await cloud.check(rig.atlas, with: .claude).fix == .settings)
        await rig.close()
    }

    @Test("Without a sign-in nothing goes out, and the owner's words wait for it")
    func signIn() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_START": "signed-out"]), cloud = rig.cloud, center = rig.place.model.center
        let id = try await rig.start()
        #expect(await rig.wait(id, .failed))
        #expect(center.signIn?.provider == .claude && cloud[id]?.words.contains("claude.ai sign-in") == true && cloud.unsent(cloud[id]!) == "Fix the login page")
        #expect(rig.place.openedPages.isEmpty && rig.starts == 1)
        // That is what the cloud says. How it stands on this Mac, the tool knows.
        #expect(rig.place.model.fleet.lacksSignIn(.claude, inCloud: true) && !rig.place.model.fleet.lacksSignIn(.codex, inCloud: true))
        #expect(await rig.place.waitUntil { !rig.place.model.workspace.isCheckingEngines && !rig.place.model.fleet.lacksSignIn(.claude, inCloud: false) })
        let branch = cloud[id]?.branch
        rig.place.environment["FIXTURE_CLOUD_START"] = "prints"
        // The sign-in is done.
        center.signIn?.after.forEach { $0() }
        #expect(await rig.wait(id, .done))
        #expect(rig.starts == 2 && cloud[id]?.branch != branch && cloud.unsent(cloud[id]!) == nil)
        #expect(!rig.place.model.fleet.lacksSignIn(.claude, inCloud: true))
        await rig.close()
    }

    @Test("Where the clouds of both tools want a sign-in, one window comes after the other, and none for a cloud that is no longer allowed")
    func signIns() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_START": "signed-out", "FIXTURE_CODEX_CLOUD": "signed-out"]), cloud = rig.cloud, center = rig.place.model.center, fleet = rig.place.model.fleet!
        let first = try await rig.start(), second = try await rig.start(with: .codex)
        try #require(await rig.place.waitUntil { cloud.refusedSignIns.count == 2 && rig.state(first) == .failed && rig.state(second) == .failed && !rig.place.model.workspace.isCheckingEngines })
        // On this Mac both are signed in, so nothing else waits for it.
        #expect(await rig.place.waitUntil { AgentProvider.allCases.allSatisfy { !fleet.lacksSignIn($0, inCloud: false) } })
        let window = try #require(center.signIn)
        window.cancel()
        #expect(center.signIn?.provider == window.provider.other)
        center.signIn?.cancel()
        #expect(center.signIn == nil && AgentProvider.allCases.allSatisfy { fleet.lacksSignIn($0, inCloud: true) })
        cloud.withdraw(from: [.codex])
        #expect(cloud.refusedSignIns == [.claude])
        // It works again, so nobody has to sign in for it.
        rig.place.environment["FIXTURE_CLOUD_START"] = "prints"
        cloud.again(first)
        #expect(await rig.wait(first, .done))
        #expect(cloud.refusedSignIns.isEmpty)
        await rig.close()
    }

    @Test("Where nobody can tell whether it began, it is not sent twice")
    func unclear() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_START": "breaks", "FIXTURE_CLOUD_WORK": "none"])
        let id = try await rig.start()
        #expect(await rig.wait(id, .unclear))
        #expect(rig.place.model.sessions.today.needsAnswer.map(\.waitingFor) == ["Perhaps it did not begin"] && rig.cloud[id]?.words == "Claude Code says: fetch failed")
        try await rig.restart()
        let cloud = rig.cloud
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.state(id) == .unclear && rig.starts == 1 && cloud.unsent(cloud[id]!) == "Fix the login page")
        #expect(await cloud.answer("Hello", to: id) == "Project Control does not know which session it is.")
        // The owner has found it on its page.
        #expect(cloud.found("https://example.net/code/session_01HJKLMNOPQRSTUVWXYZ", for: id)?.contains("not the address") == true)
        #expect(cloud.found("https://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ?m=0", for: id) == nil)
        #expect(rig.state(id) == .working && cloud[id]?.nativeID == "session_01HJKLMNOPQRSTUVWXYZ" && cloud.unsent(cloud[id]!) == nil)
        cloud.openPage(of: cloud[id]!)
        #expect(rig.place.openedPages.map(\.absoluteString) == ["https://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ"])
        await rig.close()
    }

    @Test("A session of Codex that perhaps did not get the first words gets them once more, and no second one begins")
    func arrival() async throws {
        let rig = try await CloudRig(["FIXTURE_CODEX_CLOUD": "lost"]), cloud = rig.cloud
        let id = try await rig.start(with: .codex)
        #expect(await rig.wait(id, .unclear))
        let native = try #require(cloud[id]?.nativeID), branch = cloud[id]?.branch
        #expect(cloud.unsent(cloud[id]!) == "Fix the login page" && cloud[id]?.words.contains("before retrying") == true)
        // The owner looks at it there first.
        #expect(cloud.openInTerminal(cloud[id]!) == nil && rig.commands.last?.hasSuffix("'resume' '--cloud' '\(native)'") == true)
        rig.place.environment["FIXTURE_CODEX_CLOUD"] = "ok"
        cloud.again(id); cloud.again(id)
        #expect(await rig.wait(id, .done, commits: 1))
        let starts = rig.place.heard("start").compactMap { $0["args"].arrayValue?.compactMap(\.stringValue) }.filter { $0.contains("--cloud") }
        #expect(starts.count == 2 && starts[1] == ["exec", "resume", "--cloud", "--json", native, "-"])
        #expect(cloud[id]?.nativeID == native && cloud[id]?.branch != branch && cloud.unsent(cloud[id]!) == nil)
        // One that works is not sent anything again.
        cloud.again(id)
        #expect(rig.state(id) == .done && rig.starts == 2)
        await rig.close()
    }

    @Test("When GitHub cannot be read, that is said, and nothing about the session changes")
    func offline() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "none"]), cloud = rig.cloud
        let id = try await rig.start()
        #expect(await rig.wait(id, .working))
        try await rig.place.git(["config", "--unset-all", "url.\(rig.bare).insteadOf"], in: "atlas")
        try await rig.place.git(["config", "url.\(rig.bare)-gone.insteadOf", "https://github.com/example/atlas.git"], in: "atlas")
        #expect(await rig.place.waitUntil { cloud.problems[rig.atlas]?.hasPrefix("Git says: ") == true })
        #expect(rig.state(id) == .working)
        await #expect(throws: AgentRuntimeError.self) { try await cloud.bringHome(id) }
        try await rig.place.git(["config", "--unset-all", "url.\(rig.bare)-gone.insteadOf"], in: "atlas")
        try await rig.place.git(["config", "url.\(rig.bare).insteadOf", "https://github.com/example/atlas.git"], in: "atlas")
        #expect(await rig.place.waitUntil { cloud.problems.isEmpty })
        // Whoever leaves a page breaks nothing off, and that is no problem.
        for _ in 0..<5 {
            let page = Task { await cloud.look([id]); await cloud.renewChecks(for: rig.place.model.center.desk) }
            try await Task.sleep(for: .milliseconds(15)); page.cancel(); await page.value
            #expect(cloud.problems.isEmpty && cloud.checks.values.allSatisfy { $0.obstacle?.contains("no Git repository") != true })
        }
        // The owner no longer trusts the folder, so no Git runs there.
        rig.place.model.center.decideTrust(rig.atlas, false)
        #expect(await rig.place.waitUntil { cloud.problems[rig.atlas]?.contains("do not trust") == true })
        await rig.close()
    }

    @Test("It asks, the owner answers, and it goes on", arguments: AgentProvider.allCases)
    func answers(tool: AgentProvider) async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "needs"]), cloud = rig.cloud
        let id = try await rig.start(with: tool)
        #expect(await rig.wait(id, .needsOwner))
        #expect(rig.place.model.sessions.today.needsAnswer.count == 1 && cloud[id]?.words.isEmpty == false)
        rig.place.environment["FIXTURE_CLOUD_WORK"] = "done"
        if tool == .claude {
            // What does not arrive is said, and nothing changes.
            rig.place.environment["FIXTURE_CLOUD_SEND"] = "archived"
            #expect(await cloud.answer("The first", to: id)?.contains("is archived") == true)
            rig.place.environment["FIXTURE_CLOUD_SEND"] = "breaks"
            #expect(await cloud.answer("The first", to: id)?.contains("may have arrived") == true)
            #expect(rig.state(id) == .needsOwner)
            rig.place.environment["FIXTURE_CLOUD_SEND"] = "ok"
        }
        #expect(await cloud.answer("The first", to: id) == nil)
        #expect(rig.told().last?.hasPrefix("The first\n\nCommit and push") == true)
        #expect(await rig.wait(id, .done, commits: 2))
        #expect(cloud[id]?.commits == 2 && cloud.talk(id).shown.count { if case .asked = $0.content { true } else { false } } == 2)
        await rig.close()
    }

    @Test("Where the owner takes their permission back, nothing more goes there before they are asked again", arguments: AgentProvider.allCases)
    func withdrawn(tool: AgentProvider) async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "needs"]), cloud = rig.cloud, refusal = "You have not allowed the cloud of \(tool.maker)."
        func agree() throws { let question = try #require(cloud.question); cloud.question = nil; question.agreed?() }
        let id = try await rig.start(with: tool)
        #expect(await rig.wait(id, .needsOwner))
        cloud.maySendRepository = true
        cloud.withdraw(from: AgentProvider.allCases)
        #expect(!cloud.maySendRepository && rig.place.model.workspace.state.command.cloud.agreed.isEmpty)
        let told = rig.told().count
        rig.place.environment["FIXTURE_CLOUD_WORK"] = "done"
        #expect(await cloud.answer("The first", to: id) == refusal)
        await #expect(throws: AgentRuntimeError.self) { try await rig.start("Another one", with: tool) }
        // On its page the owner is asked, and "Not now" leaves their words there.
        for _ in 0..<2 {
            cloud.reply("The first", to: id)
            #expect(cloud.question?.tools == [tool] && cloud.talk(id).draft == "The first")
            cloud.question = nil
        }
        cloud.reply(CloudBrief.goOn, to: id, isWritten: false)
        #expect(cloud.talk(id).draft == "The first")
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.told().count == told && rig.state(id) == .needsOwner && rig.starts == 1)
        cloud.reply("The first", to: id)
        try agree()
        #expect(await rig.wait(id, .done, commits: 2))
        #expect(cloud.talk(id).draft.isEmpty && rig.told().count == told + 1 && cloud.hasAgreed(to: tool) && !cloud.hasAgreed(to: tool.other))

        // The same for those that have not gone out yet: they keep their words.
        var ids: [String] = []
        for number in 1...12 { ids.append(try await rig.start("Number \(number)", with: tool)) }
        cloud.withdraw(from: [tool])
        let last = try #require(ids.last)
        #expect(await rig.wait(last, .failed))
        #expect(cloud[last]?.words == refusal && cloud.unsent(cloud[last]!) == "Number 12")
        // One that is there can still be told to stop.
        if tool == .claude {
            cloud.reply(CloudBrief.stop, to: id, isWritten: false)
            #expect(cloud.question == nil && cloud.talk(id).draft.isEmpty)
            #expect(await rig.place.waitUntil { rig.told().contains { $0.hasPrefix("Stop now.") } })
        }
        cloud.again(last)
        #expect(await rig.wait(last, .failed))
        #expect(!rig.place.heard("start").contains { "\($0)".contains("Number 12") } && !rig.told().contains { $0.contains("Number 12") })
        cloud.allow([tool]) { cloud.again(last) }
        #expect(rig.state(last) == .failed)
        try agree()
        #expect(await rig.wait(last, .done))
        await rig.close()
    }

    @Test("What the owner answered on its own page is seen when they come back")
    func cameBack() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "needs"]), cloud = rig.cloud
        let id = try await rig.start()
        #expect(await rig.wait(id, .needsOwner))
        let one = try #require(cloud[id]), tip = try #require(one.tip), who = ["-c", "user.name=Cloud", "-c", "user.email=cloud@example.invalid"]
        let next = try await rig.output(who + ["commit-tree", tip + "^{tree}", "-p", tip, "-m", "It has the name now.\n\nSTATUS: DONE - all of it is there"])
        _ = try await rig.output(["push", "-q", "origin", next + ":refs/heads/" + one.branch])
        // Not at every glance.
        cloud.cameBack(after: 3_600)
        try await Task.sleep(for: .milliseconds(400))
        #expect(rig.state(id) == .needsOwner)
        cloud.cameBack(after: 0)
        #expect(await rig.wait(id, .done, commits: 2))
        await rig.close()
    }

    @Test("Codex stops when the owner says so, and Claude Code only on its page")
    func stops() async throws {
        let rig = try await CloudRig(["FIXTURE_CODEX_CLOUD": "hangs", "FIXTURE_CLOUD_WORK": "none"]), cloud = rig.cloud
        let codex = try await rig.start(with: .codex)
        #expect(await rig.place.waitUntil { cloud.talk(codex).shown.contains { if case let .step(step) = $0.content, case .said = step.content { true } else { false } } })
        #expect(rig.state(codex) == .working && cloud.isWatched(codex) && cloud.obstacle(toAnswering: cloud[codex]!) != nil)
        #expect(await cloud.stop(codex) == nil)
        #expect(await rig.wait(codex, .stopped))
        let claude = try await rig.start(with: .claude)
        #expect(await rig.wait(claude, .working))
        #expect(await cloud.stop(claude)?.contains("Stop it on its page") == true && rig.state(claude) == .working)
        cloud.settle(claude)
        #expect(rig.state(claude) == .stopped && rig.place.model.sessions.today.working.isEmpty)
        // One that is only beginning is let go, and may have begun.
        rig.place.environment["FIXTURE_CLOUD_START"] = "asks"
        let next = try await rig.start()
        #expect(await rig.place.waitUntil { rig.starts == 3 })
        #expect(await cloud.stop(next) == nil)
        #expect(await rig.wait(next, .unclear))
        await rig.close()
    }

    @Test("What Codex pushed last is read where the line to it breaks after that")
    func brokenLine() async throws {
        let rig = try await CloudRig(), cloud = rig.cloud
        var line: AsyncStream<CodexCloudRun.Event>.Continuation?
        cloud.listen = { _ in
            let (events, new) = AsyncStream<CodexCloudRun.Event>.makeStream()
            new.yield(.began(UUID().uuidString.lowercased())); new.yield(.took); line = new
            return events
        }
        let id = try await rig.start(with: .codex)
        #expect(await rig.wait(id, .working))
        let session = try #require(cloud[id])
        try await rig.place.git(["push", "-q", "origin", "main:refs/heads/" + session.branch], in: "atlas")
        try await rig.push("It works.\n\nSTATUS: DONE - all of it is there", to: session)
        await cloud.look([id])
        // As long as Codex tells it itself, its commits are only counted.
        #expect(cloud[id]?.commits == 1 && rig.state(id) == .working && cloud.isWatched(id))
        line?.yield(.ended(.lost("The connection to it ended.", hadBegun: true))); line?.finish()
        #expect(await rig.wait(id, .done) && cloud[id]?.words == "all of it is there")
        await rig.close()
    }

    @Test("One that is stopped just before it begins never goes out, and can go out later", arguments: AgentProvider.allCases)
    func stopBefore(tool: AgentProvider) async throws {
        let rig = try await CloudRig()
        // Many begin together, and what they need is written down first.
        var ids: [String] = []
        for number in 1...12 { ids.append(try await rig.start("Number \(number)", with: tool)) }
        #expect(rig.place.model.workspace.state.command.cloud.sessions.count >= 9)
        let last = try #require(ids.last), session = try #require(rig.cloud[last])
        #expect(session.state == .starting && rig.cloud.canStop(session) && rig.cloud.unsent(session) == "Number 12")
        #expect(await rig.cloud.stop(last) == nil)
        #expect(await rig.wait(last, .failed))
        #expect(rig.cloud[last]?.words == "You stopped it before it began.")
        #expect(await rig.place.waitUntil { ids.dropLast().allSatisfy { rig.state($0) == .done } })
        #expect(!rig.place.heard("start").contains { "\($0)".contains("Number 12") } && !rig.told().contains { $0.contains("Number 12") })
        let stored = { rig.place.model.workspace.state.command }
        #expect(await rig.place.waitUntil { stored().cloud.sessions.count == 12 && stored().cloud.sessions.count { $0.state == .done } == 11 && stored().drafts.count == 1 })
        #expect(stored().drafts[session.recordID] == "Number 12" && rig.place.model.workspace.state.auditLog?.count { $0.action.hasPrefix("Session sent to the cloud") } == 12)
        rig.cloud.again(last)
        #expect(await rig.wait(last, .done))
        await rig.close()
    }

    @Test("Its work comes home, and never over the owner's own")
    func home() async throws {
        let rig = try await CloudRig(), cloud = rig.cloud
        let id = try await rig.start()
        #expect(await rig.wait(id, .done, commits: 1))
        let branch = try #require(cloud[id]?.branch), readme = URL(fileURLWithPath: rig.atlas).appendingPathComponent("README.md")
        try Data("mine\n".utf8).write(to: readme)
        guard case let .beside(_, reason) = try await cloud.bringHome(id) else { Issue.record("It opened the branch"); return }
        #expect(reason.contains("not committed") && cloud[id]?.isHome == true)
        #expect(try String(contentsOf: readme, encoding: .utf8) == "mine\n")
        try await rig.place.git(["restore", "README.md"], in: "atlas")
        // While a session works on the files, they stay as they are.
        let local = rig.place.model.center.new(.claude, in: rig.atlas)
        local.send(text: "hang")
        #expect(await rig.place.waitUntil { local.isWorking })
        guard case let .beside(_, why) = try await cloud.bringHome(id) else { Issue.record("It opened the branch"); return }
        #expect(why.contains("Another session works"))
        #expect(try await rig.output(["branch", "--show-current"]) == "main")
        await rig.place.model.center.release(local)
        #expect(try await cloud.bringHome(id) == .open(branch: branch))
        #expect(try await rig.output(["branch", "--show-current"]) == branch)
        #expect(FileManager.default.fileExists(atPath: rig.atlas + "/work.txt"))
        // A session here goes on with it, once the owner sends the words.
        let next = cloud.goOnHere(cloud[id]!)
        #expect(next.draft.text.contains(branch) && next.draft.text.contains("all of it is there") && next.isBlank)
        #expect(cloud.openInTerminal(cloud[id]!) == nil && rig.commands.last?.contains("'--teleport' 'session_") == true)
        cloud.openPullRequest(for: cloud[id]!)
        #expect(rig.place.openedPages.last?.absoluteString == "https://github.com/example/atlas/compare/\(branch)?expand=1")
        cloud.putAway(id)
        #expect(cloud.sessions.isEmpty && rig.place.model.workspace.state.command.cloud.sessions.isEmpty)
        await rig.close()
    }

    @Test("When the app quits, only the app lets go")
    func quits() async throws {
        let rig = try await CloudRig(["FIXTURE_CODEX_CLOUD": "hangs", "FIXTURE_CLOUD_START": "asks", "FIXTURE_CLOUD_WORK": "none"])
        let codex = try await rig.start(with: .codex)
        #expect(await rig.wait(codex, .working))
        let claude = try await rig.start(with: .claude)
        #expect(await rig.place.waitUntil { rig.starts == 2 })
        #expect(rig.place.model.center.working.isEmpty)
        await rig.cloud.letGo(within: .milliseconds(200))
        #expect(await rig.place.waitUntil { rig.place.heard("cloud").last?["signal"].stringValue == "SIGTERM" })
        #expect(await rig.wait(claude, .unclear))
        #expect(rig.state(codex) == .working)
        try await rig.restart()
        #expect(rig.state(codex) == .working && rig.cloud[codex]?.nativeID != nil && !rig.cloud.isWatched(codex) && rig.state(claude) == .unclear)
        #expect(await rig.cloud.stop(codex)?.contains("Open it in Terminal") == true && rig.starts == 2)
        await rig.close()
    }

    @Test("Hours without news are said once")
    func silence() async throws {
        let rig = try await CloudRig(), model = rig.place.model
        var old = CloudSession(provider: .claude, folder: rig.atlas, repository: CloudRepository(remote: "https://github.com/example/atlas")!, title: "Fix it", branch: "claude/fix-it-abc234", startedAt: Date().addingTimeInterval(-5 * 3_600))
        old.began(as: "session_01HJKLMNOPQRSTUVWXYZ")
        model.center.update { $0.cloud.keep([old]) }
        try await rig.restart()
        let today = { rig.place.model.sessions.today }
        #expect(today().needsAnswer.map(\.waitingFor) == ["No news for hours"])
        rig.cloud.seen(old.id)
        #expect(today().needsAnswer.isEmpty && today().working.isEmpty)
        await rig.close()
    }

    @Test("A command to all projects neither waits for one nor takes it over")
    func fleet() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "none"]), model = rig.place.model, fleet = model.fleet!
        let id = try await rig.start()
        #expect(await rig.wait(id, .working))
        rig.place.model.fleet.pace = .milliseconds(40)
        fleet.give("atlas: done")
        #expect(await rig.place.waitUntil { fleet.orders.first?.step == .planned })
        let order = try #require(fleet.orders.first)
        #expect(order.plan?.work.contains { $0.name == "atlas" && $0.session == nil } == true)
        fleet.start(order.id)
        #expect(await rig.place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(rig.state(id) == .working)
        await rig.close()
    }
}

private extension AgentSessionRecord {
    @MainActor func projectPlace(in model: PortfolioModel) -> SidebarItem? { model.sessions.project(for: self).map(SidebarItem.project) }
}
