import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// How a project is set up, how far its sessions are, and what they propose to
/// do next.
@Suite("A project's setup, its overview, and what comes next", .timeLimit(.minutes(10)))
@MainActor
struct SetupTests {
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }

    @discardableResult
    private func say(_ text: String, _ place: TestPlace, in name: String = "atlas", with tool: AgentProvider = .claude, title: String? = nil) async throws -> LiveSession {
        let session = place.model.center.new(tool, in: place.root.appendingPathComponent(name).path, title: title)
        session.send(text: text)
        try #require(await place.waitUntil { isDone(session) })
        return session
    }

    // MARK: What comes next

    @Test("Sessions propose what to do next, and nothing of it begins without the owner", arguments: AgentProvider.allCases)
    func next(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(tool); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, atlas = try #require(place.project("atlas")).id
        let first = try await say("say: Done.\nNEXT: Write the tests.\n2. NEXT: Fix the links.", place, with: tool)
        #expect(talks.steps(of: atlas).map(\.text) == ["Write the tests.", "Fix the links."] && talks.steps(from: first).count == 2 && center.sessions.count == 1)
        // The same words are proposed once, and the newest answer stands first.
        try await say("say: NEXT: write the TESTS.\nNEXT: Name the colours.", place, with: tool)
        #expect(talks.steps(of: atlas).map(\.text) == ["Name the colours.", "Write the tests.", "Fix the links."])
        talks.keepAsTask(step: talks.steps(of: atlas)[2].id)
        #expect(model.workspace.planning.tasks.map(\.title) == ["Fix the links."] && talks.steps(of: atlas).count == 2)
        talks.drop(step: talks.steps(of: atlas)[0].id)
        let session = try #require(await talks.begin(step: talks.steps(of: atlas)[0].id))
        #expect(session.folder == place.atlas && session.provider == tool && talks.steps(of: atlas).isEmpty)
        #expect(await place.waitUntil { isDone(session) && place.sent.last == "Write the tests." })
        center.setUp(atlas) { $0.takesSteps = false }
        try await say("say: NEXT: Nobody hears this.", place, with: tool)
        #expect(talks.steps.isEmpty)
        center.setUp(atlas) { $0.takesSteps = true }
        try await say("say: NEXT: Stays.", place, with: tool)
        await center.shutdown()

        let again = place.restart()
        try await again.open(place.store)
        #expect(again.talks.steps(of: atlas).map(\.text) == ["Stays."])
        await again.center.shutdown()
    }

    @Test("A session looks at the project when the owner asks, and all it proposes can start at once, each on a branch of its own")
    func suggest() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, atlas = try #require(place.project("atlas")).id
        // Also where sessions may propose nothing by themselves.
        center.setUp(atlas) { $0.takesSteps = false; $0.start(.claude, with: SessionSettings(model: nil, effort: nil, level: .auto)) }
        let looker = try #require(talks.suggest(in: atlas))
        #expect(looker.settings.level == .ask && talks.suggest(in: atlas) === looker && talks.looker(at: atlas) === looker)
        #expect(await place.waitUntil { talks.steps(of: atlas).count == 2 } && talks.looker(at: atlas) == nil)
        #expect(talks.steps(of: atlas).map(\.text) == ["Write tests for the map reader.", "Check every link in the guide. This is worth doing every Monday."])
        #expect(center.choices.settings[AgentProvider.claude.rawValue] == nil && center.choices.tools[place.atlas] == nil)
        await talks.beginAll(of: atlas)
        #expect(talks.steps.isEmpty && model.copies.state.copies.count == 2 && center.sessions.count == 3 && talks.stepProblems.isEmpty)
        #expect(await place.waitUntil { center.sessions.allSatisfy { isDone($0) } })
        // Without access nothing is lost.
        try await say("say: NEXT: One more.", place)
        center.setUp(atlas) { $0.takesSteps = true }
        try await say("say: NEXT: One more.", place)
        await model.workspace.setEngineAccess(false)
        #expect(await talks.begin(step: try #require(talks.steps.first).id) == nil && talks.steps.count == 1 && talks.suggest(in: atlas) == nil)
        await center.shutdown()
    }

    // MARK: The overview

    @Test("A project's page puts each session where it stands, and the owner's word moves it")
    func groups() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")).id
        func group(_ session: LiveSession) -> WorkStage? {
            model.sessions.today.projects.first { $0.id == atlas }?.sessions.first { $0.id == session.recordID }.map { model.group(of: $0) }
        }
        let quiet = try await say("hello", place), branch = try await model.copies.start("commit map", in: place.atlas, with: .claude), busy = center.new(.claude, in: place.atlas)
        busy.send(text: "hang")
        #expect(await place.waitUntil { group(quiet) == .idle && group(branch) == .review && group(busy) == .working })
        let record = try #require(model.sessions.today.projects.first { $0.id == atlas }?.sessions.first { $0.id == quiet.recordID })
        model.mark(record, isResolved: true)
        #expect(group(quiet) == .resolved)
        model.mark(record, isResolved: false)
        #expect(group(quiet) == .idle)
        model.mark(record, isResolved: true)
        // Something new happens there, and it is no longer over.
        try await Task.sleep(for: .milliseconds(1_300))
        quiet.send(text: "hello again")
        #expect(await place.waitUntil { isDone(quiet) && group(quiet) == .idle })
        let used = center.new(.claude, in: place.atlas)
        used.send(text: "used up")
        #expect(await place.waitUntil { model.routines.rest(of: used) != nil && group(used) == .working })
        busy.stop()
        #expect(await place.waitUntil { group(busy) == .idle })
        // What is taken into the project's branch is over.
        let copy = try #require(model.copies.state.copies.first)
        #expect(await place.waitUntil { !center.sessions.contains { $0.isWorking } })
        model.copies.sign(as: GitAuthor(name: "Ada", email: "ada@example.invalid"))
        #expect(await model.copies.takeIn(copy.id, "Add a map", asOne: true), "\(String(describing: model.copies.sight(copy.id).problem))")
        #expect(await place.waitUntil { group(branch) == .resolved })
        await center.shutdown()
    }

    // MARK: What they use

    @Test("What each session has used is counted, and so is the Manager of a project", arguments: AgentProvider.allCases)
    func usage(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(tool); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")).id
        let session = try await say("hello", place, with: tool, title: "Draw the map"), one = tool == .claude ? 120 : 1_000
        #expect(session.use?.total == one && model.uses(of: atlas).map(\.counted.use.total) == [one] && model.uses(of: atlas).first?.id == session.recordID)
        session.send(text: "hello again")
        #expect(await place.waitUntil { isDone(session) && model.uses(of: atlas).first?.counted.use.total == 2 * one })
        let copy = try #require(center.copy(session))
        copy.send(text: "hello")
        #expect(await place.waitUntil { isDone(copy) && copy.use?.total == one })
        model.fleet.change { $0.managerModels = [tool.rawValue: "fixture-model"] }
        model.fleet.give("map: done", about: atlas)
        #expect(await place.waitUntil { model.fleet.orders.first?.step == .planned })
        if tool == .claude {
            #expect(place.heard("planned").map { $0["model"].stringValue } == ["fixture-model"])
            #expect(center.choices.uses[CountedUse.manager(of: atlas)]?.use == SessionUse(total: 1_040, cached: 700, written: 40) && model.uses(of: atlas).first?.counted.title == "The Manager")
        }
        #expect(model.uses(of: try #require(place.project("harbor")).id).isEmpty)
        await center.shutdown()

        let again = place.restart()
        try await again.open(place.store)
        let old = again.center.open(AgentSessionRecord(provider: tool, nativeID: try #require(session.nativeID), title: "Draw the map", folder: place.atlas, activity: .past))
        #expect(old.use?.total == 2 * one)
        for text in ["hello once more", "and again"] { old.send(text: text); #expect(await place.waitUntil { isDone(old) && old.prompts.last == text }) }
        #expect(again.uses(of: atlas).contains { $0.id == old.recordID && $0.counted.use.total > 2 * one })
        await again.center.shutdown()
    }

    @Test("The Mac stays awake for a session that the owner started, if they want that")
    func awake() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let center = place.model.center, fleet = place.model.fleet!, busy = center.new(.claude, in: place.atlas)
        busy.send(text: "hang")
        #expect(await place.waitUntil { busy.nativeID != nil && busy.isWorking })
        fleet.stayAwake()
        #expect(!fleet.isAwake)
        center.update { $0.keepsAwake = true }
        fleet.stayAwake()
        #expect(fleet.isAwake)
        busy.stop()
        #expect(await place.waitUntil { !fleet.isAwake })
        await center.shutdown()
    }

    // MARK: Commands

    @Test("What a project is set up with can be typed")
    func commands() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")).id
        func run(_ text: String, taken: Set<String> = []) -> AppCommand.Outcome? {
            AppCommand.typed(text, in: AppCommand.place(.project(atlas), model, folder: place.atlas, project: atlas, tool: .claude), taken: taken).map { $0.command.perform($0.argument) }
        }
        #expect(run("/remember The build needs Node 22.") == .told("Every new session of atlas gets this.") && center.context(of: atlas).kept.map(\.text) == ["The build needs Node 22."])
        #expect(run("/setup") == .done && model.place == .project(atlas) && model.projectPart == .setup)
        #expect(run("/later Look at the links") == .done && model.routines.editing?.prompt == "Look at the links" && model.routines.editing?.project == atlas && model.routines.schedules.isEmpty)
        // A command that the tool has itself counts.
        #expect(run("/schedule x", taken: ["schedule"]) == nil && run("/schedule x") == .done && model.routines.editing?.prompt == "x")
        model.routines.editing = nil
        #expect(run("/pause") == .told("atlas is paused. /pause lets it go on.") && center.isPaused(atlas))
        #expect(run("/pause") == .told("atlas goes on.") && !center.isPaused(atlas))
        #expect(run("/suggest") == .done && model.projectPart == .overview && model.talks.looker(at: atlas) != nil)
        #expect(await place.waitUntil { model.talks.steps(of: atlas).count == 2 })
        let home = AppCommand.place(nil, model, folder: nil, project: nil, tool: .claude).map(\.name)
        #expect(home.contains("later") && !home.contains("setup") && !home.contains("pause"))
        await center.shutdown()
    }

    // MARK: The pages

    @Test("The setup, the overview, the questions, and the scheduled prompts can be read")
    func drawn() async throws {
        let place = try await TestPlace.fleet(more: ["quarry"]); defer { place.remove() }
        let model = place.model, center = model.center, talks = model.talks!, routines = model.routines!
        let atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        try draw("setup-empty", ProjectSetup(model: model, project: atlas), size: CGSize(width: 900, height: 1_900))
        center.setUp(atlas) {
            $0.instructions = "Write short, plain sentences in all texts.\nEvery change to the map reader needs a test.\nNever touch the folder `old`."
            $0.add("The build needs Node 22."); $0.add("The guide is written in British English.", from: "Fix the guide")
            $0.add("The map tiles come from a server that allows 10 requests a second.", from: "Read the tiles", isProposed: true)
            $0.friends = [harbor.rawValue]; $0.tool = .claude; $0.place = .copy; $0.start(.claude, with: SessionSettings(model: nil, effort: nil, level: .auto))
            $0.add(folder: "/x/shared/map data")
        }
        var links = Schedule(prompt: "Check every link in the guide and repair the broken ones.", project: atlas, rhythm: .weekly(2), minute: 9 * 60)
        links.place = .copy
        var report = Schedule(prompt: "Write a short report about what changed since the last one, and put it into the folder reports.", project: atlas, rhythm: .weekdays, minute: 17 * 60 + 30)
        report.provider = .codex; report.isOn = false
        routines.save(links); routines.save(report)
        routines.save(Schedule(prompt: "Bring all projects up to date with their main branch.", project: nil, rhythm: .daily, minute: 8 * 60))
        let due = try #require(links.nextAt)
        var missed = links; missed.catchesUp = false
        routines.save(missed)
        routines.now = { due.addingTimeInterval(5 * 3_600) }
        // Only this one: the others have no time before it that counts.
        routines.turn(report.id, on: false)
        for schedule in routines.schedules where schedule.project == nil { routines.turn(schedule.id, on: false) }
        await routines.tick()
        #expect(routines[links.id]?.problem != nil)
        try draw("setup", ProjectSetup(model: model, project: atlas), size: CGSize(width: 900, height: 2_100))
        try draw("setup-narrow", ProjectSetup(model: model, project: atlas), size: CGSize(width: 560, height: 900))

        try await say("hello", place, title: "Draw the coast lines"); try await say("say: Done.\nNEXT: Write tests for the map reader, above all for tiles that are missing.\nNEXT: Check every link in the guide.", place, title: "Read the tiles")
        let branch = try await model.copies.start("commit map", in: place.atlas, with: .codex, title: "Add a map of the harbour")
        #expect(await place.waitUntil { isDone(branch) && model.copies.state.copies.first.map(model.copies.hasOpenWork) == true })
        let asker = try await say("say: I need something first.\nASK harbor: Which port does the service use, and may I change it?\nASK the lighthouse: Who are you?", place, title: "Connect to the service")
        let busy = center.new(.claude, in: place.atlas, title: "Sort the settings")
        busy.send(text: "hang")
        #expect(await place.waitUntil { busy.canStop && busy.nativeID != nil })
        for record in model.sessions.today.projects.first(where: { $0.id == atlas })?.sessions.filter({ $0.title == "Draw the coast lines" }) ?? [] { model.mark(record, isResolved: true) }
        let project = try #require(place.project("atlas")).project
        try draw("overview", ProjectPage(model: model, project: project), size: CGSize(width: 1_060, height: 1_900))
        try draw("overview-narrow", ProjectPage(model: model, project: project), size: CGSize(width: 620, height: 1_300))
        try draw("home-asks", HomeView(model: model), size: CGSize(width: 1_000, height: 1_300))
        try draw("session-asks", SessionPage(model: model, session: asker), size: CGSize(width: 860, height: 760))
        let talk = try #require(talks.waiting().first { $0.to == harbor })
        await talks.allow(talk.id)
        let tiles = try #require(center.sessions.first { $0.title == "Read the tiles" })
        try draw("session-steps", SessionPage(model: model, session: tiles), size: CGSize(width: 860, height: 700))
        try draw("tasks-scheduled", WorkView(model: model), size: CGSize(width: 1_000, height: 900))
        try draw("schedule-new", ScheduleSheet(model: model, schedule: routines.draft(for: atlas)), size: CGSize(width: 560, height: 620))
        var cloud = links; cloud.place = .cloud
        try draw("schedule-cloud", ScheduleSheet(model: model, schedule: cloud), size: CGSize(width: 560, height: 620))
        try draw("schedule-all", ScheduleSheet(model: model, schedule: Schedule(prompt: "Bring all projects up to date.", project: nil, rhythm: .once, minute: 0, startsAt: Date().addingTimeInterval(-60))), size: CGSize(width: 560, height: 620))
        for (index, session) in center.sessions.enumerated() where session.nativeID != nil {
            let used = [4_210_000, 1_380_000, 642_000, 96_000, 12_000][index % 5]
            center.update { $0.count(CountedUse(SessionUse(total: used, cached: used * 8 / 10, written: used / 50), provider: session.provider, project: atlas, title: session.title), of: session.recordID) }
        }
        center.update { $0.count(CountedUse(SessionUse(total: 310_000, cached: 200_000, written: 4_000), provider: .claude, project: atlas, title: "The Manager"), of: CountedUse.manager(of: atlas)) }
        try draw("setup-usage", ProjectUsage(model: model, project: atlas).padding(24), size: CGSize(width: 768, height: 420))
        try draw("setup-usage-narrow", ProjectUsage(model: model, project: atlas).padding(24), size: CGSize(width: 520, height: 420))
        try draw("settings", WorkspaceSettingsView(model: model), size: CGSize(width: 900, height: 2_600))
        routines.pause(atlas)
        try draw("overview-paused", ProjectPage(model: model, project: project), size: CGSize(width: 1_060, height: 900))
        await center.shutdown()
    }
}
