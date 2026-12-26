import Foundation

/// Identity confirmation is reversible. Keep plans under their original IDs,
/// while using the confirmed identity for workspace access and usage grouping.
public struct WorkspaceProjectCatalog: Sendable {
    public let projects: [ProjectSnapshot]
    public let identities: [PersistedProjectIdentity]
    public let workspaces: [PersistedWorkspaceIdentity]
    public let aliases: [ProjectCanonicalAlias]

    public init(projects: [ProjectSnapshot], identities: [PersistedProjectIdentity],
                workspaces: [PersistedWorkspaceIdentity], aliases: [ProjectCanonicalAlias]) {
        self.projects = projects; self.identities = identities
        self.workspaces = workspaces; self.aliases = aliases
    }

    public func canonicalProjectID(_ id: ProjectID) -> ProjectID {
        IdentityRegistry(aliases: aliases).canonicalProjectID(id)
    }

    public var allowedProjectIDs: Set<ProjectID> {
        Set(projects.map(\.id) + identities.map(\.projectID) + workspaces.map(\.projectID)
            + aliases.flatMap { [$0.fromProjectID, $0.toProjectID] })
    }

    public func title(for id: ProjectID) -> String {
        let canonical = canonicalProjectID(id)
        return projects.first { $0.id == canonical }?.displayName
            ?? projects.first { $0.id == id }?.displayName ?? id.rawValue
    }

    public func paths(for id: ProjectID) -> [String] {
        let canonical = canonicalProjectID(id)
        return Array(Set(workspaces.filter { canonicalProjectID($0.projectID) == canonical }
            .map(\.currentPath))).sorted()
    }

    /// Preserve separate goals when two confirmed identities already have plans.
    /// These explicit linked-plan choices avoid silently merging conflicting goals.
    public func planningProjects(for state: PlanningState) -> [ProjectSnapshot] {
        let referenced = Set(state.plans.map(\.id) + state.tasks.map(\.projectID)
            + state.milestones.map(\.projectID))
        let visible = Set(projects.map(\.id))
        let retained = referenced.subtracting(visible).intersection(allowedProjectIDs).sorted().map { id in
            let canonical = projects.first { $0.id == canonicalProjectID(id) }
            return ProjectSnapshot(id: id, displayName: "\(title(for: id)) (linked plan: \(id.rawValue))",
                asOf: canonical?.asOf ?? .distantPast, activity: .unknown,
                reportedDeliveryStage: .unknown, deliveryStage: .unknown, gateStatus: .unknown,
                ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [], sourceStatuses: [],
                coverage: .partial, isStale: true, nextAction: nil, attentionItems: [])
        }
        return projects + retained
    }
}
