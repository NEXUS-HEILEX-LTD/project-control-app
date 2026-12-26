import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// "Connect" is the first thing an owner presses. It must never look as if
/// nothing happened.
@MainActor @Suite("Connecting both tools", .serialized)
struct ConnectTests {
    @Test("The place to write is there before the lists are, and the page says what was found")
    func connects() async throws {
        let place = try await TestPlace(.lists); defer { place.remove() }
        let sessions = place.model.sessions, center = place.model.center
        await place.model.addApprovedRoots([place.root])
        // Tools that take their time.
        let engine = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RuntimeFixtures/coding-engine.py")
        let slow = place.folder.appendingPathComponent("slow")
        try Data("#!/bin/sh\nsleep 1\nexec '\(engine.path)' \"$@\"\n".utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        place.executable = slow.path

        let work = Task { await sessions.connect() }
        #expect(await place.waitUntil(.seconds(5)) { center.isOn })
        #expect(sessions.isConnecting && sessions.greeting == nil && sessions.catalog.sources.isEmpty)
        // A second click changes nothing.
        await sessions.connect()
        #expect(sessions.isConnecting)
        await work.value
        #expect(!sessions.isConnecting && sessions.isEnabled && place.model.workspace.error == nil)
        #expect(sessions.greeting?.hasPrefix("Connected. Found 1 Claude Code session and 1 Codex session.") == true)
    }

    @Test("What cannot be saved is said on the page, and nothing is switched on")
    func failure() async throws {
        let place = try await TestPlace(.lists); defer { place.remove() }
        let sessions = place.model.sessions
        place.model.workspace.persist = { _, _ in false }
        await sessions.connect()
        #expect(!place.model.center.isOn && !sessions.isEnabled && !sessions.isConnecting && sessions.greeting == nil)
        #expect(place.model.workspace.error != nil)
    }

    @Test("Without projects the prompt goes to the repository worked in last, and never moves while it is written")
    func offers() async throws {
        let place = try await TestPlace(.lists); defer { place.remove() }
        let model = place.model, desk = model.center.desk, notes = place.folder.appendingPathComponent("notes").path
        let harbor = place.root.appendingPathComponent("harbor").path
        #expect(ProjectFolders.start(model).isEmpty)
        await model.sessions.connect()
        func session(_ folder: String, _ minutes: Double) -> AgentSessionRecord {
            AgentSessionRecord(provider: .claude, nativeID: UUID().uuidString.lowercased(), title: "", folder: folder, activity: .past,
                lastActivityAt: Date().addingTimeInterval(-minutes * 60))
        }
        model.sessions.show(AgentSessionCatalog(sessions: [session(harbor, 30), session(notes, 1), session(place.atlas, 10), session("/gone", 2)],
            sources: [.claude: AgentSessionSourceState(status: .ok, checkedAt: Date(), sessionCount: 4)]))
        #expect(ProjectFolders.loose(model) == [notes, place.atlas, harbor])
        desk.offer(ProjectFolders.start(model))
        #expect(desk.folders == [place.atlas])

        desk.offer([harbor])
        #expect(desk.folders == [harbor])
        desk.draft.text = "Tidy up"
        desk.offer([place.atlas])
        #expect(desk.folders == [harbor])
        desk.draft.text = ""
        desk.choose(folders: [place.atlas]); desk.offer([harbor])
        #expect(desk.folders == [place.atlas])
    }
}
