import Foundation
import ProjectControlCore
import Testing

@Suite("Agent snapshot builder")
struct AgentSnapshotBuilderTests {
    @Test("publishes only fixed text, categorical state, and keyed opaque identifiers")
    func structuralRedaction() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let project = fixtureProject(at: now)
        let source = fixtureSource(at: now)
        let builder = AgentSnapshotBuilder()
        let requestedSnapshotID = UUID(
            uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )!

        let first = try builder.build(
            projects: [project],
            sources: [source],
            snapshotID: requestedSnapshotID,
            generatedAt: now
        )
        let second = try builder.build(
            projects: [project],
            sources: [source],
            generatedAt: now
        )

        let publishedProject = try #require(first.projects.first)
        let publishedAttention = try #require(first.attention.first)
        let publishedEvidence = try #require(first.evidence.first)

        #expect(publishedProject.id == second.projects.first?.id)
        #expect(publishedEvidence.id == second.evidence.first?.id)
        #expect(publishedAttention.id == second.attention.first?.id)
        #expect(first.snapshotID != requestedSnapshotID)
        #expect(publishedProject.displayName == "Project \(publishedProject.id.uuidString.prefix(8))")
        #expect(publishedProject.nextAction == "Review the next action in Project Control.")
        #expect(publishedAttention.ruleID == AttentionKind.staleEvidence.rawValue)
        #expect(publishedAttention.title == "Evidence is not current")
        #expect(publishedAttention.explanation == "Review evidence freshness in Project Control.")
        #expect(publishedEvidence.outcome == "Current Git-state evidence is available.")
        #expect(publishedEvidence.reference == nil)
        #expect(first.coverage.state == CoverageStatus.complete.rawValue)
        #expect(first.coverage.completedSources == 1)
        #expect(first.coverage.warnings.isEmpty)

        let encoded = try JSONEncoder().encode(first)
        let text = String(decoding: encoded, as: UTF8.self)
        for secret in sensitiveValues {
            #expect(!text.contains(secret))
        }

        // A new publisher key produces unlinkable IDs even for the same
        // low-entropy native identifiers.
        let otherPublisher = try AgentSnapshotBuilder().build(
            projects: [project],
            sources: [source],
            generatedAt: now
        )
        #expect(otherPublisher.projects.first?.id != publishedProject.id)
    }

    @Test("retained expired history and stale sources do not expire a fresh snapshot")
    func freshnessIgnoresNonCurrentDeadlines() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let projectID = ProjectID("freshness-project")
        let git = SourceStatus(
            id: SourceID("local-git"), name: "Local Git", detail: "Healthy",
            health: .healthy, coverage: .complete, observedAt: now,
            freshUntil: now.addingTimeInterval(86_400)
        )
        func item(_ id: String, observedAt: Date, expiresAt: Date) -> EvidenceItem {
            EvidenceItem(
                id: EvidenceID(id), projectID: projectID, sourceID: git.id, kind: .gitState,
                trust: .localObservation, summary: "Git", revision: "abc", dirtyFingerprint: "clean",
                observedAt: observedAt, expiresAt: expiresAt
            )
        }
        let project = ProjectSnapshot(
            id: projectID, displayName: "Freshness", asOf: now, activity: .active,
            reportedDeliveryStage: .workingMVP, deliveryStage: .workingMVP, gateStatus: .go,
            ownerGateOpen: false, blocker: .none, sessions: [],
            evidence: [
                ProjectedEvidence(
                    item: item("old", observedAt: now.addingTimeInterval(-2 * 86_400), expiresAt: now.addingTimeInterval(-86_400)),
                    freshness: .expired
                ),
                ProjectedEvidence(
                    item: item("current", observedAt: now, expiresAt: now.addingTimeInterval(86_400)),
                    freshness: .current
                ),
            ],
            sourceStatuses: [git], coverage: .complete, isStale: false,
            nextAction: nil, attentionItems: []
        )
        let snapshot = try AgentSnapshotBuilder().build(projects: [project], sources: [git], generatedAt: now)
        #expect(snapshot.projects.first?.freshUntil == now.addingTimeInterval(86_400))
        let loaded = snapshot.revalidated(at: now.addingTimeInterval(60))
        #expect(loaded.coverage.state == CoverageStatus.complete.rawValue)

        // After expiry, coverage can only weaken: a failed scan stays failed.
        let failedSource = SourceStatus(
            id: git.id, name: "Local Git", detail: "Failed",
            health: .failed, coverage: .failed, observedAt: now
        )
        let failed = try AgentSnapshotBuilder().build(projects: [project], sources: [failedSource], generatedAt: now)
        #expect(failed.coverage.state == CoverageStatus.failed.rawValue)
        #expect(failed.revalidated(at: now.addingTimeInterval(3 * 86_400)).coverage.state == CoverageStatus.failed.rawValue)
    }

    @Test("failed source coverage uses a fixed warning and never exposes its name")
    func failedCoverage() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let failed = SourceStatus(
            id: SourceID("/Users/alice/private-source-id"),
            name: "/Users/alice/Private Source",
            detail: "innocent-looking pasted transcript sentence",
            health: .failed,
            coverage: .failed,
            observedAt: now,
            warnings: [
                SourceWarning(
                    code: "C:\\Customers\\private\\warning",
                    detail: "../relative/private warning"
                )
            ]
        )

        let snapshot = try AgentSnapshotBuilder().build(
            projects: [],
            sources: [failed],
            generatedAt: now
        )

        #expect(snapshot.coverage.state == CoverageStatus.failed.rawValue)
        #expect(snapshot.coverage.completedSources == 0)
        #expect(snapshot.coverage.warnings == [
            "Project Control source coverage failed."
        ])

        let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(!text.contains("/Users/alice"))
        #expect(!text.contains("pasted transcript"))
        #expect(!text.contains("Customers"))
        #expect(!text.contains("relative/private"))
    }
}

private extension AgentSnapshotBuilderTests {
    var sensitiveValues: [String] {
        [
            "/Users/alice/Secret Project",
            "../relative/秘密 project",
            "C:\\Customers\\Acme\\repository",
            "innocent-looking pasted transcript sentence",
            "native-evidence-id-secret",
            "native-attention-id-secret",
            "native-source-id-secret",
            "sk-live-secret-value",
            "task_01PRIVATE",
            "private@example.test",
        ]
    }

    func fixtureProject(at now: Date) -> ProjectSnapshot {
        let projectID = ProjectID("/Users/alice/Secret Project")
        let source = fixtureSource(at: now)
        let evidence = EvidenceItem(
            id: EvidenceID("native-evidence-id-secret"),
            projectID: projectID,
            sourceID: source.id,
            kind: .gitState,
            trust: .localObservation,
            summary: "innocent-looking pasted transcript sentence",
            reference: "C:\\Customers\\Acme\\repository",
            revision: "task_01PRIVATE",
            dirtyFingerprint: "sk-live-secret-value",
            observedAt: now
        )
        let attention = AttentionItem(
            id: AttentionItemID("native-attention-id-secret"),
            projectID: projectID,
            priority: .p1,
            kind: .staleEvidence,
            title: "../relative/秘密 project",
            explanation: "private@example.test",
            ruleID: "C:\\Customers\\Acme\\repository",
            observedAt: now,
            sourceIDs: [source.id],
            evidenceIDs: [evidence.id]
        )

        return ProjectSnapshot(
            id: projectID,
            displayName: "../relative/秘密 project",
            asOf: now,
            activity: .active,
            reportedDeliveryStage: .workingMVP,
            deliveryStage: .workingMVP,
            gateStatus: .conditional,
            ownerGateOpen: false,
            blocker: .none,
            sessions: [],
            evidence: [
                ProjectedEvidence(item: evidence, freshness: .current)
            ],
            sourceStatuses: [source],
            coverage: .complete,
            isStale: false,
            nextAction: "sk-live-secret-value private@example.test",
            attentionItems: [attention],
            presence: .present
        )
    }

    func fixtureSource(at now: Date) -> SourceStatus {
        SourceStatus(
            id: SourceID("native-source-id-secret"),
            name: "/Users/alice/Secret Project",
            detail: "innocent-looking pasted transcript sentence",
            health: .healthy,
            coverage: .complete,
            observedAt: now,
            warnings: [
                SourceWarning(
                    code: "task_01PRIVATE",
                    detail: "C:\\Customers\\Acme\\repository"
                )
            ]
        )
    }
}
