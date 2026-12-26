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
        var current = DurableApplicationState()
        current.workspaceState.command.trustedFolders = ["/code/atlas", "/code/newer"]
        let restored = older.preparedForRestore(replacing: current).workspaceState
        #expect(!restored.preferences.engineAccessEnabled && !restored.command.allowsFullAccess)
        #expect(restored.command.trustedFolders == ["/code/atlas"] && restored.command.drafts == ["claude:a": "text"])
        #expect(!restored.command.cloud.hasAgreed(to: .claude) && !restored.command.cloud.hasAgreed(to: .codex) && !restored.command.cloud.maySendRepository)
        #expect(restored.command.fleet.settings == Mission.Settings(rounds: 4))
        // Nothing is known about now, for example on another Mac.
        #expect(older.preparedForRestore(replacing: nil).workspaceState.command.trustedFolders.isEmpty)
    }
}
