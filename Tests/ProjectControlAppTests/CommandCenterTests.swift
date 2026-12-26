import Foundation
import Synchronization
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Works in Codex and Claude Code from the app, as the owner does, with a
/// stand-in that speaks both protocols (Tests/RuntimeFixtures/live-engine.py).
@Suite("Working in both tools")
@MainActor
struct CommandCenterTests {
    // MARK: One session

    @Test("A prompt starts a session at once, its project shows it, and its end is on record", arguments: AgentProvider.allCases)
    func firstPrompt(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, folder = place.atlas
        let session = center.new(provider, in: folder)
        #expect(session.isBlank && !session.isListed && session.title == "New session")
        session.draft.text = " hello "
        session.send()
        #expect(await place.waitUntil { session.result?.outcome == .finished && !session.isWorking })
        #expect(session.title == "hello" && session.lastAnswer == "Hello from the fixture" && session.prompts == ["hello"])
        #expect(session.draft.isEmpty && session.problem == nil && session.requests.isEmpty)
        let native = try #require(session.nativeID)

        let project = try #require(place.project("atlas")), listed = try #require(project.sessions.first { $0.id == session.recordID })
        #expect(listed.activity == .finished && listed.title == "hello" && listed.nativeID == native)
        // The record on the project tells neither the prompt nor the ID.
        let record = SessionRunObservation.sessionID(recordID: session.recordID)
        #expect(await place.waitUntil { place.recorded("atlas", record) == .succeeded })
        #expect(!record.rawValue.contains(native))
        // The next session here offers the same tool.
        #expect(center.preferredTool(in: folder) == provider)
        await center.shutdown()
        #expect(center.sessions.isEmpty)
    }

    @Test("A project's own tool is the one the owner worked with there last, also in a terminal")
    func ownTool() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, harbor = place.root.appendingPathComponent("harbor").path
        model.workspace.updateSessions { $0.isEnabled = true }
        func past(_ provider: AgentProvider, _ folder: String, _ hours: Double) -> AgentSessionRecord {
            AgentSessionRecord(provider: provider, nativeID: UUID().uuidString, title: "Earlier", folder: folder, activity: .past, lastActivityAt: Date(timeIntervalSinceNow: -hours * 3_600))
        }
        let sessions = [past(.codex, place.atlas, 5), past(.claude, place.atlas + "/web", 1), past(.claude, harbor, 9), past(.codex, harbor, 2), past(.claude, "/elsewhere", 3)]
        model.sessions.show(AgentSessionCatalog(sessions: sessions, sources: [:]))
        #expect([place.atlas, place.atlas + "/web", harbor, "/elsewhere", "/new"].map(center.preferredTool) == [.claude, .claude, .codex, .claude, .codex])
        model.newSession(in: place.atlas)
        #expect(model.openSession?.provider == .claude)
        // What they chose there in this app comes first.
        center.update { $0.remember(SessionSettings(), for: .codex, folder: place.atlas) }
        #expect(center.preferredTool(in: place.atlas) == .codex)
        await center.shutdown()
    }

    @Test("Nothing starts in a folder before the owner says whether they trust it")
    func trust() async throws {
        let place = try await work(trusted: false); defer { place.remove() }
        let center = place.model.center, folder = place.atlas
        let first = center.new(.claude, in: folder)
        first.draft.text = "hello"; first.send()
        #expect(await place.waitUntil { first.asksTrust })
        #expect(place.startedSessions.isEmpty && first.draft.text == "hello" && first.title == "hello")
        #expect(place.model.sessions.today.needsAnswer.map(\.waitingFor) == ["Asks if you trust this folder"])
        #expect(place.project("atlas")?.sessions.map(\.activity) == [.needsAnswer])

        // "Not now" leaves everything as it was.
        first.postponeTrust()
        #expect(!first.needsOwner && first.draft.text == "hello" && center.choices.trustedFolders.isEmpty)

        first.send()
        #expect(await place.waitUntil { first.asksTrust })
        first.decideTrust(false)
        #expect(await place.waitUntil { first.result?.outcome == .finished })
        #expect(place.startedSessions.first?.contains("--setting-sources") == true)
        #expect(center.choices.trustedFolders.isEmpty)
        // Asked once for as long as the app runs.
        let second = center.new(.claude, in: folder)
        second.send(text: "hello")
        #expect(await place.waitUntil { second.result?.outcome == .finished })

        // What was being written meanwhile is not sent with it.
        let elsewhere = center.new(.claude, in: place.root.appendingPathComponent("harbor").path)
        elsewhere.draft.text = "Half a thought"
        elsewhere.send(text: "hello")
        #expect(await place.waitUntil { elsewhere.asksTrust })
        elsewhere.decideTrust(true)
        #expect(await place.waitUntil { elsewhere.result?.outcome == .finished })
        #expect(elsewhere.prompts == ["hello"] && elsewhere.draft.text == "Half a thought")
        #expect(place.startedSessions.last?.contains("--setting-sources") == false)
        #expect(center.choices.trustedFolders == [FolderTrust.canonical(elsewhere.folder)])
        #expect(place.model.workspace.state.auditLog?.contains { $0.action == "Folder trusted" } == true)
        center.forgetTrust(FolderTrust.canonical(elsewhere.folder))
        #expect(center.choices.trustedFolders.isEmpty)

        // What they change before they decide is sent as it stands there then.
        try await place.repository("quarry")
        let changed = center.new(.claude, in: place.root.appendingPathComponent("quarry").path)
        changed.send(text: "hello")
        #expect(await place.waitUntil { changed.asksTrust && changed.draft.text == "hello" })
        changed.draft.text = "hello there"
        changed.decideTrust(true)
        #expect(await place.waitUntil { changed.result?.outcome == .finished })
        #expect(changed.prompts == ["hello there"] && changed.draft.isEmpty)
        await center.shutdown()
    }

    @Test("A folder trusted in one of the tools is not asked about again")
    func knownTrust() async throws {
        let place = try await work(trusted: false); defer { place.remove() }
        try Data(#"{"projects": {"\#(place.root.path)": {"hasTrustDialogAccepted": true}}}"#.utf8).write(to: place.claudeHome.appendingPathComponent(".claude.json"))
        let center = place.model.center
        #expect(await center.trust(of: place.atlas) == true)
        // This one is in the stand-in's Codex settings.
        #expect(await center.trust(of: "/trusted/in/codex/project") == true)
        #expect(await center.trust(of: "/not/trusted") == nil)
        #expect(center.choices.trustedFolders.isEmpty)
        await center.shutdown()
    }

    @Test("A question waits wherever the owner looks, and a permission they give is on record", arguments: AgentProvider.allCases)
    func requests(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "permission")
        #expect(await place.waitUntil { !session.requests.isEmpty })
        #expect(session.activity == .needsAnswer && place.model.sessions.today.needsAnswer.map(\.id) == [session.recordID])
        #expect(place.model.sessions.today.needsAnswer.first?.waitingFor == "Asks for permission")
        let request = try #require(session.requests.first)
        guard case let .permission(ask) = request.content else { Issue.record("Not a permission"); return }
        #expect(ask.subject == "make release")
        session.answer(request, .allow)
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(session.lastAnswer == "Done." && place.model.sessions.today.needsAnswer.isEmpty)
        let entry = try #require(place.model.workspace.state.auditLog?.last { $0.action.hasPrefix("Allowed: ") })
        #expect(entry.action.hasSuffix("asked by \(provider.displayName)") && entry.target == "make release")

        session.send(text: "permission")
        #expect(await place.waitUntil { !session.requests.isEmpty })
        session.answer(try #require(session.requests.first), .deny(message: "Not today"))
        #expect(await place.waitUntil { place.model.workspace.state.auditLog?.last?.action.hasPrefix("Refused: ") == true })
        await center.shutdown()
    }

    @Test("Prompts can wait, be taken back, and return to the owner when they stop the turn", arguments: AgentProvider.allCases)
    func waitingPrompts(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "hang")
        #expect(await place.waitUntil { session.phase.isWorking && session.startedAt != nil })
        #expect(session.activity == .working && center.working.count == 1)
        for text in ["first", "second"] { session.draft.text = text; session.send(.later) }
        #expect(await place.waitUntil { session.waiting.count == 2 })
        let waiting = session.waiting.compactMap { if case let .prompt(prompt) = $0.content { prompt.text } else { nil } }
        #expect(waiting == ["first", "second"])
        session.withdraw(session.waiting[0].id)
        #expect(await place.waitUntil { session.draft.text == "first" && session.waiting.count == 1 })
        session.draft.text = "third"
        session.stop()
        #expect(await place.waitUntil { session.result?.outcome == .stopped && session.waiting.isEmpty })
        #expect(await place.waitUntil { session.draft.text == "second\n\nthird" && !session.isWorking }, "What was not read comes back before what is written now")
        #expect(session.activity == .past && center.working.isEmpty)
        await center.shutdown()
    }

    @Test("What was sent during a step and not read yet comes back when the owner stops, and nothing starts with it", arguments: AgentProvider.allCases)
    func unreadPrompts(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.nativeID != nil })
        session.send(text: "one"); session.send(text: "two")
        #expect(await place.waitUntil { place.prompts == ["busy", "one", "two"] })
        session.draft.text = "three"
        session.stop()
        #expect(await place.waitUntil(.seconds(5)) { session.result?.outcome == .stopped && !session.isWorking && session.draft.text == "one\n\ntwo\n\nthree" })
        #expect(session.waiting.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        #expect(place.prompts == ["busy", "one", "two"] && session.activity == .past)
        await center.shutdown()
    }

    @Test("A prompt that waits says whether the tool reads it after the step or after the turn", arguments: AgentProvider.allCases)
    func whenRead(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.lastPromptID != nil })
        // Codex knows no `/context`: to it that is a prompt like any other.
        for text in ["one", "/compact", "/context"] { session.send(text: text) }
        session.draft.text = "two"; session.send(.later)
        #expect(session.waiting.count == 4)
        let step = "Read after this step", turn = "Read after this turn"
        let wanted = [step, turn, provider == .claude ? turn : step, turn]
        func said() -> [String] { session.waiting.map { session.reading(of: $0.id) } }
        #expect(said() == wanted)
        // Codex has what it reads on the way at once, and keeps that.
        #expect(session.waiting.map { session.canWithdraw($0.id) } == wanted.map { provider == .claude || $0 == turn })
        #expect(await place.waitUntil { place.prompts.contains("one") })
        #expect(said() == wanted, "The tool having it changes nothing")
        session.stop()
        #expect(await place.waitUntil { session.waiting.isEmpty && !session.isWorking })
        await center.shutdown()
    }

    @Test("All that waits comes back at once and in its order, except what Codex has taken already", arguments: AgentProvider.allCases)
    func takeBackAll(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.lastPromptID != nil })
        #expect(!session.canWithdraw && !session.withdrawAll())
        session.send(text: "one"); session.draft.text = "two"; session.send(.later)
        #expect(await place.waitUntil { place.prompts.contains("one") && (provider == .codex || place.prompts.contains("two")) })
        // This one is still here: it waits for a command.
        session.run("sleep 60"); session.send(text: "three")
        session.draft.text = "four"
        #expect(session.canWithdraw && session.withdrawAll() && session.draft.text.hasSuffix("three\n\nfour"))
        let back = (provider == .claude ? ["one"] : []) + ["two", "three", "four"]
        #expect(await place.waitUntil { session.draft.text == back.joined(separator: "\n\n") })
        #expect(await place.waitUntil { session.waiting.count == (provider == .claude ? 0 : 1) })
        #expect(!session.canWithdraw && !session.withdrawAll() && session.problem == nil && session.isWorking)
        session.stop()
        #expect(await place.waitUntil { !session.isWorking && session.waiting.isEmpty })
        #expect(session.draft.text == (provider == .claude ? back : ["one"] + back).joined(separator: "\n\n"))
        await center.shutdown()
    }

    @Test("A prompt that comes back leaves the conversation and stands in the line in the same moment")
    func neverGone() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        for back in [SessionUpdate.returned, SessionUpdate.signedOut] {
            let prompt = SessionPrompt(text: "one")
            session.receive(.entry(TimelineEntry(id: prompt.id, content: .prompt(prompt.entry(.waiting)))))
            session.receive(.phase(.working(since: Date())))
            #expect(session.waiting.map(\.id) == [prompt.id] && session.draft.isEmpty)
            session.receive(back([prompt]))
            #expect(session.waiting.isEmpty && session.draft.text == "one")
            session.draft.text = ""
            session.receive(.phase(.idle))
        }
        await center.shutdown()
    }

    @Test("A prompt that is taken back twice in a hurry comes back once, and nothing is wrong", arguments: AgentProvider.allCases)
    func takeBackTwice(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.lastPromptID != nil })
        for all in [false, true] {
            session.draft.text = "later"; session.send(.later)
            // By then the tool's side has it.
            try await Task.sleep(for: .milliseconds(150))
            let id = try #require(session.waiting.first).id
            // The arrow and then the button, or the button twice.
            if all { _ = session.withdrawAll() } else { session.withdraw(id) }
            await Task.yield()
            session.withdraw(id)
            #expect(await place.waitUntil { session.waiting.isEmpty && !session.draft.text.isEmpty })
            try await Task.sleep(for: .milliseconds(100))
            #expect(session.draft.text == "later" && session.problem == nil)
        }
        await center.shutdown()
    }

    @Test("A prompt that failed stands behind what was done before it was sent, and one that waits for a sign-in can come back")
    func placeOfFailed() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        // All of this before the tool's side can say anything.
        session.send(text: "one")
        let id = try #require(session.rows.last?.id)
        session.receive(.phase(.working(since: Date())))
        #expect(!session.canWithdraw(id))
        session.receive(.signedOut([]))
        #expect(session.canWithdraw(id))
        session.receive(.entry(TimelineEntry(id: "work", content: .answer("Done"))))
        session.receive(.entry(TimelineEntry(id: id, content: .prompt(TimelinePrompt(text: "one", delivery: .failed("not now"))))))
        session.receive(.phase(.idle))
        #expect(session.rows.map(\.id) == ["work", id])
        await center.shutdown()
    }

    @Test("However late the tool's side speaks, a session with a prompt on its way never looks done")
    func lateWords() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, tool = QuietTool()
        center.connects = { _ in tool }
        let session = center.new(.codex, in: place.atlas)
        /// Sends it, and leaves the tool's side silent for longer than it takes to hand over.
        func send(_ text: String) async throws -> SessionPrompt {
            let count = tool.prompts.count
            session.send(text: text)
            #expect(await place.waitUntil { tool.prompts.count == count + 1 })
            try await Task.sleep(for: .milliseconds(150))
            #expect(session.isWorking && session.isStarting, "\(text): nobody has said yet what became of it")
            return try #require(tool.prompts.last)
        }

        let one = try await send("one")
        tool.say.yield(.identity(UUID().uuidString.lowercased()))
        tool.say.yield(.phase(.working(since: Date())))
        #expect(await place.waitUntil { session.phase.isWorking && !session.isStarting })
        let record = SessionRunObservation.sessionID(recordID: session.recordID)
        #expect(await place.waitUntil(.seconds(20)) { place.recorded("atlas", record) == .running }, "Its project knows that it runs")
        tool.say.yield(.read(one.entry(.sent), id: one.id, at: Date()))
        tool.say.yield(.entry(TimelineEntry(id: "end", date: Date(), content: .turnEnd(TimelineTurnEnd(.finished)))))
        tool.say.yield(.phase(.idle))
        #expect(await place.waitUntil { !session.isWorking && session.result?.outcome == .finished })

        let two = try await send("two")
        tool.say.yield(.entry(TimelineEntry(id: two.id, date: Date(), content: .prompt(two.entry(.failed("It ended before it read this."))))))
        #expect(await place.waitUntil { !session.isWorking })

        tool.say.yield(.returned([try await send("three")]))
        #expect(await place.waitUntil { !session.isWorking && session.draft.text == "three" })

        // A turn can end before the tool has read what came meanwhile.
        let four = try await send("four")
        tool.say.yield(.phase(.working(since: Date())))
        tool.say.yield(.read(four.entry(.sent), id: four.id, at: Date()))
        #expect(await place.waitUntil { session.phase.isWorking && !session.isStarting })
        session.send(text: "five")
        #expect(await place.waitUntil { tool.prompts.last?.text == "five" })
        let before = session.changeCount
        tool.say.yield(.entry(TimelineEntry(id: "end of four", date: Date(), content: .turnEnd(TimelineTurnEnd(.finished)))))
        tool.say.yield(.phase(.idle))
        #expect(await place.waitUntil { session.changeCount > before && !session.phase.isWorking })
        #expect(session.isWorking && session.activity == .working, "The next one is with the tool already")

        await session.close()
        #expect(!session.isWorking, "What is closed does not work")
        await center.shutdown()
    }

    @Test("While Codex reviews, a prompt waits for the end of that, and says so")
    func readAfterReview() async throws {
        let place = try await work(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        place.environment["FIXTURE_HOLD_REVIEW"] = go.path
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "/review")
        #expect(await place.waitUntil { session.phase.isWorking && session.lastPromptID != nil })
        session.send(text: "one")
        #expect(session.waiting.map { session.reading(of: $0.id) } == ["Read after this turn"])
        try Data().write(to: go)
        #expect(await place.waitUntil { place.prompts == ["one"] && session.waiting.isEmpty && !session.isWorking })
        #expect(session.prompts == ["/review", "one"] && session.lastAnswer == "Hello from the fixture", "It never looks done in between")
        await center.shutdown()
    }

    @Test("A session with a prompt that waits is no news when a turn ends, and its task goes to Review only at the end", arguments: AgentProvider.allCases)
    func noRestBetween(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")?.id)
        var task = PlanningTask(projectID: atlas, title: "Tidy up", status: .todo)
        model.workspace.change([.upsertTask(task)])
        func status() -> PlanningTaskStatus? { model.workspace.planning.tasks.first { $0.id == task.id }?.status }
        let session = center.begin(task, with: provider, in: place.atlas)
        session.draft.text = "permission"; session.send()
        try #require(await place.waitUntil { !session.requests.isEmpty })
        // What the lists, the notifications, and the records of the project hear.
        var heard: [AgentSessionActivity] = []
        let tell = center.onChange
        center.onChange = { tell(); if heard.last != session.activity { heard.append(session.activity) } }
        // A prompt puts its task in progress as it goes to the tool, so that shows when it is there.
        task.status = .review; model.workspace.change([.upsertTask(task)])
        session.draft.text = "hang"; session.send(.later)
        try #require(await place.waitUntil { session.waiting.count == 1 && status() == .inProgress })
        session.answer(try #require(session.requests.first), .allow)
        try #require(await place.waitUntil { place.prompts.contains("hang") && session.waiting.isEmpty && session.lastAnswer == "Done." })
        #expect(session.isWorking && !heard.contains(.finished) && status() == .inProgress)
        session.send(text: "hello")
        #expect(await place.waitUntil { !session.isWorking && status() == .review })
        #expect(heard.filter { $0 == .finished }.count == 1 && heard.last == .finished)
        await center.shutdown()
    }

    @Test("Stopping while Codex opens the conversation gives the prompt back at once, and no turn starts")
    func stoppedWhileOpening() async throws {
        let place = try await work(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        place.environment["FIXTURE_HOLD"] = go.path
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { place.heard("in").contains { $0["method"].stringValue == "thread/start" } })
        session.stop()
        #expect(await place.waitUntil { session.draft.text == "hello" && !session.isWorking })
        try Data().write(to: go)
        try await Task.sleep(for: .milliseconds(200))
        #expect(place.prompts.isEmpty && session.waiting.isEmpty && session.prompts.isEmpty)
        session.send()
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        await center.shutdown()
    }

    @Test("Closing a session while Codex still opens it keeps the prompt, and none goes out later")
    func closedWhileOpening() async throws {
        let place = try await work(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        place.environment["FIXTURE_HOLD"] = go.path
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { place.heard("in").contains { $0["method"].stringValue == "thread/start" } })
        session.draft.text = "more"
        await session.close()
        #expect(session.draft.text == "hello\n\nmore")
        try Data().write(to: go)
        try await Task.sleep(for: .milliseconds(300))
        #expect(place.prompts.isEmpty)
        await center.shutdown()
    }

    @Test("Prompts keep their order also while Codex still opens the conversation")
    func orderWhileOpening() async throws {
        let place = try await work(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        place.environment["FIXTURE_HOLD"] = go.path
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        for text in ["one", "two", "three"] { session.send(text: text) }
        #expect(await place.waitUntil { place.heard("in").contains { $0["method"].stringValue == "thread/start" } })
        // By now Codex's side has the first one, and only that.
        for _ in 0..<15 { #expect(session.prompts == ["one", "two", "three"]); try await Task.sleep(for: .milliseconds(20)) }
        try Data().write(to: go)
        #expect(await place.waitUntil { place.prompts == ["one", "two", "three"] && !session.isWorking && session.waiting.isEmpty })
        #expect(session.prompts == ["one", "two", "three"])
        await center.shutdown()
    }

    @Test("Quitting keeps what was sent and not read yet", arguments: AgentProvider.allCases)
    func quitWithWaitingPrompts(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.nativeID != nil })
        session.send(text: "one")
        #expect(await place.waitUntil { place.prompts == ["busy", "one"] })
        session.draft.text = "two"; session.send(.later)
        #expect(await place.waitUntil { session.waiting.count == 2 })
        session.draft.text = "three"
        await center.shutdown()
        #expect(center.choices.drafts[session.recordID] == "one\n\ntwo\n\nthree")
    }

    @Test("A tool that breaks down says so, and the next prompt goes on in the same session", arguments: AgentProvider.allCases)
    func breakdown(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        let native = session.nativeID
        session.send(text: "crash")
        #expect(await place.waitUntil { session.result?.outcome == .failed && !session.isWorking })
        #expect(session.activity == .failed && place.model.sessions.today.news.contains { $0.id == session.recordID })
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished && !session.isWorking })
        #expect(session.nativeID == native && session.prompts == ["hello", "crash", "hello"])
        await center.shutdown()
    }

    @Test("A session that cannot start is listed as failed and keeps what was written")
    func cannotStart() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        place.executable = "/nonexistent/claude"
        session.send(text: "hello")
        #expect(session.prompts == ["hello"] && session.draft.isEmpty, "It shows in the conversation at once")
        #expect(await place.waitUntil { session.activity == .failed })
        #expect(place.model.sessions.today.news.map(\.id) == [session.recordID])
        #expect(session.run == nil, "Nothing ran, so nothing is recorded")
        session.takeBack(try #require(session.rows.first).id)
        #expect(session.draft.text == "hello")
        // The owner corrects the path in Settings and sends it again.
        place.executable = nil
        session.send()
        #expect(await place.waitUntil { session.activity == .finished })
        #expect(session.prompts == ["hello"])
        await center.shutdown()
    }

    @Test("Stopping before the tool is ready gives the prompt back and leaves nothing behind")
    func stoppedEarly() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "hello")
        session.stop()
        #expect(session.isBlank && !session.isListed && session.draft.text == "hello")
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.isBlank && !place.heard("in").contains { $0["method"].stringValue == "turn/start" })
        await center.shutdown()
    }

    @Test("Without the owner's permission to run the tools nothing is sent, and nothing is lost")
    func switchedOff() async throws {
        let place = try await work(); defer { place.remove() }
        await place.model.sessions.disconnect()
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.draft.text = "hello"; session.send()
        #expect(session.problem == "Project Control may not run Codex yet. Turn it on in Settings.")
        #expect(session.draft.text == "hello" && place.heard("start").isEmpty)
        await center.shutdown()
    }

    // MARK: Earlier sessions

    @Test("An earlier session shows its past here and goes on where it was", arguments: AgentProvider.allCases)
    func earlierSession(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, id = "0a000000-0000-4000-8000-00000000000a"
        if provider == .claude { try place.transcript(id, prompt: "Old question", answer: "Old answer") }
        let record = AgentSessionRecord(provider: provider, nativeID: id, title: "Cache tiles", folder: place.atlas, activity: .finished)
        let session = center.open(record)
        #expect(center.open(record) === session, "Opening it again shows the same page")
        await session.load()
        #expect(session.prompts == ["Old question"] && session.lastAnswer == "Old answer" && session.title == "Cache tiles")
        #expect(place.startedSessions.isEmpty, "Reading starts no session")
        #expect(session.run == nil && session.activity == .past)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(session.nativeID == id && session.lastAnswer == "Hello from the fixture" && session.title == "Cache tiles")
        await center.shutdown()
    }

    @Test("A copy goes on without the original, and the other tool gets what was said so far")
    func copyAndHandOver() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, original = center.new(.claude, in: place.atlas)
        original.send(text: "hello\u{E0041}")
        #expect(await place.waitUntil { original.result?.outcome == .finished })
        let copy = try #require(center.copy(original))
        #expect(copy.title == original.title + " (copy)" && copy.prompts == original.prompts && copy.nativeID == nil)
        copy.send(text: "hello")
        #expect(await place.waitUntil { copy.result?.outcome == .finished })
        #expect(copy.nativeID != nil && copy.nativeID != original.nativeID)
        #expect(place.startedSessions.last?.contains("--fork-session") == true)

        let next = center.handOver(original)
        #expect(next.provider == .codex && next.folder == original.folder && next.isBlank)
        // The owner reads it before it is sent, so nothing in it is hidden.
        #expect(next.draft.text.contains("- hello\\u{E0041}") && next.draft.text.contains("Hello from the fixture"))
        await center.shutdown()
    }

    @Test("Trying a prompt again goes back to right before it, in a copy, and leaves the session whole", arguments: AgentProvider.allCases)
    func tryAgain(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, original = center.new(provider, in: place.atlas)
        center.setFullAccess(true)
        for text in ["hello", "second", "third"] {
            original.send(text: text)
            #expect(await place.waitUntil { original.prompts.last == text && original.result?.outcome == .finished && !original.isWorking })
        }
        original.setLevel(.full)
        func id(_ text: String, in session: LiveSession) -> String? {
            session.timeline.entries.last { if case let .prompt(prompt) = $0.content { prompt.text == text } else { false } }?.id
        }

        let copy = try await center.tryAgain(try #require(id("second", in: original)), of: original)
        #expect(copy.prompts == ["hello"] && copy.draft.text == "second" && copy.nativeID == nil && copy.settings.level == .ask)
        #expect(copy.title == "hello (copy)" && original.prompts == ["hello", "second", "third"])
        copy.draft.text = "second, but better"; copy.send()
        #expect(await place.waitUntil { copy.result?.outcome == .finished && !copy.isWorking })
        #expect(copy.nativeID != nil && copy.nativeID != original.nativeID && copy.prompts == ["hello", "second, but better"])
        // The tool's own store holds the same: neither the old second prompt
        // nor the third.
        let stored = center.open(AgentSessionRecord(provider: provider, nativeID: try #require(copy.nativeID), title: "", folder: place.atlas, activity: .past))
        #expect(stored === copy)
        center.discard(copy)
        let reopened = center.open(AgentSessionRecord(provider: provider, nativeID: try #require(copy.nativeID), title: "", folder: place.atlas, activity: .past))
        await reopened.load()
        #expect(reopened.prompts == ["hello", "second, but better"])

        // Again from a copy that has not started, before a prompt that only
        // its original holds.
        let third = try await center.tryAgain(try #require(id("third", in: original)), of: original)
        let again = try await center.tryAgain(try #require(id("second", in: third)), of: third)
        #expect(again.prompts == ["hello"] && again.title == "hello (copy)")
        // Before the first prompt there is nothing to copy.
        let fresh = try await center.tryAgain(try #require(id("hello", in: original)), of: original)
        #expect(fresh.isBlank && fresh.draft.text == "hello" && fresh.folder == original.folder && fresh.provider == provider)
        await #expect(throws: AgentRuntimeError.self) { try await center.tryAgain("unknown", of: original) }
        // The page shows more than the tool's store has: nothing opens.
        let first = try #require(id("hello", in: original))
        original.show(SessionTimeline([TimelineEntry(id: "x", content: .answer("Said before"))] + original.timeline.entries))
        await #expect(throws: AgentRuntimeError.self) { try await center.tryAgain(first, of: original) }
        await center.shutdown()
    }

    @Test("A session open in a terminal is ended there when it moves here, and nothing else is ever ended")
    func moveHere() async throws {
        let place = try await work(); defer { place.remove() }
        // In place of Claude Code in a terminal: its parent is not this app.
        let terminal = Process(), output = Pipe()
        terminal.executableURL = URL(fileURLWithPath: "/bin/sh")
        terminal.arguments = ["-c", "/bin/sleep 60 & echo $!; wait"]
        terminal.standardOutput = output
        try terminal.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let process = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        func isAlive() -> Bool { kill(process, 0) == 0 }
        defer { if isAlive() { kill(process, SIGKILL) }; terminal.terminate() }

        let sessions = place.model.sessions, center = place.model.center
        place.engine = .lists
        place.environment = ["FIXTURE_PID": "\(process)", "FIXTURE_CLAUDE_STATUS": "idle"]
        await sessions.setEnabled(true)
        let record = try #require(sessions.catalog.sessions.first { $0.provider == .claude })
        #expect(record.isOpen && record.processID == process)
        let session = center.open(record)
        #expect(center.isElsewhere(session, record, checkedAt: Date()))

        // The list was older than the process, so the number may mean another
        // program by now.
        var old = record; old.processID = getppid()
        await sessions.moveHere(old)
        #expect(sessions.notice == "This session changed meanwhile. Look at it again, then move it." && isAlive())
        // One that runs in the background has no window to move from.
        place.environment["FIXTURE_CLAUDE_KIND"] = "background"
        await sessions.moveHere(record)
        #expect(sessions.notice == "This session changed meanwhile. Look at it again, then move it." && isAlive())
        // One that this app runs itself is here already.
        let own = Process()
        own.executableURL = URL(fileURLWithPath: "/bin/sleep"); own.arguments = ["60"]
        try own.run(); defer { own.terminate() }
        place.environment["FIXTURE_CLAUDE_KIND"] = nil; place.environment["FIXTURE_PID"] = "\(own.processIdentifier)"
        var ours = record; ours.processID = own.processIdentifier
        await sessions.moveHere(ours)
        #expect(sessions.notice == "This session changed meanwhile. Look at it again, then move it." && own.isRunning)
        place.environment["FIXTURE_PID"] = "\(process)"

        await sessions.moveHere(record)
        #expect(!isAlive() && sessions.notice == nil)
        #expect(!center.isElsewhere(session, record, checkedAt: Date()))
        #expect(place.model.workspace.state.auditLog?.last?.action == "Session moved here from the app it was open in")
        await center.shutdown()
    }

    // MARK: Choices

    @Test("Full access needs a choice in Settings and one in the session, and ends everywhere at once")
    func fullAccess() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center
        center.setFullAccess(true)
        #expect(place.model.workspace.state.auditLog?.last?.action == "Full access allowed for sessions")
        let session = center.new(.claude, in: place.atlas)
        #expect(session.settings.level == .ask)
        var levels: [PermissionLevel] = []
        for _ in 0..<5 { session.nextLevel(); levels.append(session.settings.level) }
        #expect(levels == [.edit, .auto, .plan, .ask, .edit], "One key never leads to full access")
        session.setLevel(.full)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(session.settings.level == .full)
        // Never carried over to the next session.
        #expect(center.new(.claude, in: place.atlas).settings.level == .ask)
        center.setFullAccess(false)
        #expect(session.settings.level == .ask && !center.allowsFullAccess)
        await center.shutdown()
    }

    @Test("A task moves with the session that works on it", arguments: AgentProvider.allCases)
    func tasks(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, project = try #require(place.project("atlas")?.id)
        let task = PlanningTask(projectID: project, title: "Cache tiles", status: .todo, acceptanceCriteria: ["Works offline"])
        model.workspace.change([.upsertTask(task)])
        func status() -> PlanningTaskStatus? { model.workspace.planning.tasks.first { $0.id == task.id }?.status }
        let session = center.begin(task, with: provider, in: place.atlas)
        #expect(session.title == "Cache tiles" && session.draft.text == "Cache tiles\n\nDone when:\n- Works offline")
        #expect(status() == .todo && center.task(of: session)?.id == task.id, "Nothing moves before the owner sends it")
        session.draft.text = "permission"; session.send()
        #expect(await place.waitUntil { !session.requests.isEmpty })
        #expect(status() == .inProgress)
        session.answer(try #require(session.requests.first), .allow)
        #expect(await place.waitUntil { status() == .review })
        #expect(center.task(of: session)?.id == task.id && center.choices.tasks == [session.recordID: task.id], "It keeps its session when the tool names it")
        #expect(model.workspace.planning.auditHistory.suffix(2).allSatisfy { $0.actor == .runtime })
        await center.shutdown()
    }

    // MARK: What is written and not sent

    @Test("What was typed and not sent is there again, for a session and on Home")
    func drafts() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        session.draft.text = "Next, the map"
        await center.release(session)
        #expect(center.sessions.isEmpty)
        let record = AgentSessionRecord(provider: .codex, nativeID: try #require(session.nativeID), title: "hello", folder: place.atlas, activity: .finished)
        #expect(center.open(record).draft.text == "Next, the map")
        center.desk.recall()
        center.desk.draft.text = "Tidy up"
        await center.shutdown()

        let next = place.newModel()
        try await next.open(place.store)
        #expect(next.center.desk.draft.isEmpty)
        next.center.desk.recall()
        #expect(next.center.desk.draft.text == "Tidy up" && next.center.open(record).draft.text == "Next, the map")
        await next.center.shutdown()
    }

    @Test("One prompt on Home starts in several projects and in both tools")
    func startDesk() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, desk = center.desk, harbor = place.root.appendingPathComponent("harbor").path
        #expect(desk.send().isEmpty)
        desk.choose(folders: [place.atlas]); desk.toggle(folder: harbor)
        desk.choose(tools: [.claude, .codex])
        #expect(desk.count == 4)
        desk.change(SessionSettings(level: .plan))
        desk.draft.text = "hello"
        desk.keepWarm()
        let warm = try #require(desk.warm)
        #expect(warm.folder == place.atlas && warm.provider == .claude && !warm.isListed)
        let started = desk.send()
        #expect(started.count == 4 && started.first === warm)
        #expect(Set(started.map { $0.folder + $0.provider.rawValue }).count == 4 && started.allSatisfy { $0.settings.level == .plan })
        #expect(await place.waitUntil { started.allSatisfy { $0.result?.outcome == .finished } })
        #expect(desk.draft.isEmpty && desk.folders == [place.atlas] && desk.warm == nil)
        #expect(place.project("atlas")?.sessions.count == 2 && place.project("harbor")?.sessions.count == 2)
        await center.shutdown()
    }

    @Test("Another target takes the prepared session with it, and an unused one leaves nothing behind")
    func warmSession() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, desk = center.desk
        desk.choose(folders: [place.atlas]); desk.choose(tools: [.claude])
        desk.keepWarm()
        #expect(desk.warm == nil, "Nothing is prepared before the owner writes")
        desk.draft.text = "h"; desk.keepWarm()
        let first = try #require(desk.warm)
        #expect(await place.waitUntil { !first.commands.isEmpty }, "The commands are there while the owner writes")
        // It goes when another tool is chosen, so no other page may have it.
        place.model.newSession(.claude, in: place.atlas)
        #expect(place.model.openSession !== first && place.model.openSession?.isBlank == true && desk.warm === first)
        desk.choose(tools: [.codex])
        #expect(desk.warm !== first && desk.warm?.provider == .codex)
        #expect(await place.waitUntil { !center.sessions.contains { $0 === first } })
        #expect(place.model.sessions.today.projects.flatMap(\.sessions).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: place.claudeHome.appendingPathComponent("projects/fixture/\(first.id).jsonl").path))
        await center.shutdown()
    }

    // MARK: The end

    @Test("What ran as the app was cut off is not recorded as running for ever")
    func cutOff() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas)
        session.send(text: "hang")
        #expect(await place.waitUntil { session.nativeID != nil })
        let record = SessionRunObservation.sessionID(recordID: session.recordID)
        #expect(await place.waitUntil { place.recorded("atlas", record) == .running })
        // The app starts again without having been closed.
        let next = place.newModel()
        try await next.open(place.store)
        #expect(next.projects.first { $0.displayName == "atlas" }?.sessions.first { $0.id == record }?.lifecycle == .unknown)
        await place.model.center.shutdown()
    }

    @Test("A restore ends every session first, and each project knows that it did not finish")
    func endsBeforeRestore() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, sessions = AgentProvider.allCases.map { model.center.new($0, in: place.atlas) }
        for session in sessions { session.send(text: "hang") }
        #expect(await place.waitUntil { sessions.allSatisfy { $0.phase.isWorking && $0.nativeID != nil } })
        let records = sessions.map { SessionRunObservation.sessionID(recordID: $0.recordID) }
        #expect(await place.waitUntil { records.allSatisfy { place.recorded("atlas", $0) == .running } })
        await model.endRunningWork()
        #expect(model.center.sessions.isEmpty && records.allSatisfy { place.recorded("atlas", $0) == .cancelled })
        #expect(!model.workspace.isReady)
    }

    // MARK: Helpers

    /// Two projects, both tools on, and both projects trusted.
    private func work(trusted: Bool = true) async throws -> TestPlace {
        let place = try await TestPlace(.sessions)
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        if trusted { place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] } }
        place.forgetLog()
        return place
    }
}

/// A tool that takes what it is sent, and says only what a test has it say.
private actor QuietTool: SessionConnection {
    nonisolated let updates: AsyncStream<SessionUpdate>, say: AsyncStream<SessionUpdate>.Continuation
    private nonisolated let sent = Mutex<[SessionPrompt]>([])
    nonisolated var prompts: [SessionPrompt] { sent.withLock { $0 } }

    init() { (updates, say) = AsyncStream.makeStream() }
    func send(_ prompt: SessionPrompt) { sent.withLock { $0.append(prompt) } }
    func withdraw(_ promptID: String) -> Bool { false }
    func close() { say.finish() }
    func prepare() {}
    func ready() {}
    func renew() {}
    func stop() {}
    func answer(_ requestID: String, _ answer: SessionAnswer) {}
    func change(_ settings: SessionSettings) {}
    func rename(_ title: String) {}
    func stopBackground(_ taskID: String) {}
    func allow(fullAccess: Bool, trust: Bool) {}
}

extension TestPlace {
    var atlas: String { root.appendingPathComponent("atlas").path }
    func project(_ name: String) -> ProjectToday? { model.sessions.today.projects.first { $0.project.displayName == name } }
    func recorded(_ project: String, _ id: SessionID) -> SessionLifecycle? {
        model.projects.first { $0.displayName == project }?.sessions.first { $0.id == id }?.lifecycle
    }
    /// The arguments of each Claude Code session that was started. Codex runs
    /// all of its sessions in one service.
    var startedSessions: [[String]] {
        heard("start").map { ($0["args"].arrayValue ?? []).compactMap(\.stringValue) }.filter { $0.first == "-p" }
    }
    /// A conversation as Claude Code stores it.
    func transcript(_ id: String, prompt: String, answer: String) throws {
        let folder = claudeHome.appendingPathComponent("projects/fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = [
            #"{"parentUuid": null, "type": "user", "uuid": "u1", "timestamp": "2026-12-20T10:00:00.000Z", "message": {"role": "user", "content": "\#(prompt)"}, "cwd": "\#(atlas)"}"#,
            #"{"parentUuid": "u1", "type": "assistant", "uuid": "a1", "timestamp": "2026-12-20T10:00:05.000Z", "message": {"id": "m1", "role": "assistant", "model": "fixture-model", "content": [{"type": "text", "text": "\#(answer)"}], "usage": {"input_tokens": 10, "output_tokens": 2}}, "cwd": "\#(atlas)"}"#,
        ]
        try Data((rows.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent(id + ".jsonl"))
    }
}
