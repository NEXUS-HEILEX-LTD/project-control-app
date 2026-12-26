import Foundation

public struct RepositoryState: Codable, Hashable, Sendable {
    public let revision: String
    public let dirtyFingerprint: String
    public let observedAt: Date

    public init(
        revision: String,
        dirtyFingerprint: String,
        observedAt: Date
    ) {
        self.revision = revision
        self.dirtyFingerprint = dirtyFingerprint
        self.observedAt = observedAt
    }
}

public struct ScanContext: Codable, Hashable, Sendable {
    public let scanID: ScanID
    public let completedAt: Date
    public let coverage: CoverageStatus
    public let isCurrent: Bool

    public init(
        scanID: ScanID,
        completedAt: Date,
        coverage: CoverageStatus,
        isCurrent: Bool
    ) {
        self.scanID = scanID
        self.completedAt = completedAt
        self.coverage = coverage
        self.isCurrent = isCurrent
    }
}

/// A typed project-to-project link (DESIGN §5).
public enum ProjectRelationshipKind: String, Codable, Hashable, Sendable, CaseIterable {
    case dependsOn = "depends_on"
    case supersedes
    case relatedTo = "related_to"
}

/// One assertion about a link from the observation's project to another
/// project. `holds == false` records that the link does not hold, which
/// overrides an earlier or proposed link without deleting its history.
public struct ProjectRelationshipAssertion: Codable, Hashable, Sendable {
    public let kind: ProjectRelationshipKind
    public let targetProjectID: ProjectID
    public let holds: Bool

    public init(kind: ProjectRelationshipKind, targetProjectID: ProjectID, holds: Bool) {
        self.kind = kind
        self.targetProjectID = targetProjectID
        self.holds = holds
    }
}

/// A projected link from a project to another project, with the provenance
/// of the observation that established it.
public struct ProjectRelationship: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(kind.rawValue):\(targetProjectID.rawValue)" }

    public let kind: ProjectRelationshipKind
    public let targetProjectID: ProjectID
    public let trust: EvidenceTrust
    public let sourceID: SourceID
    public let observedAt: Date

    public init(
        kind: ProjectRelationshipKind,
        targetProjectID: ProjectID,
        trust: EvidenceTrust,
        sourceID: SourceID,
        observedAt: Date
    ) {
        self.kind = kind
        self.targetProjectID = targetProjectID
        self.trust = trust
        self.sourceID = sourceID
        self.observedAt = observedAt
    }
}

public enum ObservationPayload: Codable, Hashable, Sendable {
    case activity(ActivityState)
    case deliveryStage(DeliveryStage)
    case gate(status: GateStatus, ownerControlled: Bool)
    case blocker(BlockerKind)
    case sessionLifecycle(SessionLifecycle)
    case projectPresent
    case projectAbsent
    case nextAction(String)
    case clearNextAction
    /// Records that a user reviewed and resolved one projected attention
    /// occurrence. The underlying source/evidence fact remains immutable, and
    /// a later occurrence with a newer observed time becomes visible again.
    case attentionResolution(AttentionItemID)
    /// A typed link from this observation's project to another project.
    case relationship(ProjectRelationshipAssertion)
}

/// An immutable fact recorded by an adapter or a user.
///
/// Corrections are represented by appending an observation whose `supersedes`
/// or `retracts` field references the earlier record. Existing observations are
/// never edited in place.
public struct ProjectObservation: Identifiable, Codable, Hashable, Sendable {
    public let id: ObservationID
    public let projectID: ProjectID
    public let workspaceID: WorkspaceID?
    public let sessionID: SessionID?
    public let sourceID: SourceID
    public let trust: EvidenceTrust
    public let payload: ObservationPayload
    public let observedAt: Date
    public let effectiveAt: Date
    public let sourceRevision: String?
    public let supersedes: ObservationID?
    public let retracts: ObservationID?
    public let expiresAt: Date?
    public let scanContext: ScanContext?

    public init(
        id: ObservationID,
        projectID: ProjectID,
        workspaceID: WorkspaceID? = nil,
        sessionID: SessionID? = nil,
        sourceID: SourceID,
        trust: EvidenceTrust,
        payload: ObservationPayload,
        observedAt: Date,
        effectiveAt: Date,
        sourceRevision: String? = nil,
        supersedes: ObservationID? = nil,
        retracts: ObservationID? = nil,
        expiresAt: Date? = nil,
        scanContext: ScanContext? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.workspaceID = workspaceID
        self.sessionID = sessionID
        self.sourceID = sourceID
        self.trust = trust
        self.payload = payload
        self.observedAt = observedAt
        self.effectiveAt = effectiveAt
        self.sourceRevision = sourceRevision
        self.supersedes = supersedes
        self.retracts = retracts
        self.expiresAt = expiresAt
        self.scanContext = scanContext
    }
}

public struct EvidenceItem: Identifiable, Codable, Hashable, Sendable {
    public let id: EvidenceID
    public let projectID: ProjectID
    public let sourceID: SourceID
    public let kind: EvidenceKind
    public let trust: EvidenceTrust
    public let summary: String
    public let reference: String?
    public let revision: String
    public let dirtyFingerprint: String
    public let observedAt: Date
    public let expiresAt: Date?

    public init(
        id: EvidenceID,
        projectID: ProjectID,
        sourceID: SourceID,
        kind: EvidenceKind,
        trust: EvidenceTrust,
        summary: String,
        reference: String? = nil,
        revision: String,
        dirtyFingerprint: String,
        observedAt: Date,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.sourceID = sourceID
        self.kind = kind
        self.trust = trust
        self.summary = summary
        self.reference = reference
        self.revision = revision
        self.dirtyFingerprint = dirtyFingerprint
        self.observedAt = observedAt
        self.expiresAt = expiresAt
    }
}

public struct ProjectedEvidence: Identifiable, Codable, Hashable, Sendable {
    public var id: EvidenceID { item.id }

    public let item: EvidenceItem
    public let freshness: EvidenceFreshness

    public init(item: EvidenceItem, freshness: EvidenceFreshness) {
        self.item = item
        self.freshness = freshness
    }
}

/// A bounded, non-sensitive diagnostic emitted by a source adapter.
///
/// Warning details must describe the condition without including local paths,
/// provider record bodies, prompts, secrets, or other source-native content.
public struct SourceWarning: Codable, Hashable, Sendable {
    public let code: String
    public let detail: String

    public init(code: String, detail: String = "") {
        self.code = code
        self.detail = detail
    }
}

public struct SourceStatus: Identifiable, Codable, Hashable, Sendable {
    public let id: SourceID
    public let name: String
    public let detail: String
    public let health: SourceHealth
    public let coverage: CoverageStatus
    public let observedAt: Date
    public let lastSuccessfulScanAt: Date?
    public let currentScanID: ScanID?
    public let freshUntil: Date?
    public let warnings: [SourceWarning]

    public init(
        id: SourceID,
        name: String,
        detail: String,
        health: SourceHealth,
        coverage: CoverageStatus,
        observedAt: Date,
        lastSuccessfulScanAt: Date? = nil,
        currentScanID: ScanID? = nil,
        freshUntil: Date? = nil,
        warnings: [SourceWarning] = []
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.health = health
        self.coverage = coverage
        self.observedAt = observedAt
        self.lastSuccessfulScanAt = lastSuccessfulScanAt
        self.currentScanID = currentScanID
        self.freshUntil = freshUntil
        self.warnings = warnings
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case detail
        case health
        case coverage
        case observedAt
        case lastSuccessfulScanAt
        case currentScanID
        case freshUntil
        case warnings
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SourceID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        detail = try container.decode(String.self, forKey: .detail)
        health = try container.decode(SourceHealth.self, forKey: .health)
        coverage = try container.decode(CoverageStatus.self, forKey: .coverage)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        lastSuccessfulScanAt = try container.decodeIfPresent(
            Date.self,
            forKey: .lastSuccessfulScanAt
        )
        currentScanID = try container.decodeIfPresent(
            ScanID.self,
            forKey: .currentScanID
        )
        freshUntil = try container.decodeIfPresent(Date.self, forKey: .freshUntil)
        warnings = try container.decodeIfPresent(
            [SourceWarning].self,
            forKey: .warnings
        ) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(detail, forKey: .detail)
        try container.encode(health, forKey: .health)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(observedAt, forKey: .observedAt)
        try container.encodeIfPresent(
            lastSuccessfulScanAt,
            forKey: .lastSuccessfulScanAt
        )
        try container.encodeIfPresent(currentScanID, forKey: .currentScanID)
        try container.encodeIfPresent(freshUntil, forKey: .freshUntil)
        try container.encode(warnings, forKey: .warnings)
    }
}

public struct SessionSnapshot: Identifiable, Codable, Hashable, Sendable {
    public let id: SessionID
    public let lifecycle: SessionLifecycle
    public let observedAt: Date
    public let sourceID: SourceID

    public init(
        id: SessionID,
        lifecycle: SessionLifecycle,
        observedAt: Date,
        sourceID: SourceID
    ) {
        self.id = id
        self.lifecycle = lifecycle
        self.observedAt = observedAt
        self.sourceID = sourceID
    }
}

public struct AttentionItem: Identifiable, Codable, Hashable, Sendable {
    public let id: AttentionItemID
    public let projectID: ProjectID
    public let priority: AttentionPriority
    public let kind: AttentionKind
    public let title: String
    public let explanation: String
    public let ruleID: String
    public let observedAt: Date
    public let sourceIDs: [SourceID]
    public let evidenceIDs: [EvidenceID]

    public init(
        id: AttentionItemID,
        projectID: ProjectID,
        priority: AttentionPriority,
        kind: AttentionKind,
        title: String,
        explanation: String,
        ruleID: String,
        observedAt: Date,
        sourceIDs: [SourceID] = [],
        evidenceIDs: [EvidenceID] = []
    ) {
        self.id = id
        self.projectID = projectID
        self.priority = priority
        self.kind = kind
        self.title = title
        self.explanation = explanation
        self.ruleID = ruleID
        self.observedAt = observedAt
        self.sourceIDs = sourceIDs
        self.evidenceIDs = evidenceIDs
    }
}

public struct ProjectSnapshot: Identifiable, Codable, Hashable, Sendable {
    public let id: ProjectID
    public private(set) var displayName: String
    public let asOf: Date
    public let activity: ActivityState
    public let presence: PresenceState
    public let reportedDeliveryStage: DeliveryStage
    public let deliveryStage: DeliveryStage
    public let gateStatus: GateStatus
    public let ownerGateOpen: Bool
    public let blocker: BlockerKind
    public let sessions: [SessionSnapshot]
    public let evidence: [ProjectedEvidence]
    public let sourceStatuses: [SourceStatus]
    public let coverage: CoverageStatus
    public let isStale: Bool
    public let nextAction: String?
    public let attentionItems: [AttentionItem]
    /// Latest manual resolution time per attention item. Revalidation runs
    /// without the underlying observations, so the projection carries this
    /// watermark to keep a resolved occurrence hidden; only an occurrence
    /// observed after the resolution reappears.
    public let attentionResolutions: [AttentionItemID: Date]
    /// Provenance of the projected gate, so revalidation rebuilds gate
    /// attention items with their original occurrence time and source.
    public let gateObservedAt: Date?
    public let gateSourceID: SourceID?
    /// Links from this project to other projects that currently hold.
    public let relationships: [ProjectRelationship]

    public init(
        id: ProjectID,
        displayName: String,
        asOf: Date,
        activity: ActivityState,
        reportedDeliveryStage: DeliveryStage,
        deliveryStage: DeliveryStage,
        gateStatus: GateStatus,
        ownerGateOpen: Bool,
        blocker: BlockerKind,
        sessions: [SessionSnapshot],
        evidence: [ProjectedEvidence],
        sourceStatuses: [SourceStatus],
        coverage: CoverageStatus,
        isStale: Bool,
        absenceConfirmed: Bool = false,
        nextAction: String?,
        attentionItems: [AttentionItem],
        presence: PresenceState? = nil,
        attentionResolutions: [AttentionItemID: Date] = [:],
        gateObservedAt: Date? = nil,
        gateSourceID: SourceID? = nil,
        relationships: [ProjectRelationship] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.asOf = asOf
        self.activity = activity
        self.presence = presence ?? (absenceConfirmed ? .absent : .unknown)
        self.reportedDeliveryStage = reportedDeliveryStage
        self.deliveryStage = deliveryStage
        self.gateStatus = gateStatus
        self.ownerGateOpen = ownerGateOpen
        self.blocker = blocker
        self.sessions = sessions
        self.evidence = evidence
        self.sourceStatuses = sourceStatuses
        self.coverage = coverage
        self.isStale = isStale
        self.nextAction = nextAction
        self.attentionItems = attentionItems
        self.attentionResolutions = attentionResolutions
        self.gateObservedAt = gateObservedAt
        self.gateSourceID = gateSourceID
        self.relationships = relationships
    }

    /// Compatibility view for callers that predate the explicit presence
    /// dimension. New code should prefer ``presence``.
    public var absenceConfirmed: Bool {
        presence == .absent
    }

    /// The same project under the name its owner gave it.
    public func named(_ name: String) -> ProjectSnapshot {
        var project = self
        project.displayName = name
        return project
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case asOf
        case activity
        case presence
        case reportedDeliveryStage
        case deliveryStage
        case gateStatus
        case ownerGateOpen
        case blocker
        case sessions
        case evidence
        case sourceStatuses
        case coverage
        case isStale
        case absenceConfirmed
        case nextAction
        case attentionItems
        case attentionResolutions
        case gateObservedAt
        case gateSourceID
        case relationships
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProjectID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        asOf = try container.decode(Date.self, forKey: .asOf)
        activity = try container.decode(ActivityState.self, forKey: .activity)
        let legacyAbsence = try container.decodeIfPresent(
            Bool.self,
            forKey: .absenceConfirmed
        ) ?? false
        presence = try container.decodeIfPresent(
            PresenceState.self,
            forKey: .presence
        ) ?? (legacyAbsence ? .absent : .unknown)
        reportedDeliveryStage = try container.decode(
            DeliveryStage.self,
            forKey: .reportedDeliveryStage
        )
        deliveryStage = try container.decode(
            DeliveryStage.self,
            forKey: .deliveryStage
        )
        gateStatus = try container.decode(GateStatus.self, forKey: .gateStatus)
        ownerGateOpen = try container.decode(Bool.self, forKey: .ownerGateOpen)
        blocker = try container.decode(BlockerKind.self, forKey: .blocker)
        sessions = try container.decode([SessionSnapshot].self, forKey: .sessions)
        evidence = try container.decode([ProjectedEvidence].self, forKey: .evidence)
        sourceStatuses = try container.decode(
            [SourceStatus].self,
            forKey: .sourceStatuses
        )
        coverage = try container.decode(CoverageStatus.self, forKey: .coverage)
        isStale = try container.decode(Bool.self, forKey: .isStale)
        nextAction = try container.decodeIfPresent(String.self, forKey: .nextAction)
        attentionItems = try container.decode(
            [AttentionItem].self,
            forKey: .attentionItems
        )
        // Absent in checkpoints written before resolutions were carried.
        let resolutions = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .attentionResolutions
        ) ?? [:]
        attentionResolutions = Dictionary(
            uniqueKeysWithValues: resolutions.map { (AttentionItemID($0.key), $0.value) }
        )
        gateObservedAt = try container.decodeIfPresent(Date.self, forKey: .gateObservedAt)
        gateSourceID = try container.decodeIfPresent(SourceID.self, forKey: .gateSourceID)
        // Absent in checkpoints written before relationships were projected.
        relationships = try container.decodeIfPresent(
            [ProjectRelationship].self,
            forKey: .relationships
        ) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(asOf, forKey: .asOf)
        try container.encode(activity, forKey: .activity)
        try container.encode(presence, forKey: .presence)
        try container.encode(reportedDeliveryStage, forKey: .reportedDeliveryStage)
        try container.encode(deliveryStage, forKey: .deliveryStage)
        try container.encode(gateStatus, forKey: .gateStatus)
        try container.encode(ownerGateOpen, forKey: .ownerGateOpen)
        try container.encode(blocker, forKey: .blocker)
        try container.encode(sessions, forKey: .sessions)
        try container.encode(evidence, forKey: .evidence)
        try container.encode(sourceStatuses, forKey: .sourceStatuses)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(isStale, forKey: .isStale)
        try container.encode(absenceConfirmed, forKey: .absenceConfirmed)
        try container.encodeIfPresent(nextAction, forKey: .nextAction)
        try container.encode(attentionItems, forKey: .attentionItems)
        if !attentionResolutions.isEmpty {
            try container.encode(
                Dictionary(
                    uniqueKeysWithValues: attentionResolutions.map { ($0.key.rawValue, $0.value) }
                ),
                forKey: .attentionResolutions
            )
        }
        try container.encodeIfPresent(gateObservedAt, forKey: .gateObservedAt)
        try container.encodeIfPresent(gateSourceID, forKey: .gateSourceID)
        if !relationships.isEmpty {
            try container.encode(relationships, forKey: .relationships)
        }
    }

    public var isEvidenceCurrent: Bool {
        !evidence.isEmpty && evidence.allSatisfy { $0.freshness.isCurrent }
    }

    public var evidenceObservedAt: Date? {
        evidence.map(\.item.observedAt).max()
    }

    public var evidenceSummary: String {
        guard !evidence.isEmpty else {
            return "No revision-bound evidence"
        }

        let staleCount = evidence.count { !$0.freshness.isCurrent }
        if staleCount == 0 {
            return evidence.count == 1
                ? "1 evidence item current"
                : "\(evidence.count) evidence items current"
        }

        return staleCount == 1
            ? "1 evidence item stale"
            : "\(staleCount) evidence items stale"
    }
}

public extension SourceStatus {
    func withDefaultFreshness(seconds: TimeInterval) -> SourceStatus {
        guard freshUntil == nil, health == .healthy else { return self }
        return SourceStatus(id: id, name: name, detail: detail, health: health, coverage: coverage,
            observedAt: observedAt, lastSuccessfulScanAt: lastSuccessfulScanAt, currentScanID: currentScanID,
            freshUntil: observedAt.addingTimeInterval(seconds), warnings: warnings)
    }
}
