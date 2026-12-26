import CryptoKit
import Foundation

public struct ProviderIngestionPlan: Sendable {
    public let state: DurableApplicationState
    public let projects: [ApplicationCommitProject]
    public let observations: [ProjectObservation]
    public let evidence: [EvidenceItem]
    public let sourceScan: SourceScanRecord
    public let warning: String?

    public init(
        state: DurableApplicationState,
        projects: [ApplicationCommitProject],
        observations: [ProjectObservation],
        evidence: [EvidenceItem],
        sourceScan: SourceScanRecord,
        warning: String?
    ) {
        self.state = state
        self.projects = projects
        self.observations = observations
        self.evidence = evidence
        self.sourceScan = sourceScan
        self.warning = warning
    }
}

/// Maps a validated passive export into the same append-only truth model used
/// by Local Git. Provider parsers never choose project identity themselves.
public struct ProviderIngestionPlanner: Sendable {
    private let projectionEngine: ProjectionEngine

    public init(projectionEngine: ProjectionEngine = ProjectionEngine()) {
        self.projectionEngine = projectionEngine
    }

    public func plan(
        envelope: ExplicitExportScanEnvelope,
        priorState: DurableApplicationState,
        histories: [ProjectID: ProjectHistory]
    ) -> ProviderIngestionPlan {
        let freshUntil = envelope.completedAt.addingTimeInterval(
            priorState.freshnessSettings.providerSeconds
        )
        let registry = IdentityRegistry(
            projects: priorState.identities,
            workspaces: priorState.workspaceIdentities,
            issues: priorState.identityIssues,
            aliases: priorState.identityAliases
        )
        var assignmentBySubject: [String: IdentityAssignment] = [:]
        var displayNameByProject: [ProjectID: String] = [:]
        var skippedUnbound = 0

        func subjectKey(_ subject: NormalizedProviderSubject) -> String {
            digest([
                subject.opaqueTaskID ?? "",
                subject.opaqueSessionID ?? "",
                subject.workspace?.workspacePath ?? "",
                subject.workspace?.gitCommonDirectory ?? "",
                subject.workspace?.repositoryFingerprint ?? "",
            ].joined(separator: "|"))
        }

        func existingAssignment(
            for subject: NormalizedProviderSubject
        ) -> IdentityAssignment? {
            assignmentBySubject[subjectKey(subject)]
        }

        func makeAssignment(
            for subject: NormalizedProviderSubject
        ) -> IdentityAssignment? {
            let key = subjectKey(subject)
            if let existing = assignmentBySubject[key] {
                return existing
            }
            guard
                let workspace = subject.workspace,
                let path = workspace.workspacePath,
                let common = workspace.gitCommonDirectory,
                let fingerprint = workspace.repositoryFingerprint,
                !path.isEmpty,
                !common.isEmpty,
                !fingerprint.isEmpty
            else {
                return nil
            }
            // An export is untrusted: it may only name a workspace that
            // Local Git already discovered, by its exact path and Git common
            // directory. It never creates or changes an identity; a record
            // that names anything else stays unbound (and coverage partial).
            guard let assignment = registry.existingAssignment(
                for: RepositoryIdentityInput(
                    workspacePath: path,
                    gitCommonDirectory: common,
                    repositoryFingerprint: fingerprint
                )
            ) else {
                return nil
            }
            assignmentBySubject[key] = assignment
            displayNameByProject[assignment.projectID] = URL(
                fileURLWithPath: path
            ).lastPathComponent
            return assignment
        }

        // Facts are immutable and keyed by deterministic IDs, so a re-imported
        // or cumulative export repeats IDs that are already durable. Those are
        // replays: they are projected from stored history and never written or
        // projected a second time. The same ID with different content is a
        // collision; the stored version is kept (contract: neither version
        // overwrites prior history) and the collision is reported.
        var storedObservations: [ObservationID: ProjectObservation] = [:]
        var storedEvidence: [EvidenceID: EvidenceItem] = [:]
        for history in histories.values {
            for observation in history.observations {
                storedObservations[observation.id] = observation
            }
            for item in history.evidence {
                storedEvidence[item.id] = item
            }
        }
        var replayedProjectIDs: Set<ProjectID> = []
        var contentCollisions = 0

        var observationsByProject: [ProjectID: [ProjectObservation]] = [:]
        for normalized in envelope.observations {
            guard let assignment = existingAssignment(for: normalized.subject)
                ?? makeAssignment(for: normalized.subject) else {
                skippedUnbound += 1
                continue
            }
            let projectID = registry.canonicalProjectID(assignment.projectID)
            let observation = ProjectObservation(
                id: ObservationID(
                    "provider:\(envelope.sourceID.rawValue):\(normalized.id)"
                ),
                projectID: projectID,
                workspaceID: assignment.workspaceID,
                sessionID: normalized.subject.opaqueSessionID.map {
                    SessionID($0)
                },
                sourceID: envelope.sourceID,
                trust: normalized.trust,
                payload: normalized.payload,
                observedAt: normalized.observedAt,
                effectiveAt: normalized.effectiveAt,
                sourceRevision: normalized.sourceRevision,
                expiresAt: normalized.expiresAt
            )
            if let stored = storedObservations[observation.id] {
                if rebind(stored, to: projectID) != observation {
                    contentCollisions += 1
                }
                replayedProjectIDs.insert(projectID)
                continue
            }
            observationsByProject[projectID, default: []].append(observation)
        }

        var evidenceByProject: [ProjectID: [EvidenceItem]] = [:]
        for normalized in envelope.evidence {
            guard let assignment = existingAssignment(for: normalized.subject)
                ?? makeAssignment(for: normalized.subject) else {
                skippedUnbound += 1
                continue
            }
            let projectID = registry.canonicalProjectID(assignment.projectID)
            let item = EvidenceItem(
                id: EvidenceID(
                    "provider:\(envelope.sourceID.rawValue):\(normalized.id)"
                ),
                projectID: projectID,
                sourceID: envelope.sourceID,
                kind: normalized.kind,
                trust: normalized.trust,
                summary: normalized.summary,
                revision: normalized.revision,
                dirtyFingerprint: normalized.dirtyFingerprint,
                observedAt: normalized.observedAt,
                // Only the export's own expiry is part of the immutable fact.
                // An import-time default would differ on every re-import of the
                // same record; provider freshness is bounded by the source
                // status (`freshUntil` below) instead.
                expiresAt: normalized.expiresAt
            )
            if let stored = storedEvidence[item.id] {
                if rebind(stored, to: projectID) != item {
                    contentCollisions += 1
                }
                replayedProjectIDs.insert(projectID)
                continue
            }
            evidenceByProject[projectID, default: []].append(item)
        }

        let effectiveCoverage: CoverageStatus = skippedUnbound > 0
            && envelope.coverage == .complete
            ? .partial
            : envelope.coverage
        let effectiveHealth: SourceHealth = skippedUnbound > 0
            && envelope.health == .healthy
            ? .critical
            : envelope.health
        var sourceWarnings = envelope.warnings.map {
            SourceWarning(code: $0.code.rawValue, detail: $0.message)
        }
        if skippedUnbound > 0 {
            sourceWarnings.append(
                SourceWarning(
                    code: "unresolved_workspace",
                    detail: "\(skippedUnbound) normalized item(s) lacked a complete project identity claim."
                )
            )
        }
        if contentCollisions > 0 {
            sourceWarnings.append(
                SourceWarning(
                    code: "duplicate_content_collision",
                    detail: "\(contentCollisions) item(s) reused an existing ID with different content; the stored version was kept."
                )
            )
        }
        let previousSource = priorState.sources.first { $0.id == envelope.sourceID }
        let source = SourceStatus(
            id: envelope.sourceID,
            name: envelope.provider == .codex ? "Codex export" : "Claude export",
            detail: "Passive explicit export using \(envelope.providerSchemaVersion ?? "unsupported schema").",
            health: effectiveHealth,
            coverage: effectiveCoverage,
            observedAt: envelope.completedAt,
            lastSuccessfulScanAt: effectiveCoverage == .complete
                || effectiveCoverage == .partial && effectiveHealth.isUsable
                ? envelope.completedAt
                : previousSource?.lastSuccessfulScanAt,
            currentScanID: envelope.scanID,
            freshUntil: effectiveHealth == .healthy ? freshUntil : nil,
            warnings: sourceWarnings
        )

        var snapshots = Dictionary(
            uniqueKeysWithValues: priorState.projects.map { ($0.id, $0) }
        )
        var commitProjects: [ProjectID: ApplicationCommitProject] = [:]
        let affectedIDs = Set(observationsByProject.keys)
            .union(evidenceByProject.keys)
            .union(replayedProjectIDs)
        for projectID in affectedIDs.sorted() {
            let history = combinedHistory(
                projectID: projectID,
                registry: registry,
                histories: histories
            )
            let prior = priorState.projects.first { $0.id == projectID }
            let displayName = history?.project.displayName
                ?? prior?.displayName
                ?? displayNameByProject[projectID]
                ?? "Imported project"
            commitProjects[projectID] = ApplicationCommitProject(
                id: projectID,
                displayName: displayName
            )
            snapshots[projectID] = projectionEngine.project(
                ProjectionInput(
                    projectID: projectID,
                    displayName: displayName,
                    observations: (history?.observations ?? [])
                        + (observationsByProject[projectID] ?? []),
                    evidence: (history?.evidence ?? [])
                        + (evidenceByProject[projectID] ?? []),
                    sourceStatuses: replacingSource(
                        in: prior?.sourceStatuses ?? [],
                        with: source
                    ),
                    repositoryState: repositoryState(from: prior),
                    asOf: envelope.completedAt
                )
            )
        }

        if effectiveHealth == .failed || effectiveHealth == .unsupported {
            for prior in priorState.projects where prior.sourceStatuses.contains(
                where: { $0.id == envelope.sourceID }
            ) {
                snapshots[prior.id] = projectionEngine.retainLastKnown(
                    prior,
                    replacingSourceStatuses: [source],
                    asOf: envelope.completedAt
                )
            }
        }

        var cursors = priorState.sourceCursors
        if skippedUnbound == 0, let cursor = envelope.continuationCursor,
           effectiveCoverage == .complete || effectiveCoverage == .partial {
            cursors[envelope.sourceID.rawValue] = cursor
        }
        var connections = priorState.passiveSourceConnections.filter {
            $0.id != envelope.sourceID
        }
        connections.append(
            PassiveSourceConnection(
                id: envelope.sourceID,
                provider: envelope.provider,
                providerSchemaVersion: envelope.providerSchemaVersion,
                authorizationState: envelope.authorizationState,
                capabilities: envelope.capabilities,
                lastAttemptAt: envelope.completedAt,
                lastSuccessfulImportAt: source.lastSuccessfulScanAt,
                coverage: effectiveCoverage,
                warningCodes: envelope.warnings.map(\.code),
                cursorPresent: cursors[envelope.sourceID.rawValue] != nil,
                lastExportDigest: envelope.exportDigest
            )
        )

        let state = DurableApplicationState(
            approvedRootPaths: priorState.approvedRootPaths,
            projects: snapshots.values.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            },
            sources: (priorState.sources.filter { $0.id != envelope.sourceID }
                + [source]).sorted { $0.id < $1.id },
            lastScanAt: priorState.lastScanAt,
            identities: registry.projects,
            workspaceIdentities: registry.workspaces,
            identityIssues: registry.issues,
            identityAliases: registry.aliases,
            passiveSourceConnections: connections.sorted { $0.id < $1.id },
            agentLoopTrustRegistry: priorState.agentLoopTrustRegistry,
            agentLoopReceiptLedger: priorState.agentLoopReceiptLedger,
            sourceCursors: cursors,
            retentionSettings: priorState.retentionSettings,
            freshnessSettings: priorState.freshnessSettings,
            planningState: priorState.planningState,
            workspaceState: priorState.workspaceState
        )
        return ProviderIngestionPlan(
            state: state,
            projects: commitProjects.values.sorted { $0.id < $1.id },
            observations: observationsByProject.values.flatMap { $0 }
                .sorted { $0.id < $1.id },
            evidence: evidenceByProject.values.flatMap { $0 }
                .sorted { $0.id < $1.id },
            sourceScan: SourceScanRecord(
                id: envelope.scanID,
                sourceID: envelope.sourceID,
                adapterSchemaVersion: ExplicitExportScanEnvelope
                    .adapterSchemaVersion,
                startedAt: envelope.startedAt,
                completedAt: envelope.completedAt,
                health: effectiveHealth,
                coverage: effectiveCoverage,
                discoveredCount: envelope.statistics.encounteredRecords,
                acceptedCount: envelope.statistics.acceptedRecords,
                failedCount: envelope.statistics.rejectedRecords
                    + skippedUnbound,
                warnings: sourceWarnings
            ),
            warning: skippedUnbound == 0
                ? nil
                : "Some provider records need a complete workspace identity before they can be linked."
        )
    }

    /// Records a pre-normalization import failure without advancing a cursor,
    /// creating project facts, or making prior provider state fresh.
    public func failedPlan(
        provider: ExplicitExportProvider,
        sourceID: SourceID,
        scanID: ScanID,
        attemptedAt: Date,
        priorState: DurableApplicationState,
        warningCode: ExplicitExportWarningCode
    ) -> ProviderIngestionPlan {
        let previousSource = priorState.sources.first { $0.id == sourceID }
        let warning = SourceWarning(
            code: warningCode.rawValue,
            detail: ExplicitExportWarning(
                code: warningCode,
                severity: .failure
            ).message
        )
        let source = SourceStatus(
            id: sourceID,
            name: provider == .codex ? "Codex export" : "Claude export",
            detail: "The selected passive export could not be read safely.",
            health: .failed,
            coverage: .failed,
            observedAt: attemptedAt,
            lastSuccessfulScanAt: previousSource?.lastSuccessfulScanAt,
            currentScanID: scanID,
            warnings: [warning]
        )
        let projects = priorState.projects.map { project in
            guard project.sourceStatuses.contains(where: { $0.id == sourceID })
            else {
                return project
            }
            return projectionEngine.retainLastKnown(
                project,
                replacingSourceStatuses: [source],
                asOf: attemptedAt
            )
        }
        let previousConnection = priorState.passiveSourceConnections.first {
            $0.id == sourceID
        }
        let connection = PassiveSourceConnection(
            id: sourceID,
            provider: provider,
            providerSchemaVersion: previousConnection?
                .providerSchemaVersion,
            authorizationState: .unknown,
            capabilities: [],
            lastAttemptAt: attemptedAt,
            lastSuccessfulImportAt: previousConnection?.lastSuccessfulImportAt,
            coverage: .failed,
            warningCodes: [warningCode],
            cursorPresent: priorState.sourceCursors[sourceID.rawValue] != nil,
            lastExportDigest: previousConnection?.lastExportDigest
        )
        let state = DurableApplicationState(
            approvedRootPaths: priorState.approvedRootPaths,
            projects: projects,
            sources: (priorState.sources.filter { $0.id != sourceID } + [source])
                .sorted { $0.id < $1.id },
            lastScanAt: priorState.lastScanAt,
            identities: priorState.identities,
            workspaceIdentities: priorState.workspaceIdentities,
            identityIssues: priorState.identityIssues,
            identityAliases: priorState.identityAliases,
            passiveSourceConnections: (
                priorState.passiveSourceConnections.filter { $0.id != sourceID }
                    + [connection]
            ).sorted { $0.id < $1.id },
            agentLoopTrustRegistry: priorState.agentLoopTrustRegistry,
            agentLoopReceiptLedger: priorState.agentLoopReceiptLedger,
            sourceCursors: priorState.sourceCursors,
            retentionSettings: priorState.retentionSettings,
            freshnessSettings: priorState.freshnessSettings,
            planningState: priorState.planningState,
            workspaceState: priorState.workspaceState
        )
        return ProviderIngestionPlan(
            state: state,
            projects: [],
            observations: [],
            evidence: [],
            sourceScan: SourceScanRecord(
                id: scanID,
                sourceID: sourceID,
                adapterSchemaVersion: ExplicitExportScanEnvelope
                    .adapterSchemaVersion,
                startedAt: attemptedAt,
                completedAt: attemptedAt,
                health: .failed,
                coverage: .failed,
                discoveredCount: 0,
                acceptedCount: 0,
                failedCount: 1,
                warnings: [warning]
            ),
            warning: "The provider import failed safely; prior state and cursor were preserved."
        )
    }

    private func replacingSource(
        in sources: [SourceStatus],
        with replacement: SourceStatus
    ) -> [SourceStatus] {
        sources.filter { $0.id != replacement.id } + [replacement]
    }

    private func repositoryState(
        from snapshot: ProjectSnapshot?
    ) -> RepositoryState? {
        // Only Local Git's own observation of the checkout defines the
        // current revision a claim binds to.
        guard let item = snapshot?.evidence.first(where: {
            $0.item.kind == .gitState && $0.freshness.isCurrent
                && $0.item.sourceID == LocalGitRefreshPlanner.sourceID
                && $0.item.trust == .localObservation
        })?.item else {
            return nil
        }
        return RepositoryState(
            revision: item.revision,
            dirtyFingerprint: item.dirtyFingerprint,
            observedAt: item.observedAt
        )
    }

    private func combinedHistory(
        projectID: ProjectID,
        registry: IdentityRegistry,
        histories: [ProjectID: ProjectHistory]
    ) -> ProjectHistory? {
        let relevantIDs = Set(
            [projectID] + registry.aliases.filter {
                $0.isActive && $0.toProjectID == projectID
            }.map(\.fromProjectID)
        )
        let relevant = relevantIDs.compactMap { histories[$0] }
        guard let primary = histories[projectID] ?? relevant.first else {
            return nil
        }
        return ProjectHistory(
            project: primary.project,
            observations: relevant.flatMap(\.observations).map {
                rebind($0, to: projectID)
            },
            evidence: relevant.flatMap(\.evidence).map {
                rebind($0, to: projectID)
            }
        )
    }

    private func rebind(_ value: ProjectObservation, to projectID: ProjectID) -> ProjectObservation {
        guard value.projectID != projectID else { return value }
        return ProjectObservation(
            id: value.id,
            projectID: projectID,
            workspaceID: value.workspaceID,
            sessionID: value.sessionID,
            sourceID: value.sourceID,
            trust: value.trust,
            payload: value.payload,
            observedAt: value.observedAt,
            effectiveAt: value.effectiveAt,
            sourceRevision: value.sourceRevision,
            supersedes: value.supersedes,
            retracts: value.retracts,
            expiresAt: value.expiresAt,
            scanContext: value.scanContext
        )
    }

    private func rebind(_ value: EvidenceItem, to projectID: ProjectID) -> EvidenceItem {
        guard value.projectID != projectID else { return value }
        return EvidenceItem(
            id: value.id,
            projectID: projectID,
            sourceID: value.sourceID,
            kind: value.kind,
            trust: value.trust,
            summary: value.summary,
            reference: value.reference,
            revision: value.revision,
            dirtyFingerprint: value.dirtyFingerprint,
            observedAt: value.observedAt,
            expiresAt: value.expiresAt
        )
    }

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
