import CryptoKit
import Foundation

public struct ProjectHistory: Sendable {
    public let project: StoredProject
    public let observations: [ProjectObservation]
    public let evidence: [EvidenceItem]

    public init(
        project: StoredProject,
        observations: [ProjectObservation],
        evidence: [EvidenceItem]
    ) {
        self.project = project
        self.observations = observations
        self.evidence = evidence
    }

    /// Merges a canonical project's history with the histories of active
    /// aliases that point at it, re-keyed to the canonical project, so every
    /// reprojection sees the same facts a scan would.
    public static func combining(
        projectID: ProjectID,
        aliases: [ProjectCanonicalAlias],
        histories: [ProjectID: ProjectHistory]
    ) -> ProjectHistory? {
        let relevantIDs = Set(
            [projectID]
                + aliases.filter {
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
                guard $0.projectID != projectID else { return $0 }
                return ProjectObservation(
                    id: $0.id,
                    projectID: projectID,
                    workspaceID: $0.workspaceID,
                    sessionID: $0.sessionID,
                    sourceID: $0.sourceID,
                    trust: $0.trust,
                    payload: $0.payload,
                    observedAt: $0.observedAt,
                    effectiveAt: $0.effectiveAt,
                    sourceRevision: $0.sourceRevision,
                    supersedes: $0.supersedes,
                    retracts: $0.retracts,
                    expiresAt: $0.expiresAt,
                    scanContext: $0.scanContext
                )
            },
            evidence: relevant.flatMap(\.evidence).map {
                guard $0.projectID != projectID else { return $0 }
                return EvidenceItem(
                    id: $0.id,
                    projectID: projectID,
                    sourceID: $0.sourceID,
                    kind: $0.kind,
                    trust: $0.trust,
                    summary: $0.summary,
                    reference: $0.reference,
                    revision: $0.revision,
                    dirtyFingerprint: $0.dirtyFingerprint,
                    observedAt: $0.observedAt,
                    expiresAt: $0.expiresAt
                )
            }
        )
    }
}

public struct LocalGitRefreshPlan: Sendable {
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

/// Produces one deterministic, transaction-ready Local Git refresh.
///
/// Discovery and Git I/O happen outside this value. The returned plan includes
/// immutable facts, evidence, identity updates, and the projection checkpoint
/// that must be committed together through `ProjectControlStore`.
public struct LocalGitRefreshPlanner: Sendable {
    public static let sourceID = SourceID("local-git")

    private let projectionEngine: ProjectionEngine
    /// Whether a workspace path still holds a Git checkout. The scanner skips
    /// some folders by design (below another repository, `vendor`,
    /// `node_modules`, packages), so "not seen" proves absence only if the
    /// checkout is really gone.
    private let workspaceStillExists: @Sendable (String) -> Bool
    /// Whether a folder the owner added without a Git repository is still there.
    private let folderExists: @Sendable (String) -> Bool

    public init(
        projectionEngine: ProjectionEngine = ProjectionEngine(),
        workspaceStillExists: @escaping @Sendable (String) -> Bool = { path in
            FileManager.default.fileExists(
                atPath: URL(fileURLWithPath: path).appendingPathComponent(".git").path
            )
        },
        folderExists: @escaping @Sendable (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    ) {
        self.projectionEngine = projectionEngine
        self.workspaceStillExists = workspaceStillExists
        self.folderExists = folderExists
    }

    public func plan(
        approvedRoots: [URL],
        results: [RepositoryInspectionResult],
        gaps: [SourceWarning] = [],
        scanID: ScanID,
        observedAt: Date,
        priorState: DurableApplicationState,
        histories: [ProjectID: ProjectHistory]
    ) -> LocalGitRefreshPlan {
        let sortedResults = results.sorted {
            $0.repository.workspaceURL.path.localizedStandardCompare(
                $1.repository.workspaceURL.path
            ) == .orderedAscending
        }
        let failed = sortedResults.filter { !$0.succeeded }
        // A folder that could not be read may hold any project not seen now.
        let isComplete = failed.isEmpty && gaps.isEmpty
        let coverage: CoverageStatus = isComplete ? .complete : .partial
        let globalHealth: SourceHealth = isComplete ? .healthy : .critical
        let freshnessDeadline = observedAt.addingTimeInterval(
            priorState.freshnessSettings.localGitSeconds
        )
        let warnings = failureWarnings(failed) + gaps
        let globalSource = SourceStatus(
            id: Self.sourceID,
            name: "Local Git",
            detail: gaps.isEmpty
                ? sourceDetail(repositoryCount: sortedResults.count, failureCount: failed.count)
                : "\(sortedResults.count - failed.count) repositories read; some approved folders could not be read.",
            health: globalHealth,
            coverage: coverage,
            observedAt: observedAt,
            lastSuccessfulScanAt: isComplete
                ? observedAt
                : priorState.sources.first(where: { $0.id == Self.sourceID })?
                    .lastSuccessfulScanAt,
            currentScanID: scanID,
            freshUntil: isComplete ? freshnessDeadline : nil,
            warnings: warnings
        )
        let successfulProjectSource = SourceStatus(
            id: Self.sourceID,
            name: "Local Git",
            detail: "Repository read without writing to it.",
            health: .healthy,
            coverage: .complete,
            observedAt: observedAt,
            lastSuccessfulScanAt: observedAt,
            currentScanID: scanID,
            freshUntil: freshnessDeadline
        )

        var registry = IdentityRegistry(
            projects: priorState.identities,
            workspaces: priorState.workspaceIdentities,
            issues: priorState.identityIssues,
            aliases: priorState.identityAliases
        )
        var newObservations: [ProjectObservation] = []
        var newEvidence: [EvidenceItem] = []
        var commitProjects: [ProjectID: ApplicationCommitProject] = [:]
        var snapshots: [ProjectID: ProjectSnapshot] = [:]
        var seenWorkspaceIDs: Set<WorkspaceID> = []
        for result in sortedResults {
            guard let metadata = result.metadata else {
                let path = result.repository.workspaceURL.standardizedFileURL.path
                let assignment = registry.registerDiscoveredWorkspace(
                    path: path,
                    suggestedProjectID: ProjectID(
                        digest("discovered-project|\(path)")
                    ),
                    suggestedWorkspaceID: WorkspaceID(
                        digest("workspace|\(path)")
                    ),
                    observedAt: observedAt
                )
                let projectID = registry.canonicalProjectID(assignment.projectID)
                seenWorkspaceIDs.insert(assignment.workspaceID)
                let displayName = result.repository.workspaceURL.lastPathComponent
                commitProjects[projectID] = ApplicationCommitProject(
                    id: projectID,
                    displayName: displayName
                )
                let failureSource = SourceStatus(
                    id: Self.sourceID,
                    name: "Local Git",
                    detail: "This discovered repository could not be inspected.",
                    health: .failed,
                    coverage: .failed,
                    observedAt: observedAt,
                    lastSuccessfulScanAt: priorSnapshot(
                        projectID: projectID,
                        priorState: priorState
                    )?.sourceStatuses.first { $0.id == Self.sourceID }?
                        .lastSuccessfulScanAt,
                    currentScanID: scanID,
                    warnings: [
                        SourceWarning(
                            code: result.failure?.rawValue ?? "inspection_failed",
                            detail: "Repository inspection failed without exposing filesystem details."
                        )
                    ]
                )
                let presence = ProjectObservation(
                    id: ObservationID(
                        digest(
                            "observation|\(scanID.rawValue)|\(assignment.workspaceID.rawValue)|discovered"
                        )
                    ),
                    projectID: projectID,
                    workspaceID: assignment.workspaceID,
                    sourceID: Self.sourceID,
                    trust: .localObservation,
                    payload: .projectPresent,
                    observedAt: observedAt,
                    effectiveAt: observedAt,
                    scanContext: ScanContext(
                        scanID: scanID,
                        completedAt: observedAt,
                        coverage: .partial,
                        isCurrent: true
                    )
                )
                newObservations.append(presence)
                let history = combinedHistory(
                    projectID: projectID,
                    registry: registry,
                    histories: histories
                )
                snapshots[projectID] = projectionEngine.project(
                    ProjectionInput(
                        projectID: projectID,
                        displayName: history?.project.displayName ?? displayName,
                        observations: (history?.observations ?? []) + [presence],
                        evidence: history?.evidence ?? [],
                        sourceStatuses: replacingLocalGitSource(
                            in: priorSnapshot(
                                projectID: projectID,
                                priorState: priorState
                            )?.sourceStatuses ?? [],
                            with: failureSource
                        ),
                        repositoryState: nil,
                        asOf: observedAt
                    )
                )
                continue
            }

            let path = result.repository.workspaceURL.standardizedFileURL.path
            let identityInput = RepositoryIdentityInput(
                workspacePath: path,
                gitCommonDirectory: metadata.gitCommonDirectory,
                repositoryFingerprint: metadata.identityFingerprint
            )
            // Checkpoints written before the identity registry keyed each
            // project by this legacy digest and recorded no identities. Reuse
            // that ID when a prior snapshot carries it, so an upgraded
            // portfolio keeps one project per repository instead of a new copy
            // plus a retained ghost. Existing identities still take precedence.
            let legacyProjectID = ProjectID(
                digest(
                    "workspace:\(result.repository.workspaceURL.path)|repository:\(metadata.identityFingerprint)"
                )
            )
            let suggestedProjectID = priorState.projects.contains(where: { $0.id == legacyProjectID })
                ? legacyProjectID
                : ProjectID(digest("project|\(path)|\(metadata.identityFingerprint)"))
            let suggestedWorkspaceID = WorkspaceID(digest("workspace|\(path)"))
            let assignment = registry.reconcile(
                identityInput,
                suggestedProjectID: suggestedProjectID,
                suggestedWorkspaceID: suggestedWorkspaceID,
                issueID: IdentityIssueID(
                    digest("identity-issue|\(path)|\(metadata.identityFingerprint)")
                ),
                observedAt: observedAt
            )
            let projectID = registry.canonicalProjectID(assignment.projectID)
            seenWorkspaceIDs.insert(assignment.workspaceID)
            let displayName = result.repository.workspaceURL.lastPathComponent
            commitProjects[projectID] = ApplicationCommitProject(
                id: projectID,
                displayName: displayName
            )

            let revision = metadata.head ?? "unborn"
            let scanContext = ScanContext(
                scanID: scanID,
                completedAt: observedAt,
                coverage: coverage,
                isCurrent: true
            )
            let presence = ProjectObservation(
                id: ObservationID(
                    digest(
                        "observation|\(scanID.rawValue)|\(assignment.workspaceID.rawValue)|present"
                    )
                ),
                projectID: projectID,
                workspaceID: assignment.workspaceID,
                sourceID: Self.sourceID,
                trust: .localObservation,
                payload: .projectPresent,
                observedAt: observedAt,
                effectiveAt: observedAt,
                sourceRevision: revision,
                scanContext: scanContext
            )
            let item = EvidenceItem(
                id: EvidenceID(
                    digest(
                        "evidence|\(scanID.rawValue)|\(assignment.workspaceID.rawValue)|git"
                    )
                ),
                projectID: projectID,
                sourceID: Self.sourceID,
                kind: .gitState,
                trust: .localObservation,
                summary: gitSummary(metadata),
                revision: revision,
                dirtyFingerprint: metadata.dirtyFingerprint,
                observedAt: observedAt,
                expiresAt: freshnessDeadline
            )
            newObservations.append(presence)
            newEvidence.append(item)
            let repositoryState = RepositoryState(
                revision: revision,
                dirtyFingerprint: metadata.dirtyFingerprint,
                observedAt: observedAt
            )
            let history = combinedHistory(
                projectID: projectID,
                registry: registry,
                histories: histories
            )
            snapshots[projectID] = projectionEngine.project(
                ProjectionInput(
                    projectID: projectID,
                    displayName: history?.project.displayName ?? displayName,
                    observations: (history?.observations ?? []) + [presence],
                    evidence: (history?.evidence ?? []) + [item],
                    sourceStatuses: replacingLocalGitSource(
                        in: priorSnapshot(
                            projectID: projectID,
                            priorState: priorState
                        )?.sourceStatuses ?? [],
                        with: successfulProjectSource
                    ),
                    repositoryState: repositoryState,
                    asOf: observedAt
                )
            )
        }

        // Folders the owner added as projects. They are only known to exist:
        // there is no revision, so they carry no Git evidence.
        let repositoryPaths = Set(sortedResults.map { $0.repository.workspaceURL.standardizedFileURL.path })
        let trackedFolders = Set((priorState.workspaceState.trackedFolders ?? [])
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            .subtracting(repositoryPaths)
        for path in trackedFolders.sorted() where folderExists(path) {
            let assignment = registry.registerDiscoveredWorkspace(
                path: path,
                suggestedProjectID: ProjectID(digest("discovered-project|\(path)")),
                suggestedWorkspaceID: WorkspaceID(digest("workspace|\(path)")),
                observedAt: observedAt
            )
            let projectID = registry.canonicalProjectID(assignment.projectID)
            seenWorkspaceIDs.insert(assignment.workspaceID)
            guard snapshots[projectID] == nil else { continue }
            let displayName = URL(fileURLWithPath: path).lastPathComponent
            commitProjects[projectID] = ApplicationCommitProject(id: projectID, displayName: displayName)
            let presence = ProjectObservation(
                id: ObservationID(digest(
                    "observation|\(scanID.rawValue)|\(assignment.workspaceID.rawValue)|folder"
                )),
                projectID: projectID,
                workspaceID: assignment.workspaceID,
                sourceID: Self.sourceID,
                trust: .localObservation,
                payload: .projectPresent,
                observedAt: observedAt,
                effectiveAt: observedAt,
                scanContext: ScanContext(
                    scanID: scanID, completedAt: observedAt, coverage: coverage, isCurrent: true
                )
            )
            newObservations.append(presence)
            let history = combinedHistory(projectID: projectID, registry: registry, histories: histories)
            snapshots[projectID] = projectionEngine.project(
                ProjectionInput(
                    projectID: projectID,
                    displayName: history?.project.displayName ?? displayName,
                    observations: (history?.observations ?? []) + [presence],
                    evidence: history?.evidence ?? [],
                    sourceStatuses: replacingLocalGitSource(
                        in: priorSnapshot(projectID: projectID, priorState: priorState)?.sourceStatuses ?? [],
                        with: SourceStatus(
                            id: Self.sourceID,
                            name: "Local Git",
                            detail: "A folder you added. It holds no Git repository.",
                            health: .healthy,
                            coverage: .complete,
                            observedAt: observedAt,
                            lastSuccessfulScanAt: observedAt,
                            currentScanID: scanID,
                            freshUntil: freshnessDeadline
                        )
                    ),
                    repositoryState: nil,
                    asOf: observedAt
                )
            )
        }

        if coverage == .complete {
            appendAuthoritativeAbsence(
                approvedRoots: approvedRoots,
                scanID: scanID,
                observedAt: observedAt,
                source: successfulProjectSource,
                priorState: priorState,
                histories: histories,
                registry: registry,
                seenWorkspaceIDs: seenWorkspaceIDs,
                observations: &newObservations,
                projects: &commitProjects,
                snapshots: &snapshots
            )
        }

        for prior in priorState.projects where snapshots[prior.id] == nil {
            guard registry.canonicalProjectID(prior.id) == prior.id else {
                continue
            }
            let localStatus: SourceStatus
            if coverage == .partial {
                localStatus = SourceStatus(
                    id: Self.sourceID,
                    name: "Local Git",
                    detail: "The portfolio scan was partial; no absence was inferred.",
                    health: .critical,
                    coverage: .partial,
                    observedAt: observedAt,
                    lastSuccessfulScanAt: prior.sourceStatuses.first {
                        $0.id == Self.sourceID
                    }?.lastSuccessfulScanAt,
                    currentScanID: scanID,
                    warnings: warnings
                )
            } else {
                localStatus = SourceStatus(
                    id: Self.sourceID,
                    name: "Local Git",
                    detail: "Project is outside the folders approved for this scan.",
                    health: .unknown,
                    coverage: .notScanned,
                    observedAt: observedAt,
                    lastSuccessfulScanAt: prior.sourceStatuses.first {
                        $0.id == Self.sourceID
                    }?.lastSuccessfulScanAt,
                    currentScanID: scanID
                )
            }
            snapshots[prior.id] = projectionEngine.retainLastKnown(
                prior,
                replacingSourceStatuses: [localStatus],
                asOf: observedAt
            )
        }

        let nextProjects = snapshots.values.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let nextSources = priorState.sources.filter { $0.id != Self.sourceID }
            + [globalSource]
        let state = DurableApplicationState(
            approvedRootPaths: approvedRoots.map(\.path),
            projects: nextProjects,
            sources: nextSources.sorted { $0.id < $1.id },
            lastScanAt: observedAt,
            identities: registry.projects,
            workspaceIdentities: registry.workspaces,
            identityIssues: registry.issues,
            identityAliases: registry.aliases,
            passiveSourceConnections: priorState.passiveSourceConnections,
            agentLoopTrustRegistry: priorState.agentLoopTrustRegistry,
            agentLoopReceiptLedger: priorState.agentLoopReceiptLedger,
            sourceCursors: priorState.sourceCursors,
            retentionSettings: priorState.retentionSettings,
            freshnessSettings: priorState.freshnessSettings,
            planningState: priorState.planningState,
            workspaceState: priorState.workspaceState
        )
        return LocalGitRefreshPlan(
            state: state,
            projects: commitProjects.values.sorted { $0.id < $1.id },
            observations: newObservations.sorted { $0.id < $1.id },
            evidence: newEvidence.sorted { $0.id < $1.id },
            sourceScan: SourceScanRecord(
                id: scanID,
                sourceID: Self.sourceID,
                adapterSchemaVersion: "project-control.local-git.v1",
                startedAt: observedAt,
                completedAt: observedAt,
                health: globalHealth,
                coverage: coverage,
                discoveredCount: sortedResults.count,
                acceptedCount: sortedResults.count - failed.count,
                failedCount: failed.count,
                warnings: warnings
            ),
            warning: !failed.isEmpty
                ? "\(failed.count == 1 ? "1 repository" : "\(failed.count) repositories") could not be read; no absence was inferred for the partial scan."
                : gaps.isEmpty ? nil : "Some approved folders could not be read; no absence was inferred for the partial scan."
        )
    }

    public func failedPlan(
        approvedRoots: [URL],
        scanID: ScanID,
        observedAt: Date,
        priorState: DurableApplicationState,
        warningCode: String
    ) -> LocalGitRefreshPlan {
        let priorLocal = priorState.sources.first { $0.id == Self.sourceID }
        let failedSource = SourceStatus(
            id: Self.sourceID,
            name: "Local Git",
            detail: "The approved-root scan failed; no absence was inferred.",
            health: .failed,
            coverage: .failed,
            observedAt: observedAt,
            lastSuccessfulScanAt: priorLocal?.lastSuccessfulScanAt,
            currentScanID: scanID,
            warnings: [
                SourceWarning(
                    code: warningCode,
                    detail: "Discovery failed without exposing filesystem details."
                )
            ]
        )
        let projects = priorState.projects.map {
            projectionEngine.retainLastKnown(
                $0,
                replacingSourceStatuses: [failedSource],
                asOf: observedAt
            )
        }
        let state = DurableApplicationState(
            approvedRootPaths: approvedRoots.map(\.path),
            projects: projects,
            sources: priorState.sources.filter { $0.id != Self.sourceID }
                + [failedSource],
            lastScanAt: observedAt,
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
        return LocalGitRefreshPlan(
            state: state,
            projects: [],
            observations: [],
            evidence: [],
            sourceScan: SourceScanRecord(
                id: scanID,
                sourceID: Self.sourceID,
                adapterSchemaVersion: "project-control.local-git.v1",
                startedAt: observedAt,
                completedAt: observedAt,
                health: .failed,
                coverage: .failed,
                discoveredCount: 0,
                acceptedCount: 0,
                failedCount: 1,
                warnings: failedSource.warnings
            ),
            warning: "The read-only scan failed; existing project state was preserved."
        )
    }

    private func appendAuthoritativeAbsence(
        approvedRoots: [URL],
        scanID: ScanID,
        observedAt: Date,
        source: SourceStatus,
        priorState: DurableApplicationState,
        histories: [ProjectID: ProjectHistory],
        registry: IdentityRegistry,
        seenWorkspaceIDs: Set<WorkspaceID>,
        observations: inout [ProjectObservation],
        projects: inout [ProjectID: ApplicationCommitProject],
        snapshots: inout [ProjectID: ProjectSnapshot]
    ) {
        let grouped = Dictionary(grouping: registry.workspaces) {
            registry.canonicalProjectID($0.projectID)
        }
        for (projectID, workspaces) in grouped.sorted(by: { $0.key < $1.key }) {
            guard snapshots[projectID] == nil,
                  !workspaces.isEmpty,
                  workspaces.allSatisfy({ path($0.currentPath, isInside: approvedRoots) }),
                  workspaces.allSatisfy({ !seenWorkspaceIDs.contains($0.id) }),
                  // Absence needs proof: a checkout the scan skipped still exists.
                  !workspaces.contains(where: { workspaceStillExists($0.currentPath) }) else {
                continue
            }
            guard let prior = priorSnapshot(
                projectID: projectID,
                priorState: priorState
            ) else {
                continue
            }
            let absence = ProjectObservation(
                id: ObservationID(
                    digest("observation|\(scanID.rawValue)|\(projectID.rawValue)|absent")
                ),
                projectID: projectID,
                sourceID: Self.sourceID,
                trust: .localObservation,
                payload: .projectAbsent,
                observedAt: observedAt,
                effectiveAt: observedAt,
                scanContext: ScanContext(
                    scanID: scanID,
                    completedAt: observedAt,
                    coverage: .complete,
                    isCurrent: true
                )
            )
            observations.append(absence)
            projects[projectID] = ApplicationCommitProject(
                id: projectID,
                displayName: prior.displayName
            )
            let history = combinedHistory(
                projectID: projectID,
                registry: registry,
                histories: histories
            )
            snapshots[projectID] = projectionEngine.project(
                ProjectionInput(
                    projectID: projectID,
                    displayName: history?.project.displayName ?? prior.displayName,
                    observations: (history?.observations ?? []) + [absence],
                    evidence: history?.evidence ?? [],
                    sourceStatuses: replacingLocalGitSource(
                        in: prior.sourceStatuses,
                        with: source
                    ),
                    repositoryState: nil,
                    asOf: observedAt
                )
            )
        }
    }

    private func combinedHistory(
        projectID: ProjectID,
        registry: IdentityRegistry,
        histories: [ProjectID: ProjectHistory]
    ) -> ProjectHistory? {
        ProjectHistory.combining(
            projectID: projectID,
            aliases: registry.aliases,
            histories: histories
        )
    }

    private func priorSnapshot(
        projectID: ProjectID,
        priorState: DurableApplicationState
    ) -> ProjectSnapshot? {
        priorState.projects.first { $0.id == projectID }
    }

    private func replacingLocalGitSource(
        in sources: [SourceStatus],
        with replacement: SourceStatus
    ) -> [SourceStatus] {
        sources.filter { $0.id != Self.sourceID } + [replacement]
    }

    private func failureWarnings(
        _ failed: [RepositoryInspectionResult]
    ) -> [SourceWarning] {
        Dictionary(grouping: failed, by: {
            $0.failure?.rawValue ?? "inspection_failed"
        })
        .map { code, values in
            SourceWarning(
                code: code,
                detail: "\(values.count) repository inspection(s) reported this bounded failure."
            )
        }
        .sorted { $0.code < $1.code }
    }

    private func sourceDetail(
        repositoryCount: Int,
        failureCount: Int
    ) -> String {
        if repositoryCount == 0 {
            return "No Git repositories found in the approved folders."
        }
        if failureCount == 0 {
            return repositoryCount == 1
                ? "1 repository read without writing to it."
                : "\(repositoryCount) repositories read without writing to them."
        }
        return "\(repositoryCount - failureCount) of \(repositoryCount) repositories read; failures remain unknown."
    }

    private func gitSummary(_ metadata: GitRepositoryMetadata) -> String {
        let revision = metadata.head.map { String($0.prefix(10)) } ?? "unborn"
        return "Git \(revision), \(metadata.isDirty ? "modified" : "clean")"
    }

    private func path(_ candidatePath: String, isInside roots: [URL]) -> Bool {
        let candidate = URL(fileURLWithPath: candidatePath)
            .standardizedFileURL.pathComponents
        return roots.contains { root in
            let rootComponents = root.standardizedFileURL.pathComponents
            return candidate.count >= rootComponents.count
                && Array(candidate.prefix(rootComponents.count)) == rootComponents
        }
    }

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
