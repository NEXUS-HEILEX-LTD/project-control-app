import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What goes on without a click: prompts at their time, sessions that wait for
/// a plan to open again, and projects that the owner has paused.
@Suite("Prompts at their time, limits, and pauses", .timeLimit(.minutes(10)))
@MainActor
struct RoutineCenterTests {
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }

    private func daily(_ prompt: String, _ project: ProjectID?, _ place: WorkPlace = .folder, level: PermissionLevel = .auto, provider: AgentProvider? = nil) -> Schedule {
        var schedule = Schedule(prompt: prompt, project: project, rhythm: .daily, minute: 9 * 60)
        schedule.place = place; schedule.level = level; schedule.provider = provider
        return schedule
    }

    @Test("A prompt runs once at its time, with its own settings, and that is no choice for the next session")
    func onTime() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id
        let schedule = daily("Look at the links", atlas, level: .plan, provider: .codex)
        routines.save(schedule)
        await routines.tick()
        #expect(place.sent.isEmpty && routines[schedule.id]?.lastAt == nil)
        let due = try #require(routines[schedule.id]?.nextAt)
        routines.now = { due.addingTimeInterval(5) }
        await routines.tick()
        let session = try #require(model.center.session(routines[schedule.id]?.session))
        #expect(session.provider == .codex && session.settings.level == .plan && session.folder == place.atlas && session.isByItself && session.isOnOrder)
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.sent == ["Look at the links"] && routines[schedule.id]?.lastAt != nil && routines[schedule.id]?.problem == nil)
        #expect(routines[schedule.id]?.nextAt.map { $0 > due.addingTimeInterval(80_000) } == true)
        // It keeps to the tool's own ID, which it got meanwhile.
        #expect(await place.waitUntil { routines[schedule.id]?.session == session.recordID } && session.nativeID != nil)
        #expect(model.center.choices.tools[place.atlas] == nil && model.center.startSettings(.codex, in: place.atlas).level != .plan)
        await routines.tick()
        #expect(model.center.sessions.count == 1)
        await model.center.shutdown()

        // Neither does it run again after a restart.
        let next = place.restart()
        let later = due.addingTimeInterval(20)
        next.routines.now = { later }
        try await next.open(place.store)
        await next.routines.tick()
        #expect(next.routines[schedule.id]?.lastAt != nil && next.center.sessions.isEmpty && place.sent.count == 1)
        await next.center.shutdown()
    }

    @Test("Whoever winds the clock anew ends only the waiting, and two looks at once do nothing twice")
    func once() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        let first = daily("commit map", atlas, .copy), second = daily("hello", harbor)
        routines.save(first); routines.save(second)
        let due = try #require(first.nextAt).addingTimeInterval(5)
        routines.now = { due }
        async let one: Void = routines.tick(), two: Void = routines.tick()
        _ = await (one, two)
        #expect(await place.waitUntil { model.center.sessions.count == 2 && !model.center.sessions.contains { !isDone($0) } })
        #expect(model.copies.state.copies.count == 1 && place.sent.sorted() == ["commit map", "hello"])
        // By the clock itself, which is wound anew while it works.
        let next = try #require(routines[first.id]?.nextAt).addingTimeInterval(5)
        routines.now = { next }
        routines.wind()
        #expect(await place.waitUntil { routines[first.id]?.lastAt == next })
        #expect(await place.waitUntil { routines.wind(); return place.sent.count == 4 && model.center.sessions.count == 4 && !model.center.sessions.contains { !isDone($0) } })
        #expect(model.copies.state.copies.count == 2 && routines[first.id]?.problem == nil && routines[second.id]?.problem == nil)
        // The app ends, and nothing more begins.
        routines.letGo()
        let last = next.addingTimeInterval(86_400)
        routines.now = { last }
        await routines.tick()
        #expect(place.sent.count == 4)
        await model.center.shutdown()
    }

    @Test("What was missed is told, and runs later only where the owner wants that")
    func missed() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        var late = daily("Late", atlas); late.catchesUp = false
        let made = daily("Made up for", harbor)
        routines.save(late); routines.save(made)
        let due = try #require(late.nextAt)
        routines.now = { due.addingTimeInterval(5 * 3_600) }
        await routines.tick()
        #expect(routines[late.id]?.missedAt == due && routines[late.id]?.problem?.contains("not open") == true && routines[late.id]?.lastAt == nil)
        #expect(routines[made.id]?.lastAt != nil && routines[made.id]?.missedAt == nil)
        #expect(await place.waitUntil { place.sent == ["Made up for"] })
        routines.forgetProblem(late.id)
        #expect(routines[late.id]?.missedAt == nil && routines[late.id]?.problem == nil)
        // Switched off it does nothing, and switched on again it starts anew.
        routines.turn(late.id, on: false)
        let days = due.addingTimeInterval(3 * 86_400 + 60)
        routines.now = { days }
        await routines.tick()
        #expect(routines[late.id]?.lastAt == nil && routines[late.id]?.missedAt == nil)
        routines.turn(late.id, on: true)
        #expect(routines[late.id]?.nextAt.map { $0 > days } == true)
        routines.remove(late.id)
        #expect(routines[late.id] == nil && model.center.choices.schedules.count == 1)
        await model.center.shutdown()
    }

    @Test("It does not begin where it would do harm or wait for nobody, and says why")
    func skipped() async throws {
        let place = try await TestPlace.fleet(trusted: false); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id
        let schedule = daily("hang", atlas)
        routines.save(schedule)
        func next() { let due = routines[schedule.id]!.nextAt!; routines.now = { due.addingTimeInterval(1) } }
        next(); await routines.tick()
        #expect(routines[schedule.id]?.problem?.contains("whether you trust") == true && model.center.sessions.isEmpty && routines[schedule.id]?.missedAt != nil)
        model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        next(); await routines.tick()
        let session = try #require(model.center.session(routines[schedule.id]?.session))
        #expect(await place.waitUntil { session.isWorking && session.nativeID != nil } && routines.isAtWork(routines[schedule.id]!))
        next(); await routines.tick()
        #expect(routines[schedule.id]?.problem == "What it started last was still at work." && model.center.sessions.count == 1)
        session.stop()
        #expect(await place.waitUntil { !session.isBusy })
        routines.pause(atlas)
        next(); await routines.tick()
        #expect(routines[schedule.id]?.problem == "The project was paused." && model.center.sessions.count == 1)
        // The owner's own click counts more, and leaves its times alone.
        let time = routines[schedule.id]?.nextAt
        #expect(await routines.run(schedule.id, isOwners: true))
        #expect(model.center.sessions.count == 2 && routines[schedule.id]?.nextAt == time && routines[schedule.id]?.problem == nil)
        await model.center.shutdown()
    }

    @Test("It can have a branch of its own, and one for all projects goes to the Manager")
    func places() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id
        let own = daily("commit map", atlas, .copy), all = daily("atlas: done; harbor: done", nil)
        routines.save(own); routines.save(all)
        #expect(routines.schedules(of: atlas).map(\.id) == [own.id] && routines.schedules(of: nil).count == 2 && routines.name(all) == "All projects")
        #expect(await routines.run(own.id))
        let copy = try #require(model.copies.state.copies.first), session = try #require(model.center.session(routines[own.id]?.session))
        #expect(session.folder == copy.folder && copy.origin == place.atlas)
        #expect(await place.waitUntil { isDone(session) })
        #expect(FileManager.default.fileExists(atPath: copy.folder + "/map.txt") && !FileManager.default.fileExists(atPath: place.atlas + "/map.txt"))
        #expect(await routines.run(all.id))
        #expect(await place.waitUntil { model.fleet.missions.first?.isOver == true || model.fleet.orders.first?.step == .planned })
        #expect(model.fleet.orders.first != nil || model.fleet.missions.first != nil)
        await model.center.shutdown()
    }

    // MARK: Limits

    @Test("A session whose plan is used up goes on when it opens again, also after a restart", arguments: AgentProvider.allCases)
    func limit(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(tool); defer { place.remove() }
        let model = place.model, routines = model.routines!
        let session = model.center.new(tool, in: place.atlas)
        session.send(text: "used up")
        #expect(await place.waitUntil { routines.rest(of: session) != nil })
        let rest = try #require(routines.rest(of: session))
        #expect(session.resting?.hasPrefix("Goes on at ") == true && rest.session == session.address && rest.at.timeIntervalSinceNow > 3_600 && rest.at.timeIntervalSinceNow < 3_700)
        #expect(model.center.working.isEmpty)
        try draw("limit-page", SessionPage(model: model, session: session))
        await routines.tick()
        #expect(place.sent == ["used up"])
        await model.center.shutdown()
        #expect(model.center.choices.rests == [rest])

        let next = place.restart()
        try await next.open(place.store)
        let again = try #require(next.center.session(rest.id))
        #expect(again.resting?.hasPrefix("Goes on at ") == true && next.routines.rests == [rest])
        next.routines.now = { rest.at.addingTimeInterval(1) }
        await next.routines.tick()
        #expect(await place.waitUntil { place.sent.last == LimitRest.prompt && isDone(again) })
        #expect(next.routines.rests.isEmpty && next.center.choices.rests.isEmpty && again.resting == nil && place.sent.count == 2)
        await next.center.shutdown()
    }

    @Test("It does not go on by itself where the owner has written, stopped it, or does not want that")
    func notThen() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, routines = model.routines!, atlas = try #require(place.project("atlas")).id, center = model.center
        func used() async -> LiveSession {
            let session = center.new(.claude, in: place.atlas)
            session.send(text: "used up")
            _ = await place.waitUntil { session.result?.outcome == .failed && !session.isWorking }
            return session
        }
        let written = await used(), stopped = await used(), closed = await used(), now = await used()
        #expect(routines.rests.count == 4)
        written.send(text: "hello")
        #expect(routines.rest(of: written) == nil && written.resting == nil)
        stopped.stop()
        #expect(routines.rest(of: stopped) == nil && stopped.resting == nil)
        model.close(closed)
        #expect(model.closing === closed && routines.rest(of: closed) != nil)
        model.closeNow(closed)
        #expect(routines.rests.map(\.id) == [now.recordID])
        #expect(await place.waitUntil { isDone(written) })
        routines.goOnNow(now)
        #expect(await place.waitUntil { isDone(now) } && routines.rests.isEmpty && place.sent.filter { $0 == LimitRest.prompt }.count == 1)
        center.setUp(atlas) { $0.goesOn = false }
        let left = await used()
        #expect(routines.rests.isEmpty && left.resting == nil)
        await center.shutdown()
    }

    // MARK: Pauses

    @Test("A paused project stops, nothing begins there by itself, and it goes on when the owner says so")
    func pause() async throws {
        let place = try await TestPlace.fleet(more: ["quarry"]); defer { place.remove() }
        let model = place.model, routines = model.routines!, center = model.center, atlas = try #require(place.project("atlas")).id
        let session = center.new(.claude, in: place.atlas)
        session.send(text: "hang")
        #expect(await place.waitUntil { session.canStop && session.nativeID != nil })
        routines.pause(atlas)
        #expect(await place.waitUntil { !session.isWorking } && center.isPaused(atlas))
        let order = try await place.plan("all: done")
        #expect(order.plan?.work.contains { $0.name == "atlas" } == false && order.plan?.work.contains { $0.name == "quarry" } == true)
        #expect(order.plan?.left.contains { $0.name == "atlas" && $0.reason == "You have paused it" } == true)
        model.fleet.drop(order.id)
        // What the owner writes themselves still goes out.
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        routines.resume(atlas)
        #expect(!center.isPaused(atlas) && center.choices.contexts.isEmpty)
        await center.shutdown()
    }

    @Test("macOS tells about a project what the owner wants to hear")
    func telling() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, sessions = model.sessions, atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        #expect(sessions.isTold(of: atlas, isNeeded: false) && sessions.isTold(of: nil, isNeeded: false))
        model.center.setUp(atlas) { $0.notices = .needsMe }
        #expect(!sessions.isTold(of: atlas, isNeeded: false) && sessions.isTold(of: atlas, isNeeded: true) && sessions.isTold(of: harbor, isNeeded: false))
        model.center.setUp(atlas) { $0.notices = .nothing }
        #expect(!sessions.isTold(of: atlas, isNeeded: true) && sessions.isTold(of: harbor, isNeeded: true))
        await model.center.shutdown()
    }

    @Test("What the owner sets up for a project counts for its next session, also for one that got ready before")
    func setUp() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")).id, desk = center.desk(for: atlas)
        desk.offer([place.atlas]); desk.draft.text = "half a thought"; desk.keepWarm()
        let first = try #require(desk.warm)
        center.setUp(atlas) { $0.instructions = "Use tabs"; $0.tool = .codex; $0.start(.codex, with: SessionSettings(level: .plan)) }
        #expect(desk.warm !== first && center.preferredTool(in: place.atlas) == .codex && center.preferredTool(in: place.root.appendingPathComponent("harbor").path) == .claude)
        #expect(center.startSettings(.codex, in: place.atlas).level == .plan && center.startSettings(.codex, in: place.root.path).level != .plan)
        let session = center.new(.codex, in: place.atlas)
        #expect(session.settings.level == .plan)
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.heard("in").contains { $0["params"]["developerInstructions"].stringValue?.contains("Use tabs") == true })
        await center.shutdown()
    }
}
