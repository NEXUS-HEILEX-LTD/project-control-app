import Foundation

public struct AgentSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = "project-control.snapshot.v1"

    public let schemaVersion: String
    public let snapshotID: UUID
    public let generatedAt: Date
    public let coverage: SnapshotCoverage
    public let projects: [AgentProject]
    public let attention: [AgentAttention]
    public let evidence: [AgentEvidence]

    public init(
        schemaVersion: String = AgentSnapshot.currentSchemaVersion,
        snapshotID: UUID = UUID(),
        generatedAt: Date = Date(),
        coverage: SnapshotCoverage,
        projects: [AgentProject],
        attention: [AgentAttention],
        evidence: [AgentEvidence]
    ) {
        self.schemaVersion = schemaVersion
        self.snapshotID = snapshotID
        self.generatedAt = generatedAt
        self.coverage = coverage
        self.projects = projects
        self.attention = attention
        self.evidence = evidence
    }
}
public struct SnapshotCoverage: Codable, Sendable, Equatable {
    public let state: String
    public let completedSources: Int
    public let totalSources: Int
    public let warnings: [String]

    public init(
        state: String,
        completedSources: Int,
        totalSources: Int,
        warnings: [String] = []
    ) {
        self.state = state
        self.completedSources = completedSources
        self.totalSources = totalSources
        self.warnings = warnings
    }
}

public struct AgentProject: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let displayName: String
    public let activity: String
    public let deliveryStage: String
    public let gateStatus: String
    public let nextAction: String?
    public let evidenceCurrent: Bool
    public let freshUntil: Date?
    public let observedAt: Date

    public init(
        id: UUID,
        displayName: String,
        activity: String,
        deliveryStage: String,
        gateStatus: String,
        nextAction: String?,
        evidenceCurrent: Bool,
        observedAt: Date,
        freshUntil: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.activity = activity
        self.deliveryStage = deliveryStage
        self.gateStatus = gateStatus
        self.nextAction = nextAction
        self.evidenceCurrent = evidenceCurrent
        self.freshUntil = freshUntil
        self.observedAt = observedAt
    }
}

public struct AgentAttention: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let projectID: UUID?
    public let priority: String
    public let ruleID: String
    public let title: String
    public let explanation: String
    public let observedAt: Date

    public init(
        id: UUID,
        projectID: UUID?,
        priority: String,
        ruleID: String,
        title: String,
        explanation: String,
        observedAt: Date
    ) {
        self.id = id
        self.projectID = projectID
        self.priority = priority
        self.ruleID = ruleID
        self.title = title
        self.explanation = explanation
        self.observedAt = observedAt
    }
}

public struct AgentEvidence: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let projectID: UUID
    public let kind: String
    public let outcome: String
    public let trust: String
    public let isCurrent: Bool
    public let freshUntil: Date?
    public let observedAt: Date
    public let reference: String?

    public init(
        id: UUID,
        projectID: UUID,
        kind: String,
        outcome: String,
        trust: String,
        isCurrent: Bool,
        observedAt: Date,
        reference: String? = nil,
        freshUntil: Date? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.kind = kind
        self.outcome = outcome
        self.trust = trust
        self.isCurrent = isCurrent
        self.freshUntil = freshUntil
        self.observedAt = observedAt
        self.reference = reference
    }
}

public extension AgentSnapshot {
    /// Old snapshots have no deadlines: conservatively expire after one hour.
    func revalidated(at date: Date) -> AgentSnapshot {
        let legacyDeadline = generatedAt.addingTimeInterval(3_600)
        let expired = projects.contains { ($0.freshUntil ?? legacyDeadline) <= date }
        return AgentSnapshot(schemaVersion: schemaVersion, snapshotID: snapshotID,
            generatedAt: generatedAt,
            // Expiry can only weaken a claim: complete becomes partial, while
            // failed or other non-complete states are kept as published.
            coverage: expired ? SnapshotCoverage(
                state: coverage.state == CoverageStatus.complete.rawValue
                    ? CoverageStatus.partial.rawValue : coverage.state,
                completedSources: 0, totalSources: coverage.totalSources,
                warnings: coverage.warnings + [AgentSnapshotPrivacyPolicy.expiredWarning]) : coverage,
            projects: projects.map { project in
                let current = (project.freshUntil ?? legacyDeadline) > date
                return AgentProject(id: project.id, displayName: project.displayName,
                    activity: project.activity,
                    deliveryStage: !current && project.deliveryStage == DeliveryStage.releaseReady.rawValue
                        ? DeliveryStage.releaseCandidate.rawValue : project.deliveryStage,
                    gateStatus: project.gateStatus, nextAction: project.nextAction,
                    evidenceCurrent: project.evidenceCurrent && current,
                    observedAt: project.observedAt, freshUntil: project.freshUntil)
            }, attention: attention,
            evidence: evidence.map { item in
                AgentEvidence(id: item.id, projectID: item.projectID, kind: item.kind,
                    outcome: item.outcome, trust: item.trust,
                    isCurrent: item.isCurrent && (item.freshUntil ?? legacyDeadline) > date,
                    observedAt: item.observedAt, reference: item.reference, freshUntil: item.freshUntil)
            })
    }
}
