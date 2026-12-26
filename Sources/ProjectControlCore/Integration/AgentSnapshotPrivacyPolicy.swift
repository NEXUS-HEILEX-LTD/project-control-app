import CryptoKit
import Foundation

/// The single disclosure policy for data that leaves Project Control through
/// the local agent snapshot or MCP helper.
///
/// Snapshot DTOs intentionally retain their version-one JSON shape. This
/// policy makes that shape safe by replacing every generic text field with a
/// closed-vocabulary value and by keying all externally visible UUIDs with a
/// namespace that is never disclosed. Callers must use a fresh policy when
/// publishing a snapshot and a process-lifetime policy when serving MCP.
struct AgentSnapshotPrivacyPolicy: Sendable {
    static let maximumProjects = 10_000
    static let maximumAttentionItems = 10_000
    static let maximumEvidenceItems = 30_000
    static let maximumTotalItems = 40_000

    private let key: SymmetricKey

    init(namespace: UUID = UUID()) {
        key = SymmetricKey(data: Data(namespace.uuidString.utf8))
    }

    func project(_ snapshot: AgentSnapshot) throws -> AgentSnapshot {
        guard snapshot.schemaVersion == AgentSnapshot.currentSchemaVersion,
              snapshot.coverage.completedSources >= 0,
              snapshot.coverage.totalSources >= 0,
              snapshot.coverage.completedSources <= snapshot.coverage.totalSources,
              snapshot.projects.count <= Self.maximumProjects,
              snapshot.attention.count <= Self.maximumAttentionItems,
              snapshot.evidence.count <= Self.maximumEvidenceItems,
              Self.totalItemCount(snapshot) <= Self.maximumTotalItems,
              let coverageState = CoverageStatus(rawValue: snapshot.coverage.state),
              Self.hasUniqueIDs(snapshot.projects.map(\.id)),
              Self.hasUniqueIDs(snapshot.attention.map(\.id)),
              Self.hasUniqueIDs(snapshot.evidence.map(\.id)) else {
            throw AgentSnapshotPrivacyError.invalidStructure
        }

        let projectIDs = Dictionary(
            uniqueKeysWithValues: snapshot.projects.map {
                ($0.id, opaqueUUID(namespace: "project", value: $0.id))
            }
        )
        let knownProjectIDs = Set(projectIDs.keys)

        let projects = try snapshot.projects.map { project in
            guard let id = projectIDs[project.id],
                  ActivityState(rawValue: project.activity) != nil,
                  DeliveryStage(rawValue: project.deliveryStage) != nil,
                  GateStatus(rawValue: project.gateStatus) != nil else {
                throw AgentSnapshotPrivacyError.invalidCategoricalState
            }

            return AgentProject(
                id: id,
                displayName: Self.projectLabel(for: id),
                activity: project.activity,
                deliveryStage: project.deliveryStage,
                gateStatus: project.gateStatus,
                nextAction: project.nextAction == nil ? nil : Self.nextActionMarker,
                evidenceCurrent: project.evidenceCurrent,
                observedAt: project.observedAt,
                freshUntil: project.freshUntil
            )
        }
        .sorted { $0.id.uuidString < $1.id.uuidString }

        let attention = try snapshot.attention.map { item in
            guard let priority = Self.priority(from: item.priority),
                  let kind = Self.attentionKind(from: item.ruleID),
                  item.projectID.map(knownProjectIDs.contains) ?? true else {
                throw AgentSnapshotPrivacyError.invalidCategoricalState
            }

            return AgentAttention(
                id: opaqueUUID(namespace: "attention", value: item.id),
                projectID: item.projectID.flatMap { projectIDs[$0] },
                priority: Self.priorityString(priority),
                ruleID: kind.rawValue,
                title: Self.attentionTitle(for: kind),
                explanation: Self.attentionExplanation(for: kind),
                observedAt: item.observedAt
            )
        }
        .sorted {
            if $0.observedAt != $1.observedAt {
                return $0.observedAt > $1.observedAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }

        let evidence = try snapshot.evidence.map { item in
            guard knownProjectIDs.contains(item.projectID),
                  let projectID = projectIDs[item.projectID],
                  let kind = EvidenceKind(rawValue: item.kind),
                  EvidenceTrust(rawValue: item.trust) != nil else {
                throw AgentSnapshotPrivacyError.invalidCategoricalState
            }

            return AgentEvidence(
                id: opaqueUUID(namespace: "evidence", value: item.id),
                projectID: projectID,
                kind: kind.rawValue,
                outcome: Self.evidenceOutcome(kind: kind, isCurrent: item.isCurrent),
                trust: item.trust,
                isCurrent: item.isCurrent,
                observedAt: item.observedAt,
                reference: nil,
                freshUntil: item.freshUntil
            )
        }
        .sorted {
            if $0.observedAt != $1.observedAt {
                return $0.observedAt > $1.observedAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }

        let safe = AgentSnapshot(
            snapshotID: opaqueUUID(
                namespace: "snapshot",
                value: snapshot.snapshotID
            ),
            generatedAt: snapshot.generatedAt,
            coverage: SnapshotCoverage(
                state: coverageState.rawValue,
                completedSources: snapshot.coverage.completedSources,
                totalSources: snapshot.coverage.totalSources,
                // The expiry notice is fixed text, so it may pass through:
                // without it an agent cannot tell expired from merely partial.
                warnings: Self.coverageWarnings(for: coverageState)
                    + (snapshot.coverage.warnings.contains(Self.expiredWarning) ? [Self.expiredWarning] : [])
            ),
            projects: projects,
            attention: attention,
            evidence: evidence
        )

        try Self.validatePublished(safe)
        return safe
    }

    /// Verifies the closed-vocabulary postcondition produced by `project`.
    /// Callers at a trust boundary must still reproject, because shape alone
    /// cannot attest that externally supplied UUIDs were keyed.
    private static func validatePublished(_ snapshot: AgentSnapshot) throws {
        guard snapshot.schemaVersion == AgentSnapshot.currentSchemaVersion,
              snapshot.coverage.completedSources >= 0,
              snapshot.coverage.totalSources >= 0,
              snapshot.coverage.completedSources <= snapshot.coverage.totalSources,
              snapshot.projects.count <= maximumProjects,
              snapshot.attention.count <= maximumAttentionItems,
              snapshot.evidence.count <= maximumEvidenceItems,
              totalItemCount(snapshot) <= maximumTotalItems,
              let coverageState = CoverageStatus(rawValue: snapshot.coverage.state),
              snapshot.coverage.warnings == coverageWarnings(for: coverageState)
                || snapshot.coverage.warnings == coverageWarnings(for: coverageState) + [expiredWarning],
              hasUniqueIDs(snapshot.projects.map(\.id)),
              hasUniqueIDs(snapshot.attention.map(\.id)),
              hasUniqueIDs(snapshot.evidence.map(\.id)) else {
            throw AgentSnapshotPrivacyError.invalidStructure
        }

        let projectIDs = Set(snapshot.projects.map(\.id))
        for project in snapshot.projects {
            guard project.displayName == projectLabel(for: project.id),
                  ActivityState(rawValue: project.activity) != nil,
                  DeliveryStage(rawValue: project.deliveryStage) != nil,
                  GateStatus(rawValue: project.gateStatus) != nil,
                  project.nextAction == nil || project.nextAction == nextActionMarker else {
                throw AgentSnapshotPrivacyError.unsafeContent
            }
        }

        for item in snapshot.attention {
            guard let priority = priority(from: item.priority),
                  let kind = AttentionKind(rawValue: item.ruleID),
                  item.priority == priorityString(priority),
                  item.title == attentionTitle(for: kind),
                  item.explanation == attentionExplanation(for: kind),
                  item.projectID.map(projectIDs.contains) ?? true else {
                throw AgentSnapshotPrivacyError.unsafeContent
            }
        }

        for item in snapshot.evidence {
            guard projectIDs.contains(item.projectID),
                  let kind = EvidenceKind(rawValue: item.kind),
                  EvidenceTrust(rawValue: item.trust) != nil,
                  item.outcome == evidenceOutcome(
                      kind: kind,
                      isCurrent: item.isCurrent
                  ),
                  item.reference == nil else {
                throw AgentSnapshotPrivacyError.unsafeContent
            }
        }
    }
}

extension AgentSnapshotPrivacyPolicy {
    static let expiredWarning = "Snapshot freshness expired."
}

private extension AgentSnapshotPrivacyPolicy {
    static let nextActionMarker = "Review the next action in Project Control."

    static func projectLabel(for id: UUID) -> String {
        "Project \(id.uuidString.prefix(8))"
    }

    static func coverageWarnings(for state: CoverageStatus) -> [String] {
        switch state {
        case .complete:
            []
        case .partial:
            ["Project Control source coverage is partial."]
        case .failed:
            ["Project Control source coverage failed."]
        case .unsupported:
            ["Project Control source coverage is unsupported."]
        case .notScanned:
            ["Project Control sources have not been scanned."]
        }
    }

    static func attentionKind(from ruleID: String) -> AttentionKind? {
        if let kind = AttentionKind(rawValue: ruleID) {
            return kind
        }

        // Accept the fixed rule identifiers emitted by older v1 snapshots,
        // but never preserve their suffixes or generic message fields.
        if ruleID == "owner-gate" {
            return .ownerDecision
        }
        if ruleID == "release-no-go" {
            return .releaseNoGo
        }
        if ruleID.hasPrefix("source-unavailable") {
            return .sourceUnavailable
        }
        if ruleID.hasPrefix("stale-evidence") {
            return .staleEvidence
        }
        return nil
    }

    static func attentionTitle(for kind: AttentionKind) -> String {
        switch kind {
        case .ownerDecision:
            "Owner decision required"
        case .releaseNoGo:
            "Release gate is no-go"
        case .sourceUnavailable:
            "Source unavailable"
        case .staleEvidence:
            "Evidence is not current"
        }
    }

    static func attentionExplanation(for kind: AttentionKind) -> String {
        switch kind {
        case .ownerDecision:
            "Review the open owner decision in Project Control."
        case .releaseNoGo:
            "Review the release gate in Project Control."
        case .sourceUnavailable:
            "Review source health in Project Control."
        case .staleEvidence:
            "Review evidence freshness in Project Control."
        }
    }

    static func evidenceOutcome(kind: EvidenceKind, isCurrent: Bool) -> String {
        let state = isCurrent ? "Current" : "Non-current"
        let category: String
        switch kind {
        case .gitState:
            category = "Git-state"
        case .test:
            category = "test"
        case .build:
            category = "build"
        case .artifact:
            category = "artifact"
        case .releaseGate:
            category = "release-gate"
        case .agentLoop:
            category = "Agent loop"
        case .manual:
            category = "manual"
        }
        return "\(state) \(category) evidence is available."
    }

    static func priority(from rawValue: String) -> AttentionPriority? {
        switch rawValue {
        case "p1": .p1
        case "p2": .p2
        case "p3": .p3
        default: nil
        }
    }

    static func priorityString(_ priority: AttentionPriority) -> String {
        "p\(priority.rawValue)"
    }

    static func hasUniqueIDs(_ ids: [UUID]) -> Bool {
        Set(ids).count == ids.count
    }

    static func totalItemCount(_ snapshot: AgentSnapshot) -> Int {
        let (projectsAndAttention, overflowed) = snapshot.projects.count
            .addingReportingOverflow(snapshot.attention.count)
        guard !overflowed else {
            return .max
        }
        let (total, totalOverflowed) = projectsAndAttention
            .addingReportingOverflow(snapshot.evidence.count)
        return totalOverflowed ? .max : total
    }

    func opaqueUUID(namespace: String, value: UUID) -> UUID {
        let authenticationCode = HMAC<SHA256>.authenticationCode(
            for: Data("\(namespace):\(value.uuidString)".utf8),
            using: key
        )
        var bytes = Array(authenticationCode.prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80

        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let first = String(hex.prefix(8))
        let second = String(hex.dropFirst(8).prefix(4))
        let third = String(hex.dropFirst(12).prefix(4))
        let fourth = String(hex.dropFirst(16).prefix(4))
        let fifth = String(hex.dropFirst(20))
        let uuidString = "\(first)-\(second)-\(third)-\(fourth)-\(fifth)"

        return UUID(uuidString: uuidString)!
    }
}

enum AgentSnapshotPrivacyError: Error, Equatable {
    case invalidStructure
    case invalidCategoricalState
    case unsafeContent
}
