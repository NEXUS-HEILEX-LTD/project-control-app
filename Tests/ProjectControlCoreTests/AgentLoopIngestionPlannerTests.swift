import CryptoKit
import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Agent loop transactional ingestion")
struct AgentLoopIngestionPlannerTests {
    private let now = Date(timeIntervalSince1970: 1_780_300_000)
    private let projectID = ProjectID("lantern")
    private let repository = RepositoryState(
        revision: "abc123",
        dirtyFingerprint: "clean",
        observedAt: Date(timeIntervalSince1970: 1_780_300_000)
    )

    @Test("a current signed receipt becomes append-only facts and durable replay state")
    func acceptedReceipt() throws {
        let fixture = try makeFixture()
        let plan = try AgentLoopIngestionPlanner().plan(
            verifiedReceipt: fixture.verified,
            attemptID: ScanID("attempt-one"),
            completedAt: now,
            repositoryState: repository,
            priorState: fixture.state,
            histories: [projectID: fixture.history]
        )

        #expect(plan.outcome == .accepted)
        #expect(plan.observations.count == 2)
        #expect(plan.evidence.count == 2)
        #expect(plan.state.agentLoopReceiptLedger.count == 1)
        #expect(plan.state.projects.first?.activity == .active)
        #expect(plan.state.projects.first?.sessions.first?.lifecycle == .succeeded)
        #expect(plan.sourceScan.health == .healthy)
        #expect(plan.sourceScan.acceptedCount == 3)
    }

    @Test("an exact receipt replay is audited without duplicating facts")
    func exactReplay() throws {
        let fixture = try makeFixture()
        let planner = AgentLoopIngestionPlanner()
        let first = try planner.plan(
            verifiedReceipt: fixture.verified,
            attemptID: ScanID("attempt-one"),
            completedAt: now,
            repositoryState: repository,
            priorState: fixture.state,
            histories: [projectID: fixture.history]
        )
        let replayVerified = try AgentLoopReceiptVerifier().verify(
            fixture.envelope,
            trustRegistry: fixture.registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now.addingTimeInterval(60)
        )
        let replayHistory = ProjectHistory(
            project: fixture.history.project,
            observations: fixture.history.observations + first.observations,
            evidence: fixture.history.evidence + first.evidence
        )
        let replay = try planner.plan(
            verifiedReceipt: replayVerified,
            attemptID: ScanID("attempt-two"),
            completedAt: now.addingTimeInterval(60),
            repositoryState: repository,
            priorState: first.state,
            histories: [projectID: replayHistory]
        )

        #expect(replay.outcome == .duplicate)
        #expect(replay.observations.isEmpty)
        #expect(replay.evidence.isEmpty)
        #expect(replay.state.agentLoopReceiptLedger.count == 1)
        #expect(replay.sourceScan.warnings.contains { $0.code == "duplicate_receipt" })
    }

    @Test("a failed attempt preserves facts, replay state, and cursors")
    func failedAttemptPreservesState() throws {
        let fixture = try makeFixture()
        var prior = fixture.state
        prior.sourceCursors["codex"] = "opaque-cursor"
        let failed = AgentLoopIngestionPlanner().failedPlan(
            attemptID: ScanID("failed-attempt"),
            attemptedAt: now,
            priorState: prior,
            warningCode: "invalid_signature"
        )

        #expect(failed.outcome == nil)
        #expect(failed.state.projects == prior.projects)
        #expect(failed.state.sourceCursors == prior.sourceCursors)
        #expect(failed.state.agentLoopReceiptLedger == prior.agentLoopReceiptLedger)
        #expect(failed.sourceScan.health == .failed)
        #expect(failed.observations.isEmpty)
        #expect(failed.evidence.isEmpty)
    }

    private func makeFixture() throws -> (
        state: DurableApplicationState,
        history: ProjectHistory,
        registry: AgentLoopTrustRegistry,
        envelope: AgentLoopReceiptEnvelope,
        verified: VerifiedAgentLoopReceipt
    ) {
        let privateKey = Curve25519.Signing.PrivateKey()
        var registry = AgentLoopTrustRegistry()
        try registry.confirm(
            keyID: "loop-key",
            publicKey: privateKey.publicKey.rawRepresentation,
            at: now
        )
        let payload = AgentLoopReceiptPayload(
            receiptID: "receipt-one",
            projectID: projectID,
            sessionID: SessionID("session-one"),
            revision: repository.revision,
            dirtyFingerprint: repository.dirtyFingerprint,
            emittedAt: now,
            summary: "Bounded checks completed",
            claims: [
                .activity(.active),
                .sessionLifecycle(.succeeded),
                .evidence(summary: "Tests passed"),
            ]
        )
        let envelope = try AgentLoopReceiptParser().parse(
            AgentLoopReceiptSigner().sign(
                payload: payload,
                keyID: "loop-key",
                privateKey: privateKey
            )
        )
        let verified = try AgentLoopReceiptVerifier().verify(
            envelope,
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        let gitSource = SourceStatus(
            id: SourceID("local-git"),
            name: "Local Git",
            detail: "Current",
            health: .healthy,
            coverage: .complete,
            observedAt: now,
            lastSuccessfulScanAt: now,
            currentScanID: ScanID("git-scan"),
            freshUntil: now.addingTimeInterval(600)
        )
        let gitEvidence = EvidenceItem(
            id: EvidenceID("git-evidence"),
            projectID: projectID,
            sourceID: gitSource.id,
            kind: .gitState,
            trust: .localObservation,
            summary: "Current Git state",
            revision: repository.revision,
            dirtyFingerprint: repository.dirtyFingerprint,
            observedAt: now,
            expiresAt: now.addingTimeInterval(600)
        )
        let snapshot = ProjectionEngine().project(
            ProjectionInput(
                projectID: projectID,
                displayName: "Lantern",
                observations: [],
                evidence: [gitEvidence],
                sourceStatuses: [gitSource],
                repositoryState: repository,
                asOf: now
            )
        )
        let history = ProjectHistory(
            project: StoredProject(
                id: projectID,
                displayName: "Lantern",
                createdAt: now,
                updatedAt: now
            ),
            observations: [],
            evidence: [gitEvidence]
        )
        return (
            DurableApplicationState(
                projects: [snapshot],
                sources: [gitSource],
                agentLoopTrustRegistry: registry
            ),
            history,
            registry,
            envelope,
            verified
        )
    }
}
