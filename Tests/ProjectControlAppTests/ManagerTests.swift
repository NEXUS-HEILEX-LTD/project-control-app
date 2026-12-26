import AppKit
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// The Manager as a conversation: it looks up what the owner asks, in the
/// projects themselves, and what they want to have done comes out as a plan.
/// Both tools are played by a stand-in that really reads the projects' files.
@Suite("A conversation with the Manager", .timeLimit(.minutes(10)))
@MainActor
struct ManagerTests {
    private let question = "Which of my projects have to do with tide tables?"

    /// Three projects, and in one of them stands something about tide tables.
    private func place(_ provider: AgentProvider = .claude, trusted: Bool = true, signedIn: Bool = true) async throws -> TestPlace {
        let place = try await TestPlace.fleet(provider, trusted: trusted, more: ["lantern"], signedIn: signedIn)
        try place.write("The harbor prints its tide tables from here.\n", to: "Docs/tides.md", in: "harbor")
        return place
    }

    // MARK: Looking something up

    @Test("What the owner looks for is found in the projects, from the Manager's page and from Home, with every step to be seen", arguments: AgentProvider.allCases)
    func search(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, harbor = try #require(place.project("harbor")).id
        let session = managers.show(about: nil)
        #expect(session.provider == provider && session.isBlank && managers.current(about: nil) === session && managers.earlier(about: nil).isEmpty)
        session.draft.text = question
        session.send()
        // It is there at once, and so is that something happens.
        #expect(session.isWorking && session.draft.isEmpty && place.words(of: session) == [question])
        #expect(await place.waitUntil { place.isDone(session) })
        #expect(session.prompts == [question] && place.words(of: session).first == question)
        #expect(place.steps(of: session).map(\.subject).contains("harbor/Docs/tides.md") && place.steps(of: session).count == 4)
        #expect(Set(place.steps(of: session).filter { $0.kind == .search }.map(\.subject)) == ["tide tables in atlas", "tide tables in harbor", "tide tables in lantern"])
        let answer = try #require(session.lastAnswer)
        #expect(answer.hasPrefix("1 of them:") && answer.contains("`Docs/tides.md`") && ManagerAnswer.projects(in: answer, among: managers.names) == [harbor])
        // It is an answer, so nothing waits and nothing starts, and no list of
        // sessions shows the conversation.
        #expect(fleet.orders.isEmpty && fleet.missions.isEmpty && model.center.sessions.isEmpty && place.prompts.isEmpty)
        model.workspace.updateSessions { $0.isEnabled = true }
        await model.sessions.refresh(askedByOwner: true)
        #expect(!model.sessions.today.projects.contains { !$0.sessions.isEmpty })
        #expect(managers.whatWasTold(in: session)?.contains("\"name\":\"harbor\"") == true && !place.words(of: session).contains { $0.contains("project-control-facts") })
        #expect(managers.earlier(about: nil).map(\.title) == [question] && model.center.typedPrompts.map(\.text) == [question])

        // The same words in Home's line go on in the same conversation.
        let desk = model.center.desk
        desk.draft.text = question
        #expect(desk.send().isEmpty && desk.draft.isEmpty)
        let order = try #require(fleet.orders.first)
        #expect(order.step == .thinking && order.conversation == session.manages?.conversation && session.isWorking)
        #expect(await place.waitUntil { fleet[order: order.id]?.step == .planned })
        #expect(fleet[order: order.id]?.plan?.isAnswer == true && fleet[order: order.id]?.plan?.answer == answer && session.prompts == [question, question])
        await model.center.shutdown()
    }

    @Test("When nothing is found, it says so and where it looked; the next question knows what was found before", arguments: AgentProvider.allCases)
    func context(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let managers = place.model.fleet.managers!, session = managers.show(about: nil)
        #expect(await place.say("Which have to do with gardening?", in: session))
        #expect(session.lastAnswer == "No project has to do with gardening. I searched the files of 3 projects.")
        #expect(await place.say(question, in: session))
        #expect(await place.say("Which of them has the most?", in: session))
        #expect(session.lastAnswer == "The first of them is **harbor**." && session.prompts.count == 3)
        await place.model.center.shutdown()
    }

    @Test("A project that the owner paused is looked into and gets no work; the Manager also hears of a folder that is gone, and of folders that are no project")
    func others() async throws {
        let place = try await place(), folder = place.root.appendingPathComponent("lantern"), managers = place.model.fleet.managers!; defer { place.remove() }
        try FileManager.default.createDirectory(at: place.root.appendingPathComponent("papers"), withIntermediateDirectories: true)
        #expect(await place.say("How many projects do I have?", in: managers.show(about: nil)))
        let session = try #require(managers.current(about: nil)), before = try #require(managers.whatWasTold(in: session))
        #expect(session.lastAnswer == "3 projects." && !before.contains("can get no work now") && before.contains("without one. A folder counts as a project here once"))
        place.model.routines.pause(try #require(place.project("harbor")).id)
        try FileManager.default.moveItem(at: folder, to: place.folder.appendingPathComponent("elsewhere"))
        #expect(await place.say("How many projects do I have?", in: session))
        let told = try #require(managers.whatWasTold(in: session)), harbor = try #require(FolderTrust.real(place.root.path)) + "/harbor"
        #expect(session.lastAnswer == "1 projects." && told.contains("- harbor: the owner has paused it, reads \(harbor)\n") && told.contains("- lantern: its folder is not on this Mac\n"))
        #expect(place.heard("start").last?["args"].arrayValue?.contains { $0.stringValue?.contains(harbor) == true && $0.stringValue?.contains("lantern") == false } == true)
        // The plan leaves both out, and says why.
        let order = try await place.plan("done")
        #expect(order.plan?.work.map(\.name) == ["atlas"] && Set((order.plan?.left ?? []).map { "\($0.name): \($0.reason)" }) == ["harbor: You have paused it", "lantern: Its folder is not on this Mac"])
        // Of a hidden one it hears nothing.
        place.model.center.update { $0.hiddenProjects = [place.project("harbor")!.id.rawValue] }
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(managers.whatWasTold(in: session)?.contains("harbor") == false)
        await place.model.center.shutdown()
    }

    @Test("Its steps and the beginning of its answer are to be seen while it works, and it can be stopped", arguments: AgentProvider.allCases)
    func underway(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let fleet = place.model.fleet!, managers = fleet.managers!
        fleet.give("slowly: " + question)
        let session = try #require(managers.current(about: nil)), order = try #require(fleet.orders.first)
        #expect(await place.waitUntil { session.lastAnswer?.hasPrefix("1 of them") == true })
        #expect(session.isWorking && managers.isWorking && place.steps(of: session).count == 4 && fleet[order: order.id]?.step == .thinking)
        // Another question waits, and can be taken back.
        fleet.give("How many projects do I have?")
        let next = try #require(fleet.orders.first)
        #expect(await place.waitUntil { session.waiting.count == 1 })
        fleet.rewrite(next.id)
        #expect(await place.waitUntil { session.waiting.isEmpty })
        #expect(place.model.center.desk.draft.text == "How many projects do I have?" && fleet.orders.map(\.id) == [order.id])
        place.model.center.desk.draft.text = ""
        session.stop()
        #expect(await place.waitUntil { !session.isWorking && fleet.orders.isEmpty })
        #expect(session.result?.outcome == .stopped && session.draft.isEmpty && session.prompts == ["slowly: " + question])
        // It goes on in the same conversation.
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(session.lastAnswer == "3 projects.")
        await place.model.center.shutdown()
    }

    // MARK: Having something done

    @Test("A command on its page becomes a plan; what comes of it is said there, and the next command knows it", arguments: AgentProvider.allCases)
    func command(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, session = managers.show(about: nil)
        #expect(await place.say("atlas: done; harbor: fail, fail, fail; lantern: ask", in: session))
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        let order = try #require(fleet.orders.first)
        #expect(order.isFromPage && order.plan?.work.count == 3 && order.prompt.contains("You are the Manager") && managers[session]?.plan == order.id)
        // The plan is for the app, and no page shows how it was written.
        #expect(session.lastAnswer == "I start 3 projects." && model.center.sessions.isEmpty)
        fleet.start(order.id)
        #expect(managers[session]?.plan == nil && fleet.missions.first?.conversation == session.manages?.conversation)
        let later = Date().addingTimeInterval(600)
        #expect(await place.waitUntil { fleet.step(now: later); return fleet.missions[0].isOver })
        let lines = managers[session]?.lines.map(\.text) ?? []
        #expect(lines.first == "Started 3 sessions in 3 projects." && lines.last == "Your command is over: 1 needs you, 1 is done, 1 failed.")
        #expect(lines.contains("atlas is done: ready") && lines.contains("lantern needs you: which licence?") && lines.contains { $0.hasPrefix("harbor failed") })
        #expect(place.words(of: session).suffix(5) == lines.suffix(5) && managers[session]?.lines.first { $0.kind == .failed }?.piece == place.part("harbor")?.id)

        // It has heard of it with the next message, and takes up the very session.
        let failed = try #require(place.part("harbor")?.session)
        #expect(await place.say("Go on with those that failed", in: session))
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        let next = try #require(fleet.orders.first), told = try #require(managers.whatWasTold(in: session))
        #expect(next.plan?.work.map(\.name) == ["harbor"] && next.plan?.work.first?.session?.nativeID == failed)
        #expect(told.contains("What happened since the owner's last message") && told.contains("lantern needs the owner: which licence?") && told.contains("The last command is over: 1 needs the owner, 1 is done, 1 failed."))
        // What was heard once is no news any more.
        fleet.drop(next.id)
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(managers.whatWasTold(in: session)?.contains("atlas is done") == false && managers.whatWasTold(in: session)?.contains("The owner discarded your last plan.") == true)
        await model.center.shutdown()
    }

    @Test("A plan that cannot be read is asked for once more by itself, and only once", arguments: AgentProvider.allCases)
    func unreadable(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let fleet = place.model.fleet!, managers = fleet.managers!
        // From Home, where the card goes on thinking meanwhile.
        let order = try await place.plan("garbled once: done"), session = try #require(managers.current(about: nil))
        #expect(order.plan?.work.count == 3 && order.plan?.command == "garbled once: done" && place.heard("asked").map { $0["try"].intValue } == [1, 2])
        // The app asked, and not the owner.
        #expect(session.prompts == ["garbled once: done"] && place.model.center.typedPrompts.count == 1 && !place.words(of: session).contains { $0.contains("could not be read, so the owner") })
        #expect(place.words(of: session).contains("The plan could not be read, so the Manager was asked once to write it again."))

        #expect(await place.say("garbage", in: session))
        #expect(await place.waitUntil { managers[session]?.lines.last?.text.hasPrefix("The plan at the end of this answer cannot be read") == true })
        #expect(place.heard("asked").count == 4 && !session.isWorking && fleet.missions.isEmpty)
        await place.model.center.shutdown()
    }

    // MARK: Starting it by a word

    /// What the owner said to the app, and what it said to that.
    private func ending(_ place: TestPlace, _ session: LiveSession, _ count: Int = 2) -> [String] { Array(place.words(of: session).suffix(count)) }

    @Test("A plan that waits is started by a word, there and on Home, and no model is asked what that means", arguments: [
        (AgentProvider.claude, "start it", true), (.claude, "Go ahead!", false), (.codex, "Yes.", true), (.codex, "ok", false)
    ])
    func startByWord(provider: AgentProvider, word: String, onPage: Bool) async throws {
        let place = try await place(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!
        // Asked on the one page, and answered on the other or the same.
        _ = try await place.plan("done")
        let session = try #require(managers.current(about: nil)), desk = model.center.desk
        let draft = onPage ? session.draft : desk.draft
        draft.text = word
        if onPage { session.send() } else { #expect(desk.send().isEmpty) }
        #expect(draft.isEmpty && fleet.orders.isEmpty && fleet.missions.count == 1 && fleet.missions[0].items.count == 3 && !session.isWorking)
        #expect(ending(place, session) == [word, "Started 3 sessions in 3 projects."] && managers[session]?.plan == nil)
        #expect(managers[session]?.lines.map(\.kind) == [.owner, .note] && model.center.typedPrompts.map(\.text) == ["done", word])
        #expect(await place.waitUntil { fleet.missions[0].isOver })
        // The Manager hears of it with the next message, and that is its second one.
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(place.heard("asked").count == 2 && managers.whatWasTold(in: session)?.contains("The owner said to the app: “\(word)”.") == true)
        // The up arrow finds the word as well.
        #expect(session.prompts == ["done", word, "How many projects do I have?"])
        await model.center.shutdown()
    }

    @Test("“Start it” right after an answer means the plan in that answer and not the one before it, and while the Manager writes it is for the Manager", arguments: [
        (AgentProvider.claude, true), (.claude, false), (.codex, true), (.codex, false)
    ])
    func rightAfter(provider: AgentProvider, onPage: Bool) async throws {
        let place = try await place(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, desk = model.center.desk
        _ = try await place.plan("done")
        let session = try #require(managers.current(about: nil)), draft = onPage ? session.draft : desk.draft
        func send(_ words: String) { draft.text = words; if onPage { session.send() } else { #expect(desk.send().isEmpty) } }
        send("done, please")
        #expect(session.isWorking)
        while session.isWorking { await Task.yield() }
        // The answer can be read, and it is still being looked up whom the owner trusts.
        send("start it")
        #expect(draft.isEmpty)
        #expect(await place.waitUntil { !fleet.missions.isEmpty })
        #expect(fleet.missions.map(\.command) == ["done, please"] && fleet.orders.isEmpty && place.heard("asked").count == 2)
        #expect(await place.waitUntil { fleet.missions[0].isOver })

        // "Yes" right after another answer is for the Manager, also in that moment.
        _ = try await place.plan("done, once more")
        send("How many projects do I have?")
        while session.isWorking { await Task.yield() }
        send("yes")
        #expect(await place.waitUntil { place.heard("asked").last?["command"].stringValue == "yes" })
        #expect(await place.waitUntil { !session.isWorking && fleet.orders.first?.command == "yes" && fleet.orders.first?.step == .planned })
        // And while it writes, every word is. This time it does not come to an end.
        send("slowly: How many projects do I have?")
        #expect(await place.waitUntil { place.words(of: session).contains("slowly: How many projects do I have?") })
        send("start it")
        let isThere = session.prompts.contains("start it") || session.waiting.contains { if case let .prompt(prompt) = $0.content { prompt.text == "start it" } else { false } }
        #expect(session.isWorking && isThere && fleet.missions.count == 1)
        await model.center.shutdown()
    }

    @Test("Other words are for the Manager: more than these, a “yes” to its question, and a “yes” after something else was said")
    func notByWord() async throws {
        let place = try await place(); defer { place.remove() }
        let fleet = place.model.fleet!, managers = fleet.managers!, session = managers.show(about: nil)
        func asked() -> [String] { place.heard("asked").compactMap { $0["command"].stringValue } }
        #expect(await place.say("with a question", in: session))
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        #expect(session.lastAnswer?.hasSuffix("Shall I take all of them?") == true)
        for word in ["yes", "Start it?", "Start it with atlas"] {
            let before = fleet.orders.first?.id
            #expect(await place.say(word, in: session))
            #expect(await place.waitUntil { fleet.orders.first?.step == .planned && fleet.orders.first?.id != before })
            #expect(asked().last == word && fleet.missions.isEmpty && fleet.orders.count == 1)
        }
        // Now "yes" would mean the plan. But after another answer it means that.
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(await place.say("Yes", in: session))
        #expect(asked().suffix(2) == ["How many projects do I have?", "Yes"] && fleet.missions.isEmpty)
        // What says it plainly means the plan all the same.
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        #expect(await place.say("How many projects do I have?", in: session))
        session.draft.text = "Start them"
        session.send()
        #expect(fleet.missions.count == 1 && fleet.orders.isEmpty && asked().count == 7)
        #expect(await place.waitUntil { fleet.missions[0].isOver })

        // Where no plan waits, the words are for the Manager.
        #expect(await place.say("start it", in: session))
        #expect(asked().last == "start it")
        await place.model.center.shutdown()
    }

    @Test("What the plan has to say first, a word does not answer: it says why it has not started", arguments: [true, false])
    func wordIsNotEnough(onPage: Bool) async throws {
        let place = try await place(trusted: false); defer { place.remove() }
        let fleet = place.model.fleet!, managers = fleet.managers!, session = managers.show(about: nil), order = try await place.plan("done")
        func say(_ word: String) { if onPage { session.draft.text = word; session.send() } else { fleet.give(word) } }
        // It could read in folders that the owner does not trust, so they look
        // at its plan before anything starts.
        let words = try #require(order.hold) + " Look at the plan and start it with its button."
        say("start it")
        #expect(fleet.missions.isEmpty && fleet[order: order.id]?.asks == words && fleet[order: order.id]?.step == .planned && fleet.orders.count == 1 && session.draft.isEmpty)
        #expect(ending(place, session) == ["start it", "Not started yet. " + words] && place.heard("asked").count == 1)
        fleet.edit(order.id) { $0.skipped = Set(order.plan?.work.map(\.id) ?? []) }
        say("go")
        #expect(fleet[order: order.id]?.asks?.hasPrefix("Nothing in this plan is checked.") == true && fleet.missions.isEmpty)
        // Its button does.
        fleet.edit(order.id) { $0.skipped = []; $0.trustsFolders = true }
        fleet.start(order.id)
        #expect(fleet.missions.count == 1 && fleet.orders.isEmpty && ending(place, session, 1) == ["Started 3 sessions in 3 projects."])
        #expect(await place.waitUntil { fleet.missions[0].isOver })
        await place.model.center.shutdown()
    }

    // MARK: What can stand in the way

    @Test("Without a sign-in the words wait where they were written, and go out after it", arguments: AgentProvider.allCases, [true, false])
    func signedOut(provider: AgentProvider, onPage: Bool) async throws {
        let place = try await place(provider, signedIn: false); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, session = managers.show(about: nil)
        if onPage { session.draft.text = question; session.send() } else { fleet.give(question) }
        #expect(await place.waitUntil { model.center.signIn != nil && !session.isWorking })
        #expect(model.center.signIn?.provider == provider && session.waiting.count == 1 && session.lacksSignIn)
        #expect(onPage || fleet.orders.first?.step == .failed("Sign in to \(provider.displayName) first. This goes out as soon as you have."))
        try place.approve(provider)
        model.center.signIn?.start()
        #expect(await place.waitUntil { place.isDone(session) && session.lastAnswer?.contains("**harbor**") == true })
        #expect(await place.waitUntil { onPage ? fleet.orders.isEmpty : fleet.orders.first?.step == .planned })
        #expect(session.prompts == [question] && place.heard("asked").count == 1)
        await model.center.shutdown()
    }

    @Test("A sign-in that ends in the middle is asked for, and no word is lost or answered twice", arguments: AgentProvider.allCases, [true, false])
    func expired(provider: AgentProvider, onPage: Bool) async throws {
        let place = try await place(provider, signedIn: false); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!
        for tool in AgentProvider.allCases { try place.signIn(tool) }
        try Data("expired".utf8).write(to: place.folder.appendingPathComponent("accounts/\(provider.rawValue)"))
        await model.workspace.checkEngines()
        let session = managers.show(about: nil)
        if onPage { session.draft.text = question; session.send() } else { fleet.give(question) }
        #expect(await place.waitUntil { model.center.signIn?.provider == provider && !session.isWorking })
        // On its page they stand in the line again, and Home's card keeps them.
        #expect(onPage ? session.draft.text == question : session.draft.isEmpty && fleet.orders.first?.waitsForSignIn == true && fleet.orders.first?.command == question)
        try place.approve(provider)
        model.center.signIn?.start()
        #expect(await place.waitUntil { model.center.signIn == nil })
        if onPage { session.send() }
        #expect(await place.waitUntil { place.isDone(session) && session.lastAnswer?.contains("**harbor**") == true })
        #expect(await place.waitUntil { onPage ? fleet.orders.isEmpty : fleet.orders.first?.plan?.isAnswer == true })
        #expect(place.heard("asked").count == 1 && session.draft.isEmpty)
        await model.center.shutdown()
    }

    @Test("Where the app may not work, and where there is nothing to look into, that is said, and the words stay")
    func cannot() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, desk = model.center.desk
        await model.workspace.setEngineAccess(false)
        #expect(fleet.give(question)?.contains("Allow Project Control") == true && fleet.orders.isEmpty && model.commandAll(question)?.contains("Allow Project Control") == true)
        desk.draft.text = question
        #expect(desk.send().isEmpty && desk.draft.text == question)
        let session = fleet.managers.show(about: nil)
        session.draft.text = question
        session.send()
        #expect(session.draft.text == question && session.problem?.contains("Turn it on in Settings") == true && place.heard("start").isEmpty)
        await model.center.shutdown()

        let empty = try await TestPlace(.sessions); defer { empty.remove() }
        await empty.model.workspace.setEngineAccess(true)
        empty.model.fleet.give(question)
        #expect(await empty.waitUntil { empty.model.fleet.orders.first?.step == .failed("There is no project with a folder on this Mac yet. Add your project folders first.") })
        #expect(empty.model.fleet.orders.first?.command == question)
        await empty.model.center.shutdown()
    }

    // MARK: What it may read

    @Test("Where plans start at once, it reads only in folders that the owner trusts; one that read elsewhere before waits for them", arguments: AgentProvider.allCases)
    func strangers(provider: AgentProvider) async throws {
        let place = try await place(provider, trusted: false); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, session = managers.show(about: nil)
        func open() -> [String] { (place.heard("asked").last?["projects"].arrayValue ?? []).filter { $0["reads"] != .null }.compactMap { $0["name"].stringValue }.sorted() }
        // Where the owner reads every plan first, it may look into all of them.
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(open() == ["atlas", "harbor", "lantern"] && managers[session]?.strangers.count == 3)
        model.center.decideTrust(place.atlas, true)
        fleet.change { $0.startsAtOnce = true }
        #expect(await place.say("Finish all of them", in: session))
        #expect(open() == ["atlas"] && place.heard("asked").last?["projects"].arrayValue?.count == 3)
        // Words from the others are in its memory still.
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        #expect(fleet.orders.first?.hold?.contains("folders that you do not trust") == true && fleet.missions.isEmpty)
        // A new one has none.
        let new = managers.begin(about: nil)
        #expect(new !== session && managers.current(about: nil) === new)
        #expect(await place.say("Finish all of them", in: new))
        #expect(await place.waitUntil { fleet.missions.count == 1 })
        #expect(open() == ["atlas"] && managers[new]?.strangers == [])
        #expect(await place.waitUntil { fleet.missions[0].isOver })
        await model.center.shutdown()
    }

    // MARK: Which conversation

    @Test("After a restart the conversation goes on, with what the app said in it; a plan that waited is not started", arguments: AgentProvider.allCases)
    func restart(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let session = place.model.fleet.managers.show(about: nil)
        #expect(await place.say(question, in: session))
        _ = try await place.plan("done")
        let native = try #require(session.nativeID)
        await place.model.center.shutdown()

        place.forgetLog()
        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let managers = next.fleet.managers!, again = managers.show(about: nil)
        #expect(again !== session && again.nativeID == native && again.title == question && again.provider == provider && next.fleet.orders.isEmpty && next.fleet.missions.isEmpty)
        await again.load()
        if provider == .claude {
            #expect(again.prompts == [question, "done"] && again.lastAnswer == "I start 3 projects.")
            #expect(place.words(of: again).last?.hasPrefix("Project Control was closed before this plan was started.") == true)
        }
        #expect(await place.say("How many projects do I have?", in: again))
        #expect(again.lastAnswer == "3 projects." && managers.whatWasTold(in: again)?.contains("The app was closed before your last plan was started.") == true)
        if provider == .claude { #expect(await place.say("Which of them has the most?", in: again)); #expect(again.lastAnswer?.contains("**harbor**") == true) }
        #expect(managers.earlier(about: nil).count == 1)
        await next.center.shutdown()
    }

    @Test("A new conversation knows nothing of the last one, which can be opened again; that of one project is its own")
    func conversations() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, first = managers.show(about: nil)
        #expect(await place.say(question, in: first))
        first.draft.text = "Not sent yet"
        let second = managers.begin(about: nil)
        #expect(second !== first && second.draft.text == "Not sent yet" && first.draft.isEmpty && managers.begin(about: nil) === second)
        second.draft.text = ""
        #expect(await place.say("Which of them has the most?", in: second))
        #expect(second.lastAnswer == "I do not know which ones you mean." && managers.whatWasTold(in: second)?.contains("What was said before") == false)
        #expect(managers.earlier(about: nil).map(\.title) == ["Which of them has the most?", question])
        #expect(managers.open(try #require(managers[first])) === first && managers.current(about: nil) === first)

        let atlas = try #require(place.project("atlas")).id
        let order = try await place.plan("map: done; guide: done", about: atlas), own = try #require(managers.current(about: atlas))
        #expect(own !== first && own.manages?.project == atlas && order.plan?.work.map(\.title) == ["map", "guide"] && order.prompt.contains("You are the Manager of one software project"))
        #expect(place.heard("asked").last?["projects"].arrayValue?.count == 1 && managers.current(about: nil) === first && managers.earlier(about: atlas).count == 1)
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(managers[own]?.lines.map(\.text) == ["Started 2 sessions.", "“map” is done: ready", "“guide” is done: ready", "Your command is over: 2 are done."]
            || managers[own]?.lines.map(\.text) == ["Started 2 sessions.", "“guide” is done: ready", "“map” is done: ready", "Your command is over: 2 are done."])
        #expect(managers[first]?.lines.isEmpty == true)
        await model.center.shutdown()
    }

    @Test("A tool that cannot start keeps the conversation, and trying again goes on in it", arguments: AgentProvider.allCases)
    func slow(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        #expect(await place.say(question, in: place.model.fleet.managers.show(about: nil)))
        let native = try #require(place.model.fleet.managers.current(about: nil)?.nativeID)
        await place.model.center.shutdown()
        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let fleet = next.fleet!, managers = fleet.managers!
        place.executable = "/nonexistent/tool"
        fleet.give("How many projects do I have?")
        let order = try #require(fleet.orders.first)
        #expect(await place.waitUntil { fleet[order: order.id]?.step != .thinking })
        guard case .failed = fleet[order: order.id]?.step else { Issue.record("It cannot have started"); return }
        #expect(managers.current(about: nil)?.nativeID == native && managers.earlier(about: nil).count == 1)
        place.executable = nil
        fleet.again(order.id)
        #expect(await place.waitUntil { fleet[order: order.id]?.step == .planned })
        #expect(fleet[order: order.id]?.plan?.answer == "3 projects." && managers.current(about: nil)?.nativeID == native && managers.earlier(about: nil).count == 1)
        await next.center.shutdown()
    }

    @Test("Codex says that it does not have a conversation any more: trying again goes on in a new one")
    func goneInCodex() async throws {
        let place = try await place(.codex); defer { place.remove() }
        await place.model.center.shutdown()
        place.model.center.update { $0.fleet.keep([ManagerConversation(provider: .codex, session: "missing", title: "Before")]); $0.fleet.add(FleetTalk(command: "Before", answer: "It was so.", date: Date(), project: nil)) }
        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let fleet = next.fleet!, managers = fleet.managers!
        #expect(managers.show(about: nil).nativeID == "missing")
        fleet.give("How many projects do I have?")
        let order = try #require(fleet.orders.first)
        #expect(await place.waitUntil { fleet[order: order.id]?.step != .thinking })
        guard case let .failed(reason) = fleet[order: order.id]?.step else { Issue.record("Codex does not have it"); return }
        #expect(ManagerCenter.isGone(reason) && managers.current(about: nil)?.nativeID == "missing", "\(reason)")
        fleet.again(order.id)
        #expect(await place.waitUntil { fleet[order: order.id]?.step == .planned })
        #expect(managers.current(about: nil)?.nativeID != "missing" && fleet[order: order.id]?.prompt.contains("the owner: Before\n  You: It was so.") == true)
        await next.center.shutdown()
    }

    @Test("Only what was said about the projects is kept for a later conversation, and no command of the tool itself")
    func kept() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, managers = model.fleet.managers!, session = managers.show(about: nil)
        #expect(await place.say("How many projects do I have?", in: session))
        #expect(await place.waitUntil { model.center.choices.fleet.talks(about: nil).count == 1 })
        let told = try #require(managers.last.values.first).date
        #expect(await place.say("/compact", in: session))
        #expect(session.lastAnswer == "Hello from the fixture" && managers.last.values.first?.date == told, "It was told nothing with it")
        #expect(await place.say("Which of them has the most?", in: session))
        #expect(await place.waitUntil { model.center.choices.fleet.talks(about: nil).count == 2 })
        #expect(!model.center.choices.fleet.talks(about: nil).contains { $0.command.hasPrefix("/") || $0.command.isEmpty })
        await model.center.shutdown()
    }

    @Test("A conversation that its tool does not have any more is replaced by one that is told what was said")
    func gone() async throws {
        let place = try await place(); defer { place.remove() }
        let fleet = place.model.fleet!, order = try await place.plan("How many projects do I have?"), native = try #require(fleet.managers.current(about: nil)?.nativeID)
        fleet.drop(order.id)
        await place.model.center.shutdown()
        let file = try #require(ClaudeTranscript.file(sessionID: native, home: place.claudeHome))
        try FileManager.default.moveItem(at: file, to: place.folder.appendingPathComponent("elsewhere.jsonl"))
        place.forgetLog()
        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let again = try await place.plan("How many projects do I have?")
        #expect(again.plan?.answer == "3 projects." && again.prompt.contains("the owner: How many projects do I have?\n  You: 3 projects."))
        #expect(next.fleet.managers.current(about: nil)?.nativeID != native)
        await next.center.shutdown()
    }
}

@MainActor
extension TestPlace {
    func write(_ text: String, to file: String, in project: String) throws {
        let url = root.appendingPathComponent(project).appendingPathComponent(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func isDone(_ session: LiveSession) -> Bool { !session.isWorking && session.result != nil }

    /// Says something to the Manager on its page. Returns when the answer is there.
    func say(_ words: String, in session: LiveSession) async -> Bool {
        let before = session.prompts.count
        session.draft.text = words
        session.send()
        return await waitUntil { !session.isWorking && session.prompts.count > before && session.waiting.isEmpty && session.result?.outcome == .finished && !session.rows.isEmpty }
    }

    func steps(of session: LiveSession) -> [TimelineStep] {
        session.timeline.entries.compactMap { if case let .step(step) = $0.content { step } else { nil } }
    }
    /// What stands in a conversation, without its steps.
    func words(of session: LiveSession) -> [String] {
        session.rows.compactMap { row in
            switch row.content {
            case let .prompt(prompt): prompt.text
            case let .answer(text): text
            case let .notice(notice): notice.text
            default: nil
            }
        }
    }
}
