import CryptoKit
import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Local Git refresh planning")
struct LocalGitRefreshPlannerTests {
    private let root = URL(fileURLWithPath: "/approved")
    private let now = Date(timeIntervalSince1970: 1_780_100_000)
    private let planner = LocalGitRefreshPlanner()

    @Test("first scan creates append-only presence, evidence, identity, and projection")
    func firstScan() throws {
        let plan = planner.plan(
            approvedRoots: [root],
            results: [successfulResult()],
            scanID: ScanID("scan-1"),
            observedAt: now,
            priorState: DurableApplicationState(),
            histories: [:]
        )

        let snapshot = try #require(plan.state.projects.first)
        #expect(snapshot.presence == .present)
        #expect(snapshot.activity == .unknown)
        #expect(snapshot.blocker == .unknown)
        #expect(snapshot.isEvidenceCurrent)
        #expect(plan.projects.count == 1)
        #expect(plan.observations.count == 1)
        #expect(plan.observations.first?.payload == .projectPresent)
        #expect(plan.evidence.count == 1)
        #expect(plan.state.identities.count == 1)
        #expect(plan.state.workspaceIdentities.count == 1)
        #expect(plan.state.identityIssues.isEmpty)
        #expect(plan.state.sources.first?.coverage == .complete)
    }

    @Test("unchanged rescans preserve identity and append scan-bound facts")
    func unchangedRescan() throws {
        let first = firstPlan()
        let firstSnapshot = try #require(first.state.projects.first)
        let history = ProjectHistory(
            project: StoredProject(
                id: firstSnapshot.id,
                displayName: firstSnapshot.displayName,
                createdAt: now,
                updatedAt: now
            ),
            observations: first.observations,
            evidence: first.evidence
        )
        let second = planner.plan(
            approvedRoots: [root],
            results: [successfulResult()],
            scanID: ScanID("scan-2"),
            observedAt: now.addingTimeInterval(30),
            priorState: first.state,
            histories: [firstSnapshot.id: history]
        )

        #expect(second.state.projects.first?.id == firstSnapshot.id)
        #expect(second.state.workspaceIdentities.first?.id == first.state.workspaceIdentities.first?.id)
        #expect(second.observations.first?.id != first.observations.first?.id)
        #expect(second.evidence.first?.id != first.evidence.first?.id)
        // Both scan-bound facts are committed; the projection carries only the
        // current scan's evidence, so the superseded item is not reported stale.
        let projected = try #require(second.state.projects.first)
        #expect(projected.evidence.map(\.id) == second.evidence.map(\.id))
        #expect(projected.isEvidenceCurrent)
        #expect(!projected.attentionItems.contains { $0.kind == .staleEvidence })
    }

    @Test("a rescan after a commit does not leave superseded evidence stale")
    func rescanAfterCommitStaysCurrent() throws {
        let first = firstPlan()
        let firstSnapshot = try #require(first.state.projects.first)
        let history = ProjectHistory(
            project: StoredProject(
                id: firstSnapshot.id,
                displayName: firstSnapshot.displayName,
                createdAt: now,
                updatedAt: now
            ),
            observations: first.observations,
            evidence: first.evidence
        )
        let second = planner.plan(
            approvedRoots: [root],
            results: [successfulResult()],
            scanID: ScanID("scan-2"),
            observedAt: now.addingTimeInterval(2 * 86_400),
            priorState: first.state,
            histories: [firstSnapshot.id: history]
        )
        let projected = try #require(second.state.projects.first)
        #expect(projected.evidence.count == 1)
        #expect(projected.isEvidenceCurrent)
        #expect(!projected.attentionItems.contains { $0.kind == .staleEvidence })
    }

    @Test("projects from a pre-registry checkpoint keep their ID after upgrade")
    func upgradedCheckpointKeepsLegacyProjectID() throws {
        let legacyID = ProjectID(
            SHA256.hash(
                data: Data("workspace:/approved/repository|repository:identity-fingerprint".utf8)
            ).map { String(format: "%02x", $0) }.joined()
        )
        let legacySnapshot = ProjectSnapshot(
            id: legacyID, displayName: "repository", asOf: now,
            activity: .unknown, reportedDeliveryStage: .unknown, deliveryStage: .unknown,
            gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown,
            sessions: [], evidence: [], sourceStatuses: [], coverage: .complete,
            isStale: false, nextAction: nil, attentionItems: []
        )
        let plan = planner.plan(
            approvedRoots: [root],
            results: [successfulResult()],
            scanID: ScanID("scan-upgrade"),
            observedAt: now,
            priorState: DurableApplicationState(projects: [legacySnapshot]),
            histories: [:]
        )
        #expect(plan.state.projects.map(\.id) == [legacyID])
    }

    @Test("complete empty scan confirms absence and keeps project visible")
    func completeScanConfirmsAbsence() throws {
        let first = firstPlan()
        let snapshot = try #require(first.state.projects.first)
        let history = ProjectHistory(
            project: StoredProject(
                id: snapshot.id,
                displayName: snapshot.displayName,
                createdAt: now,
                updatedAt: now
            ),
            observations: first.observations,
            evidence: first.evidence
        )
        let missing = planner.plan(
            approvedRoots: [root],
            results: [],
            scanID: ScanID("scan-empty"),
            observedAt: now.addingTimeInterval(60),
            priorState: first.state,
            histories: [snapshot.id: history]
        )

        #expect(missing.state.projects.count == 1)
        #expect(missing.state.projects.first?.presence == .absent)
        #expect(missing.observations.contains { $0.payload == .projectAbsent })
        #expect(missing.state.sources.first?.lastSuccessfulScanAt == now.addingTimeInterval(60))
    }

    @Test("an unseen project whose checkout still exists is not declared absent")
    func skippedCheckoutIsNotAbsent() throws {
        let first = firstPlan()
        let snapshot = try #require(first.state.projects.first)
        let history = ProjectHistory(
            project: StoredProject(id: snapshot.id, displayName: snapshot.displayName, createdAt: now, updatedAt: now),
            observations: first.observations,
            evidence: first.evidence
        )
        // The scanner can skip a real checkout (below another repository, in
        // vendor or node_modules); its .git is still there.
        let missing = LocalGitRefreshPlanner(workspaceStillExists: { _ in true }).plan(
            approvedRoots: [root],
            results: [],
            scanID: ScanID("scan-skipped"),
            observedAt: now.addingTimeInterval(60),
            priorState: first.state,
            histories: [snapshot.id: history]
        )
        #expect(!missing.observations.contains { $0.payload == .projectAbsent })
        #expect(missing.state.projects.first?.presence != .absent)
    }

    @Test("a folder that could not be read never confirms absence, and the scan says it is partial")
    func gapDoesNotConfirmAbsence() throws {
        let first = firstPlan()
        let snapshot = try #require(first.state.projects.first)
        let history = ProjectHistory(
            project: StoredProject(id: snapshot.id, displayName: snapshot.displayName, createdAt: now, updatedAt: now),
            observations: first.observations, evidence: first.evidence)
        let plan = planner.plan(
            approvedRoots: [root], results: [],
            gaps: RepositoryDiscovery(missingRoots: [root]).gaps,
            scanID: ScanID("scan-gap"), observedAt: now.addingTimeInterval(60),
            priorState: first.state, histories: [snapshot.id: history])
        #expect(plan.state.projects.map(\.id) == [snapshot.id])
        #expect(plan.state.projects.first?.presence != .absent)
        #expect(!plan.observations.contains { $0.payload == .projectAbsent })
        let source = try #require(plan.state.sources.first)
        #expect(source.coverage == .partial && source.warnings.map(\.code) == ["root_missing"])
        #expect(source.lastSuccessfulScanAt == now, "A partial scan is not a successful one")
        #expect(plan.sourceScan.coverage == .partial && plan.warning != nil)
        // The folder stays approved, so its projects return with it.
        #expect(plan.state.approvedRootPaths == [root.path])
    }

    @Test("partial inspection never confirms absence")
    func partialScanDoesNotConfirmAbsence() throws {
        let first = firstPlan()
        let failedRepository = DiscoveredRepository(
            workspaceURL: URL(fileURLWithPath: "/approved/repository"),
            markerKind: .directory
        )
        let partial = planner.plan(
            approvedRoots: [root],
            results: [
                RepositoryInspectionResult(
                    repository: failedRepository,
                    metadata: nil,
                    failure: .timedOut
                )
            ],
            scanID: ScanID("scan-partial"),
            observedAt: now.addingTimeInterval(60),
            priorState: first.state,
            histories: [:]
        )

        #expect(partial.state.projects.first?.presence != .absent)
        #expect(!partial.observations.contains { $0.payload == .projectAbsent })
        #expect(partial.state.sources.first?.coverage == .partial)
        #expect(partial.warning != nil)
    }

    @Test("a newly discovered unreadable repository remains visible as unknown")
    func firstInspectionFailureIsVisible() throws {
        let repository = DiscoveredRepository(
            workspaceURL: URL(fileURLWithPath: "/approved/unreadable"),
            markerKind: .directory
        )
        let plan = planner.plan(
            approvedRoots: [root],
            results: [
                RepositoryInspectionResult(
                    repository: repository,
                    metadata: nil,
                    failure: .timedOut
                )
            ],
            scanID: ScanID("scan-unreadable"),
            observedAt: now,
            priorState: DurableApplicationState(),
            histories: [:]
        )

        let project = try #require(plan.state.projects.first)
        #expect(project.displayName == "unreadable")
        #expect(project.presence == .present)
        #expect(project.activity == .unknown)
        #expect(project.blocker == .unknown)
        #expect(project.isStale)
        #expect(plan.projects.count == 1)
        #expect(plan.observations.first?.payload == .projectPresent)
        #expect(plan.evidence.isEmpty)
        #expect(plan.state.workspaceIdentities.first?.gitCommonDirectory.isEmpty == true)
        #expect(plan.state.workspaceIdentities.first?.repositoryFingerprints.isEmpty == true)
    }

    @Test("A folder the owner added is a project without Git evidence, and keeps its identity when it gains a repository")
    func trackedFolders() throws {
        let planner = LocalGitRefreshPlanner(workspaceStillExists: { _ in false }, folderExists: { $0 != "/approved/gone" })
        var prior = firstPlan().state
        prior.workspaceState.trackedFolders = ["/approved/notes", "/elsewhere/plans", "/approved/gone"]
        let plan = planner.plan(approvedRoots: [root], results: [successfulResult()], scanID: ScanID("scan-2"),
            observedAt: now, priorState: prior, histories: [:])
        #expect(plan.state.projects.map(\.displayName) == ["notes", "plans", "repository"])
        let notes = try #require(plan.state.projects.first { $0.displayName == "notes" })
        #expect(notes.presence == .present && !notes.isStale && notes.evidence.isEmpty && notes.attentionItems.isEmpty)
        #expect(plan.state.workspaceState.trackedFolders?.count == 3)

        // The next scan neither duplicates it nor calls it absent.
        let again = planner.plan(approvedRoots: [root], results: [successfulResult()], scanID: ScanID("scan-3"),
            observedAt: now.addingTimeInterval(60), priorState: plan.state, histories: [:])
        #expect(again.state.projects.map(\.id) == plan.state.projects.map(\.id))
        #expect(again.state.projects.allSatisfy { $0.presence == .present })

        // `git init` in that folder: the same project, now with evidence.
        let repository = DiscoveredRepository(workspaceURL: URL(fileURLWithPath: "/approved/notes"), markerKind: .directory)
        let metadata = GitRepositoryMetadata(topLevel: "/approved/notes", gitDirectory: "/approved/notes/.git", gitCommonDirectory: "/approved/notes/.git",
            head: "abc", branch: "main", isDirty: false, dirtyFingerprint: "clean", statusWasTruncated: false, originURL: nil,
            identityFingerprint: "notes-fingerprint", isLinkedWorktree: false, worktrees: [])
        let upgraded = planner.plan(approvedRoots: [root], results: [successfulResult(), RepositoryInspectionResult(repository: repository, metadata: metadata)],
            scanID: ScanID("scan-4"), observedAt: now.addingTimeInterval(120), priorState: again.state, histories: [:])
        let same = try #require(upgraded.state.projects.first { $0.displayName == "notes" })
        #expect(same.id == notes.id && same.evidence.count == 1)
        #expect(upgraded.state.projects.count == 3)
    }

    private func firstPlan() -> LocalGitRefreshPlan {
        planner.plan(
            approvedRoots: [root],
            results: [successfulResult()],
            scanID: ScanID("scan-1"),
            observedAt: now,
            priorState: DurableApplicationState(),
            histories: [:]
        )
    }

    private func successfulResult() -> RepositoryInspectionResult {
        let repository = DiscoveredRepository(
            workspaceURL: URL(fileURLWithPath: "/approved/repository"),
            markerKind: .directory
        )
        return RepositoryInspectionResult(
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
                originURL: "https://example.invalid/repository.git",
                identityFingerprint: "identity-fingerprint",
                isLinkedWorktree: false,
                worktrees: []
            )
        )
    }
}
