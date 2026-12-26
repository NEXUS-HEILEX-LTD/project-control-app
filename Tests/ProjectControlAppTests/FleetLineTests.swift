import AppKit
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What the owner says to all projects from Home, sees there, and answers.
@Suite("The line that speaks to all projects")
@MainActor
struct FleetLineTests {
    @Test("Home's line speaks to all projects until the owner chooses some, and what they chose stays")
    func line() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, center = model.center, desk = center.desk, fleet = model.fleet!
        #expect(desk.isForAll && !center.desk(for: place.project("atlas")?.id).isForAll)
        desk.offer([place.atlas])
        desk.draft.text = "How many projects do I have?"
        desk.keepWarm()
        #expect(desk.warm == nil, "The Manager needs no session that is kept ready")
        #expect(desk.send().isEmpty && desk.draft.isEmpty && fleet.orders.map(\.command) == ["How many projects do I have?"])
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        // A picture says nothing by itself, and stays where it is.
        desk.draft.pictures = [.init(type: "image/png", data: Data([1]))]
        #expect(desk.send().isEmpty && desk.draft.pictures.count == 1 && fleet.orders.count == 1)
        desk.draft.pictures = []
        // A command for the shell runs in one project, and never in all.
        #expect(desk.draft.beginShell() && !desk.isForAll)
        desk.draft.endShell()
        #expect(desk.isForAll)

        desk.choose(folders: [place.atlas])
        #expect(!desk.isForAll)
        desk.draft.text = "hello"
        let started = desk.send()
        #expect(started.count == 1 && started[0].part == nil && fleet.orders.count == 1)
        #expect(await place.waitUntil { started[0].result?.outcome == .finished })
        await center.shutdown()

        let next = place.newModel()
        try await next.open(place.store)
        #expect(next.sessions.today.projects.count == 2 && !next.center.desk.isForAll)
        next.center.desk.chooseAll()
        #expect(next.center.desk.isForAll)
    }

    @Test("With one project there is nothing to divide")
    func single() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        await place.model.addApprovedRoots([URL(fileURLWithPath: place.atlas)])
        await place.model.workspace.setEngineAccess(true)
        #expect(place.model.sessions.today.projects.count == 1 && !place.model.center.desk.isForAll)
        await place.model.center.shutdown()
    }

    @Test("\"/all\" says it to all projects from every page, and \"/login\" there signs in to a tool")
    func typed() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, atlas = try #require(place.project("atlas")).id, fleet = model.fleet!, desk = model.center.desk
        func run(_ text: String) -> AppCommand.Outcome? {
            let all = AppCommand.place(.project(atlas), model, folder: place.atlas, project: atlas, tool: .claude)
            return AppCommand.typed(text, in: all, taken: []).map { $0.command.perform($0.argument) }
        }
        desk.choose(folders: [place.atlas])
        model.show(atlas)
        // Without words it only goes to the line.
        #expect(run("/all") == .done && model.selection == .home && desk.isForAll && fleet.orders.isEmpty)
        model.show(atlas)
        #expect(run("/all How many are there?") == .done && model.selection == .home && fleet.orders.map(\.command) == ["How many are there?"])
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        desk.draft.text = "/login"
        #expect(desk.send().isEmpty && desk.draft.isEmpty && fleet.orders.count == 1 && model.center.signIn?.provider == .claude)
        await model.center.shutdown()
    }

    @Test("A command that has not begun can be taken back into the line, before what is written there")
    func rewrite() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let fleet = place.model.fleet!, desk = place.model.center.desk
        desk.draft.text = "hang"; desk.draft.pictures = [.init(type: "image/png", data: Data([1]))]
        _ = desk.send()
        #expect(await place.waitUntil { !place.heard("asked").isEmpty })
        #expect(fleet.orders.first?.pictures.count == 1 && desk.draft.isEmpty)
        desk.draft.text = "Something else"
        desk.choose(folders: [place.atlas])
        fleet.rewrite(try #require(fleet.orders.first).id)
        #expect(fleet.orders.isEmpty && desk.isForAll && desk.draft.text == "hang\n\nSomething else" && desk.draft.pictures.count == 1)
        await place.model.center.shutdown()
    }

    @Test("A project that the Manager left out can be taken in, and is told the same")
    func include() async throws {
        let place = try await TestPlace.fleet(trusted: false, more: ["lantern", "quarry"], released: ["lantern", "quarry"]); defer { place.remove() }
        let fleet = place.model.fleet!, center = place.model.center
        center.update { $0.hiddenProjects = [place.project("quarry")!.id.rawValue] }
        let order = try await place.plan("done"), plan = try #require(order.plan)
        #expect(Set(plan.left.map { "\($0.name): \($0.reason)" }) == ["lantern: It has v1.0", "quarry: You have hidden it"])
        fleet.include(try #require(plan.left.first { $0.name == "lantern" }).project, in: order.id)
        #expect(fleet[order: order.id]?.plan?.work.map(\.name).last == "lantern" && fleet[order: order.id]?.plan?.left.map(\.name) == ["quarry"])
        // It is asked about like the others.
        #expect(await place.waitUntil { fleet[order: order.id]?.unknownFolders.count == 3 })
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(place.part("lantern")?.state == .done && place.sent.contains { $0.hasPrefix("done\n\nMy command to all my projects: “done”") && $0.contains("Finish it.") })
        await center.shutdown()
    }

    @Test("A command can stop what runs here, and says of the rest that it cannot")
    func stops() async throws {
        let place = try await TestPlace.fleet(released: ["atlas", "harbor"]); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, center = model.center
        let own = center.new(.codex, in: place.atlas)
        own.send(text: "hang")
        #expect(await place.waitUntil { own.phase.isWorking && own.nativeID != nil })
        place.environment["FIXTURE_ELSEWHERE"] = """
        [{"sessionId": "0b000000-0000-4000-8000-00000000000b", "name": "In a terminal", "cwd": "\(place.root.path)/harbor", "status": "busy", "kind": "interactive", "startedAt": \(Int(Date().timeIntervalSince1970 * 1_000))}]
        """
        model.workspace.updateSessions { $0.isEnabled = true }
        await model.sessions.refresh(askedByOwner: true)
        #expect(place.project("harbor")?.sessions.map(\.title) == ["In a terminal"])
        let order = try await place.plan("stop"), plan = try #require(order.plan)
        #expect(!plan.isAnswer && plan.work.isEmpty && plan.stop.map(\.id) == [own.recordID] && plan.answer.contains("“In a terminal” runs outside Project Control"))
        #expect(own.isWorking, "Nothing stops before the owner says so")
        fleet.start(order.id)
        #expect(await place.waitUntil { !own.isWorking })
        #expect(own.result?.outcome == .stopped && fleet.missions.isEmpty && fleet.orders.isEmpty)
        await center.shutdown()
    }

    @Test("What a session asks is answered on Home, left, or skipped, and is still known after a restart", arguments: AgentProvider.allCases)
    func asking(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider, more: ["quarry"]); defer { place.remove() }
        let model = place.model, fleet = model.fleet!
        fleet.start(try await place.plan("atlas: ask, done; harbor: ask; quarry: ask").id)
        #expect(await place.waitUntil { fleet.missions[0].isOver && !model.center.sessions.contains(where: \.isWorking) })
        #expect(model.sessions.today.needsAnswer.count == 3 && model.sessions.today.needsAnswer.allSatisfy { $0.waitingFor == "which licence?" })
        #expect(model.center.sessions.allSatisfy { $0.needsOwner && !$0.hasRequest })
        // It goes on without an answer.
        fleet.goOn(try #require(place.session("atlas")))
        #expect(await place.waitUntil { place.part("atlas")?.state == .done })
        // The owner leaves one, and it is off the list but not forgotten.
        let harbor = try #require(place.session("harbor"))
        fleet.leave(harbor)
        #expect(harbor.asking == nil && harbor.activity == .finished && place.part("harbor")?.state == .stopped && place.part("harbor")?.words == "which licence?")
        #expect(model.sessions.today.needsAnswer.map(\.title) == ["Finish quarry"] && model.sessions.today.news.isEmpty)
        #expect(fleet.missions[0].summary == "1 needs you, 1 is done, 1 was stopped")
        let native = try #require(place.part("quarry")?.session)
        await model.center.shutdown()

        let next = place.restart()
        try await next.open(place.store)
        let session = next.center.open(AgentSessionRecord(provider: provider, nativeID: native, title: "Finish quarry", folder: place.root.appendingPathComponent("quarry").path, activity: .past))
        #expect(session.part != nil && session.asking == "which licence?")
        // Everything ends when the command does.
        next.fleet.close(next.fleet.missions[0].id)
        #expect(session.asking == nil && next.fleet.shown.isEmpty && next.fleet.missions[0].count(.stopped) == 2)
        await next.center.shutdown()
    }

    @Test("Where the sessions only plan, each plan waits for the owner", arguments: AgentProvider.allCases)
    func plans(provider: AgentProvider) async throws {
        let place = try await TestPlace.fleet(provider); defer { place.remove() }
        let model = place.model, fleet = model.fleet!
        fleet.change { $0.level = .plan }
        fleet.start(try await place.plan("atlas: plan; harbor: done").id)
        #expect(await place.waitUntil { place.part("harbor")?.state == .done && place.session("atlas")?.needsOwner == true })
        let session = try #require(place.session("atlas"))
        #expect(session.settings.level == .plan && model.sessions.today.needsAnswer.map(\.title) == ["Finish atlas"])
        if provider == .codex {
            #expect(session.openPlan == "1. Do it" && session.asking == "Its plan waits for you" && place.part("atlas")?.state == .needsOwner)
            session.startPlan(.auto)
            #expect(place.part("atlas")?.state == .working && session.openPlan == nil && session.settings.level == .auto)
        } else {
            #expect(session.openPlan == nil && session.requests.count == 1 && place.part("atlas")?.state == .working)
            session.answer(try #require(session.requests.first), .allow)
        }
        #expect(await place.waitUntil { !session.isWorking && place.part("atlas")?.isOpen == false })
        await model.center.shutdown()
    }

    /// Lays a page out as a window would, and says how much of it is drawn.
    private func draws(_ view: some View, width: CGFloat = 1_000) async -> Int {
        let size = NSRect(x: 40_000, y: 40_000, width: width, height: 900)
        let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true; window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentViewController = NSHostingController(rootView: view.frame(width: width, height: 900))
        window.setFrame(size, display: true); window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
        try? await Task.sleep(for: .milliseconds(120))
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let data = picture.bitmapData, picture.samplesPerPixel >= 3 else { return 0 }
        // One for each point, whatever the screen makes of a point.
        let step = max(1, picture.pixelsHigh / 900)
        return stride(from: 0, to: picture.pixelsHigh, by: step).reduce(0) { count, y in
            count + stride(from: 0, to: picture.pixelsWide, by: step).count { data[y * picture.bytesPerRow + $0 * picture.samplesPerPixel] < 110 }
        }
    }

    @Test("Every step of a command is drawn: the thinking, the plan, the work, what it asks, and its end")
    func pages() async throws {
        let place = try await TestPlace.fleet(trusted: false, more: (1...12).map { "project-\($0)" } + ["lantern"], released: ["lantern"]); defer { place.remove() }
        let model = place.model, fleet = model.fleet!, center = model.center
        fleet.give("hang")
        #expect(await draws(HomeView(model: model)) > 1_000)
        fleet.drop(fleet.orders[0].id)
        fleet.give("garbage")
        #expect(await place.waitUntil { fleet.orders.first?.step != .thinking })
        #expect(await draws(HomeView(model: model)) > 1_000)
        fleet.drop(fleet.orders[0].id)
        let order = try await place.plan("atlas: hang; harbor: ask; project-1: go on, hang; project-2: fail; project-3: permission")
        for width in [700.0, 1_100] { #expect(await draws(HomeView(model: model), width: width) > 1_000) }
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions[0].count(.done) == 9 && fleet.missions[0].count(.needsOwner) == 1 && place.session("project-3")?.hasRequest == true && place.part("project-2")?.notBefore != nil })
        for width in [700.0, 1_100] { #expect(await draws(HomeView(model: model), width: width) > 1_000) }
        #expect(await draws(SessionPage(model: model, session: try #require(place.session("harbor")))) > 1_000)
        fleet.pause(fleet.missions[0].id)
        #expect(await draws(HomeView(model: model)) > 1_000)
        fleet.stop(fleet.missions[0].id)
        // Who stopped it all is asked nothing more, and hears no old news.
        #expect(await place.waitUntil { !center.sessions.contains(where: \.isWorking) && model.sessions.today.needsAnswer.isEmpty && model.sessions.today.news.isEmpty })
        #expect(fleet.missions[0].count(.stopped) == 5)
        #expect(await draws(HomeView(model: model)) > 1_000)
        await center.shutdown()
    }

    @Test("How one project of a command stands is said in a few words, and when it goes on comes first")
    func words() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var item = Mission.Item(project: ProjectID("atlas"), name: "atlas", folder: "/code/atlas", provider: .claude, title: "Finish it", prompt: "x")
        func said(_ isPaused: Bool = false) -> String { PartLook.words(item, nil, isPaused: isPaused, now: now) }
        #expect(said() == "Waits for its turn" && said(true) == "Has not begun")
        item.hold = "Waits until another one is done"
        #expect(said() == "Waits until another one is done")
        item.hold = nil; item.session = "s"; item.words = "Overloaded"; item.notBefore = now.addingTimeInterval(20)
        #expect(said() == "Goes on in a moment. Overloaded" && said(true) == "Paused")
        item.notBefore = now.addingTimeInterval(7_200)
        #expect(said() == "Goes on at \(TimeText.time(now.addingTimeInterval(7_200))). Overloaded")
        item.state = .done; item.words = "ready"
        #expect(said() == "Ready" && PartLook(item, nil) == .done)
        item.state = .stopped; item.words = "which licence?"
        #expect(said() == "Left: which licence?" && PartLook(item, nil) == .stopped)
        item.words = ""
        #expect(said() == "Stopped")
    }
}
