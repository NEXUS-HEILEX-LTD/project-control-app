import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// The Manager's conversations and the choice that lets the app run the tools,
/// with a stand-in for both (Tests/RuntimeFixtures/coding-engine.py).
@Suite("The Manager, and what the owner turned on", .serialized)
@MainActor
struct WorkspaceModelTests {
    @Test("Neither tool runs until the owner says so, and both decisions are on record")
    func optIn() async throws {
        let place = try await ManagerPlace(isOn: false); defer { place.remove() }
        let workspace = place.workspace
        #expect(!workspace.engineAccessEnabled && workspace.readiness.isEmpty)
        workspace.newPlan(projectID: place.project, provider: .codex)
        #expect(workspace.runtime.conversations.isEmpty)
        #expect(workspace.error == "Project Control may not run Codex or Claude Code yet. Turn it on in Settings.")

        await workspace.setEngineAccess(true)
        #expect(workspace.readiness[.codex]?.authenticated == true && workspace.readiness[.claude]?.authenticated == true)
        #expect(workspace.state.auditLog?.last?.action == "Working in Codex and Claude Code turned on")
        let plan = try place.plan(.codex)
        // It runs in a folder of the app's own, so no project's files or
        // instructions reach it.
        #expect(workspace.runtime.conversations.map(\.workspacePath) == [workspace.planningFolder.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.planningFolder.path).isEmpty)

        await workspace.setEngineAccess(false)
        #expect(workspace.state.auditLog?.last?.action == "Working in Codex and Claude Code turned off")
        #expect(workspace.readiness.isEmpty)
        #expect(await !workspace.send("More", conversationID: plan, model: nil))
        await workspace.shutdown()
    }

    @Test("The Manager's answer is a proposal, and nothing changes until the owner takes it over", arguments: AgentProvider.allCases)
    func proposal(provider: AgentProvider) async throws {
        let place = try await ManagerPlace(); defer { place.remove() }
        let workspace = place.workspace, plan = try place.plan(provider)
        #expect(await workspace.send("What is next?", conversationID: plan, model: nil))
        #expect(workspace.runtime.conversations.first?.title == "What is next?")
        #expect(await place.waitUntil { place.status(plan) == .succeeded })
        let proposal = try #require(workspace.planning.proposals.first)
        #expect(proposal.conversationID == plan && workspace.planning.tasks.isEmpty)
        workspace.applyProposal(proposal, selectedIDs: Set(proposal.changes.map(\.id)))
        #expect(workspace.planning.tasks.map(\.title) == ["Review proposed priorities"])
        await workspace.shutdown()
    }

    @Test("Questions are answered one after another, and each conversation takes one at a time")
    func oneAfterAnother() async throws {
        let place = try await ManagerPlace(); defer { place.remove() }
        let workspace = place.workspace, first = try place.plan(.codex), second = try place.plan(.claude)
        #expect(await workspace.send("hang", conversationID: first, model: nil))
        #expect(await place.waitUntil { place.status(first) == .running })
        #expect(await workspace.send("What is next?", conversationID: second, model: nil))
        #expect(place.status(second) == .queued)
        #expect(await !workspace.send("again", conversationID: first, model: nil))
        #expect(workspace.error == "The Manager is still working on your last question. Stop it, or wait for the answer.")

        await workspace.interrupt(conversationID: first)
        #expect(await place.waitUntil { place.status(first) == .interrupted && place.status(second) == .succeeded })
        await workspace.shutdown()
    }

    @Test("A question that waits can be taken back before it begins")
    func takenBack() async throws {
        let place = try await ManagerPlace(); defer { place.remove() }
        let workspace = place.workspace, first = try place.plan(.codex), second = try place.plan(.claude)
        #expect(await workspace.send("hang", conversationID: first, model: nil))
        #expect(await place.waitUntil { place.status(first) == .running })
        #expect(await workspace.send("What is next?", conversationID: second, model: nil))
        await workspace.interrupt(conversationID: second)
        #expect(place.status(second) == .interrupted && place.status(first) == .running)
        #expect(workspace.runtime.runs.last { $0.conversationID == second }?.result == "Stopped before it began.")
        await workspace.interrupt(conversationID: first)
        #expect(await place.waitUntil { place.status(first) == .interrupted })
        await workspace.shutdown()
    }

    @Test("A tool that breaks down says why, and the next question starts it again")
    func breakdown() async throws {
        let place = try await ManagerPlace(); defer { place.remove() }
        let workspace = place.workspace, plan = try place.plan(.codex)
        #expect(await workspace.send("crash", conversationID: plan, model: nil))
        #expect(await place.waitUntil { place.status(plan) == .unknown })
        #expect(workspace.runtime.runs.last?.result?.contains("The fixture was told to crash") == true)
        #expect(await workspace.send("What is next?", conversationID: plan, model: nil))
        #expect(await place.waitUntil { place.status(plan) == .succeeded })
        await workspace.shutdown()
    }

    @Test("The tools cannot be turned off under a working Manager")
    func notUnderway() async throws {
        let place = try await ManagerPlace(); defer { place.remove() }
        let workspace = place.workspace, plan = try place.plan(.codex)
        #expect(await workspace.send("hang", conversationID: plan, model: nil))
        #expect(await place.waitUntil { place.status(plan) == .running })
        await workspace.setEngineAccess(false)
        #expect(workspace.engineAccessEnabled)
        #expect(workspace.error == "The Manager is working on an answer. Stop it, or wait for it, before turning this off.")
        await workspace.interrupt(conversationID: plan)
        #expect(await place.waitUntil { place.status(plan) == .interrupted })
        await workspace.setEngineAccess(false)
        #expect(!workspace.engineAccessEnabled)
        await workspace.shutdown()
    }

    @Test("An answer that was cut off when the app closed is not taken for one")
    func relaunch() {
        let workspace = WorkspaceModel()
        let plan = RuntimeConversation(title: "Plan", provider: .codex, workspacePath: "/planning", mode: .planning)
        var state = PersonalWorkspaceState()
        state.runtime = RuntimeState(conversations: [plan], runs: [RuntimeRun(conversationID: plan.id, status: .running)])
        workspace.hydrate(planning: PlanningState(), state: state)
        #expect(workspace.runtime.runs.map(\.status) == [.unknown])
        #expect(workspace.runtime.runs.first?.result?.contains("ended without a confirmed result") == true)
    }

    @Test("Paths of the tools must be full and readable as they are")
    func enginePaths() async throws {
        let place = try await ManagerPlace(isOn: false); defer { place.remove() }
        let workspace = place.workspace, before = workspace.state.preferences
        for path in ["codex", "/usr/bin/co\u{202E}dex"] {
            await workspace.setEnginePaths(codex: path, claude: "")
            #expect(workspace.state.preferences == before && workspace.error?.hasPrefix("The path of a tool must be a full path") == true)
        }
        await workspace.setEnginePaths(codex: " /opt/codex ", claude: "")
        #expect(workspace.state.preferences.codexExecutable == "/opt/codex" && workspace.error == nil)
        #expect(workspace.state.auditLog?.last?.action == "Paths of the tools saved")
        await workspace.shutdown()
    }

    @Test("Dismissing a proposal applies nothing, and unassigning removes only that assignment")
    func dismissAndUnassign() async {
        let workspace = WorkspaceModel(), project = ProjectID("project")
        workspace.persist = { _, _ in true }
        var planning = PlanningState(revision: 3)
        let proposal = ManagerProposal(baseRevision: 3, summary: "s", changes: [
            PlanningChange(kind: .upsertTask, task: PlanningTask(id: "t", projectID: project, title: "T")),
        ], conversationID: "conversation")
        planning.proposals = [proposal]
        var state = PersonalWorkspaceState()
        state.tokenMappings = ["/approved/a", "/approved/b"].map { TokenWorkspaceBinding(projectID: project, canonicalWorkspacePath: $0) }
        workspace.hydrate(planning: planning, state: state)
        await workspace.activate()

        workspace.dismissProposal(proposal)
        #expect(workspace.planning.proposals.isEmpty && workspace.planning.tasks.isEmpty && workspace.planning.revision == 3)
        workspace.unmapUsage(path: "/approved/a")
        #expect(workspace.state.tokenMappings.map(\.canonicalWorkspacePath) == ["/approved/b"])
    }
}

/// The workspace model alone, with one project.
@MainActor
private final class ManagerPlace {
    let workspace = WorkspaceModel()
    let project = ProjectID("project")
    private let folder: URL

    init(isOn: Bool = true) async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pc-manager-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RuntimeFixtures/coding-engine.py").path, home = folder.path
        workspace.planningFolder = folder.appendingPathComponent("planning", isDirectory: true)
        let planning = workspace.planningFolder.path
        workspace.runtimeConfigurationOverride = { provider in
            AgentRuntimeConfiguration(provider: provider, executablePath: fixture,
                environment: ["PATH": "/usr/bin:/bin", "FIXTURE_PROVIDER": provider.rawValue, "FIXTURE_WORKSPACE": planning, "CLAUDE_CONFIG_DIR": home])
        }
        workspace.persist = { _, _ in true }
        workspace.reportedProjects = [ProjectSnapshot(id: project, displayName: "Project", asOf: Date(), activity: .active, reportedDeliveryStage: .prototype,
            deliveryStage: .prototype, gateStatus: .unknown, ownerGateOpen: false, blocker: .none, sessions: [], evidence: [], sourceStatuses: [],
            coverage: .complete, isStale: false, nextAction: nil, attentionItems: [])]
        var state = PersonalWorkspaceState()
        state.preferences.codexExecutable = fixture; state.preferences.claudeExecutable = fixture
        state.preferences.engineAccessEnabled = isOn
        workspace.hydrate(planning: PlanningState(), state: state)
        await workspace.activate()
    }

    func plan(_ provider: AgentProvider) throws -> String {
        workspace.selectedConversationID = nil
        workspace.newPlan(projectID: project, provider: provider)
        return try #require(workspace.selectedConversationID)
    }

    func status(_ conversationID: String) -> AgentRunStatus? { workspace.runtime.runs.last { $0.conversationID == conversationID }?.status }

    func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<3_000 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return false
    }

    nonisolated func remove() { try? FileManager.default.removeItem(at: folder) }
}

/// Uses a folder of its own; the real temporary folder is never swept.
@Suite("Commands for Terminal")
struct TerminalCommandTests {
    @Test("The command that resumes a session quotes its folder and takes nothing but a UUID")
    func resumeCommand() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pc it's \(UUID().uuidString)", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let id = "8B0C1A52-6F55-4E3A-9C41-3F7E52A0D111"
        func command(_ id: String, _ folder: String, _ executable: String = "/usr/bin/true") -> String? {
            WorkspaceModel.claudeResumeCommand(id, in: folder, executable: executable)
        }
        #expect(command(id, folder, "/opt/claude bin/claude")
            == "cd '\(folder.replacingOccurrences(of: "'", with: "'\\''"))' && '/opt/claude bin/claude' --resume '\(id.lowercased())'")
        for wrong in ["x; rm -rf ~", "", "--help"] { #expect(command(wrong, folder) == nil) }
        #expect(command(id, folder + "-missing") == nil && command(id, "relative") == nil && command(id, folder, "") == nil)
        #expect(command(id, folder, "/usr/bin/tr\u{200B}ue") == nil)
        try FileManager.default.createDirectory(atPath: folder + "/a\u{202E}b", withIntermediateDirectories: true)
        #expect(command(id, folder + "/a\u{202E}b") == nil && command(id, folder + "/.") != nil)
    }

    private func makeParent() throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("pc-open-scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return parent
    }

    private func makeScriptFolder(in parent: URL, name: String? = nil, extraFile: Bool = false, modified: Date? = nil) throws -> URL {
        let folder = parent.appendingPathComponent(name ?? WorkspaceModel.openScriptDirectoryPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("#!/bin/sh\n".utf8).write(to: folder.appendingPathComponent(WorkspaceModel.openScriptName))
        if extraFile { try Data("keep".utf8).write(to: folder.appendingPathComponent("notes.txt")) }
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: folder.path) }
        return folder
    }

    @Test("Only a real script folder that holds nothing but the script is removed")
    func removesOnlyOwnScriptFolders() throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        let own = try makeScriptFolder(in: parent)
        #expect(WorkspaceModel.removeOpenScriptDirectory(own) && !exists(own))
        let empty = parent.appendingPathComponent(WorkspaceModel.openScriptDirectoryPrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        #expect(WorkspaceModel.removeOpenScriptDirectory(empty))
        // The one that chose a terminal's tab holds its script and the answer too.
        let chose = try makeScriptFolder(in: parent)
        for name in [TerminalTabs.commandName, TerminalTabs.scriptName, TerminalTabs.answerName] {
            try Data().write(to: chose.appendingPathComponent(name))
        }
        #expect(WorkspaceModel.removeOpenScriptDirectory(chose) && !exists(chose))

        let withExtra = try makeScriptFolder(in: parent, extraFile: true)
        #expect(!WorkspaceModel.removeOpenScriptDirectory(withExtra) && exists(withExtra.appendingPathComponent("notes.txt")))
        let unrelated = try makeScriptFolder(in: parent, name: WorkspaceModel.openScriptDirectoryPrefix + "not-a-uuid")
        #expect(!WorkspaceModel.removeOpenScriptDirectory(unrelated))
        let target = try makeScriptFolder(in: parent, name: "link-target")
        let link = parent.appendingPathComponent(WorkspaceModel.openScriptDirectoryPrefix + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(!WorkspaceModel.removeOpenScriptDirectory(link) && exists(target.appendingPathComponent(WorkspaceModel.openScriptName)))
    }

    @Test("The sweep at launch removes old script folders and keeps fresh or unrelated ones")
    func launchSweep() throws {
        let parent = try makeParent(), now = Date(), old = now.addingTimeInterval(-3_600)
        defer { try? FileManager.default.removeItem(at: parent) }
        let stale = try makeScriptFolder(in: parent, modified: old), fresh = try makeScriptFolder(in: parent, modified: now.addingTimeInterval(-30))
        let staleWithExtra = try makeScriptFolder(in: parent, extraFile: true, modified: old)
        let other = parent.appendingPathComponent("other-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: other.path)

        WorkspaceModel.removeStaleOpenScripts(in: parent, olderThan: 600, now: now)
        #expect([stale, fresh, staleWithExtra, other].map { FileManager.default.fileExists(atPath: $0.path) } == [false, true, true, true])
    }
}
