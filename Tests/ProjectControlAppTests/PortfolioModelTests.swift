import Foundation
import Testing
@testable import ProjectControlApp
import ProjectControlCore

/// Runs the app's real model on an encrypted in-memory store, real Git
/// folders, and stand-ins for both tools. No window, Keychain, or real engine.
@Suite("The portfolio keeps itself current", .serialized)
@MainActor
struct PortfolioModelTests {
    @Test("Projects show their branch and changes without a click, and only changes are stored")
    func repositoriesRefresh() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        let model = setup.model
        #expect(model.selection == .home)
        await model.addApprovedRoots([setup.root])
        #expect(model.sessions.today.projects.map(\.project.displayName).sorted() == ["atlas", "harbor"])
        let atlas = try #require(model.projects.first { $0.displayName == "atlas" })
        func item() -> ProjectToday? { model.sessions.today.projects.first { $0.id == atlas.id } }
        #expect(item()?.repositories.first?.branch == "main")
        #expect(item()?.repositories.first?.activity.lastCommit?.subject == "fixture")
        #expect(item()?.uncommittedFiles == 0)
        #expect(try setup.store.observations(projectID: atlas.id).count == 1)

        // Nothing changed: the page is fresh and the database does not grow.
        let readAt = model.repositoriesReadAt
        await model.refreshRepositories()
        #expect(model.repositoriesReadAt != readAt)
        #expect(try setup.store.observations(projectID: atlas.id).count == 1)

        try Data("draft".utf8).write(to: setup.root.appendingPathComponent("atlas/notes.txt"))
        await model.refreshRepositories()
        #expect(item()?.uncommittedFiles == 1)
        #expect(try setup.store.observations(projectID: atlas.id).count == 2)

        // A new repository appears by itself.
        try await setup.repository("lantern")
        await model.refreshRepositories()
        #expect(model.projects.count == 3)

        // Adding a folder keeps the ones already there.
        let second = setup.folder.appendingPathComponent("more", isDirectory: true)
        try await setup.repository("tidepool", in: second)
        await model.addApprovedRoots([second])
        #expect(model.approvedRoots.count == 2 && model.projects.count == 4)
        #expect(model.scanError == nil)
        #expect(model.ownerAttentionItems.isEmpty)

        // Removing a folder takes its projects off the list.
        model.removeDiscoveryRoot(second)
        #expect(model.sessions.today.projects.count == 3)
        #expect(!model.sessions.today.projects.contains { $0.project.displayName == "tidepool" })
    }

    @Test("A folder that disappears is named; the others keep updating, and new ones can still be added")
    func missingFolder() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        let model = setup.model
        let disk = setup.folder.appendingPathComponent("disk", isDirectory: true), away = setup.folder.appendingPathComponent("away")
        try await setup.repository("tidepool", in: disk)
        await model.addApprovedRoots([setup.root, disk])
        #expect(model.projects.count == 3 && model.repositoryProblem == nil)
        func item(_ name: String) -> ProjectToday? { model.sessions.today.projects.first { $0.project.displayName == name } }

        try FileManager.default.moveItem(at: disk, to: away)
        try Data("draft".utf8).write(to: setup.root.appendingPathComponent("atlas/notes.txt"))
        await model.refreshRepositories()
        #expect(item("atlas")?.uncommittedFiles == 1, "The other folder is still read")
        #expect(model.repositoryProblem?.hasPrefix("“disk” could not be found") == true)
        #expect(item("tidepool")?.repositories.first?.branch == "main", "Its last known values stay")
        #expect(model.projects.first { $0.displayName == "tidepool" }?.presence != .absent)

        let second = setup.folder.appendingPathComponent("more", isDirectory: true)
        try await setup.repository("lantern", in: second)
        await model.addApprovedRoots([second])
        #expect(item("lantern")?.repositories.first?.branch == "main")
        #expect(model.approvedRoots.count == 3 && model.scanError == model.repositoryProblem && model.scanError != nil)

        let last = setup.newModel()
        try await last.open(setup.store)
        await last.refreshRepositories()
        #expect(last.repositoryProblem != nil)
        last.removeDiscoveryRoot(disk)
        #expect(last.repositoryProblem == nil && last.approvedRoots.count == 2)
        // Put it back for the rest of this test.
        await last.addApprovedRoots([disk])
        #expect(last.approvedRoots.count == 3)

        // After a restart nothing is known about it yet, which is not the same
        // as a project without Git.
        let next = setup.newModel()
        try await next.open(setup.store)
        let unread = try #require(next.sessions.today.projects.first { $0.project.displayName == "tidepool" })
        #expect(unread.repositories.isEmpty && unread.hasUnreadRepository)

        try FileManager.default.moveItem(at: away, to: disk)
        await model.refreshRepositories()
        #expect(model.repositoryProblem == nil && model.scanError == nil)
        #expect(model.sessions.today.projects.count == 4)
    }

    @Test("A repository that stops answering keeps its last values and says why")
    func unreadableRepository() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        let model = setup.model
        await model.addApprovedRoots([setup.root])
        try Data("gitdir: /somewhere/else\n".utf8).write(to: setup.root.appendingPathComponent("broken-marker"))
        let git = setup.root.appendingPathComponent("atlas/.git")
        try FileManager.default.removeItem(at: git)
        try FileManager.default.moveItem(at: setup.root.appendingPathComponent("broken-marker"), to: git)
        await model.refreshRepositories()
        let atlas = try #require(model.sessions.today.projects.first { $0.project.displayName == "atlas" })
        #expect(atlas.repositories.first?.failure == .outsideApprovedRoots)
        #expect(atlas.repositories.first?.branch == "main")
        #expect(RepositoryText.problem(atlas)?.hasPrefix("Could not be read: its Git data lies outside") == true)
    }

    @Test("Sessions appear after one choice, land on their project, and can be placed by hand")
    func sessions() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        let model = setup.model, sessions = model.sessions
        await model.addApprovedRoots([setup.root])
        await sessions.refresh()
        #expect(sessions.catalog.sessions.isEmpty, "No tool may be asked before the owner turns the list on")

        await sessions.setEnabled(true)
        #expect(sessions.today.working.map(\.title) == ["Fixture session"])
        let working = try #require(sessions.today.working.first)
        let atlas = try #require(model.projects.first { $0.displayName == "atlas" })
        let harbor = try #require(model.projects.first { $0.displayName == "harbor" })
        #expect(sessions.project(for: working) == atlas.id)
        #expect(sessions.today.projects.first?.id == atlas.id)
        #expect(sessions.catalog.sessions.count == 2)
        #expect(model.workspace.state.auditLog?.last?.action == "Session list turned on")

        sessions.assign([working], to: harbor.id)
        #expect(sessions.today.projects.first { $0.id == harbor.id }?.sessions.map(\.id) == [working.id])
        sessions.assign([working], to: nil)
        #expect(sessions.project(for: working) == atlas.id)
        sessions.hide([working])
        #expect(sessions.today.working.isEmpty)
        sessions.showHidden()
        #expect(sessions.today.working.count == 1)

        // Titles come from prompts and must never reach the database.
        let stored = try #require(try setup.store.applicationState())
        #expect(stored.workspaceState.sessions.isEnabled)
        #expect(!String(decoding: try JSONEncoder().encode(stored), as: UTF8.self).contains("Fixture session"))

        await sessions.setEnabled(false)
        #expect(sessions.catalog.sessions.isEmpty && sessions.today.working.isEmpty)
        await model.stopAutomaticRefresh()
    }

    @Test("A folder without Git becomes a project, gathers its sessions, and can be removed")
    func plainFolder() async throws {
        let setup = try await TestPlace(claudeFolder: "notes")
        defer { setup.remove() }
        let model = setup.model
        let notes = setup.folder.appendingPathComponent("notes", isDirectory: true)
        await model.addApprovedRoots([setup.root])
        await model.sessions.setEnabled(true)
        let session = try #require(model.sessions.today.unplaced.first { $0.provider == .claude })
        #expect(session.folder == notes.path)
        #expect(SortSessionsView.canBecomeProject(notes.path, roots: model.approvedRoots))
        #expect(!SortSessionsView.canBecomeProject(setup.root.path, roots: model.approvedRoots))
        #expect(!SortSessionsView.canBecomeProject(FileManager.default.homeDirectoryForCurrentUser.path, roots: []))
        #expect(!SortSessionsView.canBecomeProject("/", roots: []))

        await model.setTrackedFolder(notes.path, tracked: true)
        let project = try #require(model.sessions.today.projects.first { $0.project.displayName == "notes" })
        // The stand-in for Codex runs in the same folder.
        #expect(Set(project.sessions.map(\.provider)) == [.claude, .codex])
        #expect(project.sessions.contains { $0.id == session.id })
        #expect(project.repositories.isEmpty)
        // A plan can be kept for it like for any other project.
        model.workspace.change([.upsertTask(PlanningTask(projectID: project.id, title: "Sort the notes", status: .todo))])
        #expect(model.workspace.error == nil)

        await model.setTrackedFolder(notes.path, tracked: false)
        #expect(!model.sessions.today.projects.contains { $0.project.displayName == "notes" })
        #expect(model.sessions.today.unplaced.contains { $0.id == session.id }, "Its sessions stay visible")
        #expect(model.workspace.planning.tasks.count == 1, "Its plan is kept")
        await model.setTrackedFolder(notes.path, tracked: true)
        #expect(model.sessions.today.projects.first { $0.id == project.id }?.openTasks.map(\.title) == ["Sort the notes"])
        await model.stopAutomaticRefresh()
    }

    @Test("A repository outside the chosen folders becomes a project from a session that ran in it")
    func outsideRepository() async throws {
        let setup = try await TestPlace(claudeFolder: "elsewhere/lantern/Sources")
        defer { setup.remove() }
        let model = setup.model, elsewhere = setup.folder.appendingPathComponent("elsewhere", isDirectory: true)
        try await setup.repository("lantern", in: elsewhere)
        let lantern = elsewhere.appendingPathComponent("lantern")
        try FileManager.default.createDirectory(at: lantern.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        await model.addApprovedRoots([setup.root])
        await model.sessions.setEnabled(true)
        let session = try #require(model.sessions.today.unplaced.first { $0.provider == .claude })
        #expect(PortfolioModel.repositoryRoot(of: session.folder) == lantern.path)
        #expect(PortfolioModel.repositoryRoot(of: setup.folder.appendingPathComponent("notes").path) == nil)
        #expect(PortfolioModel.repositoryRoot(of: "/") == nil)

        await model.makeProject(of: session.folder)
        let project = try #require(model.sessions.today.projects.first { $0.project.displayName == "lantern" })
        #expect(project.repositories.first?.branch == "main")
        #expect(model.sessions.project(for: session) == project.id)
        #expect(model.approvedRoots.count == 2 && (model.workspace.state.trackedFolders ?? []).isEmpty)
        await model.stopAutomaticRefresh()
    }

    @Test("Manager conversations, which run in the app's own folder, are not listed as sessions")
    func planningFolder() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        let sessions = setup.model.sessions
        await sessions.setEnabled(true)
        let shown = sessions.today.working.count + sessions.today.unplaced.count
        var catalog = sessions.catalog
        catalog.sessions.append(AgentSessionRecord(provider: .codex, nativeID: "thread-planning", title: "Plan", folder: setup.model.workspace.planningFolder.path,
            activity: .working, isOpen: true))
        sessions.show(catalog)
        #expect(sessions.today.working.count + sessions.today.unplaced.count == shown)
        #expect(!sessions.today.working.contains { $0.nativeID == "thread-planning" })
        await setup.model.stopAutomaticRefresh()
    }

    @Test("Everything shown on the page is there again after a restart")
    func restart() async throws {
        let setup = try await TestPlace()
        defer { setup.remove() }
        await setup.model.addApprovedRoots([setup.root])
        await setup.model.sessions.setEnabled(true)
        let working = try #require(setup.model.sessions.today.working.first)
        let harbor = try #require(setup.model.projects.first { $0.displayName == "harbor" })
        setup.model.sessions.assign([working], to: harbor.id)
        await setup.model.stopAutomaticRefresh()

        let next = setup.newModel()
        try await next.open(setup.store)
        #expect(next.sessions.isEnabled && next.approvedRoots == setup.model.approvedRoots)
        #expect(next.sessions.today.projects.count == 2)
        await next.sessions.refresh()
        await next.refreshRepositories()
        #expect(next.sessions.project(for: working) == harbor.id)
        #expect(next.sessions.today.projects.allSatisfy { $0.repositories.first?.branch == "main" })
        await next.stopAutomaticRefresh()
    }
}
