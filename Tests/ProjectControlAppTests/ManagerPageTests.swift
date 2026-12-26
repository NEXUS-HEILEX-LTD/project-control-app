import AppKit
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What the owner sees of the Manager: the page of a conversation, the cards on
/// Home and on a project's page, and the way from one to the other.
@Suite("The pages of the Manager", .serialized, .timeLimit(.minutes(10)))
@MainActor
struct ManagerPageTests {
    private let question = "Which of my projects have to do with tide tables?"
    private let wide = CGSize(width: 1_000, height: 780), narrow = CGSize(width: 580, height: 700)

    private func place(_ provider: AgentProvider = .claude, trusted: Bool = true, signedIn: Bool = true) async throws -> TestPlace {
        let place = try await TestPlace.fleet(provider, trusted: trusted, more: ["lantern", "quarry", "river-notes"], released: ["quarry"], signedIn: signedIn)
        try place.write("The harbor prints its tide tables from here.\n", to: "Docs/tides.md", in: "harbor")
        try place.write("Notes on the river, with tide tables for its mouth.\n", to: "README.md", in: "river-notes")
        return place
    }
    private func drawBoth(_ name: String, _ view: some View) throws {
        try draw(name, view, size: wide)
        try draw(name + "-narrow", view, size: narrow)
    }

    // MARK: How it looks

    @Test("The page is drawn before anything was said, with an answer, and while it works")
    func conversation() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, managers = model.fleet.managers!, atlas = try #require(place.project("atlas")).id
        try drawBoth("manager-start", ManagerPage(model: model))
        try draw("manager-start-one", ManagerPage(model: model, project: atlas), size: wide)
        let session = managers.show(about: nil)
        #expect(await place.say(question, in: session))
        try drawBoth("manager-found", ManagerPage(model: model))
        session.draft.text = "slowly: " + question
        session.send()
        #expect(await place.waitUntil { session.lastAnswer?.hasPrefix("2 of them") == true && place.steps(of: session).count == 14 })
        try drawBoth("manager-works", ManagerPage(model: model))
        try draw("manager-sidebar", Sidebar(model: model), size: CGSize(width: 260, height: 620))
        session.stop()
        #expect(await place.waitUntil { !session.isWorking })
        // The plan is not shown before it is whole, but that it is being written.
        session.draft.text = "slowly: finish them"
        session.send()
        #expect(await place.waitUntil { session.planSize != nil })
        #expect(WorkingLine.words(session) == "Writing the plan, 2 projects so far")
        try draw("manager-writes-plan", ManagerPage(model: model), size: wide)
        session.stop()
        #expect(await place.waitUntil { !session.isWorking })
        #expect(session.planSize == nil)
        await model.center.shutdown()
    }

    @Test("A plan, the reason why a word did not start it, its work, and what came of it are drawn, there and on Home")
    func command() async throws {
        let place = try await place(trusted: false); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, session = managers.show(about: nil)
        #expect(await place.say("atlas: hang; harbor: ask; lantern: done; river-notes: fail, fail, fail", in: session))
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        let order = try #require(fleet.orders.first)
        try drawBoth("manager-plan", ManagerPage(model: model))
        session.draft.text = "start it"
        session.send()
        #expect(fleet[order: order.id]?.asks != nil)
        try draw("manager-plan-asks", ManagerPage(model: model), size: wide)
        try draw("manager-home-plan", HomeView(model: model), size: CGSize(width: 1_000, height: 1_000))
        fleet.start(order.id)
        let later = Date().addingTimeInterval(600)
        #expect(await place.waitUntil { fleet.step(now: later); return fleet.missions[0].count(.done) == 1 && fleet.missions[0].count(.needsOwner) == 1 && fleet.missions[0].count(.failed) == 1 })
        try drawBoth("manager-runs", ManagerPage(model: model))
        fleet.stop(fleet.missions[0].id)
        #expect(await place.waitUntil { fleet.missions[0].isOver })
        #expect(managers[session]?.lines.last?.kind == .over)
        // Once the owner has put it away, the lines stay and the panel goes.
        fleet.close(fleet.missions[0].id)
        try draw("manager-over", ManagerPage(model: model), size: wide)
        await model.center.shutdown()
    }

    @Test("What stands in the way is said on the page, with the one thing to do, and the line stays")
    func obstacles() async throws {
        let out = try await place(signedIn: false); defer { out.remove() }
        await out.model.workspace.checkEngines()
        let session = out.model.fleet.managers.show(about: nil)
        try draw("manager-signed-out", ManagerPage(model: out.model), size: wide)
        session.draft.text = question
        session.send()
        #expect(await out.waitUntil { session.lacksSignIn })
        try draw("manager-signs-in", ManagerPage(model: out.model), size: wide)
        await out.model.workspace.setEngineAccess(false)
        try drawBoth("manager-off", ManagerPage(model: out.model))
        await out.model.center.shutdown()

        let used = try await place(); defer { used.remove() }
        let model = used.model, managers = model.fleet.managers!, before = managers.show(about: nil)
        model.center.limited([AgentPlanLimit(usedPercent: 100, windowMinutes: 300, resetsAt: Date().addingTimeInterval(7_200))], .claude)
        #expect(model.center.closedUntil(.claude) != nil && model.fleet.thinker == .codex)
        before.draft.text = question
        try draw("manager-used-up", ManagerPage(model: model), size: wide)
        // The other tool goes on with what is written, and the choice stays.
        let other = managers.begin(about: nil, with: .codex, isHeir: true)
        #expect(other.provider == .codex && other.draft.text == question && model.fleet.settings.manager == nil)
        used.executable = ""
        try draw("manager-no-tool", ManagerPage(model: model), size: wide)
        await model.center.shutdown()

        let empty = try await TestPlace(.sessions); defer { empty.remove() }
        await empty.model.workspace.setEngineAccess(true)
        try draw("manager-no-projects", ManagerPage(model: empty.model), size: wide)
        await empty.model.center.shutdown()
    }

    // MARK: The cards

    @Test("Home's card shows what the Manager does right now, that a question waits for its turn, the answer, and why there is none", arguments: AgentProvider.allCases)
    func cards(provider: AgentProvider) async throws {
        let place = try await place(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!, home = CGSize(width: 1_000, height: 900)
        fleet.give("slowly: " + question)
        let first = try #require(fleet.orders.first), session = try #require(managers.current(about: nil))
        // At once there is something to see, before the tool has said a word.
        #expect(session.isWorking && WorkingLine.words(session).hasPrefix("Reads how your projects stand") || WorkingLine.words(session) == "Working")
        #expect(await place.waitUntil { ManagerProgress.rows(session, after: first.message).count == 2 && session.lastAnswer?.hasPrefix("2 of them") == true })
        fleet.give("How many projects do I have?")
        let second = try #require(fleet.orders.first)
        #expect(await place.waitUntil { ManagerProgress.waits(session, second.message) })
        #expect(!ManagerProgress.waits(session, first.message) && ManagerProgress.rows(session, after: second.message).isEmpty)
        if provider == .claude { try draw("manager-home-works", HomeView(model: model), size: home) }
        // Who stops the one means that one alone: the other is answered now.
        fleet.rewrite(first.id)
        #expect(await place.waitUntil { fleet[order: second.id]?.step == .planned })
        #expect(fleet.orders.map(\.id) == [second.id] && fleet.orders.first?.plan?.answer == "5 projects.")
        #expect(model.center.desk.draft.text == "slowly: " + question && place.heard("asked").count == 2)
        model.center.desk.draft.text = ""
        // A new question takes the place of the answer before it.
        fleet.give(question)
        #expect(fleet.orders.count == 1 && fleet[order: second.id] == nil)
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        #expect(managers.sign == .finished)
        if provider == .claude { try draw("manager-home-answer", HomeView(model: model), size: home); try draw("manager-sidebar-answer", Sidebar(model: model), size: CGSize(width: 260, height: 620)) }
        // Who has read the conversation needs the card no more.
        managers.seen(session)
        #expect(fleet.orders.isEmpty && managers.sign == nil)
        fleet.give("garbage")
        #expect(await place.waitUntil { fleet.orders.first.map { $0.step != .thinking } ?? false })
        #expect(managers.sign == .failed && place.heard("asked").last?["try"].intValue == 2)
        if provider == .claude { try draw("manager-home-failed", HomeView(model: model), size: home) }
        fleet.rewrite(fleet.orders[0].id)
        #expect(model.center.desk.draft.text == "garbage" && fleet.orders.isEmpty)
        await model.center.shutdown()
    }

    @Test("What goes on when the app ends is not lost: words that wait are in the line again, and the conversation says what was broken off")
    func quitting() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, managers = fleet.managers!
        fleet.give("slowly: " + question)
        let session = try #require(managers.current(about: nil))
        #expect(await place.waitUntil { session.lastAnswer?.hasPrefix("2 of them") == true })
        fleet.give("How many projects do I have?")
        // One that has not begun keeps what is written in it.
        let atlas = try #require(place.project("atlas")).id, other = managers.show(about: atlas)
        other.draft.text = "Not sent yet"
        model.center.keepDraft(of: other)
        await model.center.shutdown()

        let next = place.restart()
        try await next.open(place.store)
        await next.workspace.checkEngines()
        let again = next.fleet.managers.show(about: nil)
        await again.load()
        next.center.desk.recall()
        #expect(next.fleet.orders.isEmpty && next.center.desk.draft.text == "How many projects do I have?")
        #expect(place.words(of: again).last == "This was broken off before the Manager had answered. Say “go on” to let it." && place.words(of: again).count { $0.hasPrefix("This was broken off") } == 1)
        let blank = next.fleet.managers.show(about: atlas)
        #expect(blank.isBlank && blank.draft.text == "Not sent yet" && next.fleet.managers.earlier(about: atlas).isEmpty)
        #expect(await place.say("How many projects do I have?", in: again))
        #expect(next.fleet.managers.whatWasTold(in: again)?.contains("The app was closed before you had answered.") == true)
        await next.center.shutdown()
    }

    // MARK: The way from one page to the other

    @Test("The Manager is one click away from everywhere, and the way back leads where the owner was")
    func navigation() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, managers = model.fleet.managers!, atlas = try #require(place.project("atlas")).id
        let session = managers.show(about: nil)
        #expect(model.openManager == nil && !model.canGoBack)
        model.showManager()
        #expect(model.selection == .manager && model.openManager === session && !model.canGoBack)
        #expect(await place.say(question, in: session))
        // Find looks in the conversation, and a new one begins beside it.
        model.find()
        #expect(session.search.isOpen)
        session.search.close()
        model.newSession()
        let second = try #require(model.openManager)
        #expect(second !== session && second.isBlank && model.openSession == nil)
        model.showManager(about: nil, session.manages?.conversation)
        #expect(model.openManager === session)

        // The plans for goals and tasks are a page behind it.
        model.showsPlans = true
        #expect(model.openManager == nil && model.canGoBack)
        try draw("manager-plans", ManagerView(workspace: model.workspace, center: model.center, back: {}), size: wide)
        model.goBack()
        #expect(model.openManager === session)
        model.showsPlans = true
        model.open(.manager)
        #expect(!model.showsPlans)

        // One project has its own, on a tab.
        model.showManager(about: atlas)
        let own = managers.show(about: atlas)
        #expect(model.place == .project(atlas) && model.projectPart == .manager && model.openManager === own && own !== session)
        try draw("manager-project", ProjectDetailView(model: model, projectID: atlas), size: wide)
        model.moveTab(by: 1)
        #expect(model.projectPart == .overview && model.openManager == nil)
        model.moveTab(by: 1)
        #expect(model.openManager === own)
        model.goBack()
        #expect(model.place == .page(.projects))

        // A notification leads to the conversation that it is about.
        model.open(notified: ManagerCenter.key(atlas))
        #expect(model.openManager === own)
        model.open(notified: ManagerCenter.key(nil))
        #expect(model.openManager === session && model.selection == .manager)
        model.open(notified: "unknown")
        #expect(model.selection == .home)
        // An answer names projects, and each is one click away.
        let names = Set(ManagerAnswer.projects(in: try #require(session.lastAnswer), among: managers.names).map(model.projectName))
        #expect(names == ["harbor", "river-notes"])
        #expect(QuickSwitcher.items(model).contains { $0.title == "Manager" })
        await model.center.shutdown()
    }

    @Test("Its line has the commands that make sense there, and no others")
    func commands() async throws {
        let place = try await place(); defer { place.remove() }
        let model = place.model, managers = model.fleet.managers!, atlas = try #require(place.project("atlas")).id
        var asked = 0
        func all(_ session: LiveSession) -> [AppCommand] { AppCommand.manager(session, model) { asked += 1 } }
        func run(_ text: String, _ session: LiveSession) -> AppCommand.Outcome? { AppCommand.typed(text, in: all(session), taken: []).map { $0.command.perform($0.argument) } }
        func titles(_ name: String, _ session: LiveSession) -> [String] { all(session).first { $0.name == name }?.choices?().map(\.title) ?? [] }
        let first = managers.show(about: nil), names = all(first).map(\.name)
        #expect(Set(names).count == names.count && Set(["new", "resume", "rename", "tool", "plans", "copy", "export", "stop", "project", "later", "usage"]).isSubset(of: names))
        #expect(Set(names).isDisjoint(with: ["plan", "permissions", "all", "init", "memory", "open", "fork", "rewind", "handoff", "diff", "close"]))
        var context = ComposerContext(provider: .claude, settings: SessionSettings(), placeholder: "", isManager: true, change: { _ in }, send: { _ in })
        #expect(AppCommand.settings(context).map(\.name) == ["model", "effort"])
        context.isManager = false
        #expect(AppCommand.settings(context).map(\.name) == ["permissions", "plan", "model", "effort"])

        #expect(run("/rename Tides", first) == .refused("Nothing was said here yet.") && run("/copy", first) == .refused("There is no answer yet."))
        #expect(await place.say(question, in: first))
        #expect(run("/rename Tides", first) == .done && first.title == "Tides" && managers.earlier(about: nil).map(\.title) == ["Tides"])
        #expect(run("/rename", first) == .done && asked == 1)
        // The words after "/new" are said in the new one.
        #expect(run("/new How many projects do I have?", first) == .done)
        let second = try #require(managers.current(about: nil))
        #expect(second !== first)
        #expect(await place.waitUntil { second.lastAnswer == "5 projects." && !second.isWorking })
        #expect(titles("resume", second) == ["Tides"] && titles("tool", second) == ["Claude Code", "Codex"])
        #expect(run("/resume tides", second) == .done && managers.current(about: nil) === first)
        // Another tool knows nothing of it, so it is told in short what was said.
        #expect(run("/tool codex", first) == .done)
        let third = try #require(managers.current(about: nil))
        #expect(third.provider == .codex && model.fleet.settings.manager == .codex && managers.isHeir(third) && model.fleet.thinker == .codex)
        #expect(await place.say("How many projects do I have?", in: third))
        #expect(managers.whatWasTold(in: third)?.contains("the owner: " + question) == true)
        #expect(run("/plans", third) == .done && model.showsPlans)
        let own = managers.show(about: atlas)
        #expect(Set(all(own).map(\.name)).isSuperset(of: ["all", "task", "setup"]) && !all(own).contains { $0.name == "plans" })
        await model.center.shutdown()
    }
}
