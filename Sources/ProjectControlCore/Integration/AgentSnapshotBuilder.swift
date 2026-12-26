import CryptoKit
import Foundation

/// Produces the bounded, provider-neutral snapshot exposed to agents.
///
/// The builder applies the snapshot privacy policy before returning. Generic
/// project, attention, evidence, and source text never reaches the published
/// representation; source-native identifiers become keyed opaque UUIDs.
public struct AgentSnapshotBuilder: Sendable {
    private let privacyPolicy: AgentSnapshotPrivacyPolicy

    public init() {
        privacyPolicy = AgentSnapshotPrivacyPolicy()
    }

    public func build(
        projects: [ProjectSnapshot],
        sources: [SourceStatus],
        snapshotID: UUID = UUID(),
        generatedAt: Date = Date()
    ) throws -> AgentSnapshot {
        var projectIDs: [ProjectID: UUID] = [:]
        for project in projects {
            projectIDs[project.id] = Self.stableUUID(
                namespace: "project",
                value: project.id.rawValue
            )
        }

        let agentProjects = projects
            .sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            .map { project in
                AgentProject(
                    id: projectIDs[project.id]!,
                    displayName: project.displayName,
                    activity: project.activity.rawValue,
                    deliveryStage: project.deliveryStage.rawValue,
                    gateStatus: project.gateStatus.rawValue,
                    nextAction: project.nextAction,
                    evidenceCurrent: project.isEvidenceCurrent,
                    observedAt: project.asOf,
                    // Only deadlines that still bound a claim asserted now count:
                    // a source that is already unusable or evidence that is
                    // already non-current (for example retained history) has a
                    // past deadline and would expire the snapshot on load.
                    freshUntil: (project.sourceStatuses
                        .filter { $0.health.isUsable }
                        .compactMap(\.freshUntil)
                        + project.evidence
                            .filter { $0.freshness.isCurrent }
                            .compactMap { $0.item.expiresAt }).min()
                        ?? generatedAt.addingTimeInterval(3_600)
                )
            }

        let attention = projects
            .flatMap(\.attentionItems)
            .sorted {
                if $0.priority != $1.priority {
                    return $0.priority < $1.priority
                }
                return $0.observedAt > $1.observedAt
            }
            .map { item in
                AgentAttention(
                    id: Self.stableUUID(
                        namespace: "attention",
                        value: item.id.rawValue
                    ),
                    projectID: projectIDs[item.projectID],
                    priority: "p\(item.priority.rawValue)",
                    ruleID: item.kind.rawValue,
                    title: item.title,
                    explanation: item.explanation,
                    observedAt: item.observedAt
                )
            }

        let evidence = projects
            .flatMap { project in
                project.evidence.map { (project, $0) }
            }
            .sorted { lhs, rhs in
                if lhs.1.item.observedAt != rhs.1.item.observedAt {
                    return lhs.1.item.observedAt > rhs.1.item.observedAt
                }
                return lhs.1.item.id.rawValue < rhs.1.item.id.rawValue
            }
            .compactMap { project, projected -> AgentEvidence? in
                guard let projectID = projectIDs[project.id] else {
                    return nil
                }
                return AgentEvidence(
                    id: Self.stableUUID(
                        namespace: "evidence",
                        value: projected.item.id.rawValue
                    ),
                    projectID: projectID,
                    kind: projected.item.kind.rawValue,
                    outcome: projected.item.summary,
                    trust: projected.item.trust.rawValue,
                    isCurrent: projected.freshness.isCurrent,
                    observedAt: projected.item.observedAt,
                    reference: nil,
                    freshUntil: [projected.item.expiresAt,
                        project.sourceStatuses.first { $0.id == projected.item.sourceID }?.freshUntil]
                        .compactMap { $0 }.min() ?? generatedAt.addingTimeInterval(3_600)
                )
            }

        let candidate = AgentSnapshot(
            snapshotID: snapshotID,
            generatedAt: generatedAt,
            coverage: coverage(for: sources),
            projects: agentProjects,
            attention: attention,
            evidence: evidence
        )

        return try privacyPolicy.project(candidate)
    }
}

private extension AgentSnapshotBuilder {
    func coverage(for sources: [SourceStatus]) -> SnapshotCoverage {
        guard !sources.isEmpty else {
            return SnapshotCoverage(
                state: CoverageStatus.notScanned.rawValue,
                completedSources: 0,
                totalSources: 0
            )
        }

        let completed = sources.count {
            $0.coverage == .complete && $0.health == .healthy
        }
        let state: CoverageStatus
        if completed == sources.count {
            state = .complete
        } else if sources.allSatisfy({ $0.coverage == .failed }) {
            state = .failed
        } else {
            state = .partial
        }

        return SnapshotCoverage(
            state: state.rawValue,
            completedSources: completed,
            totalSources: sources.count
        )
    }

    static func stableUUID(namespace: String, value: String) -> UUID {
        var bytes = Array(
            SHA256.hash(data: Data("\(namespace):\(value)".utf8)).prefix(16)
        )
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
