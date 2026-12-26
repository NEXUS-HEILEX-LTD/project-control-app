import Foundation

public enum AgentLoopIngestionPlannerError: Error, Equatable, Sendable {
    case projectNotFound(ProjectID)
}

public struct AgentLoopIngestionPlan: Sendable {
    public let state: DurableApplicationState
    public let projects: [ApplicationCommitProject]
    public let observations: [ProjectObservation]
    public let evidence: [EvidenceItem]
    public let sourceScan: SourceScanRecord
    public let outcome: AgentLoopReceiptIngestionOutcome?
    public let warning: String?

    public init(
        state: DurableApplicationState,
        projects: [ApplicationCommitProject],
        observations: [ProjectObservation],
        evidence: [EvidenceItem],
        sourceScan: SourceScanRecord,
        outcome: AgentLoopReceiptIngestionOutcome?,
        warning: String?
    ) {
        self.state = state
        self.projects = projects
        self.observations = observations
        self.evidence = evidence
        self.sourceScan = sourceScan
        self.outcome = outcome
        self.warning = warning
    }
}

/// Turns a signature-verified, exact-revision agent loop receipt into one
/// transaction-ready append-only commit. Receipt replay state advances in the
/// same encrypted checkpoint as its facts and scan audit row.
public struct AgentLoopIngestionPlanner: Sendable {
    public static let sourceID = SourceID("agent-loop")

    private let projectionEngine: ProjectionEngine

    public init(projectionEngine: ProjectionEngine = ProjectionEngine()) {
        self.projectionEngine = projectionEngine
    }

    public func plan(
        verifiedReceipt: VerifiedAgentLoopReceipt,
        attemptID: ScanID,
        completedAt: Date,
        repositoryState: RepositoryState,
        priorState: DurableApplicationState,
        histories: [ProjectID: ProjectHistory]
    ) throws -> AgentLoopIngestionPlan {
        let projectID = verifiedReceipt.envelope.payload.projectID
        // Project from the same alias-combined history every other planner
        // uses, so facts recorded under a confirmed alias (including an
        // owner's gate hold) are never dropped from the result.
        guard
            let priorSnapshot = priorState.projects.first(where: {
                $0.id == projectID
            }),
            let history = ProjectHistory.combining(
                projectID: projectID,
                aliases: priorState.identityAliases,
                histories: histories
            )
        else {
            throw AgentLoopIngestionPlannerError.projectNotFound(projectID)
        }

        var ledger = priorState.agentLoopReceiptLedger
        let outcome = try ledger.ingest(verifiedReceipt)
        let normalized = try verifiedReceipt.normalizedRecords(
            sourceID: Self.sourceID
        )
        let observations = outcome == .accepted ? normalized.observations : []
        let evidence = outcome == .accepted ? normalized.evidence : []
        let diagnostics = verifiedReceipt.diagnostics.map {
            SourceWarning(
                code: $0.code.rawValue,
                detail: "Agent loop receipt policy rule \($0.ruleID) was applied."
            )
        }
        var warnings = diagnostics
        if outcome == .duplicate {
            warnings.append(
                SourceWarning(
                    code: "duplicate_receipt",
                    detail: "An identical signed receipt was already committed."
                )
            )
        }
        let freshUntil = completedAt.addingTimeInterval(
            priorState.freshnessSettings.providerSeconds
        )
        let source = SourceStatus(
            id: Self.sourceID,
            name: "Agent loop receipts",
            detail: "Signed structured receipts only; no transcript content.",
            health: .healthy,
            coverage: .complete,
            observedAt: completedAt,
            lastSuccessfulScanAt: completedAt,
            currentScanID: attemptID,
            freshUntil: freshUntil,
            warnings: warnings
        )
        let snapshot = projectionEngine.project(
            ProjectionInput(
                projectID: projectID,
                displayName: history.project.displayName,
                observations: history.observations + observations,
                evidence: history.evidence + evidence,
                sourceStatuses: priorSnapshot.sourceStatuses.filter {
                    $0.id != Self.sourceID
                } + [source],
                repositoryState: repositoryState,
                asOf: completedAt
            )
        )
        var snapshots = priorState.projects.filter { $0.id != projectID }
        snapshots.append(snapshot)
        let state = DurableApplicationState(
            approvedRootPaths: priorState.approvedRootPaths,
            projects: snapshots.sorted {
                $0.displayName.localizedStandardCompare($1.displayName)
                    == .orderedAscending
            },
            sources: (priorState.sources.filter { $0.id != Self.sourceID }
                + [source]).sorted { $0.id < $1.id },
            lastScanAt: priorState.lastScanAt,
            identities: priorState.identities,
            workspaceIdentities: priorState.workspaceIdentities,
            identityIssues: priorState.identityIssues,
            identityAliases: priorState.identityAliases,
            passiveSourceConnections: priorState.passiveSourceConnections,
            agentLoopTrustRegistry: priorState.agentLoopTrustRegistry,
            agentLoopReceiptLedger: ledger,
            sourceCursors: priorState.sourceCursors,
            retentionSettings: priorState.retentionSettings,
            freshnessSettings: priorState.freshnessSettings,
            planningState: priorState.planningState,
            workspaceState: priorState.workspaceState
        )
        return AgentLoopIngestionPlan(
            state: state,
            projects: outcome == .accepted
                ? [
                    ApplicationCommitProject(
                        id: projectID,
                        displayName: history.project.displayName
                    )
                ]
                : [],
            observations: observations,
            evidence: evidence,
            sourceScan: SourceScanRecord(
                id: attemptID,
                sourceID: Self.sourceID,
                adapterSchemaVersion: AgentLoopReceiptPayload
                    .supportedSchemaVersion,
                startedAt: completedAt,
                completedAt: completedAt,
                health: .healthy,
                coverage: .complete,
                discoveredCount: verifiedReceipt.envelope.payload.claims.count,
                acceptedCount: outcome == .accepted
                    ? verifiedReceipt.acceptedClaims.count
                    : 0,
                failedCount: verifiedReceipt.rejectedClaims.count,
                warnings: warnings
            ),
            outcome: outcome,
            warning: outcome == .duplicate
                ? "This exact signed receipt was already imported; no facts were duplicated."
                : nil
        )
    }

    public func failedPlan(
        attemptID: ScanID,
        attemptedAt: Date,
        priorState: DurableApplicationState,
        warningCode: String
    ) -> AgentLoopIngestionPlan {
        let previousSource = priorState.sources.first {
            $0.id == Self.sourceID
        }
        let warning = SourceWarning(
            code: warningCode,
            detail: "The signed receipt was rejected before append-only ingestion."
        )
        let source = SourceStatus(
            id: Self.sourceID,
            name: "Agent loop receipts",
            detail: "The selected signed receipt could not be accepted safely.",
            health: .failed,
            coverage: .failed,
            observedAt: attemptedAt,
            lastSuccessfulScanAt: previousSource?.lastSuccessfulScanAt,
            currentScanID: attemptID,
            warnings: [warning]
        )
        let snapshots = priorState.projects.map { snapshot in
            guard snapshot.sourceStatuses.contains(where: {
                $0.id == Self.sourceID
            }) else {
                return snapshot
            }
            return projectionEngine.retainLastKnown(
                snapshot,
                replacingSourceStatuses: [source],
                asOf: attemptedAt
            )
        }
        let state = DurableApplicationState(
            approvedRootPaths: priorState.approvedRootPaths,
            projects: snapshots,
            sources: (priorState.sources.filter { $0.id != Self.sourceID }
                + [source]).sorted { $0.id < $1.id },
            lastScanAt: priorState.lastScanAt,
            identities: priorState.identities,
            workspaceIdentities: priorState.workspaceIdentities,
            identityIssues: priorState.identityIssues,
            identityAliases: priorState.identityAliases,
            passiveSourceConnections: priorState.passiveSourceConnections,
            agentLoopTrustRegistry: priorState.agentLoopTrustRegistry,
            agentLoopReceiptLedger: priorState.agentLoopReceiptLedger,
            sourceCursors: priorState.sourceCursors,
            retentionSettings: priorState.retentionSettings,
            freshnessSettings: priorState.freshnessSettings,
            planningState: priorState.planningState,
            workspaceState: priorState.workspaceState
        )
        return AgentLoopIngestionPlan(
            state: state,
            projects: [],
            observations: [],
            evidence: [],
            sourceScan: SourceScanRecord(
                id: attemptID,
                sourceID: Self.sourceID,
                adapterSchemaVersion: AgentLoopReceiptPayload
                    .supportedSchemaVersion,
                startedAt: attemptedAt,
                completedAt: attemptedAt,
                health: .failed,
                coverage: .failed,
                discoveredCount: 0,
                acceptedCount: 0,
                failedCount: 1,
                warnings: [warning]
            ),
            outcome: nil,
            warning: "The agent loop receipt was rejected; prior state was preserved."
        )
    }
}
