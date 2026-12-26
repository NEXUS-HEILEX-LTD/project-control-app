import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Workspace monitoring reliability")
struct WorkspaceReliabilityTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let project = ProjectID("workspace")
    let source = SourceID("provider")
    @Test("Manual no-go and protected blockers survive provider clear claims")
    func protectedDecisions() {
        for kind in [BlockerKind.owner, .security, .external, .release] {
            let observations = [
                observation("gate", payload: .gate(status: .noGo, ownerControlled: false), trust: .manualAssertion, offset: -3),
                observation("blocker", payload: .blocker(kind), trust: .localObservation, offset: -3),
                observation("go", payload: .gate(status: .go, ownerControlled: false), trust: .providerClaim, offset: -1),
                observation("clear", payload: .blocker(.none), trust: .providerClaim, offset: -1)
            ]
            let snapshot = ProjectionEngine().project(ProjectionInput(projectID: project, displayName: "Workspace", observations: observations,
                evidence: [], sourceStatuses: [], repositoryState: nil, asOf: now))
            #expect(snapshot.gateStatus == .noGo)
            #expect(snapshot.blocker == kind)
        }
    }
    @Test("Missing current evidence prevents release-ready presentation")
    func releaseRequiresEvidence() {
        let observations = [observation("stage", payload: .deliveryStage(.releaseReady), trust: .manualAssertion, offset: -1),
            observation("go", payload: .gate(status: .go, ownerControlled: false), trust: .manualAssertion, offset: -1)]
        let snapshot = ProjectionEngine().project(ProjectionInput(projectID: project, displayName: "Workspace", observations: observations,
            evidence: [], sourceStatuses: [], repositoryState: nil, asOf: now))
        #expect(snapshot.reportedDeliveryStage == .releaseReady)
        #expect(snapshot.deliveryStage == .releaseCandidate)
    }
    @Test("MCP deadlines expire offline evidence and release claims")
    func offlineExpiration() {
        let id = UUID()
        let snapshot = AgentSnapshot(generatedAt: now, coverage: SnapshotCoverage(state: "complete", completedSources: 1, totalSources: 1),
            projects: [AgentProject(id: id, displayName: "Workspace", activity: "active", deliveryStage: "release_ready", gateStatus: "go", nextAction: nil,
                evidenceCurrent: true, observedAt: now, freshUntil: now.addingTimeInterval(10))], attention: [],
            evidence: [AgentEvidence(id: UUID(), projectID: id, kind: "test", outcome: "pass", trust: "local_observation", isCurrent: true,
                observedAt: now, freshUntil: now.addingTimeInterval(10))])
        let expired = snapshot.revalidated(at: now.addingTimeInterval(11))
        #expect(!expired.projects[0].evidenceCurrent)
        #expect(!expired.evidence[0].isCurrent)
        #expect(expired.projects[0].deliveryStage == "release_candidate")
        #expect(expired.coverage.state == "partial")
    }
    @Test("Encrypted workspace and uncertain runs survive backup and reopen")
    func durableWorkspace() throws {
        let key = Data(repeating: 42, count: 32)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ProjectControlStore(fileURL: directory.appendingPathComponent("state.sqlite"), cipher: AESGCMCipher(keyData: key))
        let conversation = RuntimeConversation(title: "Private instruction", provider: .codex, projectID: project, workspacePath: directory.path)
        var state = DurableApplicationState()
        state.workspaceState.runtime.conversations = [conversation]
        state.workspaceState.runtime.runs = [RuntimeRun(conversationID: conversation.id, status: .running)]
        state.workspaceState.runtime.messages = [RuntimeMessage(conversationID: conversation.id, runID: "run", role: "user", text: "sensitive prompt")]
        try store.saveApplicationState(state)
        let data = try Data(contentsOf: directory.appendingPathComponent("state.sqlite"))
        #expect(!String(decoding: data, as: UTF8.self).contains("sensitive prompt"))
        var loaded = try #require(try store.applicationState())
        loaded.workspaceState.runtime.recoverInterruptedRuns(now: now)
        #expect(loaded.workspaceState.runtime.runs[0].status == .unknown)
        #expect(loaded.workspaceState.runtime.messages[0].text == "sensitive prompt")
        let backup = directory.appendingPathComponent("backup.sqlite")
        try store.createBackup(at: backup)
        let reopened = try ProjectControlStore(fileURL: backup, cipher: AESGCMCipher(keyData: key))
        #expect(try reopened.applicationState()?.workspaceState == state.workspaceState)
    }
    private func observation(_ id: String, payload: ObservationPayload, trust: EvidenceTrust, offset: Double) -> ProjectObservation {
        ProjectObservation(id: ObservationID(id), projectID: project, sourceID: source, trust: trust, payload: payload,
            observedAt: now.addingTimeInterval(offset), effectiveAt: now.addingTimeInterval(offset))
    }
}
