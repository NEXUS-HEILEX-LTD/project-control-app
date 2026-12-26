import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// One command to all projects, from the owner's words to the last session,
/// with a stand-in that plays the Manager and every session.
@Suite("A command to all projects")
@MainActor
struct FleetTests {
    @Test("One command starts every project it is meant for, follows each to its end, and says which are left out", arguments: AgentProvider.allCases)
    func command(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider, more: ["lantern"], released: ["lantern"]); defer { place.remove() }
        let model = place.model, center = model.center, fleet = model.fleet!
        let order = try await place.plan("atlas: go on, done; harbor: ask")
        // What the owner sees before anything begins.
        #expect(order.provider == provider && order.plan?.answer == "I start 2 projects." && place.heard("asked").map { $0["command"].stringValue } == ["atlas: go on, done; harbor: ask"])
        #expect(Set(order.plan?.work.map(\.title) ?? []) == ["Finish atlas", "Finish harbor"])
        #expect(order.plan?.left.map(\.name) == ["lantern"] && order.plan?.left.first?.reason == "It has v1.0")
        #expect(center.sessions.isEmpty && fleet.missions.isEmpty)
        // All that it was told can be read, and a path only where it may look.
        #expect(order.prompt.contains("You are the Manager") && order.prompt.hasSuffix("\n\natlas: go on, done; harbor: ask"))
        #expect(order.prompt.components(separatedBy: place.folder.path).count == 4 && order.prompt.components(separatedBy: "\"reads\":\"").count == 4)

        fleet.start(order.id)
        #expect(fleet.orders.isEmpty && fleet.shown.count == 1)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true && !center.sessions.contains(where: \.isWorking) })
        let atlas = try #require(place.part("atlas")), harbor = try #require(place.part("harbor"))
        #expect(atlas.state == .done && atlas.rounds == 2 && atlas.words == "ready" && atlas.provider == provider)
        #expect(harbor.state == .needsOwner && harbor.words == "which licence?" && fleet.missions[0].endedAt != nil)
        #expect(place.sent.contains { $0.hasPrefix("Finish atlas\n\nMy command to all my projects: “atlas: go on, done; harbor: ask”") })
        #expect(place.sent.count { $0 == WorkReport.goOn } == 1 && place.sent.count == 3)
        // Only the one that needs the owner is on their list, with what it asks.
        #expect(model.sessions.today.needsAnswer.map(\.title) == ["Finish harbor"] && model.sessions.today.news.isEmpty)
        #expect(place.session("harbor")?.asking == "which licence?" && place.session("atlas")?.asking == nil)
        // How it works here is no choice for the owner's next session.
        #expect(center.choices.settings.isEmpty && center.choices.tools.isEmpty && center.typedPrompts.map(\.text) == ["atlas: go on, done; harbor: ask"])
        #expect(center.sessions.allSatisfy { $0.settings.level == .auto && $0.draft.isEmpty })

        // The owner answers. A talk goes on only when they say so.
        let session = try #require(place.session("harbor"))
        session.send(text: "hello")
        #expect(place.part("harbor")?.state == .working && fleet.missions[0].endedAt == nil && session.asking == nil && model.sessions.today.needsAnswer.isEmpty)
        #expect(await place.waitUntil { place.part("harbor")?.state == .needsOwner })
        fleet.goOn(fleet.missions[0].id, harbor.id)
        #expect(await place.waitUntil { fleet.missions[0].isOver && !session.isWorking })
        #expect(place.part("harbor")?.state == .done && model.sessions.today.news.isEmpty && fleet.missions[0].summary == "2 are done")
        #expect(FleetState.outcomes(fleet.missions)[harbor.project]?.hasSuffix(": done, ready") == true)
        await center.shutdown()
    }

    @Test("A question gets an answer and starts nothing, and the next command knows what was said")
    func question() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let fleet = place.model.fleet!
        let first = try await place.plan("How many projects do I have?")
        #expect(first.plan?.isAnswer == true && first.plan?.answer == "2 projects.")
        fleet.start(first.id)
        #expect(fleet.missions.isEmpty && fleet.orders.count == 1)
        let second = try await place.plan("done")
        // The next command puts an answer away, which stands in the conversation;
        // of two plans the last one counts.
        #expect(fleet.orders.map(\.id) == [second.id])
        let third = try await place.plan("done, please")
        #expect(fleet.orders.map(\.id) == [third.id])
        // All of it is one conversation, so the tool itself knows what was said.
        #expect(Set([first, second, third].map(\.conversation)).count == 1 && place.startedSessions.count == 1)
        // In the other tool a new one goes on, which is told.
        fleet.change { $0.manager = .codex }
        let fourth = try await place.plan("done, all of them")
        #expect(fourth.provider == .codex && fourth.conversation != first.conversation && fleet.orders.map(\.id) == [fourth.id])
        #expect(fourth.prompt.contains("the owner: How many projects do I have?\n  You: 2 projects.") && fourth.prompt.contains("I chose: "))
        fleet.change { $0.manager = nil }
        fleet.drop(fourth.id)
        #expect(fleet.orders.isEmpty && place.model.center.sessions.isEmpty)
        // An answer that cannot be read is said, and can be asked for again.
        fleet.give("garbage")
        #expect(await place.waitUntil { fleet.orders.first?.step != .thinking })
        guard case let .failed(reason)? = fleet.orders.first?.step else { return #expect(Bool(false), "It has to fail") }
        #expect(reason.contains("cannot be used"))
        await place.model.center.shutdown()
    }

    @Test("A tool that was too slow to say how it stands is asked again while something waits for it")
    func silentTool() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let fleet = place.model.fleet!, workspace = place.model.workspace, order = try await place.plan("done")
        for tool in AgentProvider.allCases {
            workspace.readiness[tool] = AgentReadiness(installed: true, authenticated: false, detail: AgentRuntimeError.noAnswer(tool).localizedDescription)
        }
        fleet.start(order.id)
        #expect(["atlas", "harbor"].allSatisfy { place.part($0)?.hold == "Claude Code cannot work here yet" })
        #expect(await place.waitUntil { fleet.missions[0].count(.done) == 2 })
        #expect(place.part("atlas")?.provider == .claude && workspace.readiness[.claude]?.authenticated == true)
        await place.model.center.shutdown()
    }

    @Test("Before it starts, the owner can leave projects out, choose the tool, change the words, and say which folders they trust")
    func changes() async throws {
        let place = try await TestPlace.fleet(trusted: false, more: ["quarry"]); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        let order = try await place.plan("done")
        let work = try #require(order.plan?.work)
        #expect(work.count == 3 && order.unknownFolders.count == 3)
        let quarry = try #require(work.first { $0.name == "quarry" }), atlas = try #require(work.first { $0.name == "atlas" })
        fleet.edit(order.id) { $0.skipped.insert(quarry.id) }
        fleet.use(.codex, for: atlas.id, in: order.id)
        fleet.write("Only read.", for: order.id)
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true && !center.sessions.contains(where: \.isWorking) })
        let mission = try #require(fleet.missions.first)
        #expect(mission.items.count == 2 && mission.count(.done) == 2 && mission.left.map(\.reason) == ["You left it out"])
        #expect(place.part("atlas")?.provider == .codex && place.part("harbor")?.provider == .claude)
        #expect(place.sent.count == 2 && place.sent.allSatisfy { $0.contains("understood it:\nOnly read.\n") })
        // Nobody was asked fourteen times; the folders' own settings stay off.
        #expect(place.startedSessions.filter { !$0.contains("--restricted") }.allSatisfy { $0.contains("--setting-sources") } && center.choices.trustedFolders.isEmpty)

        let second = try await place.plan("done")
        fleet.edit(second.id) { $0.trustsFolders = true }
        place.forgetLog()
        fleet.start(second.id)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(center.choices.trustedFolders.count == 3 && place.startedSessions.allSatisfy { !$0.contains("--setting-sources") })
        await center.shutdown()
    }

    @Test("It can start at once, and then words that strangers wrote in a project have no say")
    func atOnce() async throws {
        let place = try await TestPlace.fleet(trusted: false); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        center.decideTrust(place.atlas, true)
        fleet.change(.init(level: .edit, rounds: 1, startsAtOnce: true))
        fleet.give("atlas: go on")
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true && !center.sessions.contains(where: \.isWorking) })
        let facts = try #require(place.heard("asked").first?["projects"].arrayValue)
        #expect(facts.first { $0["name"].stringValue == "atlas" }?["files"].arrayValue?.compactMap(\.stringValue) == ["README.md"])
        #expect(facts.first { $0["name"].stringValue == "harbor" }?["files"] == .null && facts.first { $0["name"].stringValue == "harbor" }?["lastCommits"] == .null)
        // One round, and no more.
        #expect(place.part("atlas")?.state == .needsOwner && place.part("atlas")?.words == "It could go on after 1 round: the rest")
        #expect(center.sessions.allSatisfy { $0.settings.level == .edit } && place.part("harbor")?.state == .done)
        await center.shutdown()
        // How the owner wants it is still known after a restart.
        let next = place.newModel()
        try await next.open(place.store)
        #expect(next.fleet.settings == .init(level: .edit, rounds: 1, startsAtOnce: true) && next.fleet.missions.first?.isOver == true && next.fleet.missions.first?.isPaused == false)
    }

    @Test("All of them work at the same time, and with a limit the others wait for their turn")
    func parallel() async throws {
        let names = (1...10).map { "project-\($0)" }
        let place = try await TestPlace.fleet(more: names); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        fleet.room = { MacRoom(memory: 48 << 30, processors: 16) }
        let all = (names + ["atlas", "harbor"]).map { $0 + ": hang" }.joined(separator: "; ")
        fleet.start(try await place.plan(all).id)
        #expect(await place.waitUntil { center.sessions.count { $0.phase.isWorking } == 12 })
        #expect(fleet.missions[0].count(.working) == 12 && fleet.isAtWork)
        fleet.stop(fleet.missions[0].id)
        #expect(await place.waitUntil { !center.sessions.contains(where: \.isWorking) })
        #expect(fleet.missions[0].count(.stopped) == 12 && !fleet.isAtWork)

        fleet.change(.init(parallel: 2))
        fleet.start(try await place.plan(all).id)
        #expect(await place.waitUntil { center.sessions.count { $0.phase.isWorking } == 2 })
        #expect(fleet.missions[0].count(.waiting) == 10 && fleet.missions[0].items.filter { $0.state == .waiting }.allSatisfy { $0.hold == "Waits until another one is done" })
        // One is stopped, and the next one begins.
        let working = try #require(center.sessions.first { $0.phase.isWorking }), part = try #require(working.part)
        working.stop()
        #expect(await place.waitUntil { fleet.missions[0].count(.working) == 2 && center.sessions.count { $0.phase.isWorking } == 2 })
        #expect(fleet[part]?.state == .stopped && fleet.missions[0].count(.waiting) == 9)
        // Put away, it leaves nothing running behind.
        fleet.close(fleet.missions[0].id)
        #expect(await place.waitUntil { !center.sessions.contains(where: \.isWorking) })
        #expect(fleet.shown.count == 1 && fleet.missions.count == 2)
        await center.shutdown()
    }

    @Test("One that was just sent something counts, also before it shows that it works")
    func underway() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        fleet.pace = .seconds(600)
        fleet.change(.init(parallel: 1))
        fleet.start(try await place.plan("atlas: hang, done; harbor: hang, done").id)
        #expect(await place.waitUntil { center.sessions.first?.phase.isWorking == true })
        let id = fleet.missions[0].id, first = try #require(center.sessions.first), part = try #require(first.part)
        let other = try #require(fleet.missions[0].items.first { $0.id != part.piece }).id
        fleet.stop(id)
        #expect(await place.waitUntil { !first.isWorking })
        // Its command has sent it something. On a busy Mac the session shows
        // that a moment later.
        fleet.change(mission: id) { $0.goOn(part.piece); $0.sent(part.piece); $0.goOn(other) }
        fleet.step()
        #expect(!first.isWorking && center.sessions.count == 1 && fleet.missions[0][other]?.hold == "Waits until another one is done")
        // Nor does another command begin in the same project.
        fleet.change(.init())
        fleet.start(try await place.plan("done").id)
        #expect(fleet.missions[0][part.piece]?.hold == "Waits for another session in this project" && center.sessions.count { $0.folder == first.folder } == 1)
        fleet.stop(id)
        #expect(await place.waitUntil { fleet.missions.allSatisfy(\.isOver) })
        #expect(fleet.missions[0].count(.done) == 2 && fleet.missions[1].count(.stopped) == 2)
        await center.shutdown()
    }

    @Test("The next ones begin as soon as those before them work", arguments: AgentProvider.allCases)
    func nextOnes(provider: AgentProvider) async throws {
        let names = (1...10).map { "project-\($0)" }
        let place = try await TestPlace.fleet(provider, more: names); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        // Only four may start at the same time, and it does not look by itself.
        fleet.room = { MacRoom(memory: 48 << 30, processors: 4) }
        fleet.pace = .seconds(600)
        fleet.start(try await place.plan((names + ["atlas", "harbor"]).map { $0 + ": hang" }.joined(separator: "; ")).id)
        #expect(center.sessions.count == 4 && fleet.missions[0].items.compactMap(\.hold) == Array(repeating: "Starts in a moment", count: 8))
        #expect(await place.waitUntil { center.sessions.count { $0.phase.isWorking } == 12 })
        fleet.close(fleet.missions[0].id)
        #expect(await place.waitUntil { !center.sessions.contains(where: \.isWorking) })
        await center.shutdown()
    }

    @Test("Projects whose tool does not get ready hold the others up for some seconds only")
    func hanging() async throws {
        let names = (1...10).map { "project-\($0)" }
        let place = try await TestPlace.fleet(more: names); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        place.environment["FIXTURE_HOLD"] = go.path
        let fleet = place.model.fleet!, center = place.model.center
        fleet.room = { MacRoom(memory: 48 << 30, processors: 4) }
        fleet.pace = .seconds(600)
        fleet.change(.init(tool: .codex))
        fleet.start(try await place.plan("done").id)
        #expect(center.sessions.count == 4)
        fleet.step(now: Date() + 5)
        #expect(center.sessions.count == 4 && center.sessions.allSatisfy(\.isStarting))
        fleet.step(now: Date() + 11)
        #expect(center.sessions.count == 8)
        // Once the tool gets ready, all of them do what they were told.
        try Data().write(to: go)
        #expect(await place.waitUntil { fleet.missions[0].count(.done) == 12 })
        #expect(place.sent.count == 12)
        await center.shutdown()
    }
}

/// What can come between a command and its end.
@Suite("What comes between a command to all projects and its end")
@MainActor
struct FleetMoreTests {
    @Test("Two sessions never work in the same project at the same time")
    func places() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        let own = center.new(.codex, in: place.atlas)
        own.send(text: "hang")
        #expect(await place.waitUntil { own.phase.isWorking })
        fleet.start(try await place.plan("done").id)
        #expect(await place.waitUntil { place.part("harbor")?.state == .done })
        #expect(place.part("atlas")?.state == .waiting && place.part("atlas")?.hold == "Waits for another session in this project")
        own.stop()
        #expect(await place.waitUntil { place.part("atlas")?.state == .done })
        // The owner's own session is no part of it.
        #expect(own.part == nil && fleet.missions[0].isOver)
        await center.shutdown()
    }

    @Test("Where a plan's limit is reached the work waits until it opens, and what has not begun goes to the other tool", arguments: AgentProvider.allCases)
    func limit(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        fleet.change(.init(parallel: 1))
        let order = try await place.plan("atlas: limit, done; harbor: limit, done")
        let names = order.plan?.work.map(\.name) ?? []
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions[0].items.last?.state != .waiting || fleet.missions[0].items.last?.provider != provider })
        #expect(await place.waitUntil { !center.sessions.contains(where: \.isWorking) && fleet.missions[0].items.allSatisfy { $0.notBefore != nil } })
        let first = try #require(place.part(names[0])), second = try #require(place.part(names[1]))
        // Both plans are used up now, one after the other.
        #expect(first.provider == provider && second.provider == provider.other)
        #expect(abs((first.notBefore ?? .distantPast).timeIntervalSinceNow - 3_660) < 60 && first.words.contains("reached its limit") && first.prompt == WorkReport.resume)
        #expect(place.session(names[0])?.resting == nil && place.model.sessions.today.news.isEmpty)
        // An hour later both go on by themselves, each in its own session.
        fleet.change(.init())
        let later = Date().addingTimeInterval(3_700)
        center.limited([AgentPlanLimit(usedPercent: 1, windowMinutes: 300)], .claude); center.limited([AgentPlanLimit(usedPercent: 1, windowMinutes: 300)], .codex)
        fleet.step(now: later)
        #expect(await place.waitUntil { fleet.step(now: later); return fleet.missions[0].count(.done) == 2 })
        #expect(center.sessions.count == 2)
        await center.shutdown()
    }

    @Test("A session that breaks off goes on again a little later, and gives up in the end", arguments: AgentProvider.allCases)
    func breaks(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        fleet.start(try await place.plan(provider == .claude ? "atlas: crash, done; harbor: fail, fail, fail" : "atlas: silent, done; harbor: fail, fail, fail").id)
        #expect(await place.waitUntil { place.part("harbor")?.failures == 1 && place.part("harbor")?.state == .waiting })
        #expect(place.part("harbor")?.notBefore.map { $0.timeIntervalSinceNow > 5 } == true && place.session("harbor")?.activity == .working)
        // As if its time had come, each time.
        let later = Date().addingTimeInterval(600)
        #expect(await place.waitUntil { fleet.step(now: later); return fleet.missions[0].isOver })
        #expect(place.part("harbor")?.state == .failed && place.part("atlas")?.state == .done)
        #expect(place.sent.count { $0 == WorkReport.resume } == (provider == .claude ? 3 : 2))
        #expect(await place.waitUntil { place.model.sessions.today.news.map(\.title) == ["Finish harbor"] })
        await center.shutdown()
    }

    @Test("It waits while the owner takes a break, and after a restart until they say so", arguments: AgentProvider.allCases)
    func breakAndRestart(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider); defer { place.remove() }
        let fleet = place.model.fleet!
        fleet.change(.init(parallel: 1))
        let order = try await place.plan("atlas: hang; harbor: hang"), names = order.plan?.work.map(\.name) ?? []
        fleet.start(order.id)
        #expect(await place.waitUntil { place.session(names[0])?.phase.isWorking == true && place.part(names[0])?.session != nil && place.part(names[0])?.prompt == nil })
        fleet.pause(fleet.missions[0].id)
        #expect(!fleet.isAtWork && fleet.missions[0].isPaused && place.session(names[0])?.isWorking == true)
        await place.model.center.shutdown()

        // The app starts again with the same storage.
        place.forgetLog()
        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let mission = try #require(next.fleet.missions.first)
        #expect(mission.isPaused && mission.count(.waiting) == 2 && mission[mission.items[0].id]?.prompt == WorkReport.resume)
        next.fleet.step()
        #expect(next.center.sessions.isEmpty && place.sent.isEmpty)
        next.fleet.change(.init(parallel: 2))
        next.fleet.goOn(mission.id)
        #expect(await place.waitUntil { next.fleet.missions[0].count(.done) >= 1 })
        // The first one goes on in its own session, and the other one begins.
        #expect(place.sent.contains(WorkReport.resume))
        next.fleet.stop(mission.id)
        #expect(await place.waitUntil { !next.center.sessions.contains(where: \.isWorking) })
        await next.center.shutdown()
    }

    @Test("Without a sign-in the whole command waits, and goes on by itself after it", arguments: AgentProvider.allCases)
    func signIn(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider, signedIn: false); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        fleet.give("done")
        #expect(await place.waitUntil { fleet.orders.first.map { $0.step != .thinking } == true && center.signIn != nil })
        guard case .failed? = fleet.orders.first?.step else { return #expect(Bool(false), "The Manager needs a sign-in too") }
        #expect(center.signIn?.provider == provider)
        try place.approve(provider)
        center.signIn?.start()
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned && center.signIn == nil })
        // The owner wants the sessions in the other tool, where nobody is
        // signed in yet.
        fleet.change(.init(tool: provider.other))
        fleet.start(try #require(fleet.orders.first).id)
        #expect(center.signIn?.provider == provider.other && fleet.missions[0].count(.waiting) == 2)
        #expect(fleet.missions[0].items.allSatisfy { $0.hold == "Waits until you are signed in to \(provider.other.displayName)" })
        #expect(center.sessions.isEmpty && place.model.sessions.today.needsAnswer.isEmpty)
        try place.approve(provider.other)
        center.signIn?.start()
        #expect(await place.waitUntil { fleet.missions[0].count(.done) == 2 })
        #expect(fleet.missions[0].items.allSatisfy { $0.provider == provider.other })
        await center.shutdown()
    }

    @Test("A sign-in that is lost on the way is asked for once, and the work waits for it")
    func lostSignIn() async throws {
        let place = try await TestPlace.fleet(signedIn: false); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        for provider in AgentProvider.allCases { try place.signIn(provider) }
        await place.model.workspace.checkEngines()
        fleet.change(.init(tool: .claude))
        let order = try await place.plan("atlas: go on, done; harbor: go on, done")
        try place.signOut(.claude)
        fleet.start(order.id)
        #expect(await place.waitUntil { center.signIn?.provider == .claude && fleet.missions[0].count(.waiting) == 2 })
        #expect(await place.waitUntil { fleet.missions[0].items.allSatisfy { $0.hold == "Waits until you are signed in to Claude Code" } })
        // Nothing of it is in a place where the owner writes, and no session
        // asks for itself. The second one may not have begun when the first
        // one found out.
        #expect((1...2).contains(center.sessions.count) && center.sessions.allSatisfy { !$0.lacksSignIn && $0.draft.isEmpty } && place.model.sessions.today.needsAnswer.isEmpty)
        try place.approve(.claude)
        center.signIn?.start()
        #expect(await place.waitUntil { fleet.missions[0].count(.done) == 2 })
        #expect(place.sent.count == 4 && fleet.missions[0].items.allSatisfy { $0.rounds == 2 })
        await center.shutdown()
    }
}

@MainActor
extension TestPlace {
    /// Projects without a version, unless they are in `released`.
    static func fleet(_ provider: AgentProvider = .claude, trusted: Bool = true, more: [String] = [], released: [String] = [], signedIn: Bool = true) async throws -> TestPlace {
        let place = try await TestPlace(.sessions)
        for name in more { try await place.repository(name) }
        for name in released { try await place.git(["tag", "v1.0"], in: name) }
        if !signedIn {
            place.environment["FIXTURE_ACCOUNTS"] = place.folder.appendingPathComponent("accounts").path
            try FileManager.default.createDirectory(at: place.folder.appendingPathComponent("accounts"), withIntermediateDirectories: true)
        }
        await place.model.addApprovedRoots([place.root])
        place.model.workspace.state.preferences.preferredProvider = provider
        await place.model.workspace.setEngineAccess(true)
        if trusted { place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] } }
        place.model.fleet.pace = .milliseconds(40)
        place.forgetLog()
        return place
    }

    /// Gives a command and waits for the Manager's plan.
    func plan(_ command: String, about project: ProjectID? = nil) async throws -> FleetCenter.Order {
        let fleet = model.fleet!
        fleet.give(command, about: project)
        let id = try #require(fleet.orders.first).id
        _ = await waitUntil { fleet[order: id]?.step != .thinking }
        let order = try #require(fleet[order: id])
        #expect(order.step == .planned)
        return order
    }

    /// What the sessions were told. What the Manager was asked is noted apart.
    var sent: [String] { prompts }

    /// The part that a project has in the newest command.
    func part(_ name: String) -> Mission.Item? { model.fleet.missions.first?.items.first { $0.name == name } }
    func session(_ name: String) -> LiveSession? {
        guard let mission = model.fleet.missions.first, let item = part(name) else { return nil }
        return model.fleet.session(.init(mission: mission.id, piece: item.id))
    }

    func signIn(_ provider: AgentProvider) throws {
        try Data("plan".utf8).write(to: folder.appendingPathComponent("accounts/\(provider.rawValue)"))
    }
    /// The owner is done on the sign-in page.
    func approve(_ provider: AgentProvider) throws {
        try Data("plan".utf8).write(to: folder.appendingPathComponent("accounts/\(provider.rawValue)-page"))
    }
    func signOut(_ provider: AgentProvider) throws { try FileManager.default.removeItem(at: folder.appendingPathComponent("accounts/\(provider.rawValue)")) }
}
