import Foundation

public enum ActivityState: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case dormant
    case active
    case waiting
    case blocked
    case paused
    case finished
}

/// Whether the project was observed inside the scope of the latest
/// authoritative discovery scan.
///
/// Presence is deliberately independent from activity. A repository can be
/// present while its activity remains unknown, and a previously active project
/// can be confirmed absent without rewriting its last-known activity claim.
public enum PresenceState: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case present
    case absent
}

public enum DeliveryStage: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case discovery
    case prototype
    case workingMVP = "working_mvp"
    case hardening
    case verification
    case releaseCandidate = "release_candidate"
    case releaseReady = "release_ready"
    case retired
}

public enum GateStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case go
    case conditional
    case noGo = "no_go"
}

public enum BlockerKind: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case none
    case owner
    case technical
    case external
    case security
    case release
}

public enum SessionLifecycle: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case queued
    case running
    case needsInput = "needs_input"
    case succeeded
    case failed
    case cancelled
    case stale
}

public enum EvidenceTrust: String, Codable, Hashable, Sendable, CaseIterable {
    case providerClaim = "provider_claim"
    case structuredArtifact = "structured_artifact"
    case localObservation = "local_observation"
    case manualAssertion = "manual_assertion"
}

public enum CoverageStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case complete
    case partial
    case failed
    case unsupported
    case notScanned = "not_scanned"
}

public enum SourceHealth: String, Codable, Hashable, Sendable, CaseIterable {
    case unknown
    case healthy
    case stale
    case critical
    case failed
    case unsupported

    public var isUsable: Bool {
        self == .healthy
    }
}

public enum EvidenceKind: String, Codable, Hashable, Sendable, CaseIterable {
    case gitState = "git_state"
    case test
    case build
    case artifact
    case releaseGate = "release_gate"
    case agentLoop = "agent_loop"
    case manual
}

public enum EvidenceFreshness: String, Codable, Hashable, Sendable, CaseIterable {
    case current
    case staleRevision = "stale_revision"
    case staleDirtyFingerprint = "stale_dirty_fingerprint"
    case staleRevisionAndDirtyFingerprint = "stale_revision_and_dirty_fingerprint"
    case sourceUnavailable = "source_unavailable"
    case expired

    public var isCurrent: Bool {
        self == .current
    }
}

public enum AttentionPriority: Int, Codable, Hashable, Sendable, CaseIterable, Comparable {
    case p1 = 1
    case p2 = 2
    case p3 = 3

    public static func < (lhs: AttentionPriority, rhs: AttentionPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum AttentionKind: String, Codable, Hashable, Sendable, CaseIterable {
    case ownerDecision = "owner_decision"
    case releaseNoGo = "release_no_go"
    case sourceUnavailable = "source_unavailable"
    case staleEvidence = "stale_evidence"

    /// Whether the item is about how current Project Control's own data is,
    /// rather than something in the project that waits for the owner.
    public var isAboutOwnData: Bool {
        switch self {
        case .ownerDecision, .releaseNoGo: false
        case .sourceUnavailable, .staleEvidence: true
        }
    }
}
