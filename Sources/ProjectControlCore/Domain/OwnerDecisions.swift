import Foundation

/// An owner gate decision (DESIGN §2 Yellow: "Record a manual gate decision").
/// Each case maps to the manual gate observation the projection engine
/// already understands: a manual decision other than Go protects the gate
/// from provider and agent claims, and Hold opens an owner gate that only a
/// newer owner decision can clear.
public enum OwnerGateDecision: String, CaseIterable, Hashable, Sendable {
    case go
    case conditional
    case noGo = "no_go"
    case holdForOwner = "hold_for_owner"

    public var payload: ObservationPayload {
        switch self {
        case .go:
            .gate(status: .go, ownerControlled: true)
        case .conditional:
            .gate(status: .conditional, ownerControlled: false)
        case .noGo:
            .gate(status: .noGo, ownerControlled: false)
        case .holdForOwner:
            .gate(status: .unknown, ownerControlled: true)
        }
    }
}

public enum OwnerDecisionError: Error, Equatable, Sendable {
    case unknownProject
    case selfRelationship
    case unknownRelationshipTarget
    case unknownBlocker
}

/// A Yellow-zone owner decision recorded as an immutable manual observation.
/// Later decisions supersede earlier ones through normal projection
/// precedence; nothing is edited in place.
public enum OwnerDecision: Hashable, Sendable {
    case gate(OwnerGateDecision)
    case blocker(BlockerKind)
    case relationship(ProjectRelationshipAssertion)

    public static let sourceID = SourceID("manual")

    public var payload: ObservationPayload {
        switch self {
        case let .gate(decision):
            decision.payload
        case let .blocker(kind):
            .blocker(kind)
        case let .relationship(assertion):
            .relationship(assertion)
        }
    }

    /// Validates the decision against the projects the owner can see. A
    /// relationship must point at a different, known project, and a blocker
    /// decision must name a definite state.
    public func validate(
        projectID: ProjectID,
        knownProjectIDs: Set<ProjectID>
    ) throws {
        guard knownProjectIDs.contains(projectID) else {
            throw OwnerDecisionError.unknownProject
        }
        switch self {
        case .gate:
            return
        case let .blocker(kind):
            guard kind != .unknown else {
                throw OwnerDecisionError.unknownBlocker
            }
        case let .relationship(assertion):
            guard assertion.targetProjectID != projectID else {
                throw OwnerDecisionError.selfRelationship
            }
            // Removing a link to a project that has since disappeared is
            // allowed; adding one is not.
            guard !assertion.holds || knownProjectIDs.contains(assertion.targetProjectID) else {
                throw OwnerDecisionError.unknownRelationshipTarget
            }
        }
    }

    public func observation(
        projectID: ProjectID,
        recordedAt: Date,
        id: ObservationID = ObservationID(UUID().uuidString)
    ) -> ProjectObservation {
        ProjectObservation(
            id: id,
            projectID: projectID,
            sourceID: Self.sourceID,
            trust: .manualAssertion,
            payload: payload,
            observedAt: recordedAt,
            effectiveAt: recordedAt
        )
    }
}
