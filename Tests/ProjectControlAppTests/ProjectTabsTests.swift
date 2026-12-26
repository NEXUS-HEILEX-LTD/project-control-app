import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// The line of tabs above a project, and the command line below it.
@MainActor @Suite("The tabs of a project", .serialized)
struct ProjectTabsTests {
    /// Two projects, both trusted, and sessions the tools have listed.
    private func work(_ sessions: [AgentSessionRecord] = []) async throws -> TestPlace {
        let place = try await TestPlace(.sessions)
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        place.model.workspace.updateSessions { $0.isEnabled = true }
        place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        list(sessions, in: place)
        return place
    }
    private func list(_ sessions: [AgentSessionRecord], in place: TestPlace) {
        place.model.sessions.show(AgentSessionCatalog(sessions: sessions, sources: [.claude: AgentSessionSourceState(status: .ok, checkedAt: Date(), sessionCount: sessions.count)]))
    }
    /// The end of a turn and rest are two reports.
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }
    private func record(_ title: String, _ folder: String, _ activity: AgentSessionActivity, startedHoursAgo hours: Double) -> AgentSessionRecord {
        AgentSessionRecord(provider: .codex, nativeID: "thread-" + title, title: title, folder: folder, activity: activity, startedAt: Date().addingTimeInterval(-hours * 3_600),
            lastActivityAt: Date().addingTimeInterval(-60), isOpen: activity != .past)
    }

    @Test("A tab is there for what goes on and for what was opened, in the order it began, and never changes its place")
    func membership() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, atlas = try #require(place.project("atlas")?.id)
        func titles() -> [String] { model.tabs(in: .project(atlas)).map(\.title) }
        let old = record("Old", place.atlas, .past, startedHoursAgo: 50)
        list([record("Tiles", place.atlas, .working, startedHoursAgo: 2), old, record("Elsewhere", place.root.appendingPathComponent("harbor").path, .working, startedHoursAgo: 1)], in: place)
        #expect(titles() == ["Tiles"])
        // Opened from the list, an old one stands where it began.
        model.sessions.open(old)
        #expect(titles() == ["Old", "Tiles"] && model.place == .project(atlas))
        #expect(model.tabs(in: .project(atlas)).map(\.closes) == [true, false])

        // A new one comes last, and is no tab any more once nothing came of it.
        model.newSession(.claude, in: place.atlas)
        #expect(titles() == ["Old", "Tiles", "New session"])
        model.show(atlas)
        #expect(titles() == ["Old", "Tiles"])
        model.newSession(.claude, in: place.atlas)
        let session = try #require(model.openSession)
        session.draft.text = "Later"
        model.show(atlas)
        #expect(titles() == ["Old", "Tiles", "New session"])
        // Begun after it, but sent before it.
        let next = model.center.new(.codex, in: place.atlas, title: "Next")
        next.send(text: "hello")
        #expect(await place.waitUntil { isDone(next) })
        #expect(titles() == ["Old", "Tiles", "New session", "Next"])

        // The tool gives it an ID of its own; the tab stays the one it was.
        session.draft.text = "hello"; session.send()
        #expect(await place.waitUntil { session.nativeID != nil && isDone(session) })
        #expect(titles() == ["Old", "Tiles", "hello", "Next"])
        let tab = try #require(model.tabs(in: .project(atlas)).first { $0.title == "hello" })
        #expect(tab.id == session.id && tab.activity == .finished)
        // Looked at, it is no news any more, and stays at hand.
        model.open(tab); model.sessions.markAllSeen()
        #expect(model.openSession === session && model.tabs(in: .project(atlas)).first { $0.id == tab.id }?.activity == .past)
        await model.center.shutdown()
    }

    @Test("One key goes through the tabs and the project's page, and around at the ends")
    func moving() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, atlas = try #require(place.project("atlas")?.id), notes = place.folder.appendingPathComponent("notes").path
        list([record("One", place.atlas, .working, startedHoursAgo: 2), record("Two", place.atlas, .finished, startedHoursAgo: 1),
              record("Loose", notes, .working, startedHoursAgo: 4), record("Other", notes, .working, startedHoursAgo: 3)], in: place)
        // On a page that belongs to no project there is nothing to go through.
        model.moveTab(by: 1)
        #expect(model.openSession == nil && model.place == .page(.home))
        model.show(atlas)
        var seen: [String] = []
        for _ in 0..<5 { model.moveTab(by: 1); seen.append(model.openSession?.title ?? "\(model.projectPart)") }
        #expect(seen == ["manager", "One", "Two", "overview", "manager"] && model.place == .project(atlas))
        model.moveTab(by: -1); model.moveTab(by: -1)
        #expect(model.openSession?.title == "Two")
        // A folder outside every project has its sessions, and no page.
        model.sessions.open(record("Loose", notes, .working, startedHoursAgo: 4))
        #expect(model.place == .folder(notes))
        model.moveTab(by: 1)
        #expect(model.openSession?.title == "Other")
        model.moveTab(by: 1)
        #expect(model.openSession?.title == "Loose")
        await model.center.shutdown()
    }

    @Test("Closing a tab goes to the project's page, and one that still works is asked about first")
    func closing() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, atlas = try #require(place.project("atlas")?.id)
        let quiet = model.center.new(.claude, in: place.atlas), busy = model.center.new(.codex, in: place.atlas)
        quiet.send(text: "hello"); busy.send(text: "hang")
        #expect(await place.waitUntil { isDone(quiet) && busy.phase.isWorking })
        model.show(quiet)
        model.close(quiet)
        #expect(model.closing == nil && model.openSession == nil && model.place == .project(atlas))
        #expect(await place.waitUntil { !model.center.sessions.contains { $0 === quiet } })
        // It stays in the list, as every session that is closed here.
        model.show(busy)
        model.close(busy)
        #expect(model.closing === busy && model.openSession === busy && busy.phase.isWorking)
        model.closeNow(busy)
        #expect(await place.waitUntil { model.center.sessions.isEmpty })
        #expect(model.place == .project(atlas))
        await model.center.shutdown()
    }

    @Test("A project opens where it was left, and its page shows the records only when asked")
    func whereItWasLeft() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, atlas = try #require(place.project("atlas")?.id), harbor = try #require(place.project("harbor")?.id)
        let session = model.center.new(.claude, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        model.show(session); model.sessions.markAllSeen()
        model.show(harbor)
        let list = ProjectList(model.sessions.today)
        model.go(to: .project(atlas), in: list)
        #expect(model.openSession === session)
        // Leaving it for the project's page is a choice as well.
        model.show(atlas, .evidence)
        #expect(model.openSession == nil && model.projectPart == .evidence)
        model.go(to: .project(harbor), in: list); model.go(to: .project(atlas), in: list)
        #expect(model.openSession == nil && model.projectPart == .overview && model.place == .project(atlas))
        model.goBack()
        #expect(model.place == .page(.projects) && !model.canGoBack)
        await model.center.shutdown()
    }

    @Test("Until something is sent the other tool can have it, with what is written")
    func otherTool() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model
        model.newSession(.claude, in: place.atlas)
        let first = try #require(model.openSession)
        first.draft.text = "Tidy up"
        model.replace(first, with: .codex)
        let second = try #require(model.openSession)
        #expect(second !== first && second.provider == .codex && second.draft.text == "Tidy up" && first.draft.isEmpty)
        #expect(await place.waitUntil { model.center.sessions.count == 1 })
        second.draft.text = "hello"; second.send()
        #expect(await place.waitUntil { isDone(second) })
        model.replace(second, with: .claude)
        #expect(model.openSession === second)
        await model.center.shutdown()
    }

    @Test("Each project has a command line of its own, and what is written there waits for the owner")
    func desks() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, atlas = try #require(place.project("atlas")?.id), harbor = try #require(place.project("harbor")?.id)
        let here = center.desk(for: atlas), there = center.desk(for: harbor)
        #expect(here === center.desk(for: atlas) && here !== there && center.desk !== here)
        for desk in [here, there, center.desk] { desk.recall() }
        here.offer([place.atlas]); here.draft.text = "For atlas"; there.draft.text = "For harbor"
        await center.shutdown()
        let next = place.newModel()
        try await next.open(place.store)
        for desk in [next.center.desk(for: atlas), next.center.desk(for: harbor), next.center.desk] { desk.recall() }
        #expect(next.center.desk(for: atlas).draft.text == "For atlas" && next.center.desk(for: harbor).draft.text == "For harbor" && next.center.desk.draft.isEmpty)
        await next.center.shutdown()
    }
}
