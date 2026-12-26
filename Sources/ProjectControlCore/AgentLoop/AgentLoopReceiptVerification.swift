import CryptoKit
import Foundation

public enum AgentLoopTrustState: String, Codable, Sendable {
    case confirmed
    case revoked
}

public struct AgentLoopTrustedKey: Codable, Equatable, Sendable {
    public let keyID: String
    public let publicKey: Data
    public let state: AgentLoopTrustState
    public let confirmedAt: Date
    public let revokedAt: Date?

    public init(
        keyID: String,
        publicKey: Data,
        state: AgentLoopTrustState,
        confirmedAt: Date,
        revokedAt: Date? = nil
    ) {
        self.keyID = keyID
        self.publicKey = publicKey
        self.state = state
        self.confirmedAt = confirmedAt
        self.revokedAt = revokedAt
    }

    /// The owner-facing fingerprint of `publicKey` (Docs/AGENT_LOOP_KEYS.md).
    public var fingerprint: String {
        Self.fingerprint(of: publicKey)
    }

    /// Lowercase hex SHA-256 of the raw 32-byte Ed25519 public key, in 16
    /// space-separated groups of four, so the owner can compare it with the
    /// value the signing install prints before trusting the key.
    public static func fingerprint(of publicKey: Data) -> String {
        let hex = SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }
}

public enum AgentLoopTrustRegistryChange: Equatable, Sendable {
    case confirmed
    case alreadyConfirmed
    case revoked
    case alreadyRevoked
}

public enum AgentLoopTrustRegistryError: Error, Equatable, Sendable {
    case invalidKeyID
    case invalidPublicKey
    case invalidTrustState
    case invalidRevocationDate
    case keyIDCollision
    case keyAlreadyRevoked
    case unknownKey
}

/// A small persistable trust registry. Confirmation is explicit, revocation is
/// sticky, and registering the same confirmed key is idempotent.
public struct AgentLoopTrustRegistry: Codable, Equatable, Sendable {
    private var entries: [String: AgentLoopTrustedKey]

    private enum CodingKeys: String, CodingKey {
        case keys
    }

    public init() {
        entries = [:]
    }

    public init(entries: [AgentLoopTrustedKey]) throws {
        self.entries = [:]
        for entry in entries.sorted(by: { $0.keyID < $1.keyID }) {
            guard Self.validKeyID(entry.keyID) else {
                throw AgentLoopTrustRegistryError.invalidKeyID
            }
            guard Self.validPublicKey(entry.publicKey) else {
                throw AgentLoopTrustRegistryError.invalidPublicKey
            }
            switch entry.state {
            case .confirmed:
                guard entry.revokedAt == nil else {
                    throw AgentLoopTrustRegistryError.invalidTrustState
                }
            case .revoked:
                guard let revokedAt = entry.revokedAt,
                      revokedAt >= entry.confirmedAt else {
                    throw AgentLoopTrustRegistryError.invalidTrustState
                }
            }
            guard self.entries[entry.keyID] == nil else {
                throw AgentLoopTrustRegistryError.keyIDCollision
            }
            self.entries[entry.keyID] = entry
        }
    }

    public var keys: [AgentLoopTrustedKey] {
        entries.values.sorted { $0.keyID < $1.keyID }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            entries: container.decode(
                [AgentLoopTrustedKey].self,
                forKey: .keys
            )
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(keys, forKey: .keys)
    }

    public func key(for keyID: String) -> AgentLoopTrustedKey? {
        entries[keyID]
    }

    @discardableResult
    public mutating func confirm(
        keyID: String,
        publicKey: Data,
        at date: Date
    ) throws -> AgentLoopTrustRegistryChange {
        guard Self.validKeyID(keyID) else {
            throw AgentLoopTrustRegistryError.invalidKeyID
        }
        guard Self.validPublicKey(publicKey) else {
            throw AgentLoopTrustRegistryError.invalidPublicKey
        }
        if let existing = entries[keyID] {
            guard existing.publicKey == publicKey else {
                throw AgentLoopTrustRegistryError.keyIDCollision
            }
            guard existing.state != .revoked else {
                throw AgentLoopTrustRegistryError.keyAlreadyRevoked
            }
            return .alreadyConfirmed
        }
        // Revocation belongs to the key, not to the ID it was enrolled under:
        // a revoked public key can never be trusted again under a new ID, and
        // one key is trusted under one ID, so revoking that ID revokes it.
        if let other = entries.values.first(where: { $0.publicKey == publicKey }) {
            throw other.state == .revoked
                ? AgentLoopTrustRegistryError.keyAlreadyRevoked
                : AgentLoopTrustRegistryError.keyIDCollision
        }

        entries[keyID] = AgentLoopTrustedKey(
            keyID: keyID,
            publicKey: publicKey,
            state: .confirmed,
            confirmedAt: date
        )
        return .confirmed
    }

    @discardableResult
    public mutating func revoke(
        keyID: String,
        at date: Date
    ) throws -> AgentLoopTrustRegistryChange {
        guard let existing = entries[keyID] else {
            throw AgentLoopTrustRegistryError.unknownKey
        }
        guard existing.state != .revoked else {
            return .alreadyRevoked
        }
        // Revoke the key under every ID it holds (a registry written before
        // one key could have only one ID may list it twice). A clock that
        // moved backwards must never block a revocation.
        for entry in entries.values
        where entry.publicKey == existing.publicKey && entry.state != .revoked {
            entries[entry.keyID] = AgentLoopTrustedKey(
                keyID: entry.keyID,
                publicKey: entry.publicKey,
                state: .revoked,
                confirmedAt: entry.confirmedAt,
                revokedAt: max(date, entry.confirmedAt)
            )
        }
        return .revoked
    }

    /// Keeps every revocation in `other` when this registry replaces it, for
    /// example after restoring an older backup or recovery kit: a key revoked
    /// now stays revoked even if the restored checkpoint predates that
    /// revocation (Docs/AGENT_LOOP_KEYS.md §2.4-2.5).
    public func mergingRevocations(from other: AgentLoopTrustRegistry) -> AgentLoopTrustRegistry {
        var merged = self
        for revoked in other.entries.values where revoked.state == .revoked {
            let matching = merged.entries.values.filter {
                $0.keyID == revoked.keyID || $0.publicKey == revoked.publicKey
            }
            for entry in matching where entry.state != .revoked {
                merged.entries[entry.keyID] = AgentLoopTrustedKey(
                    keyID: entry.keyID,
                    publicKey: entry.publicKey,
                    state: .revoked,
                    confirmedAt: entry.confirmedAt,
                    revokedAt: max(revoked.revokedAt ?? entry.confirmedAt, entry.confirmedAt)
                )
            }
            if merged.entries[revoked.keyID] == nil {
                merged.entries[revoked.keyID] = revoked
            }
        }
        return merged
    }
}

private extension AgentLoopTrustRegistry {
    static func validKeyID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.lengthOfBytes(using: .utf8) <= 1_024
            && !value.unicodeScalars.contains { $0.value < 0x20 }
    }

    static func validPublicKey(_ bytes: Data) -> Bool {
        guard bytes.count == 32, !hasSmallOrder(bytes) else { return false }
        return (try? Curve25519.Signing.PublicKey(rawRepresentation: bytes)) != nil
    }

    /// Ed25519 points of order 1, 2, 4, or 8 (libsodium's blocklist, ignoring
    /// the x sign bit). A signature over any message verifies under such a
    /// key with a constant forgery, so it can never identify a signer.
    static func hasSmallOrder(_ bytes: Data) -> Bool {
        let encoded = [UInt8](bytes)
        return smallOrderEncodings.contains { blocked in
            (0..<31).allSatisfy { encoded[$0] == blocked[$0] }
                && (encoded[31] & 0x7f) == blocked[31]
        }
    }

    static let smallOrderEncodings: [[UInt8]] = [
        [UInt8](repeating: 0, count: 32),
        [0x01] + [UInt8](repeating: 0, count: 31),
        [0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0, 0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0,
         0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39, 0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05],
        [0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f, 0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f,
         0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6, 0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a],
        [0xec] + [UInt8](repeating: 0xff, count: 30) + [0x7f],
        [0xed] + [UInt8](repeating: 0xff, count: 30) + [0x7f],
        [0xee] + [UInt8](repeating: 0xff, count: 30) + [0x7f],
    ]
}

public enum AgentLoopReceiptBinding: String, Codable, Sendable {
    case current
    case staleRevision = "stale_revision"
    case staleDirtyFingerprint = "stale_dirty_fingerprint"
    case staleRevisionAndDirtyFingerprint =
        "stale_revision_and_dirty_fingerprint"

    public var isCurrent: Bool { self == .current }
}

public enum AgentLoopReceiptDiagnosticCode: String, Codable, Sendable {
    case revisionMismatch = "revision_mismatch"
    case dirtyFingerprintMismatch = "dirty_fingerprint_mismatch"
    case protectedGateClearForbidden = "protected_gate_clear_forbidden"
    case technicalGateClearRequiresAuthorization =
        "technical_gate_clear_requires_authorization"
    case gateRelaxationRequiresAuthorization =
        "gate_relaxation_requires_authorization"
    case unknownGateStatusIgnored = "unknown_gate_status_ignored"
    case releaseReadyDowngraded = "release_ready_downgraded"
    case sessionIDRequired = "session_id_required"

    public var ruleID: String {
        "agent-loop.receipt.\(rawValue).v1"
    }
}

/// Diagnostics carry fixed codes and indexes only; untrusted receipt text is
/// never copied into an error message.
public struct AgentLoopReceiptDiagnostic: Codable, Equatable, Sendable {
    public let code: AgentLoopReceiptDiagnosticCode
    public let claimIndex: Int?

    public init(code: AgentLoopReceiptDiagnosticCode, claimIndex: Int? = nil) {
        self.code = code
        self.claimIndex = claimIndex
    }

    public var ruleID: String { code.ruleID }
}

public struct RejectedAgentLoopReceiptClaim: Equatable, Sendable {
    public let index: Int
    public let claim: AgentLoopReceiptClaim
    public let diagnostic: AgentLoopReceiptDiagnostic

    public init(
        index: Int,
        claim: AgentLoopReceiptClaim,
        diagnostic: AgentLoopReceiptDiagnostic
    ) {
        self.index = index
        self.claim = claim
        self.diagnostic = diagnostic
    }
}

public struct VerifiedAgentLoopReceipt: Equatable, Sendable {
    public let envelope: AgentLoopReceiptEnvelope
    public let verifiedAt: Date
    public let binding: AgentLoopReceiptBinding
    public let acceptedClaims: [AgentLoopReceiptClaim]
    public let rejectedClaims: [RejectedAgentLoopReceiptClaim]
    public let diagnostics: [AgentLoopReceiptDiagnostic]

    init(
        envelope: AgentLoopReceiptEnvelope,
        verifiedAt: Date,
        binding: AgentLoopReceiptBinding,
        acceptedClaims: [AgentLoopReceiptClaim],
        rejectedClaims: [RejectedAgentLoopReceiptClaim],
        diagnostics: [AgentLoopReceiptDiagnostic]
    ) {
        self.envelope = envelope
        self.verifiedAt = verifiedAt
        self.binding = binding
        self.acceptedClaims = acceptedClaims
        self.rejectedClaims = rejectedClaims
        self.diagnostics = diagnostics
    }

    /// Only exact repository bindings can affect a current projection.
    public var isProjectionEligible: Bool { binding.isCurrent }
}

public enum AgentLoopReceiptVerificationError: Error, Equatable, Sendable {
    case projectMismatch
    case unknownKey
    case revokedKey
    case invalidPublicKey
    case invalidSignature
}

public struct AgentLoopReceiptVerifier: Sendable {
    public init() {}

    public func verify(
        _ envelope: AgentLoopReceiptEnvelope,
        trustRegistry: AgentLoopTrustRegistry,
        expectedProjectID: ProjectID,
        repositoryState: RepositoryState,
        verifiedAt: Date = Date()
    ) throws -> VerifiedAgentLoopReceipt {
        guard let trustedKey = trustRegistry.key(for: envelope.keyID) else {
            throw AgentLoopReceiptVerificationError.unknownKey
        }
        guard trustedKey.state == .confirmed else {
            throw AgentLoopReceiptVerificationError.revokedKey
        }

        let publicKey: Curve25519.Signing.PublicKey
        do {
            publicKey = try Curve25519.Signing.PublicKey(
                rawRepresentation: trustedKey.publicKey
            )
        } catch {
            throw AgentLoopReceiptVerificationError.invalidPublicKey
        }
        guard publicKey.isValidSignature(
            envelope.signature,
            for: AgentLoopReceiptSignatureInput.make(
                schemaVersion: envelope.schemaVersion,
                algorithm: envelope.algorithm,
                keyID: envelope.keyID,
                payload: envelope.signedPayload
            )
        ) else {
            throw AgentLoopReceiptVerificationError.invalidSignature
        }
        guard envelope.payload.projectID == expectedProjectID else {
            throw AgentLoopReceiptVerificationError.projectMismatch
        }

        let revisionMatches = envelope.payload.revision == repositoryState.revision
        let dirtyMatches = envelope.payload.dirtyFingerprint
            == repositoryState.dirtyFingerprint
        let binding: AgentLoopReceiptBinding
        switch (revisionMatches, dirtyMatches) {
        case (true, true):
            binding = .current
        case (false, true):
            binding = .staleRevision
        case (true, false):
            binding = .staleDirtyFingerprint
        case (false, false):
            binding = .staleRevisionAndDirtyFingerprint
        }

        var diagnostics: [AgentLoopReceiptDiagnostic] = []
        if !revisionMatches {
            diagnostics.append(
                AgentLoopReceiptDiagnostic(code: .revisionMismatch)
            )
        }
        if !dirtyMatches {
            diagnostics.append(
                AgentLoopReceiptDiagnostic(code: .dirtyFingerprintMismatch)
            )
        }

        var acceptedClaims: [AgentLoopReceiptClaim] = []
        var rejectedClaims: [RejectedAgentLoopReceiptClaim] = []
        for (index, claim) in envelope.payload.claims.enumerated() {
            switch claim {
            case let .gate(status, domain)
                where status == .go && domain.requiresIndependentAuthorization:
                let diagnostic = AgentLoopReceiptDiagnostic(
                    code: .protectedGateClearForbidden,
                    claimIndex: index
                )
                diagnostics.append(diagnostic)
                rejectedClaims.append(
                    RejectedAgentLoopReceiptClaim(
                        index: index,
                        claim: claim,
                        diagnostic: diagnostic
                    )
                )
            case .gate(status: .go, domain: .technical):
                // The shared projection currently stores an unscoped `go`.
                // Emitting one could accidentally clear a security, external,
                // or release no-go. Keep the signed claim as an advisory until
                // separately authorized, domain-aware state exists.
                let diagnostic = AgentLoopReceiptDiagnostic(
                    code: .technicalGateClearRequiresAuthorization,
                    claimIndex: index
                )
                diagnostics.append(diagnostic)
                rejectedClaims.append(
                    RejectedAgentLoopReceiptClaim(
                        index: index,
                        claim: claim,
                        diagnostic: diagnostic
                    )
                )
            case .gate(status: .conditional, domain: _):
                let diagnostic = AgentLoopReceiptDiagnostic(
                    code: .gateRelaxationRequiresAuthorization,
                    claimIndex: index
                )
                diagnostics.append(diagnostic)
                rejectedClaims.append(
                    RejectedAgentLoopReceiptClaim(
                        index: index,
                        claim: claim,
                        diagnostic: diagnostic
                    )
                )
            case let .gate(status, _) where status == .unknown:
                let diagnostic = AgentLoopReceiptDiagnostic(
                    code: .unknownGateStatusIgnored,
                    claimIndex: index
                )
                diagnostics.append(diagnostic)
                rejectedClaims.append(
                    RejectedAgentLoopReceiptClaim(
                        index: index,
                        claim: claim,
                        diagnostic: diagnostic
                    )
                )
            case .sessionLifecycle where envelope.payload.sessionID == nil:
                let diagnostic = AgentLoopReceiptDiagnostic(
                    code: .sessionIDRequired,
                    claimIndex: index
                )
                diagnostics.append(diagnostic)
                rejectedClaims.append(
                    RejectedAgentLoopReceiptClaim(
                        index: index,
                        claim: claim,
                        diagnostic: diagnostic
                    )
                )
            case .deliveryStage(.releaseReady):
                diagnostics.append(
                    AgentLoopReceiptDiagnostic(
                        code: .releaseReadyDowngraded,
                        claimIndex: index
                    )
                )
                acceptedClaims.append(.deliveryStage(.releaseCandidate))
            default:
                acceptedClaims.append(claim)
            }
        }

        return VerifiedAgentLoopReceipt(
            envelope: envelope,
            verifiedAt: verifiedAt,
            binding: binding,
            acceptedClaims: acceptedClaims,
            rejectedClaims: rejectedClaims,
            diagnostics: diagnostics
        )
    }
}

public struct AgentLoopNormalizedReceiptRecords: Equatable, Sendable {
    public let observations: [ProjectObservation]
    public let evidence: [EvidenceItem]

    public init(observations: [ProjectObservation], evidence: [EvidenceItem]) {
        self.observations = observations
        self.evidence = evidence
    }
}

public enum AgentLoopReceiptNormalizationError: Error, Equatable, Sendable {
    case staleRepositoryBinding
}

public extension VerifiedAgentLoopReceipt {
    /// Converts only policy-accepted claims into append-only domain records.
    /// Calling this on a stale revision/dirty binding fails closed.
    func normalizedRecords(
        sourceID: SourceID
    ) throws -> AgentLoopNormalizedReceiptRecords {
        guard binding.isCurrent else {
            throw AgentLoopReceiptNormalizationError.staleRepositoryBinding
        }

        let payload = envelope.payload
        // The signer controls `emitted_at`, so it is never a trust input
        // (Docs/AGENT_LOOP_KEYS.md §2.5). Every fact is placed at the time
        // Project Control verified the receipt: a future-dated receipt cannot
        // hide newer evidence, plant observations that activate later, or
        // outrank facts recorded after it. The ledger refuses replays, so a
        // receipt is placed in time exactly once.
        let recordedAt = verifiedAt
        var observations: [ProjectObservation] = []
        var evidence: [EvidenceItem] = [
            EvidenceItem(
                id: EvidenceID(Self.recordID(
                    receiptID: payload.receiptID,
                    category: "receipt-evidence",
                    index: 0
                )),
                projectID: payload.projectID,
                sourceID: sourceID,
                kind: .agentLoop,
                trust: .structuredArtifact,
                summary: payload.summary,
                revision: payload.revision,
                dirtyFingerprint: payload.dirtyFingerprint,
                observedAt: recordedAt
            )
        ]

        for (index, claim) in acceptedClaims.enumerated() {
            let observationPayload: ObservationPayload?
            switch claim {
            case let .activity(value):
                observationPayload = .activity(value)
            case let .deliveryStage(value):
                observationPayload = .deliveryStage(value)
            case let .gate(status, domain):
                observationPayload = .gate(
                    status: status,
                    ownerControlled: domain == .owner
                )
            case let .sessionLifecycle(value):
                observationPayload = .sessionLifecycle(value)
            case let .nextAction(value):
                observationPayload = .nextAction(value)
            case let .evidence(summary):
                evidence.append(
                    EvidenceItem(
                        id: EvidenceID(Self.recordID(
                            receiptID: payload.receiptID,
                            category: "claim-evidence",
                            index: index
                        )),
                        projectID: payload.projectID,
                        sourceID: sourceID,
                        kind: .agentLoop,
                        trust: .structuredArtifact,
                        summary: summary,
                        revision: payload.revision,
                        dirtyFingerprint: payload.dirtyFingerprint,
                        observedAt: recordedAt
                    )
                )
                observationPayload = nil
            }

            if let observationPayload {
                observations.append(
                    ProjectObservation(
                        id: ObservationID(Self.recordID(
                            receiptID: payload.receiptID,
                            category: "observation",
                            index: index
                        )),
                        projectID: payload.projectID,
                        sessionID: payload.sessionID,
                        sourceID: sourceID,
                        trust: .structuredArtifact,
                        payload: observationPayload,
                        observedAt: recordedAt,
                        effectiveAt: recordedAt,
                        sourceRevision: payload.revision
                    )
                )
            }
        }
        return AgentLoopNormalizedReceiptRecords(
            observations: observations,
            evidence: evidence
        )
    }
}

private extension VerifiedAgentLoopReceipt {
    static func recordID(
        receiptID: String,
        category: String,
        index: Int
    ) -> String {
        let input = Data(
            "project-control:agent-loop:\(receiptID):\(category):\(index)".utf8
        )
        let digest = SHA256.hash(data: input)
            .map { String(format: "%02x", $0) }
            .joined()
        return "agent-loop:\(digest)"
    }
}

public enum AgentLoopReceiptIngestionOutcome: Equatable, Sendable {
    case accepted
    case duplicate
}

public enum AgentLoopReceiptLedgerError: Error, Equatable, Sendable {
    case receiptIDCollision
}

/// Minimal persistable replay/collision index. Exact signed payload bytes,
/// signature, and key identity define idempotence; a receipt ID reused for any
/// different signed content is a collision.
public struct AgentLoopReceiptLedger: Codable, Equatable, Sendable {
    private var fingerprintsByReceiptID: [String: String]

    public init(fingerprintsByReceiptID: [String: String] = [:]) {
        self.fingerprintsByReceiptID = fingerprintsByReceiptID
    }

    public var count: Int { fingerprintsByReceiptID.count }

    @discardableResult
    public mutating func ingest(
        _ receipt: VerifiedAgentLoopReceipt
    ) throws -> AgentLoopReceiptIngestionOutcome {
        let receiptID = receipt.envelope.payload.receiptID
        let fingerprint = Self.fingerprint(receipt.envelope)
        if let existing = fingerprintsByReceiptID[receiptID] {
            guard existing == fingerprint else {
                throw AgentLoopReceiptLedgerError.receiptIDCollision
            }
            return .duplicate
        }
        fingerprintsByReceiptID[receiptID] = fingerprint
        return .accepted
    }
}

private extension AgentLoopReceiptLedger {
    static func fingerprint(_ envelope: AgentLoopReceiptEnvelope) -> String {
        var bytes = Data("project-control-agent-loop-ledger-v1".utf8)
        append(Data(envelope.keyID.utf8), to: &bytes)
        append(envelope.signedPayload, to: &bytes)
        append(envelope.signature, to: &bytes)
        return SHA256.hash(data: bytes)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func append(_ field: Data, to target: inout Data) {
        var size = UInt64(field.count).bigEndian
        withUnsafeBytes(of: &size) { target.append(contentsOf: $0) }
        target.append(field)
    }
}
