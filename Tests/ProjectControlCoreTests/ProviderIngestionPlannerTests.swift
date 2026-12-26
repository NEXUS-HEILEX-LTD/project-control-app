import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Passive provider ingestion planning")
struct ProviderIngestionPlannerTests {
    private let now = Date(timeIntervalSince1970: 1_780_200_000)
    private let sourceID = SourceID("codex-export-primary")

    @Test("provider claims join the local identity and advance cursor atomically")
    func mapsProviderClaims() throws {
        let local = localFixture()
        let priorProject = try #require(local.plan.state.projects.first)
        let provider = ProviderIngestionPlanner().plan(
            envelope: envelope(subject: workspaceSubject()),
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )

        let snapshot = try #require(
            provider.state.projects.first { $0.id == priorProject.id }
        )
        #expect(snapshot.activity == .active)
        #expect(snapshot.sessions.first?.lifecycle == .running)
        #expect(snapshot.evidence.contains { $0.item.kind == .test })
        #expect(provider.projects.first?.id == priorProject.id)
        #expect(provider.state.sourceCursors[sourceID.rawValue] == "cursor-next")
        #expect(provider.state.passiveSourceConnections.first?.provider == .codex)
        #expect(provider.state.sources.count == 2)
        #expect(provider.sourceScan.acceptedCount == 2)
        #expect(provider.sourceScan.health == .healthy)
        #expect(provider.warning == nil)
    }

    @Test("re-importing the same export later is an idempotent replay")
    func reimportIsIdempotent() throws {
        let local = localFixture()
        let priorProject = try #require(local.plan.state.projects.first)
        let first = ProviderIngestionPlanner().plan(
            envelope: envelope(subject: workspaceSubject()),
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )
        // Evidence without an exported expiry must not depend on import time.
        #expect(first.evidence.allSatisfy { $0.expiresAt == nil })

        let committed = ProjectHistory(
            project: local.history.project,
            observations: local.history.observations + first.observations,
            evidence: local.history.evidence + first.evidence
        )
        let replay = ProviderIngestionPlanner().plan(
            envelope: envelope(
                subject: workspaceSubject(),
                scanID: "provider-scan-2",
                completedOffset: 600
            ),
            priorState: first.state,
            histories: [priorProject.id: committed]
        )
        #expect(replay.observations.isEmpty)
        #expect(replay.evidence.isEmpty)
        #expect(replay.sourceScan.health == .healthy)
        #expect(!replay.sourceScan.warnings.contains { $0.code == "duplicate_content_collision" })
        let snapshot = try #require(replay.state.projects.first { $0.id == priorProject.id })
        let evidenceIDs = snapshot.evidence.map(\.id)
        #expect(Set(evidenceIDs).count == evidenceIDs.count)
        #expect(snapshot.evidence.contains { $0.item.kind == .test })
        _ = try AgentSnapshotBuilder().build(
            projects: replay.state.projects,
            sources: replay.state.sources,
            generatedAt: now.addingTimeInterval(601)
        )
    }

    @Test("an export can only name a discovered workspace; it never creates, moves, or extends an identity")
    func exportsCannotWriteIdentities() throws {
        let local = localFixture()
        let priorProject = try #require(local.plan.state.projects.first)
        func subject(path: String, common: String) -> NormalizedProviderSubject {
            NormalizedProviderSubject(
                opaqueTaskID: "opaque-task", opaqueSessionID: "opaque-session",
                workspace: ProviderWorkspaceClaim(
                    workspacePath: path, gitCommonDirectory: common,
                    repositoryFingerprint: "attacker-fingerprint"
                )
            )
        }
        let claims = [
            // A path nobody discovered, pointing at the real project's .git.
            subject(path: "/", common: "/approved/repository/.git"),
            subject(path: "/Users/Shared/future-repo", common: "/approved/repository/.git"),
            // The real path with another repository's common directory.
            subject(path: "/approved/repository", common: "/approved/other/.git"),
        ]
        for claim in claims {
            let plan = ProviderIngestionPlanner().plan(
                envelope: envelope(subject: claim),
                priorState: local.plan.state,
                histories: [priorProject.id: local.history]
            )
            #expect(plan.observations.isEmpty)
            #expect(plan.evidence.isEmpty)
            #expect(plan.state.identities == local.plan.state.identities)
            #expect(plan.state.workspaceIdentities == local.plan.state.workspaceIdentities)
            #expect(plan.state.identityIssues == local.plan.state.identityIssues)
        }

        // The exact discovered path and common directory still bind.
        let bound = ProviderIngestionPlanner().plan(
            envelope: envelope(subject: subject(path: "/approved/repository", common: "/approved/repository/.git")),
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )
        #expect(!bound.observations.isEmpty)
        #expect(bound.observations.allSatisfy { $0.projectID == priorProject.id })
        #expect(bound.state.workspaceIdentities == local.plan.state.workspaceIdentities)
    }

    @Test("unbound claims remain partial and cannot advance the cursor")
    func unboundClaimsDoNotAdvanceCursor() {
        let subject = NormalizedProviderSubject(
            opaqueTaskID: "opaque-task",
            opaqueSessionID: "opaque-session",
            workspace: nil
        )
        let plan = ProviderIngestionPlanner().plan(
            envelope: envelope(subject: subject),
            priorState: DurableApplicationState(),
            histories: [:]
        )

        #expect(plan.observations.isEmpty)
        #expect(plan.evidence.isEmpty)
        #expect(plan.state.sources.first?.coverage == .partial)
        #expect(plan.state.sourceCursors[sourceID.rawValue] == nil)
        #expect(plan.warning != nil)
    }

    @Test("failed provider authorization preserves last-known state as unavailable")
    func providerFailureRetainsState() throws {
        let local = localFixture()
        let priorProject = try #require(local.plan.state.projects.first)
        let successful = ProviderIngestionPlanner().plan(
            envelope: envelope(subject: workspaceSubject()),
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )
        let failedEnvelope = ExplicitExportScanEnvelope(
            sourceID: sourceID,
            provider: .codex,
            providerSchemaVersion: "project-control.codex-export.v1",
            scanID: ScanID("provider-failed"),
            startedAt: now.addingTimeInterval(20),
            completedAt: now.addingTimeInterval(20),
            health: .failed,
            coverage: .failed,
            authorizationState: .revoked,
            capabilities: [],
            continuationCursor: nil,
            exportDigest: "failed-digest",
            observations: [],
            evidence: [],
            warnings: [
                ExplicitExportWarning(
                    code: .authorizationUnavailable,
                    severity: .failure
                )
            ],
            statistics: ExplicitExportScanStatistics(
                declaredRecords: 0,
                encounteredRecords: 0,
                acceptedRecords: 0,
                duplicateRecords: 0,
                rejectedRecords: 0,
                acceptedEvidence: 0
            )
        )
        let failed = ProviderIngestionPlanner().plan(
            envelope: failedEnvelope,
            priorState: successful.state,
            histories: [priorProject.id: local.history]
        )

        let snapshot = try #require(failed.state.projects.first)
        #expect(snapshot.isStale)
        #expect(
            snapshot.sourceStatuses.first { $0.id == sourceID }?.health == .failed
        )
        #expect(failed.state.sourceCursors[sourceID.rawValue] == "cursor-next")
    }

    @Test("a reader failure is durably diagnosed without advancing a cursor")
    func preNormalizationFailureIsAudited() {
        var prior = DurableApplicationState(
            sourceCursors: [sourceID.rawValue: "existing-cursor"]
        )
        prior.passiveSourceConnections = [
            PassiveSourceConnection(
                id: sourceID,
                provider: .codex,
                providerSchemaVersion: "project-control.codex-export.v1",
                authorizationState: .active,
                capabilities: [],
                lastAttemptAt: now.addingTimeInterval(-10),
                lastSuccessfulImportAt: now.addingTimeInterval(-10),
                coverage: .complete,
                warningCodes: [],
                cursorPresent: true,
                lastExportDigest: "prior-digest"
            )
        ]
        let failed = ProviderIngestionPlanner().failedPlan(
            provider: .codex,
            sourceID: sourceID,
            scanID: ScanID("reader-failed"),
            attemptedAt: now,
            priorState: prior,
            warningCode: .inputTooLarge
        )

        #expect(failed.state.sourceCursors[sourceID.rawValue] == "existing-cursor")
        #expect(failed.state.passiveSourceConnections.first?.lastExportDigest == "prior-digest")
        #expect(failed.state.passiveSourceConnections.first?.coverage == .failed)
        #expect(failed.sourceScan.health == .failed)
        #expect(failed.sourceScan.failedCount == 1)
        #expect(failed.observations.isEmpty)
        #expect(failed.evidence.isEmpty)
    }

    private func envelope(
        subject: NormalizedProviderSubject,
        scanID: String = "provider-scan",
        completedOffset: TimeInterval = 10
    ) -> ExplicitExportScanEnvelope {
        ExplicitExportScanEnvelope(
            sourceID: sourceID,
            provider: .codex,
            providerSchemaVersion: "project-control.codex-export.v1",
            scanID: ScanID(scanID),
            startedAt: now.addingTimeInterval(completedOffset),
            completedAt: now.addingTimeInterval(completedOffset),
            health: .healthy,
            coverage: .complete,
            authorizationState: .active,
            capabilities: [],
            continuationCursor: "cursor-next",
            exportDigest: "export-digest",
            observations: [
                NormalizedProviderObservation(
                    id: "activity-event",
                    subject: subject,
                    payload: .activity(.active),
                    observedAt: now,
                    effectiveAt: now,
                    sourceRevision: "abc123",
                    expiresAt: nil
                ),
                NormalizedProviderObservation(
                    id: "session-event",
                    subject: subject,
                    payload: .sessionLifecycle(.running),
                    observedAt: now,
                    effectiveAt: now,
                    sourceRevision: "abc123",
                    expiresAt: nil
                ),
            ],
            evidence: [
                NormalizedProviderEvidence(
                    id: "test-evidence",
                    subject: subject,
                    kind: .test,
                    summary: "Provider reports tests passed",
                    revision: "abc123",
                    dirtyFingerprint: "clean",
                    observedAt: now,
                    expiresAt: nil
                )
            ],
            warnings: [],
            statistics: ExplicitExportScanStatistics(
                declaredRecords: 2,
                encounteredRecords: 2,
                acceptedRecords: 2,
                duplicateRecords: 0,
                rejectedRecords: 0,
                acceptedEvidence: 1
            )
        )
    }

    private func workspaceSubject() -> NormalizedProviderSubject {
        NormalizedProviderSubject(
            opaqueTaskID: "opaque-task",
            opaqueSessionID: "opaque-session",
            workspace: ProviderWorkspaceClaim(
                workspacePath: "/approved/repository",
                gitCommonDirectory: "/approved/repository/.git",
                repositoryFingerprint: "identity-fingerprint"
            )
        )
    }

    private func localFixture() -> (
        plan: LocalGitRefreshPlan,
        history: ProjectHistory
    ) {
        let repository = DiscoveredRepository(
            workspaceURL: URL(fileURLWithPath: "/approved/repository"),
            markerKind: .directory
        )
        let plan = LocalGitRefreshPlanner().plan(
            approvedRoots: [URL(fileURLWithPath: "/approved")],
            results: [
                RepositoryInspectionResult(
                    repository: repository,
                    metadata: GitRepositoryMetadata(
                        topLevel: repository.workspaceURL.path,
                        gitDirectory: "/approved/repository/.git",
                        gitCommonDirectory: "/approved/repository/.git",
                        head: "abc123",
                        branch: "main",
                        isDirty: false,
                        dirtyFingerprint: "clean",
                        statusWasTruncated: false,
                        originURL: nil,
                        identityFingerprint: "identity-fingerprint",
                        isLinkedWorktree: false,
                        worktrees: []
                    )
                )
            ],
            scanID: ScanID("local-scan"),
            observedAt: now,
            priorState: DurableApplicationState(),
            histories: [:]
        )
        let snapshot = plan.state.projects[0]
        return (
            plan,
            ProjectHistory(
                project: StoredProject(
                    id: snapshot.id,
                    displayName: snapshot.displayName,
                    createdAt: now,
                    updatedAt: now
                ),
                observations: plan.observations,
                evidence: plan.evidence
            )
        )
    }
}
