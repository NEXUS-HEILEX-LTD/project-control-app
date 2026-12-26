import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// A command to all projects whose sessions run in the cloud, as far as each
/// project can. "atlas" and those named in `more` are on GitHub, "harbor" is
/// not.
@Suite("A command to all projects in the cloud", .timeLimit(.minutes(10)))
@MainActor
struct FleetCloudTests {
    private func rig(_ tool: AgentProvider = .claude, agreed: [AgentProvider] = AgentProvider.allCases, trusted: Bool = true, more: [String] = ["quarry"], wishes: [String: String] = [:]) async throws -> CloudRig {
        let rig = try await CloudRig(agreed: agreed, trusted: trusted, more: more, wishes)
        rig.place.model.workspace.state.preferences.preferredProvider = tool
        rig.place.model.fleet.pace = .milliseconds(40)
        return rig
    }

    /// Gives a command and waits until the plan says where each project runs.
    private func plan(_ rig: CloudRig, _ command: String, inCloud: Bool = true) async throws -> FleetCenter.Order {
        let fleet = rig.place.model.fleet!
        fleet.give(command, in: inCloud ? .cloud : .folder)
        let id = try #require(fleet.orders.first).id
        try #require(await rig.place.waitUntil { fleet[order: id].map { order in order.step == .planned && !order.chosen.contains { fleet.place(of: $0, in: order) == .looking } } ?? false })
        return try #require(fleet[order: id])
    }
    private func place(_ rig: CloudRig, _ order: FleetCenter.Order, _ name: String) throws -> FleetPlace {
        rig.place.model.fleet.place(of: try #require(order.plan?.work.first { $0.name == name }), in: order)
    }
    /// How often a tool was asked for a new session there.
    private func asked(_ rig: CloudRig) -> Int {
        rig.place.heard("start").count { ["--cloud", "exec --cloud"].contains(($0["args"].arrayValue ?? []).prefix { $0.stringValue != "--json" }.prefix(2).compactMap(\.stringValue).filter { $0.count < 10 }.joined(separator: " ")) }
    }
    private func session(_ rig: CloudRig, _ name: String) throws -> CloudSession { try #require(rig.cloud[rig.place.part(name)?.session]) }

    @Test("Projects on GitHub run in the cloud, the others here, and all of them go on until they are done", arguments: AgentProvider.allCases)
    func command(tool: AgentProvider) async throws {
        let rig = try await rig(tool), model = rig.place.model, fleet = model.fleet!, center = model.center
        let order = try await plan(rig, "atlas: go on, done; quarry: ask; harbor: go on, done")
        #expect(try place(rig, order, "atlas") == .cloud(missing: nil) && place(rig, order, "quarry").isInCloud)
        guard case let .kept(reason, _) = try place(rig, order, "harbor") else { return #expect(Bool(false), "It is not on GitHub") }
        #expect(reason.contains("no “origin” on github.com") && asked(rig) == 0)

        fleet.start(order.id)
        try #require(await rig.place.waitUntil { fleet.missions.first?.isOver == true && !center.sessions.contains(where: \.isWorking) })
        let atlas = try #require(rig.place.part("atlas")), quarry = try #require(rig.place.part("quarry")), harbor = try #require(rig.place.part("harbor"))
        #expect(atlas.isInCloud && atlas.state == .done && atlas.rounds == 2 && atlas.words == "all of it is there")
        #expect(!harbor.isInCloud && harbor.state == .done && harbor.rounds == 2 && center.sessions.count == 1)
        #expect(quarry.state == .needsOwner && quarry.words == (tool == .claude ? "tell me the name" : "which name?"))
        // Codex says itself that it is done, and its commits are read after that.
        let id = try session(rig, "atlas").id
        try #require(await rig.wait(id, .done, commits: 2))
        #expect(rig.cloud.sessions.count == 2)
        // What it is told: the command, what holds in the cloud, and no rule
        // that belongs to this Mac.
        let first = try #require((rig.place.heard("start").compactMap { $0["args"].arrayValue?.compactMap(\.stringValue) }.filter { $0.first == "--cloud" }.compactMap(\.last) + rig.told()).first { $0.hasPrefix("Finish atlas\n") })
        #expect(first.contains("My command to all my projects: “atlas: go on, done;") && first.contains("Work only in this repository") && first.contains("How this session works together with my Mac"))
        #expect(!first.contains("End every answer") && !first.contains(rig.place.folder.path))
        #expect(rig.told().count { $0.hasPrefix("Go on.\n\nCommit and push") } == 1)
        // The words of this app are none that the owner typed, and only the one
        // that needs them is on their list.
        #expect(center.typedPrompts.map(\.text) == [order.command] && model.sessions.today.news.isEmpty)
        #expect(model.sessions.today.needsAnswer.map(\.title) == ["Finish quarry"] && model.sessions.today.needsAnswer[0].isInCloud)
        #expect(model.sessions.today.needsAnswer.allSatisfy(fleet.shows))

        // The owner answers it, and it goes on by itself again.
        let asking = try session(rig, "quarry")
        #expect(await rig.cloud.answer("Call it garden", to: asking.id) == nil)
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.done) == 3 })
        #expect(rig.told().contains { $0.hasPrefix("Call it garden") } && model.sessions.today.needsAnswer.isEmpty && model.sessions.today.news.isEmpty)
        #expect(FleetState.outcomes(fleet.missions)[quarry.project]?.contains(": done") == true)
        await rig.close()
    }

    @Test("Nothing goes to a cloud that the owner has not allowed, and words in a command never start it alone")
    func consent() async throws {
        let rig = try await rig(agreed: []), fleet = rig.place.model.fleet!, desk = rig.place.model.center.desk
        // In the line it is read once, for the tools that would be used.
        #expect(desk.isForAll)
        fleet.choose(.cloud, for: desk)
        #expect(!desk.isForCloud && rig.cloud.question?.tools == [.claude])
        rig.cloud.question = nil

        // The Manager heard it in the command. It still waits for the owner,
        // also where plans start at once.
        fleet.change { $0.startsAtOnce = true }
        let order = try await plan(rig, "atlas: done; run it: in the cloud", inCloud: false)
        #expect(order.isForCloud && order.step == .planned && fleet.missions.isEmpty)
        fleet.start(order.id)
        try #require(await rig.place.waitUntil { rig.cloud.question != nil })
        #expect(rig.cloud.question?.tools == [.claude] && fleet.missions.isEmpty && asked(rig) == 0 && rig.cloud.sessions.isEmpty)
        // "Not now" leaves the plan as it is.
        rig.cloud.question = nil
        #expect(fleet[order: order.id]?.step == .planned)
        fleet.start(order.id)
        try #require(await rig.place.waitUntil { rig.cloud.question != nil })
        let question = rig.cloud.question
        rig.cloud.question = nil
        question?.agreed?()
        try #require(await rig.place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(asked(rig) == 2 && fleet.missions[0].count(.done) == 3)

        // Once it is allowed, the owner's choice in the line is enough.
        fleet.choose(.cloud, for: desk)
        #expect(desk.isForCloud)
        desk.draft.text = "atlas: done"
        #expect(desk.send().isEmpty && !desk.isForCloud && desk.draft.isEmpty)
        try #require(await rig.place.waitUntil { fleet.missions.count == 2 && fleet.missions[0].isOver })
        #expect(asked(rig) == 4)
        // "On my Mac" in the command wins over it.
        fleet.give("atlas: done; run it: on my Mac", in: .cloud)
        try #require(await rig.place.waitUntil { fleet.missions.count == 3 && fleet.missions[0].isOver })
        #expect(fleet.missions[0].items.allSatisfy { !$0.isInCloud } && asked(rig) == 4)
        await rig.close()
    }

    @Test("“Start it” does not stand for what the plan asks: whether folders are trusted, and whether a cloud is allowed", arguments: [true, false])
    func word(trusted: Bool) async throws {
        let rig = try await rig(agreed: [], trusted: trusted), fleet = rig.place.model.fleet!
        // Then the Manager itself has read in no folder that nobody trusts.
        fleet.change { $0.startsAtOnce = true }
        let order = try await plan(rig, "atlas: done; run it: in the cloud", inCloud: false)
        #expect(order.isForCloud && order.hold == nil && fleet.missions.isEmpty)
        fleet.give("start it")
        try #require(await rig.place.waitUntil { fleet[order: order.id]?.asks != nil })
        #expect(fleet[order: order.id]?.asks?.hasPrefix(trusted ? "You have not allowed the cloud of Anthropic yet." : "You have not said yet whether you trust 3 of these folders.") == true)
        #expect(rig.cloud.question == nil && fleet.missions.isEmpty && asked(rig) == 0 && rig.place.heard("asked").count == 1)
        if trusted {
            // The button asks for it.
            fleet.start(order.id)
            try #require(await rig.place.waitUntil { rig.cloud.question != nil })
            let question = rig.cloud.question
            rig.cloud.question = nil
            question?.agreed?()
        } else {
            // It is said in the plan, and then the word is enough. None of them
            // can run in the cloud yet.
            fleet.edit(order.id) { $0.trustsFolders = true }
            fleet.give("start it")
        }
        try #require(await rig.place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(asked(rig) == (trusted ? 2 : 0) && fleet.missions[0].count(.done) == 3)
        await rig.close()
    }

    @Test("Where the owner takes their permission back, what would go on by itself waits until they are asked again", arguments: [false, true])
    func withdrawn(restarts: Bool) async throws {
        let rig = try await rig(), names = ["atlas", "quarry"], hold = "Waits for your permission"
        func agree() throws { let question = try #require(rig.cloud.question); #expect(question.tools == [.claude]); rig.cloud.question = nil; question.agreed?() }
        rig.place.model.fleet.start(try await plan(rig, "atlas: hang, done; quarry: hang, done; harbor: done").id)
        // Just before anything goes out.
        rig.cloud.withdraw(from: [.claude])
        try #require(await rig.place.waitUntil { rig.place.part("harbor")?.state == .done && names.allSatisfy { rig.place.part($0)?.state == .waiting && rig.place.part($0)?.hold == hold } })
        #expect(asked(rig) == 0 && names.allSatisfy { rig.place.part($0)?.failures == 0 } && rig.cloud.question == nil)
        rig.place.model.fleet.carryOn(rig.place.model.fleet.missions[0].id)
        try agree()
        try #require(await rig.place.waitUntil { names.allSatisfy { rig.place.part($0)?.prompt == nil && rig.place.part($0)?.state == .working } && rig.cloud.sessions.count { $0.state == .working } == 2 })

        // Between two rounds, and perhaps by restoring a backup.
        rig.cloud.withdraw(from: AgentProvider.allCases)
        let told = rig.told().count, both = try names.map { try session(rig, $0) }
        if restarts {
            await rig.cloud.letGo(within: .seconds(5))
            await rig.place.model.center.shutdown()
        }
        for one in both {
            let name = URL(fileURLWithPath: one.folder).lastPathComponent
            try await rig.place.git(["push", "-q", "origin", "main:refs/heads/" + one.branch], in: name)
            try await rig.push("Half of it is there\n\nSTATUS: GO ON - the tests are left", to: one)
        }
        if restarts { try await rig.restart(); rig.place.model.fleet.pace = .milliseconds(40) }
        let fleet = rig.place.model.fleet!, id = fleet.missions[0].id
        try #require(await rig.place.waitUntil { names.allSatisfy { rig.place.part($0)?.state == .waiting && (restarts || rig.place.part($0)?.hold == hold) } })
        #expect(rig.cloud.question == nil && fleet.unallowed(fleet.missions[0].items) == [.claude])
        fleet.goOn(id)
        #expect(rig.cloud.question != nil)
        // "Not now": nothing goes out, and it can be asked again.
        rig.cloud.question = nil
        try #require(await rig.place.waitUntil { names.allSatisfy { rig.place.part($0)?.hold == hold } })
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.told().count == told && !fleet.missions[0].isPaused)
        fleet.carryOn(id)
        try agree()
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.done) == 3 })
        #expect(rig.told().count == told + 2 && asked(rig) == 2)

        // To stop is always possible.
        rig.place.environment["FIXTURE_CLOUD_WORK"] = "none"
        fleet.start(try await plan(rig, "atlas: hang; quarry: hang; harbor: done").id)
        try #require(await rig.place.waitUntil { rig.cloud.sessions.count { $0.state == .working } == 2 })
        rig.cloud.withdraw(from: [.claude])
        fleet.stop(fleet.missions[0].id)
        try #require(await rig.place.waitUntil { rig.told().count { $0.hasPrefix("Stop now.") } == 2 && !rig.cloud.sessions.contains { $0.state.isOpen } })
        await rig.close()
    }

    @Test("What stands in the way is said for each project, and the owner can change where it runs")
    func places() async throws {
        let rig = try await rig(trusted: false), fleet = rig.place.model.fleet!, center = rig.place.model.center
        try await rig.place.git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-q", "--allow-empty", "-m", "Only here"], in: "quarry")
        let order = try await plan(rig, "done")
        // Git and the tool follow what lies in a folder, so it is trusted first.
        #expect(try place(rig, order, "atlas") == .kept("Claude Code has not asked you yet whether you trust this folder, and only asks in a terminal. Open it there once, answer, and close it.", .openTool))
        let atlas = try #require(order.plan?.work.first { $0.name == "atlas" }), quarry = try #require(order.plan?.work.first { $0.name == "quarry" })
        for work in [atlas, quarry] { fleet.use(.codex, for: work.id, in: order.id) }
        try #require(await rig.place.waitUntil { fleet[order: order.id].map { now in !now.chosen.contains { fleet.place(of: $0, in: now) == .looking } } ?? false })
        var now = try #require(fleet[order: order.id])
        guard case let .kept(reason, fix) = try place(rig, now, "atlas") else { return #expect(Bool(false), "Nobody trusts it yet") }
        #expect(fix == .trust && reason.contains("Codex follow"))
        fleet.edit(order.id) { $0.trustsFolders = true }
        now = try #require(fleet[order: order.id])
        #expect(try place(rig, now, "atlas") == .cloud(missing: nil))
        guard case let .cloud(missing?) = try place(rig, now, "quarry") else { return #expect(Bool(false), "A commit is only here") }
        #expect(missing.contains("commit"))
        fleet.choose(.folder, for: order.id)
        now = try #require(fleet[order: order.id])
        #expect(try place(rig, now, "atlas") == .mac && place(rig, now, "harbor") == .mac)
        // Each one runs where its row said.
        fleet.choose(.cloud, for: order.id)
        fleet.edit(order.id) { $0.skipped = [quarry.id] }
        fleet.start(order.id)
        try #require(await rig.place.waitUntil { fleet.missions.first?.isOver == true && !center.sessions.contains(where: \.isWorking) })
        #expect(rig.place.part("atlas")?.isInCloud == true && rig.place.part("atlas")?.provider == .codex && rig.place.part("harbor")?.isInCloud == false && rig.place.part("quarry") == nil)
        #expect(center.choices.trustedFolders.contains(FolderTrust.canonical(rig.atlas)))
        await rig.close()
    }

    @Test("In the cloud no limit of this Mac counts, but the number that the owner chose does")
    func parallel() async throws {
        let names = (1...7).map { "project-\($0)" }
        let rig = try await rig(more: names), fleet = rig.place.model.fleet!, all = (names + ["atlas"]).map { $0 + ": hang" }.joined(separator: "; ") + "; harbor: done"
        // Four sessions are the most that such a Mac has room for.
        fleet.room = { MacRoom(memory: 1 << 30, processors: 4) }
        fleet.start(try await plan(rig, all).id)
        try #require(await rig.place.waitUntil { rig.cloud.sessions.count { $0.state == .working } == 8 && rig.place.part("harbor")?.state == .done })
        #expect(rig.place.model.fleet.missions[0].count(.working) == 8)
        // They need neither this app nor this Mac any more.
        try #require(await rig.place.waitUntil { !fleet.isAtWork && !fleet.isLeaving })
        fleet.stop(fleet.missions[0].id)
        try #require(await rig.place.waitUntil { rig.cloud.sessions.allSatisfy { $0.state == .stopped } })
        #expect(rig.told().count { $0.hasPrefix("Stop now.") } == 8 && fleet.missions[0].count(.stopped) == 8)

        fleet.change(.init(parallel: 2))
        fleet.start(try await plan(rig, all).id)
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.working) == 2 && rig.cloud.sessions.count { $0.state == .working } == 2 })
        #expect(fleet.missions[0].items.filter { $0.state == .waiting }.allSatisfy { $0.hold == "Waits until another one is done" })
        fleet.close(fleet.missions[0].id)
        try #require(await rig.place.waitUntil { !rig.cloud.sessions.contains { $0.state.isOpen } })
        await rig.close()
    }

    @Test("They go on while the app is closed, and nothing new goes out before the owner says so", arguments: AgentProvider.allCases)
    func restart(tool: AgentProvider) async throws {
        let rig = try await rig(tool), names = ["atlas", "quarry"]
        rig.place.model.fleet.start(try await plan(rig, "atlas: hang, done; quarry: hang, done; harbor: hang, done").id)
        // What the tool has not read yet would go out again after the restart.
        try #require(await rig.place.waitUntil { (names + ["harbor"]).allSatisfy { rig.place.part($0)?.prompt == nil && rig.place.part($0)?.state == .working } && rig.cloud.sessions.count { $0.state == .working } == 2 })
        await rig.cloud.letGo(within: .seconds(5))
        await rig.place.model.center.shutdown()
        // Meanwhile one of them ends its step, and the other one goes on.
        let atlas = try session(rig, "atlas"), told = rig.told().count
        try await rig.place.git(["push", "-q", "origin", "main:refs/heads/" + atlas.branch], in: "atlas")
        try await rig.push("Half of it is there\n\nSTATUS: GO ON - the tests are left", to: atlas)
        try await rig.restart()
        let fleet = rig.place.model.fleet!
        fleet.pace = .milliseconds(40)
        #expect(fleet.missions[0].isPaused && rig.place.part("atlas")?.isInCloud == true && rig.place.part("harbor")?.state == .waiting)
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .waiting })
        #expect(rig.place.part("quarry")?.state == .working && rig.place.part("atlas")?.prompt == WorkReport.goOn && rig.told().count == told)
        // It does not wait for an answer of theirs, so it is on no list.
        #expect(rig.place.model.sessions.today.needsAnswer.isEmpty)
        fleet.goOn(fleet.missions[0].id)
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .done && rig.place.part("harbor")?.state == .done }, "\(fleet.missions[0].items)")
        #expect(rig.told().count == told + 1 && rig.cloud.sessions.count == 2)
        await rig.close()
    }

    @Test("A session that is stopped ends as far as its tool allows, and what comes of it after that wants nothing", arguments: AgentProvider.allCases)
    func stop(tool: AgentProvider) async throws {
        let rig = try await rig(tool), fleet = rig.place.model.fleet!, model = rig.place.model
        fleet.start(try await plan(rig, "atlas: hang, done; quarry: hang; harbor: done").id)
        try #require(await rig.place.waitUntil { rig.cloud.sessions.count { $0.state == .working } == 2 && rig.place.part("harbor")?.state == .done })
        let atlas = try #require(rig.place.part("atlas")), part = LiveSession.Part(mission: fleet.missions[0].id, piece: atlas.id)
        fleet.stop(part)
        #expect(rig.place.part("atlas")?.state == .stopped && rig.place.part("quarry")?.state == .working)
        try #require(await rig.place.waitUntil { rig.cloud[atlas.session]?.state == .stopped })
        #expect(rig.told().contains { $0.hasPrefix("Stop now.") } == (tool == .claude))
        #expect(model.sessions.today.needsAnswer.isEmpty && model.sessions.today.news.isEmpty)
        #expect(rig.place.part("atlas").map { PartLook.words(away: rig.cloud[atlas.session], $0) == nil } == true)
        // The owner lets it go on after all.
        fleet.goOn(part.mission, part.piece)
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .done })
        #expect(rig.cloud.sessions.count == 2)
        // One that is taken off the list is followed no more.
        let quarry = try session(rig, "quarry")
        rig.cloud.putAway(quarry.id)
        #expect(rig.place.part("quarry")?.state == .stopped && fleet.missions[0].isOver)
        await rig.close()
    }

    @Test("Codex is listened to in every round, so nothing it did before counts twice, and each round can be stopped")
    func rounds() async throws {
        let rig = try await rig(.codex, more: []), fleet = rig.place.model.fleet!
        // On a busy Mac the line to a turn closes only when the next one has
        // begun.
        var lines: [AsyncStream<CodexCloudRun.Event>.Continuation] = []
        rig.cloud.listen = { run in
            let (events, line) = AsyncStream<CodexCloudRun.Event>.makeStream(), said = run.start()
            Task { for await event in said { line.yield(event) } }
            lines.last?.finish(); lines.append(line)
            return events
        }
        fleet.start(try await plan(rig, "atlas: go on, hang; harbor: done").id)
        try #require(await rig.place.waitUntil { rig.told().count == 2 })
        let id = try session(rig, "atlas").id
        try #require(await rig.wait(id, .working, commits: 1))
        await rig.cloud.look([id])
        let atlas = try #require(rig.place.part("atlas")), now = try session(rig, "atlas")
        #expect(atlas.rounds == 2 && atlas.state == .working && rig.told().count == 2)
        #expect(rig.cloud.isWatched(id) && rig.cloud.canStop(now))
        fleet.stop(LiveSession.Part(mission: fleet.missions[0].id, piece: atlas.id))
        #expect(await rig.wait(id, .stopped))
        await rig.close()
    }

    @Test("What perhaps arrived never goes out a second time by itself")
    func unclear() async throws {
        let rig = try await rig(wishes: ["FIXTURE_CLOUD_START": "silent"]), fleet = rig.place.model.fleet!
        fleet.start(try await plan(rig, "atlas: go on, done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { fleet.missions[0].isOver })
        #expect(rig.place.part("atlas")?.state == .needsOwner && rig.place.part("atlas")?.words.contains("Perhaps it did not begin") == true && asked(rig) == 2)
        fleet.goOn(fleet.missions[0].id)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(asked(rig) == 2 && fleet.missions[0].isOver)
        // Only the owner asks again, on the page of the session.
        rig.place.environment["FIXTURE_CLOUD_START"] = "prints"
        rig.place.environment["FIXTURE_CLOUD_SEND"] = "breaks"
        let atlas = try session(rig, "atlas")
        fleet.goOn(fleet.missions[0].id, rig.place.part("atlas")!.id)
        #expect(rig.place.model.openCloudSession?.id == atlas.id && asked(rig) == 2)
        rig.cloud.again(atlas.id)
        #expect(rig.place.part("atlas")?.state == .working)

        // The same with what follows: the line broke, so perhaps it arrived.
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .needsOwner })
        #expect(asked(rig) == 3 && rig.place.part("atlas")?.isUnsure == true && rig.place.part("atlas")?.words.hasPrefix("Perhaps the last words did not arrive.") == true)
        let told = rig.told().count
        fleet.goOn(fleet.missions[0].id)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(rig.told().count == told)
        rig.place.environment["FIXTURE_CLOUD_SEND"] = "ok"
        fleet.sendAgain(LiveSession.Part(mission: fleet.missions[0].id, piece: rig.place.part("atlas")!.id))
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .done })
        #expect(rig.told().count == told + 1)
        await rig.close()
    }

    @Test("Where the tool said no, it is asked again a little later, with the same words")
    func retry() async throws {
        let rig = try await rig(wishes: ["FIXTURE_CLOUD_START": "busy"]), fleet = rig.place.model.fleet!, model = rig.place.model
        fleet.start(try await plan(rig, "atlas: go on, done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { ["atlas", "quarry"].allSatisfy { rig.place.part($0)?.failures == 1 && rig.place.part($0)?.state == .waiting } })
        #expect(rig.place.part("atlas")?.words.contains("Too many requests") == true && rig.place.part("atlas")?.notBefore.map { $0.timeIntervalSinceNow > 5 } == true)
        #expect(model.sessions.today.news.isEmpty && asked(rig) == 2)
        // As if its time had come.
        let later = Date().addingTimeInterval(600)
        try #require(await rig.place.waitUntil { fleet.step(now: later); return fleet.missions[0].isOver })
        #expect(fleet.missions[0].count(.done) == 3 && asked(rig) == 4 && rig.cloud.sessions.count == 2)
        // It gives up in the end, and the owner can still let it go on.
        rig.place.environment["FIXTURE_CLOUD_START"] = "refused"
        fleet.start(try await plan(rig, "atlas: done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { fleet.step(now: Date().addingTimeInterval(600)); return fleet.missions[0].isOver })
        #expect(asked(rig) == 10 && rig.place.part("atlas")?.state == .failed && rig.place.part("atlas")?.words.contains("organization") == true)
        try #require(await rig.place.waitUntil { model.sessions.today.news.count == 2 })
        rig.place.environment["FIXTURE_CLOUD_START"] = "prints"
        fleet.goOn(fleet.missions[0].id)
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.done) == 3 })
        #expect(asked(rig) == 12)
        await rig.close()
    }

    @Test("Without a sign-in they wait, and go out once after it")
    func signIn() async throws {
        let rig = try await rig(wishes: ["FIXTURE_CLOUD_START": "signed-out"]), fleet = rig.place.model.fleet!, center = rig.place.model.center
        let accounts = rig.place.folder.appendingPathComponent("accounts")
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: true)
        for tool in AgentProvider.allCases { try rig.place.signIn(tool) }
        rig.place.environment["FIXTURE_ACCOUNTS"] = accounts.path
        fleet.start(try await plan(rig, "atlas: done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { center.signIn?.provider == .claude && ["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .waiting && rig.place.part($0)?.hold == "Waits until you are signed in to Claude Code" } })
        #expect(asked(rig) == 2 && rig.place.model.sessions.today.news.isEmpty)
        // Claude Code itself takes the sign-in for a good one, so what runs on
        // this Mac goes on, and the cloud is not asked again because of that.
        let workspace = rig.place.model.workspace
        try #require(await rig.place.waitUntil { rig.place.part("harbor")?.state == .done && !workspace.isCheckingEngines })
        #expect(workspace.signInProblem(.claude) == nil && rig.place.part("harbor")?.provider == .claude)
        await workspace.checkEngines([.claude])
        fleet.step(now: Date().addingTimeInterval(600))
        #expect(["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .waiting } && asked(rig) == 2)
        rig.place.environment["FIXTURE_CLOUD_START"] = "prints"
        try rig.place.approve(.claude)
        center.signIn?.start()
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.done) == 3 })
        #expect(asked(rig) == 4 && rig.cloud.sessions.count == 2)
        await rig.close()
    }

    @Test("Where the sign-in is gone while they are still looked at, they wait for it as well")
    func signedOutMeanwhile() async throws {
        let rig = try await rig(), fleet = rig.place.model.fleet!, center = rig.place.model.center
        let accounts = rig.place.folder.appendingPathComponent("accounts")
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: true)
        let order = try await plan(rig, "atlas: done; quarry: done; harbor: done")
        rig.place.environment["FIXTURE_ACCOUNTS"] = accounts.path
        fleet.start(order.id)
        // They are on their way, and another session has just found it out.
        #expect(["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .working })
        center.foundSignedOut(.claude)
        try #require(await rig.place.waitUntil { center.signIn?.provider == .claude && ["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .waiting && rig.place.part($0)?.hold == "Waits until you are signed in to Claude Code" } })
        #expect(asked(rig) == 0 && rig.cloud.sessions.isEmpty && rig.place.model.sessions.today.news.isEmpty)
        try rig.place.approve(.claude)
        center.signIn?.start()
        try #require(await rig.place.waitUntil { ["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .done } })
        #expect(asked(rig) == 2)
        await rig.close()
    }

    @Test("What the owner does with a session on its page at the tool counts here as well")
    func elsewhere() async throws {
        let rig = try await rig(), fleet = rig.place.model.fleet!
        rig.cloud.pause = { session, _ in [.working, .unclear, .needsOwner, .paused].contains(session.state) ? 0.15 : nil }
        fleet.start(try await plan(rig, "atlas: ask; quarry: ask; harbor: done").id)
        try #require(await rig.place.waitUntil { ["atlas", "quarry"].allSatisfy { rig.place.part($0)?.state == .needsOwner } })
        let atlas = try session(rig, "atlas"), quarry = try session(rig, "quarry"), told = rig.told().count
        // Git counts in whole seconds.
        try? await Task.sleep(for: .milliseconds(1_100))
        try await rig.push("All of it is there\n\nSTATUS: DONE - with the name garden", to: atlas)
        try await rig.push("Another question\n\nSTATUS: NEEDS ME - which colour?", to: quarry)
        try #require(await rig.place.waitUntil { rig.place.part("atlas")?.state == .done && rig.place.part("quarry")?.words == "which colour?" })
        #expect(rig.place.part("atlas")?.words == "with the name garden" && rig.told().count == told)
        // The owner leaves the other one as it is.
        fleet.leave(try #require(rig.cloud[quarry.id]))
        #expect(rig.place.part("quarry")?.state == .stopped && rig.state(quarry.id) == .stopped && rig.place.model.sessions.today.needsAnswer.isEmpty)
        await rig.close()
    }

    @Test("A turn that says nothing of how far it is gets asked, and an earlier session goes on with a new command")
    func howFar() async throws {
        let rig = try await rig(.codex), fleet = rig.place.model.fleet!
        fleet.start(try await plan(rig, "atlas: silent, done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { fleet.missions[0].isOver })
        #expect(rig.place.part("atlas")?.state == .done && rig.place.part("atlas")?.rounds == 2)
        #expect(rig.told().contains { $0.hasPrefix(WorkReport.short(WorkReport.howFar)) })
        // Its own branch and everything it knows are still there.
        let sessions = rig.cloud.sessions.count
        let order = try await plan(rig, "atlas: go on, done; go on in: that session", inCloud: false), there = try place(rig, order, "atlas")
        #expect(!order.isForCloud && there == .cloud(missing: nil))
        fleet.start(order.id)
        try #require(await rig.place.waitUntil { fleet.missions[0].isOver && !rig.place.model.center.sessions.contains(where: \.isWorking) })
        #expect(rig.place.part("atlas")?.state == .done && rig.cloud.sessions.count == sessions && fleet.missions.count == 2)
        #expect(rig.told().contains { $0.hasPrefix("Finish atlas\n\nMy command to all my projects: “atlas: go on, done; go on in: that session”") })
        await rig.close()
    }

    @Test("The work of a whole command comes home at once, and what lies open here stays")
    func home() async throws {
        let rig = try await rig(), fleet = rig.place.model.fleet!
        fleet.start(try await plan(rig, "atlas: done; quarry: done; harbor: done").id)
        try #require(await rig.place.waitUntil { fleet.missions[0].count(.done) == 3 })
        let mission = fleet.missions[0], atlas = try session(rig, "atlas"), quarry = try session(rig, "quarry")
        #expect(fleet.ready(mission).count == 2)
        try Data("Mine\n".utf8).write(to: URL(fileURLWithPath: rig.atlas).appendingPathComponent("README.md"))
        await fleet.bringHome(mission.id, opens: true)
        let words = try #require(fleet.homecomings[mission.id]?.words)
        #expect(words.contains("One project has the new branch open now.") && words.contains("One project has the new branch, and its files stay as they were.") && words.contains("atlas: "))
        #expect(try await rig.output(["branch", "--show-current"]) == "main")
        #expect(try await rig.output(["branch", "--show-current"], in: "quarry") == quarry.branch)
        #expect(try await rig.output(["branch", "--list", atlas.branch]).contains(atlas.branch))
        #expect(try String(contentsOfFile: rig.atlas + "/README.md", encoding: .utf8) == "Mine\n")
        #expect(fleet.ready(mission).isEmpty)
        #expect(FleetCenter.words(opened: 0, beside: 3, opens: false, reasons: []) == "3 projects have the new branch, and their files stay as they were.")
        #expect(FleetPlaceSummary.words(2, ["harbor"], looking: 0).contains("harbor stays on this Mac") && FleetPlaceSummary.words(0, ["harbor"], looking: 0).hasPrefix("None of them can run in the cloud. They run on this Mac."))
        #expect(FleetPlaceSummary.words(5, ["harbor", "quay"], looking: 0).contains(" harbor and quay stay on this Mac."))
        #expect(FleetPlaceSummary.list(["harbor"], most: 4) == "harbor" && FleetPlaceSummary.list(["atlas", "harbor", "quay"], most: 4) == "atlas, harbor, and quay" && FleetPlaceSummary.list(["atlas", "harbor", "quay", "zebra", "quarry", "lantern"], most: 4) == "atlas, harbor, quay, zebra, and 2 more")
        await rig.close()
    }
}
