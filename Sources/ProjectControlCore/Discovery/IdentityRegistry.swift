import Foundation

public struct PersistedWorkspaceIdentity: Identifiable, Codable, Equatable, Sendable {
    public let id: WorkspaceID
    public var projectID: ProjectID
    public var currentPath: String
    public var confirmedPaths: Set<String>
    public var gitCommonDirectory: String
    public var repositoryFingerprints: Set<String>
    public var lastSeenAt: Date

    public init(
        id: WorkspaceID,
        projectID: ProjectID,
        currentPath: String,
        confirmedPaths: Set<String> = [],
        gitCommonDirectory: String,
        repositoryFingerprints: Set<String>,
        lastSeenAt: Date
    ) {
        self.id = id
        self.projectID = projectID
        self.currentPath = Self.normalize(currentPath)
        self.confirmedPaths = Set(confirmedPaths.map(Self.normalize))
        self.gitCommonDirectory = gitCommonDirectory.isEmpty
            ? ""
            : Self.normalize(gitCommonDirectory)
        self.repositoryFingerprints = repositoryFingerprints
        self.lastSeenAt = lastSeenAt
    }

    private static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

public enum IdentityIssueKind: String, Codable, Equatable, Sendable {
    case fingerprintCandidate = "fingerprint_candidate"
    case exactEvidenceConflict = "exact_evidence_conflict"
}

public struct IdentityIssue: Identifiable, Codable, Equatable, Sendable {
    public let id: IdentityIssueID
    public let provisionalProjectID: ProjectID
    public let workspaceID: WorkspaceID
    public let workspacePath: String
    public let repositoryFingerprint: String
    public let kind: IdentityIssueKind
    public let candidateProjectIDs: [ProjectID]
    public let basis: String
    public let observedAt: Date

    public init(
        id: IdentityIssueID,
        provisionalProjectID: ProjectID,
        workspaceID: WorkspaceID,
        workspacePath: String,
        repositoryFingerprint: String,
        kind: IdentityIssueKind,
        candidateProjectIDs: [ProjectID],
        basis: String,
        observedAt: Date
    ) {
        self.id = id
        self.provisionalProjectID = provisionalProjectID
        self.workspaceID = workspaceID
        self.workspacePath = URL(fileURLWithPath: workspacePath)
            .standardizedFileURL.path
        self.repositoryFingerprint = repositoryFingerprint
        self.kind = kind
        self.candidateProjectIDs = candidateProjectIDs.sorted()
        self.basis = basis
        self.observedAt = observedAt
    }
}

public struct ProjectCanonicalAlias: Identifiable, Codable, Equatable, Sendable {
    public let id: IdentityAliasID
    public let fromProjectID: ProjectID
    public let toProjectID: ProjectID
    public let workspaceID: WorkspaceID
    public let workspacePath: String
    public let repositoryFingerprint: String
    public let confirmedAt: Date
    public var revokedAt: Date?

    public init(
        id: IdentityAliasID,
        fromProjectID: ProjectID,
        toProjectID: ProjectID,
        workspaceID: WorkspaceID,
        workspacePath: String,
        repositoryFingerprint: String,
        confirmedAt: Date,
        revokedAt: Date? = nil
    ) {
        self.id = id
        self.fromProjectID = fromProjectID
        self.toProjectID = toProjectID
        self.workspaceID = workspaceID
        self.workspacePath = URL(fileURLWithPath: workspacePath)
            .standardizedFileURL.path
        self.repositoryFingerprint = repositoryFingerprint
        self.confirmedAt = confirmedAt
        self.revokedAt = revokedAt
    }

    public var isActive: Bool { revokedAt == nil }
}

public enum IdentityAssignmentStatus: String, Codable, Equatable, Sendable {
    case matched
    case created
    case needsConfirmation = "needs_confirmation"
}

public struct IdentityAssignment: Equatable, Sendable {
    public let projectID: ProjectID
    public let workspaceID: WorkspaceID
    public let status: IdentityAssignmentStatus
    public let matchBasis: IdentityMatchBasis?
    public let issueID: IdentityIssueID?

    public init(
        projectID: ProjectID,
        workspaceID: WorkspaceID,
        status: IdentityAssignmentStatus,
        matchBasis: IdentityMatchBasis? = nil,
        issueID: IdentityIssueID? = nil
    ) {
        self.projectID = projectID
        self.workspaceID = workspaceID
        self.status = status
        self.matchBasis = matchBasis
        self.issueID = issueID
    }
}

/// Mutable, deterministic identity state used while reconciling one scan.
/// Fingerprint-only matches are persisted as issues and never auto-merged.
public struct IdentityRegistry: Sendable {
    public private(set) var projects: [PersistedProjectIdentity]
    public private(set) var workspaces: [PersistedWorkspaceIdentity]
    public private(set) var issues: [IdentityIssue]
    public private(set) var aliases: [ProjectCanonicalAlias]

    private let resolver: IdentityResolver

    public init(
        projects: [PersistedProjectIdentity] = [],
        workspaces: [PersistedWorkspaceIdentity] = [],
        issues: [IdentityIssue] = [],
        aliases: [ProjectCanonicalAlias] = [],
        resolver: IdentityResolver = IdentityResolver()
    ) {
        self.projects = projects.sorted { $0.projectID < $1.projectID }
        self.workspaces = workspaces.sorted { $0.id < $1.id }
        self.issues = issues.sorted { $0.id < $1.id }
        self.aliases = aliases.sorted { $0.id < $1.id }
        self.resolver = resolver
    }

    /// A read-only binding for an untrusted claim, such as a provider export
    /// record: the existing workspace identity whose stored path (current or
    /// confirmed) and Git common directory both equal the claim's. It never
    /// creates, extends, or rewrites an identity, so an imported file cannot
    /// plant paths, attach a workspace to another project, or change what
    /// Local Git discovered. Anything else is unbound.
    public func existingAssignment(
        for input: RepositoryIdentityInput
    ) -> IdentityAssignment? {
        guard let workspace = workspaces.first(where: {
            ($0.currentPath == input.workspacePath
                || $0.confirmedPaths.contains(input.workspacePath))
                && !$0.gitCommonDirectory.isEmpty
                && $0.gitCommonDirectory == input.gitCommonDirectory
        }) else {
            return nil
        }
        return IdentityAssignment(
            projectID: canonicalProjectID(workspace.projectID),
            workspaceID: workspace.id,
            status: .matched,
            matchBasis: .exactWorkspacePath
        )
    }

    public mutating func reconcile(
        _ input: RepositoryIdentityInput,
        suggestedProjectID: ProjectID,
        suggestedWorkspaceID: WorkspaceID,
        issueID: IdentityIssueID,
        observedAt: Date
    ) -> IdentityAssignment {
        if let existingIndex = workspaces.firstIndex(where: {
            $0.currentPath == input.workspacePath
                || $0.confirmedPaths.contains(input.workspacePath)
        }) {
            let projectID = canonicalProjectID(workspaces[existingIndex].projectID)
            let workspaceID = workspaces[existingIndex].id
            updateWorkspace(
                at: existingIndex,
                projectID: projectID,
                input: input,
                observedAt: observedAt
            )
            registerProjectEvidence(projectID: projectID, input: input)
            return IdentityAssignment(
                projectID: projectID,
                workspaceID: workspaceID,
                status: .matched,
                matchBasis: .exactWorkspacePath
            )
        }

        let resolution = resolver.resolve(
            input,
            among: projects.map(\.resolverIdentity)
        )
        switch resolution {
        case let .matched(rawProjectID, basis):
            let projectID = canonicalProjectID(ProjectID(rawProjectID))
            registerWorkspace(
                id: suggestedWorkspaceID,
                projectID: projectID,
                input: input,
                observedAt: observedAt
            )
            registerProjectEvidence(projectID: projectID, input: input)
            return IdentityAssignment(
                projectID: projectID,
                workspaceID: suggestedWorkspaceID,
                status: .matched,
                matchBasis: basis
            )

        case let .candidate(candidates) where !candidates.isEmpty:
            registerWorkspace(
                id: suggestedWorkspaceID,
                projectID: suggestedProjectID,
                input: input,
                observedAt: observedAt
            )
            registerProjectEvidence(projectID: suggestedProjectID, input: input)
            upsertIssue(
                IdentityIssue(
                    id: issueID,
                    provisionalProjectID: suggestedProjectID,
                    workspaceID: suggestedWorkspaceID,
                    workspacePath: input.workspacePath,
                    repositoryFingerprint: input.repositoryFingerprint,
                    kind: .fingerprintCandidate,
                    candidateProjectIDs: candidates.map { ProjectID($0.projectID) },
                    basis: IdentityCandidateBasis.repositoryFingerprintOnly.rawValue,
                    observedAt: observedAt
                )
            )
            return IdentityAssignment(
                projectID: suggestedProjectID,
                workspaceID: suggestedWorkspaceID,
                status: .needsConfirmation,
                issueID: issueID
            )

        case let .conflict(rawProjectIDs, basis):
            registerWorkspace(
                id: suggestedWorkspaceID,
                projectID: suggestedProjectID,
                input: input,
                observedAt: observedAt
            )
            registerProjectEvidence(projectID: suggestedProjectID, input: input)
            upsertIssue(
                IdentityIssue(
                    id: issueID,
                    provisionalProjectID: suggestedProjectID,
                    workspaceID: suggestedWorkspaceID,
                    workspacePath: input.workspacePath,
                    repositoryFingerprint: input.repositoryFingerprint,
                    kind: .exactEvidenceConflict,
                    candidateProjectIDs: rawProjectIDs.map { ProjectID($0) },
                    basis: basis.rawValue,
                    observedAt: observedAt
                )
            )
            return IdentityAssignment(
                projectID: suggestedProjectID,
                workspaceID: suggestedWorkspaceID,
                status: .needsConfirmation,
                issueID: issueID
            )

        case .candidate:
            registerWorkspace(
                id: suggestedWorkspaceID,
                projectID: suggestedProjectID,
                input: input,
                observedAt: observedAt
            )
            registerProjectEvidence(projectID: suggestedProjectID, input: input)
            return IdentityAssignment(
                projectID: suggestedProjectID,
                workspaceID: suggestedWorkspaceID,
                status: .created
            )
        }
    }

    /// Registers a path that discovery proved exists even when Git metadata
    /// could not be inspected. No repository fingerprint or common-directory
    /// claim is invented. A later successful inspection at the same path
    /// enriches this workspace through the normal strong-evidence path.
    public mutating func registerDiscoveredWorkspace(
        path: String,
        suggestedProjectID: ProjectID,
        suggestedWorkspaceID: WorkspaceID,
        observedAt: Date
    ) -> IdentityAssignment {
        let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        if let index = workspaces.firstIndex(where: {
            $0.currentPath == normalizedPath
                || $0.confirmedPaths.contains(normalizedPath)
        }) {
            let projectID = canonicalProjectID(workspaces[index].projectID)
            workspaces[index].projectID = projectID
            workspaces[index].currentPath = normalizedPath
            workspaces[index].lastSeenAt = observedAt
            ensureProject(projectID)
            if let projectIndex = projects.firstIndex(where: {
                $0.projectID == projectID
            }) {
                projects[projectIndex].workspacePaths.insert(normalizedPath)
            }
            return IdentityAssignment(
                projectID: projectID,
                workspaceID: workspaces[index].id,
                status: .matched,
                matchBasis: .exactWorkspacePath
            )
        }

        ensureProject(suggestedProjectID)
        workspaces.append(
            PersistedWorkspaceIdentity(
                id: suggestedWorkspaceID,
                projectID: suggestedProjectID,
                currentPath: normalizedPath,
                gitCommonDirectory: "",
                repositoryFingerprints: [],
                lastSeenAt: observedAt
            )
        )
        workspaces.sort { $0.id < $1.id }
        if let projectIndex = projects.firstIndex(where: {
            $0.projectID == suggestedProjectID
        }) {
            projects[projectIndex].workspacePaths.insert(normalizedPath)
        }
        return IdentityAssignment(
            projectID: suggestedProjectID,
            workspaceID: suggestedWorkspaceID,
            status: .created
        )
    }

    @discardableResult
    public mutating func confirm(
        issueID: IdentityIssueID,
        targetProjectID: ProjectID,
        aliasID: IdentityAliasID,
        at confirmedAt: Date
    ) -> ProjectCanonicalAlias? {
        // A merge is the owner's choice among the issue's own candidates;
        // the registry enforces that itself rather than trusting its caller.
        guard
            let issueIndex = issues.firstIndex(where: { $0.id == issueID }),
            issues[issueIndex].candidateProjectIDs.contains(targetProjectID),
            targetProjectID != issues[issueIndex].provisionalProjectID,
            projects.contains(where: { $0.projectID == targetProjectID })
        else {
            return nil
        }
        let issue = issues.remove(at: issueIndex)
        let alias = ProjectCanonicalAlias(
            id: aliasID,
            fromProjectID: issue.provisionalProjectID,
            toProjectID: targetProjectID,
            workspaceID: issue.workspaceID,
            workspacePath: issue.workspacePath,
            repositoryFingerprint: issue.repositoryFingerprint,
            confirmedAt: confirmedAt
        )
        aliases.removeAll { $0.id == aliasID }
        aliases.append(alias)
        aliases.sort { $0.id < $1.id }

        if let workspaceIndex = workspaces.firstIndex(where: {
            $0.id == issue.workspaceID
        }) {
            workspaces[workspaceIndex].projectID = targetProjectID
            workspaces[workspaceIndex].confirmedPaths.insert(issue.workspacePath)
        }
        ensureProject(targetProjectID)
        if let projectIndex = projects.firstIndex(where: {
            $0.projectID == targetProjectID
        }) {
            projects[projectIndex].userConfirmedWorkspacePaths.insert(
                issue.workspacePath
            )
            projects[projectIndex].aliases.insert(
                PersistedIdentityAlias(
                    workspacePath: issue.workspacePath,
                    repositoryFingerprint: issue.repositoryFingerprint
                )
            )
        }
        return alias
    }

    @discardableResult
    public mutating func revokeAlias(
        _ aliasID: IdentityAliasID,
        at revokedAt: Date
    ) -> ProjectCanonicalAlias? {
        guard
            let aliasIndex = aliases.firstIndex(where: {
                $0.id == aliasID && $0.isActive
            })
        else {
            return nil
        }
        let alias = aliases[aliasIndex]
        aliases[aliasIndex].revokedAt = revokedAt
        if let workspaceIndex = workspaces.firstIndex(where: {
            $0.id == alias.workspaceID
        }) {
            workspaces[workspaceIndex].projectID = alias.fromProjectID
            workspaces[workspaceIndex].confirmedPaths.remove(alias.workspacePath)
        }
        if let projectIndex = projects.firstIndex(where: {
            $0.projectID == alias.toProjectID
        }) {
            projects[projectIndex].userConfirmedWorkspacePaths.remove(
                alias.workspacePath
            )
            projects[projectIndex].aliases.remove(
                PersistedIdentityAlias(
                    workspacePath: alias.workspacePath,
                    repositoryFingerprint: alias.repositoryFingerprint
                )
            )
        }
        return aliases[aliasIndex]
    }

    public func canonicalProjectID(_ projectID: ProjectID) -> ProjectID {
        var current = projectID
        var visited: Set<ProjectID> = []
        while !visited.contains(current),
              let alias = aliases.first(where: {
                  $0.isActive && $0.fromProjectID == current
              }) {
            visited.insert(current)
            current = alias.toProjectID
        }
        return current
    }

    private mutating func registerWorkspace(
        id: WorkspaceID,
        projectID: ProjectID,
        input: RepositoryIdentityInput,
        observedAt: Date
    ) {
        if let index = workspaces.firstIndex(where: { $0.id == id }) {
            updateWorkspace(
                at: index,
                projectID: projectID,
                input: input,
                observedAt: observedAt
            )
        } else {
            workspaces.append(
                PersistedWorkspaceIdentity(
                    id: id,
                    projectID: projectID,
                    currentPath: input.workspacePath,
                    gitCommonDirectory: input.gitCommonDirectory,
                    repositoryFingerprints: [input.repositoryFingerprint],
                    lastSeenAt: observedAt
                )
            )
            workspaces.sort { $0.id < $1.id }
        }
    }

    private mutating func updateWorkspace(
        at index: Int,
        projectID: ProjectID,
        input: RepositoryIdentityInput,
        observedAt: Date
    ) {
        workspaces[index].projectID = projectID
        workspaces[index].currentPath = input.workspacePath
        workspaces[index].gitCommonDirectory = input.gitCommonDirectory
        workspaces[index].repositoryFingerprints.insert(
            input.repositoryFingerprint
        )
        workspaces[index].lastSeenAt = observedAt
    }

    private mutating func registerProjectEvidence(
        projectID: ProjectID,
        input: RepositoryIdentityInput
    ) {
        ensureProject(projectID)
        guard let index = projects.firstIndex(where: {
            $0.projectID == projectID
        }) else {
            return
        }
        projects[index].workspacePaths.insert(input.workspacePath)
        projects[index].gitCommonDirectories.insert(input.gitCommonDirectory)
        projects[index].repositoryFingerprints.insert(
            input.repositoryFingerprint
        )
    }

    private mutating func ensureProject(_ projectID: ProjectID) {
        guard !projects.contains(where: { $0.projectID == projectID }) else {
            return
        }
        projects.append(PersistedProjectIdentity(projectID: projectID))
        projects.sort { $0.projectID < $1.projectID }
    }

    private mutating func upsertIssue(_ issue: IdentityIssue) {
        issues.removeAll { $0.id == issue.id }
        issues.append(issue)
        issues.sort { $0.id < $1.id }
    }
}
