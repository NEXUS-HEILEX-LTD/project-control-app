import Foundation
import Testing
@testable import ProjectControlCore

@Suite("What the owner chose for working in both tools")
struct CommandStateTests {
    @Test("Nothing is trusted or allowed until the owner says so, and full access is never carried over")
    func defaults() {
        var state = CommandState()
        #expect(state.trustedFolders.isEmpty && !state.allowsFullAccess)
        #expect(state.startSettings(.claude) == SessionSettings(level: .ask))
        state.allowsFullAccess = true
        state.remember(SessionSettings(model: "big", effort: "high", level: .full), for: .claude, folder: "/code/atlas")
        #expect(state.startSettings(.claude) == SessionSettings(model: "big", effort: "high", level: .ask))
        #expect(state.startSettings(.codex) == SessionSettings())
        state.remember(SessionSettings(level: .plan), for: .codex, folder: "/code/atlas")
        #expect(state.startSettings(.codex).level == .plan && state.tools["/code/atlas"] == .codex)
    }

    @Test("Drafts, pins, and tasks are kept within limits, and an empty draft is none")
    func limits() {
        var state = CommandState()
        state.keepDraft("Fix the map", for: "claude:a"); state.keepDraft(" \n", for: "claude:b")
        #expect(state.drafts == ["claude:a": "Fix the map"])
        state.keepDraft("", for: "claude:a")
        #expect(state.drafts.isEmpty)
        for index in 0...CommandState.maximumDrafts { state.keepDraft("text", for: "claude:\(index)") }
        #expect(state.drafts.count == CommandState.maximumDrafts)
        state.keepDraft(String(repeating: "x", count: CommandState.maximumDraftBytes * 2), for: "claude:0")
        #expect((state.drafts["claude:0"]?.utf8.count ?? 0) <= CommandState.maximumDraftBytes + 200)

        state.setPinned("codex:1", true); state.setPinned("codex:2", true); state.setPinned("codex:1", true)
        #expect(state.pinned == ["codex:2", "codex:1"])
        let sessions = ["3", "1", "2"].map { AgentSessionRecord(provider: .codex, nativeID: $0, title: $0, folder: "/a", activity: .past) }
        #expect(state.pinnedFirst(sessions).map(\.nativeID) == ["2", "1", "3"] && CommandState().pinnedFirst(sessions) == sessions)
        state.setPinned("codex:2", false)
        #expect(state.pinned == ["codex:1"])
        state.link("claude:a", to: "task"); state.link("claude:b", to: "task"); state.link("claude:a", to: nil)
        #expect(state.tasks == ["claude:b": "task"])
    }

    @Test("Projects can be pinned, hidden, and named; a project is never pinned and hidden at once")
    func projects() {
        let atlas = ProjectID("atlas"), harbor = ProjectID("harbor")
        var state = CommandState()
        state.setPinned(atlas, true); state.setPinned(harbor, true); state.setPinned(atlas, true)
        #expect(state.pinnedProjects == ["harbor", "atlas"])
        state.setHidden(harbor, true)
        #expect(state.pinnedProjects == ["atlas"] && state.hiddenProjects == ["harbor"])
        state.setPinned(harbor, true)
        #expect(state.pinnedProjects == ["atlas", "harbor"] && state.hiddenProjects.isEmpty)
        state.setPinned(atlas, false); state.setHidden(harbor, false)
        #expect(state.pinnedProjects == ["harbor"] && state.hiddenProjects.isEmpty)

        state.rename(atlas, to: " Maps \n")
        #expect(state.projectNames == ["atlas": "Maps"])
        // Nothing in a name stays hidden, and none is endless.
        state.rename(harbor, to: "Port\u{202E}" + String(repeating: "x", count: 200))
        #expect(state.projectNames["harbor"]?.hasPrefix("Port\\u{202E}x") == true && state.projectNames["harbor"]?.count == CommandState.maximumNameCharacters)
        state.rename(atlas, to: ""); state.rename(harbor, to: "  ")
        #expect(state.projectNames.isEmpty)
    }

    @Test("It is stored with the workspace, and older checkpoints read as nothing chosen")
    func persistence() throws {
        var workspace = PersonalWorkspaceState()
        #expect(workspace.command == CommandState())
        workspace.command = CommandState(trustedFolders: ["/code/atlas"], allowsFullAccess: true, settings: ["claude": SessionSettings(model: "big", level: .edit)],
            tools: ["/code/atlas": .claude], drafts: ["claude:a": "text", CommandState.startPage: "more"], pinned: ["claude:a"], tasks: ["claude:a": "task"],
            models: ["codex": [SessionModelChoice(id: "m", name: "M", efforts: ["low"], isDefault: true)]],
            pinnedProjects: ["atlas"], hiddenProjects: ["harbor"], projectNames: ["atlas": "Maps"])
        let stored = try JSONEncoder().encode(workspace)
        #expect(try JSONDecoder().decode(PersonalWorkspaceState.self, from: stored) == workspace)
        #expect(try JSONDecoder().decode(CommandState.self, from: Data("{}".utf8)) == CommandState())

        // A checkpoint of the first version, with what only it knew.
        var old = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
        old["commandCenter"] = nil; old["workspacesAwaitingReview"] = ["/code/atlas": "run"]
        let upgraded = try JSONDecoder().decode(PersonalWorkspaceState.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(upgraded.command == CommandState())
    }

    @Test("A restored checkpoint brings no consent back: full access is off, and only folders trusted now stay trusted")
    func restore() {
        var older = DurableApplicationState()
        older.workspaceState.preferences.engineAccessEnabled = true
        older.workspaceState.command = CommandState(trustedFolders: ["/code/atlas", "/code/given-up"], allowsFullAccess: true, drafts: ["claude:a": "text"])
        older.workspaceState.command.cloud = CloudState(agreed: ["claude", "codex"], maySendRepository: true)
        older.workspaceState.command.fleet.settings = Mission.Settings(rounds: 4, startsAtOnce: true)
        older.workspaceState.command.fleet.keep([ManagerConversation(provider: .claude, session: "talk", title: "Tide tables")])
        var current = DurableApplicationState()
        current.workspaceState.command.trustedFolders = ["/code/atlas", "/code/newer"]
        let restored = older.preparedForRestore(replacing: current).workspaceState
        #expect(!restored.preferences.engineAccessEnabled && !restored.command.allowsFullAccess)
        #expect(restored.command.trustedFolders == ["/code/atlas"] && restored.command.drafts == ["claude:a": "text"])
        #expect(!restored.command.cloud.hasAgreed(to: .claude) && !restored.command.cloud.hasAgreed(to: .codex) && !restored.command.cloud.maySendRepository)
        #expect(restored.command.fleet.settings == Mission.Settings(rounds: 4) && restored.command.fleet.conversations.map(\.title) == ["Tide tables"])
        // Nothing is known about now, for example on another Mac.
        #expect(older.preparedForRestore(replacing: nil).workspaceState.command.trustedFolders.isEmpty)
    }

    @Test("Nothing goes on by itself after a restore that did so when the backup was made")
    func restoreOfWhatGoesOn() throws {
        func copy(_ id: String, _ root: String, _ title: String) -> WorkCopy {
            var copy = WorkCopy(id: id, origin: "/code/atlas", root: root, folder: root, branch: "work/" + id, startBranch: "main", startCommit: "a", title: title, provider: .claude)
            var request = PullRequest(repository: CloudRepository(remote: "https://github.com/example/atlas.git")!, number: 7, title: title, base: "main", branch: "work/" + id)
            request.repairs = true
            copy.request = request
            return copy
        }
        let asker = SessionAddress(provider: .claude, nativeID: "one", folder: "/code/atlas", title: "Asks")
        var then = CommandState()
        var atlas = ProjectContext()
        atlas.instructions = "Write tests."; atlas.keepsNotes = true; atlas.friends = ["harbor"]; atlas.add("Ports are fixed.")
        atlas.add(folder: "/code/shared"); atlas.add(folder: "/code/given-up")
        then.contexts = ["atlas": atlas]
        then.schedules = [Schedule(prompt: "Look for broken links", project: nil, rhythm: .daily, minute: 540)]
        then.rests = [LimitRest(asker, opensAt: Date())]
        then.talks = [ProjectTalk(from: ProjectID("atlas"), to: ProjectID("harbor"), name: "harbor", asker: asker, text: "Which port?")]
        then.copies = CopyState(copies: [copy("old", "/copies/old", "As it was"), copy("gone", "/copies/gone", "Not known now")], author: GitAuthor(name: "Bob", email: "bob@example.com"), repairs: true)

        var now = CommandState(), paused = ProjectContext(), shared = ProjectContext()
        paused.isPaused = true; shared.add(folder: "/code/shared"); shared.isPaused = true
        now.contexts = ["atlas": shared, "quay": paused]
        now.copies = CopyState(copies: [copy("new", "/copies/new", "Made since"), copy("old", "/copies/old", "As it is")], author: GitAuthor(name: "Ada", email: "ada@example.com"))

        var older = DurableApplicationState(), current = DurableApplicationState()
        older.workspaceState.command = then; current.workspaceState.command = now
        let restored = older.preparedForRestore(replacing: current).workspaceState.command
        #expect(restored.schedules.map(\.prompt) == ["Look for broken links"] && !restored.schedules.contains { $0.isOn })
        #expect(restored.rests.isEmpty && restored.talks.isEmpty)
        let context = try #require(restored.contexts["atlas"])
        #expect(context.instructions == "Write tests." && context.kept.map(\.text) == ["Ports are fixed."])
        #expect(!context.keepsNotes && context.friends.isEmpty && context.folders == ["/code/shared"] && context.isPaused)
        #expect(restored.contexts["quay"]?.isPaused == true)
        // The branches and folders are those that lie on this Mac now.
        #expect(restored.copies.copies.map(\.title) == ["Made since", "As it is", "Not known now"] && restored.copies.author?.name == "Ada")
        #expect(!restored.copies.copies.contains { $0.request?.repairs != false } && !restored.copies.repairs)

        let elsewhere = older.preparedForRestore(replacing: nil).workspaceState.command
        #expect(elsewhere.contexts["atlas"]?.folders == [] && elsewhere.copies.copies.count == 2 && elsewhere.copies.author?.name == "Bob")
    }
}
