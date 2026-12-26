import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Owner decisions and project relationships")
struct OwnerDecisionTests {
    private let projectID = ProjectID("project-a")
    private let projectB = ProjectID("project-b")
    private let projectC = ProjectID("project-c")
    private let providerSource = SourceID("provider")
    private let engine = ProjectionEngine()
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("an owner no-go decision outranks a later provider go claim")
    func ownerNoGoIsProtected() {
        let snapshot = project([
            claim("provider-go", .gate(status: .go, ownerControlled: false), at: 10),
            decision("owner-no-go", .gate(.noGo), at: 20),
            claim("provider-go-later", .gate(status: .go, ownerControlled: false), at: 30),
        ])

        #expect(snapshot.gateStatus == .noGo)
        #expect(!snapshot.ownerGateOpen)
        #expect(snapshot.attentionItems.contains { $0.kind == .releaseNoGo })
        #expect(snapshot.gateSourceID == OwnerDecision.sourceID)
    }

    @Test("holding a gate opens an owner decision that agent claims cannot clear")
    func holdOpensOwnerGate() {
        let held = project([
            decision("owner-hold", .gate(.holdForOwner), at: 10),
            claim("agent-go", .gate(status: .go, ownerControlled: false), at: 20),
        ])
        #expect(held.ownerGateOpen)
        #expect(held.gateStatus == .unknown)
        #expect(held.attentionItems.first?.kind == .ownerDecision)
        #expect(held.attentionItems.first?.priority == .p1)

        let approved = project([
            decision("owner-hold", .gate(.holdForOwner), at: 10),
            claim("agent-go", .gate(status: .go, ownerControlled: false), at: 20),
            decision("owner-go", .gate(.go), at: 30),
        ])
        #expect(!approved.ownerGateOpen)
        #expect(approved.gateStatus == .go)
        #expect(!approved.attentionItems.contains { $0.kind == .ownerDecision })
    }

    @Test("every gate decision maps to the documented manual gate payload")
    func gateDecisionPayloads() {
        #expect(OwnerGateDecision.go.payload == .gate(status: .go, ownerControlled: true))
        #expect(OwnerGateDecision.conditional.payload == .gate(status: .conditional, ownerControlled: false))
        #expect(OwnerGateDecision.noGo.payload == .gate(status: .noGo, ownerControlled: false))
        #expect(OwnerGateDecision.holdForOwner.payload == .gate(status: .unknown, ownerControlled: true))
    }

    @Test("an owner blocker decision holds against later provider claims")
    func ownerBlockerIsSticky() {
        let blocked = project([
            claim("provider-technical", .blocker(.technical), at: 10),
            decision("owner-external", .blocker(.external), at: 20),
            claim("provider-none", .blocker(.none), at: 30),
        ])
        #expect(blocked.blocker == .external)

        let cleared = project([
            claim("provider-technical", .blocker(.technical), at: 10),
            decision("owner-external", .blocker(.external), at: 20),
            claim("provider-none", .blocker(.none), at: 30),
            decision("owner-none", .blocker(.none), at: 40),
        ])
        #expect(cleared.blocker == .none)
    }

    @Test("relationships are added, removed, and never point at the project itself")
    func relationshipsProject() throws {
        let snapshot = project([
            decision("depends-b", .relationship(link(.dependsOn, projectB, holds: true)), at: 10),
            decision("related-c", .relationship(link(.relatedTo, projectC, holds: true)), at: 20),
            decision("self", .relationship(link(.supersedes, projectID, holds: true)), at: 25),
            decision("unrelate-c", .relationship(link(.relatedTo, projectC, holds: false)), at: 30),
        ])

        #expect(snapshot.relationships.count == 1)
        let relationship = try #require(snapshot.relationships.first)
        #expect(relationship.kind == .dependsOn)
        #expect(relationship.targetProjectID == projectB)
        #expect(relationship.trust == .manualAssertion)
        #expect(relationship.sourceID == OwnerDecision.sourceID)
        #expect(relationship.observedAt == date(10))
    }

    @Test("a non-owner assertion cannot override the owner's relationship decision")
    func ownerRelationshipDecisionWins() {
        let kept = project([
            decision("owner-depends", .relationship(link(.dependsOn, projectB, holds: true)), at: 10),
            claim("provider-removes", .relationship(link(.dependsOn, projectB, holds: false)), at: 20),
        ])
        #expect(kept.relationships.map(\.targetProjectID) == [projectB])

        let rejected = project([
            claim("provider-proposes", .relationship(link(.supersedes, projectC, holds: true)), at: 10),
            decision("owner-rejects", .relationship(link(.supersedes, projectC, holds: false)), at: 5),
        ])
        #expect(rejected.relationships.isEmpty)

        let proposed = project([
            claim("provider-proposes", .relationship(link(.supersedes, projectC, holds: true)), at: 10),
        ])
        #expect(proposed.relationships.first?.trust == .providerClaim)
    }

    @Test("relationships survive revalidation and checkpoint encoding")
    func relationshipsPersist() throws {
        let snapshot = project([
            decision("depends-b", .relationship(link(.dependsOn, projectB, holds: true)), at: 10),
        ])
        let revalidated = engine.revalidate(snapshot, asOf: date(500))
        #expect(revalidated.relationships == snapshot.relationships)
        let retained = engine.retainLastKnown(snapshot, replacingSourceStatuses: [], asOf: date(500))
        #expect(retained.relationships == snapshot.relationships)

        let encoder = JSONEncoder()
        let decoded = try JSONDecoder().decode(
            ProjectSnapshot.self,
            from: encoder.encode(snapshot)
        )
        #expect(decoded.relationships == snapshot.relationships)

        // Checkpoints written before relationships existed omit the key.
        let empty = project([])
        let emptyJSON = try JSONSerialization.jsonObject(with: encoder.encode(empty)) as? [String: Any]
        #expect(emptyJSON?["relationships"] == nil)
        #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: encoder.encode(empty)).relationships.isEmpty)
    }

    @Test("a relationship payload round-trips through observation encoding")
    func relationshipPayloadCodable() throws {
        let payload = ObservationPayload.relationship(link(.supersedes, projectB, holds: false))
        let decoded = try JSONDecoder().decode(
            ObservationPayload.self,
            from: JSONEncoder().encode(payload)
        )
        #expect(decoded == payload)
    }

    @Test("decisions are validated against visible projects and recorded as manual observations")
    func decisionValidationAndObservation() throws {
        let known: Set<ProjectID> = [projectID, projectB]

        try OwnerDecision.gate(.noGo).validate(projectID: projectID, knownProjectIDs: known)
        try OwnerDecision.blocker(.owner).validate(projectID: projectID, knownProjectIDs: known)
        try OwnerDecision.relationship(link(.dependsOn, projectB, holds: true))
            .validate(projectID: projectID, knownProjectIDs: known)
        // Removing a link to a project that is no longer visible is allowed.
        try OwnerDecision.relationship(link(.dependsOn, projectC, holds: false))
            .validate(projectID: projectID, knownProjectIDs: known)

        #expect(throws: OwnerDecisionError.unknownProject) {
            try OwnerDecision.gate(.go).validate(projectID: projectC, knownProjectIDs: known)
        }
        #expect(throws: OwnerDecisionError.selfRelationship) {
            try OwnerDecision.relationship(link(.relatedTo, projectID, holds: true))
                .validate(projectID: projectID, knownProjectIDs: known)
        }
        #expect(throws: OwnerDecisionError.unknownRelationshipTarget) {
            try OwnerDecision.relationship(link(.relatedTo, projectC, holds: true))
                .validate(projectID: projectID, knownProjectIDs: known)
        }
        #expect(throws: OwnerDecisionError.unknownBlocker) {
            try OwnerDecision.blocker(.unknown).validate(projectID: projectID, knownProjectIDs: known)
        }

        let observation = OwnerDecision.blocker(.security).observation(
            projectID: projectID,
            recordedAt: date(42),
            id: ObservationID("decision")
        )
        #expect(observation.trust == .manualAssertion)
        #expect(observation.sourceID == SourceID("manual"))
        #expect(observation.payload == .blocker(.security))
        #expect(observation.observedAt == date(42))
        #expect(observation.effectiveAt == date(42))
        #expect(observation.projectID == projectID)
    }

    // MARK: - Helpers

    private func project(_ observations: [ProjectObservation]) -> ProjectSnapshot {
        engine.project(
            ProjectionInput(
                projectID: projectID,
                displayName: "Project A",
                observations: observations,
                evidence: [],
                sourceStatuses: [],
                repositoryState: nil,
                asOf: date(100)
            )
        )
    }

    private func decision(_ id: String, _ decision: OwnerDecision, at offset: TimeInterval) -> ProjectObservation {
        decision.observation(projectID: projectID, recordedAt: date(offset), id: ObservationID(id))
    }

    private func claim(_ id: String, _ payload: ObservationPayload, at offset: TimeInterval) -> ProjectObservation {
        ProjectObservation(
            id: ObservationID(id),
            projectID: projectID,
            sourceID: providerSource,
            trust: .providerClaim,
            payload: payload,
            observedAt: date(offset),
            effectiveAt: date(offset)
        )
    }

    private func link(
        _ kind: ProjectRelationshipKind,
        _ target: ProjectID,
        holds: Bool
    ) -> ProjectRelationshipAssertion {
        ProjectRelationshipAssertion(kind: kind, targetProjectID: target, holds: holds)
    }

    private func date(_ offset: TimeInterval) -> Date {
        start.addingTimeInterval(offset)
    }
}
