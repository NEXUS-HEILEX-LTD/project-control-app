import CryptoKit
import Foundation
import ProjectControlCore
import Testing

@Suite("Agent loop signed receipts")
struct AgentLoopReceiptTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private let projectID = ProjectID("lantern")
    private let repository = RepositoryState(
        revision: "abc123",
        dirtyFingerprint: "dirty-456",
        observedAt: Date(timeIntervalSince1970: 1_780_000_000)
    )

    @Test("Ed25519 verification covers the exact decoded payload bytes")
    func exactByteVerification() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        // New confirmations give one key one ID, but a registry written
        // earlier may hold two IDs for the same key; the signature must
        // still bind the exact ID.
        let registry = try AgentLoopTrustRegistry(entries: [
            AgentLoopTrustedKey(keyID: "loop-key", publicKey: privateKey.publicKey.rawRepresentation,
                                state: .confirmed, confirmedAt: now),
            AgentLoopTrustedKey(keyID: "alias-key", publicKey: privateKey.publicKey.rawRepresentation,
                                state: .confirmed, confirmedAt: now),
        ])
        let signer = AgentLoopReceiptSigner()
        let payloadBytes = try signer.encodePayload(payload())
        let wire = try signer.signExactPayload(
            payloadBytes,
            keyID: "loop-key",
            privateKey: privateKey
        )
        let parsed = try AgentLoopReceiptParser().parse(wire)

        #expect(parsed.signedPayload == payloadBytes)
        let verified = try AgentLoopReceiptVerifier().verify(
            parsed,
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        #expect(verified.binding == .current)

        var substitutedHeader = try #require(
            JSONSerialization.jsonObject(with: wire) as? [String: Any]
        )
        substitutedHeader["key_id"] = "alias-key"
        let substitutedWire = try JSONSerialization.data(
            withJSONObject: substitutedHeader
        )
        let substitutedEnvelope = try AgentLoopReceiptParser().parse(
            substitutedWire
        )
        #expect(throws: AgentLoopReceiptVerificationError.invalidSignature) {
            try AgentLoopReceiptVerifier().verify(
                substitutedEnvelope,
                trustRegistry: registry,
                expectedProjectID: projectID,
                repositoryState: repository,
                verifiedAt: now
            )
        }

        var alteredPayload = Data("{ ".utf8)
        alteredPayload.append(payloadBytes.dropFirst())
        var outer = try #require(
            JSONSerialization.jsonObject(with: wire) as? [String: Any]
        )
        outer["payload"] = alteredPayload.base64EncodedString()
        let alteredWire = try JSONSerialization.data(withJSONObject: outer)
        let alteredEnvelope = try AgentLoopReceiptParser().parse(alteredWire)

        #expect(alteredEnvelope.payload == parsed.payload)
        #expect(throws: AgentLoopReceiptVerificationError.invalidSignature) {
            try AgentLoopReceiptVerifier().verify(
                alteredEnvelope,
                trustRegistry: registry,
                expectedProjectID: projectID,
                repositoryState: repository,
                verifiedAt: now
            )
        }
    }

    @Test("Trust confirmation is idempotent and revocation is sticky")
    func trustLifecycle() throws {
        let first = Curve25519.Signing.PrivateKey()
        let second = Curve25519.Signing.PrivateKey()
        var registry = AgentLoopTrustRegistry()

        #expect(
            try registry.confirm(
                keyID: "loop-key",
                publicKey: first.publicKey.rawRepresentation,
                at: now
            ) == .confirmed
        )
        #expect(
            try registry.confirm(
                keyID: "loop-key",
                publicKey: first.publicKey.rawRepresentation,
                at: now.addingTimeInterval(1)
            ) == .alreadyConfirmed
        )
        #expect(throws: AgentLoopTrustRegistryError.keyIDCollision) {
            try registry.confirm(
                keyID: "loop-key",
                publicKey: second.publicKey.rawRepresentation,
                at: now
            )
        }
        #expect(try registry.revoke(keyID: "loop-key", at: now) == .revoked)
        #expect(
            try registry.revoke(
                keyID: "loop-key",
                at: now.addingTimeInterval(1)
            ) == .alreadyRevoked
        )
        #expect(throws: AgentLoopTrustRegistryError.keyAlreadyRevoked) {
            try registry.confirm(
                keyID: "loop-key",
                publicKey: first.publicKey.rawRepresentation,
                at: now.addingTimeInterval(2)
            )
        }

        let envelope = try AgentLoopReceiptParser().parse(
            AgentLoopReceiptSigner().sign(
                payload: payload(),
                keyID: "loop-key",
                privateKey: first
            )
        )
        #expect(throws: AgentLoopReceiptVerificationError.revokedKey) {
            try AgentLoopReceiptVerifier().verify(
                envelope,
                trustRegistry: registry,
                expectedProjectID: projectID,
                repositoryState: repository,
                verifiedAt: now
            )
        }
    }

    @Test("Revision and dirty fingerprint mismatches remain distinct")
    func bindingDiagnostics() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let registry = try confirmedRegistry(privateKey)
        let verifier = AgentLoopReceiptVerifier()

        let revisionEnvelope = try envelope(
            payload(revision: "old-revision"),
            privateKey: privateKey
        )
        let revision = try verifier.verify(
            revisionEnvelope,
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        #expect(revision.binding == .staleRevision)
        #expect(revision.diagnostics.map(\.code) == [.revisionMismatch])

        let dirtyEnvelope = try envelope(
            payload(dirtyFingerprint: "old-dirty"),
            privateKey: privateKey
        )
        let dirty = try verifier.verify(
            dirtyEnvelope,
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        #expect(dirty.binding == .staleDirtyFingerprint)
        #expect(dirty.diagnostics.map(\.code) == [.dirtyFingerprintMismatch])

        let bothEnvelope = try envelope(
            payload(revision: "old", dirtyFingerprint: "old"),
            privateKey: privateKey
        )
        let both = try verifier.verify(
            bothEnvelope,
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        #expect(both.binding == .staleRevisionAndDirtyFingerprint)
        #expect(
            both.diagnostics.map(\.code)
                == [.revisionMismatch, .dirtyFingerprintMismatch]
        )
        #expect(throws: AgentLoopReceiptNormalizationError.staleRepositoryBinding) {
            try both.normalizedRecords(sourceID: SourceID("agent-loop"))
        }
    }

    @Test("Receipts cannot clear independently authorized gates")
    func protectedGateClaimsFailClosed() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let registry = try confirmedRegistry(privateKey)
        let claims: [AgentLoopReceiptClaim] = [
            .gate(status: .go, domain: .owner),
            .gate(status: .go, domain: .security),
            .gate(status: .go, domain: .external),
            .gate(status: .go, domain: .release),
            .gate(status: .go, domain: .technical),
            .gate(status: .conditional, domain: .security),
            .gate(status: .noGo, domain: .owner),
            .deliveryStage(.releaseReady),
            .sessionLifecycle(.succeeded),
        ]
        let verified = try AgentLoopReceiptVerifier().verify(
            envelope(payload(claims: claims), privateKey: privateKey),
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )

        #expect(verified.rejectedClaims.count == 7)
        #expect(
            verified.diagnostics.count {
                $0.code == .protectedGateClearForbidden
            } == 4
        )
        #expect(
            verified.diagnostics.contains {
                $0.code == .technicalGateClearRequiresAuthorization
            }
        )
        #expect(
            verified.diagnostics.contains {
                $0.code == .gateRelaxationRequiresAuthorization
            }
        )
        #expect(
            verified.acceptedClaims.contains(
                .gate(status: .noGo, domain: .owner)
            )
        )
        #expect(verified.acceptedClaims.contains(.deliveryStage(.releaseCandidate)))
        #expect(!verified.acceptedClaims.contains(.deliveryStage(.releaseReady)))

        let records = try verified.normalizedRecords(
            sourceID: SourceID("agent-loop")
        )
        let gates: [(GateStatus, Bool)] = records.observations.compactMap { observation in
            guard case let .gate(status, ownerControlled) = observation.payload else {
                return nil
            }
            return (status, ownerControlled)
        }
        #expect(gates.count == 1)
        #expect(gates.contains { $0.0 == .noGo && $0.1 })
        #expect(records.observations.allSatisfy { $0.trust == .structuredArtifact })
    }

    @Test("A receipt's signer-controlled emitted_at never places its facts in time")
    func emittedAtIsNotATrustInput() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let registry = try confirmedRegistry(privateKey)
        let futureDated = AgentLoopReceiptPayload(
            receiptID: "receipt-from-2099",
            projectID: projectID,
            revision: "abc123",
            dirtyFingerprint: "dirty-456",
            emittedAt: Date(timeIntervalSince1970: 4_070_908_800),
            summary: "Checks completed",
            claims: [.activity(.finished), .evidence(summary: "Unit tests passed")]
        )
        let verified = try AgentLoopReceiptVerifier().verify(
            envelope(futureDated, privateKey: privateKey),
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
        let records = try verified.normalizedRecords(sourceID: SourceID("agent-loop"))
        #expect(!records.observations.isEmpty && !records.evidence.isEmpty)
        #expect(records.observations.allSatisfy { $0.observedAt == now && $0.effectiveAt == now })
        #expect(records.evidence.allSatisfy { $0.observedAt == now })
    }

    @Test("Revocation belongs to the key: it survives a new ID, a backwards clock, and a restored older registry")
    func revocationIsStickyByKey() throws {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        var registry = AgentLoopTrustRegistry()
        try registry.confirm(keyID: "al1:install:1", publicKey: key, at: now)
        let restoredOlder = registry

        // A second ID for a trusted key is refused, so one revocation covers it.
        #expect(throws: AgentLoopTrustRegistryError.keyIDCollision) {
            try registry.confirm(keyID: "al1:install:alias", publicKey: key, at: now)
        }
        // A clock behind the confirmation time still revokes.
        #expect(try registry.revoke(keyID: "al1:install:1", at: now.addingTimeInterval(-3_600)) == .revoked)
        #expect(registry.key(for: "al1:install:1")?.revokedAt == now)
        // The revoked key cannot come back under a new ID.
        #expect(throws: AgentLoopTrustRegistryError.keyAlreadyRevoked) {
            try registry.confirm(keyID: "al1:install:2-new-id", publicKey: key, at: now)
        }

        // Restoring an older registry keeps the current revocation.
        let merged = restoredOlder.mergingRevocations(from: registry)
        #expect(merged.key(for: "al1:install:1")?.state == .revoked)
        var restoredEmpty = AgentLoopTrustRegistry().mergingRevocations(from: registry)
        #expect(throws: AgentLoopTrustRegistryError.keyAlreadyRevoked) {
            try restoredEmpty.confirm(keyID: "al1:install:1", publicKey: key, at: now)
        }
    }

    @Test("Small-order Ed25519 public keys, under which a constant forgery verifies, are never trusted")
    func smallOrderKeysAreRefused() {
        let identity = Data([0x01] + [UInt8](repeating: 0, count: 31))
        let identityWithSignBit = Data([0x01] + [UInt8](repeating: 0, count: 30) + [0x80])
        for key in [identity, identityWithSignBit, Data(repeating: 0, count: 32)] {
            var registry = AgentLoopTrustRegistry()
            #expect(throws: AgentLoopTrustRegistryError.invalidPublicKey) {
                try registry.confirm(keyID: "weak", publicKey: key, at: now)
            }
        }
    }

    @Test("A restored checkpoint keeps current revocations and starts with work in sessions and monitoring off")
    func restoredStateIsPrepared() throws {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        var older = DurableApplicationState()
        try older.agentLoopTrustRegistry.confirm(keyID: "k", publicKey: key, at: now)
        older.workspaceState.preferences.engineAccessEnabled = true
        older.workspaceState.preferences.codexExecutable = "/Users/Shared/not-codex"
        older.workspaceState.tokens.isEnabled = true
        var current = older
        try current.agentLoopTrustRegistry.revoke(keyID: "k", at: now)

        let prepared = older.preparedForRestore(replacing: current)
        #expect(prepared.agentLoopTrustRegistry.key(for: "k")?.state == .revoked)
        #expect(!prepared.workspaceState.preferences.engineAccessEnabled)
        #expect(!prepared.workspaceState.tokens.isEnabled)
        #expect(!older.preparedForRestore(replacing: nil).workspaceState.preferences.engineAccessEnabled)
    }

    @Test("Receipt ingestion is idempotent and rejects ID collisions")
    func idempotenceAndCollision() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let registry = try confirmedRegistry(privateKey)
        let first = try verify(
            payload(summary: "First signed result"),
            privateKey: privateKey,
            registry: registry
        )
        let collision = try verify(
            payload(summary: "Different signed result"),
            privateKey: privateKey,
            registry: registry
        )
        var ledger = AgentLoopReceiptLedger()

        #expect(try ledger.ingest(first) == .accepted)
        #expect(try ledger.ingest(first) == .duplicate)
        #expect(ledger.count == 1)
        #expect(throws: AgentLoopReceiptLedgerError.receiptIDCollision) {
            try ledger.ingest(collision)
        }
        #expect(ledger.count == 1)
    }

    @Test("Unknown wire fields and oversized payloads fail closed")
    func boundedStrictParser() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let wire = try AgentLoopReceiptSigner().sign(
            payload: payload(),
            keyID: "loop-key",
            privateKey: privateKey
        )
        var outer = try #require(
            JSONSerialization.jsonObject(with: wire) as? [String: Any]
        )
        outer["transcript"] = "must not be accepted"
        let unknownField = try JSONSerialization.data(withJSONObject: outer)
        #expect(throws: AgentLoopReceiptParseError.unexpectedEnvelopeFields) {
            try AgentLoopReceiptParser().parse(unknownField)
        }

        let tinyLimits = AgentLoopReceiptLimits(maximumEnvelopeBytes: 8)
        #expect(throws: AgentLoopReceiptParseError.inputTooLarge) {
            try AgentLoopReceiptParser(limits: tinyLimits).parse(wire)
        }

        var duplicateEnvelopeKey = Data("{\"algorithm\":\"Ed25519\",".utf8)
        duplicateEnvelopeKey.append(wire.dropFirst())
        #expect(throws: AgentLoopReceiptParseError.ambiguousJSON) {
            try AgentLoopReceiptParser().parse(duplicateEnvelopeKey)
        }

        let signer = AgentLoopReceiptSigner()
        let payloadBytes = try signer.encodePayload(payload())
        var duplicatePayloadKey = Data("{\"summary\":\"shadow\",".utf8)
        duplicatePayloadKey.append(payloadBytes.dropFirst())
        let duplicatePayloadWire = try signer.signExactPayload(
            duplicatePayloadKey,
            keyID: "loop-key",
            privateKey: privateKey
        )
        #expect(throws: AgentLoopReceiptParseError.ambiguousJSON) {
            try AgentLoopReceiptParser().parse(duplicatePayloadWire)
        }
    }
}

extension AgentLoopReceiptTests {
    /// Docs/AGENT_LOOP_KEYS.md: one key per install, explicit trust, and
    /// rotation by overlapping confirmation followed by sticky revocation.
    @Test("key rotation overlaps two confirmed keys, then revocation retires the old one")
    func rotationWithOverlap() throws {
        let old = Curve25519.Signing.PrivateKey()
        let new = Curve25519.Signing.PrivateKey()
        var registry = AgentLoopTrustRegistry()
        try registry.confirm(keyID: "al1:install-a:1", publicKey: old.publicKey.rawRepresentation, at: now)
        try registry.confirm(
            keyID: "al1:install-a:2",
            publicKey: new.publicKey.rawRepresentation,
            at: now.addingTimeInterval(60)
        )

        func verify(_ keyID: String, _ key: Curve25519.Signing.PrivateKey) throws -> VerifiedAgentLoopReceipt {
            try AgentLoopReceiptVerifier().verify(
                AgentLoopReceiptParser().parse(
                    AgentLoopReceiptSigner().sign(payload: payload(), keyID: keyID, privateKey: key)
                ),
                trustRegistry: registry,
                expectedProjectID: projectID,
                repositoryState: repository,
                verifiedAt: now.addingTimeInterval(120)
            )
        }

        // During the overlap both generations verify.
        #expect(try verify("al1:install-a:1", old).binding == .current)
        #expect(try verify("al1:install-a:2", new).binding == .current)
        // A key ID is bound to exactly one public key.
        #expect(throws: AgentLoopTrustRegistryError.keyIDCollision) {
            try registry.confirm(keyID: "al1:install-a:1", publicKey: new.publicKey.rawRepresentation, at: now)
        }
        // A receipt signed by one generation cannot claim the other's ID.
        #expect(throws: AgentLoopReceiptVerificationError.invalidSignature) {
            _ = try verify("al1:install-a:2", old)
        }

        try registry.revoke(keyID: "al1:install-a:1", at: now.addingTimeInterval(14 * 86_400))
        #expect(throws: AgentLoopReceiptVerificationError.revokedKey) {
            _ = try verify("al1:install-a:1", old)
        }
        #expect(try verify("al1:install-a:2", new).binding == .current)
        // Revocation is sticky: the retired key cannot be trusted again.
        #expect(throws: AgentLoopTrustRegistryError.keyAlreadyRevoked) {
            try registry.confirm(keyID: "al1:install-a:1", publicKey: old.publicKey.rawRepresentation, at: now)
        }
    }

    @Test("the public-key fingerprint is the grouped SHA-256 of the raw key")
    func fingerprintFormat() throws {
        let zero = Data(repeating: 0, count: 32)
        // SHA-256 of 32 zero bytes.
        #expect(
            AgentLoopTrustedKey.fingerprint(of: zero)
                == "6668 7aad f862 bd77 6c8f c18b 8e9f 8e20 0897 1485 6ee2 33b3 902a 591d 0d5f 2925"
        )
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let fingerprint = AgentLoopTrustedKey.fingerprint(of: key)
        #expect(fingerprint.split(separator: " ").count == 16)
        #expect(fingerprint.split(separator: " ").allSatisfy { $0.count == 4 })
        #expect(
            AgentLoopTrustedKey(keyID: "k", publicKey: key, state: .confirmed, confirmedAt: now).fingerprint
                == fingerprint
        )
    }
}

private extension AgentLoopReceiptTests {
    func payload(
        revision: String = "abc123",
        dirtyFingerprint: String = "dirty-456",
        summary: String = "Checks completed",
        claims: [AgentLoopReceiptClaim] = [
            .activity(.active),
            .evidence(summary: "Unit tests passed"),
        ]
    ) -> AgentLoopReceiptPayload {
        AgentLoopReceiptPayload(
            receiptID: "receipt-one",
            projectID: projectID,
            revision: revision,
            dirtyFingerprint: dirtyFingerprint,
            emittedAt: now,
            summary: summary,
            claims: claims
        )
    }

    func envelope(
        _ payload: AgentLoopReceiptPayload,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> AgentLoopReceiptEnvelope {
        try AgentLoopReceiptParser().parse(
            AgentLoopReceiptSigner().sign(
                payload: payload,
                keyID: "loop-key",
                privateKey: privateKey
            )
        )
    }

    func confirmedRegistry(
        _ privateKey: Curve25519.Signing.PrivateKey
    ) throws -> AgentLoopTrustRegistry {
        var registry = AgentLoopTrustRegistry()
        try registry.confirm(
            keyID: "loop-key",
            publicKey: privateKey.publicKey.rawRepresentation,
            at: now
        )
        return registry
    }

    func verify(
        _ payload: AgentLoopReceiptPayload,
        privateKey: Curve25519.Signing.PrivateKey,
        registry: AgentLoopTrustRegistry
    ) throws -> VerifiedAgentLoopReceipt {
        try AgentLoopReceiptVerifier().verify(
            envelope(payload, privateKey: privateKey),
            trustRegistry: registry,
            expectedProjectID: projectID,
            repositoryState: repository,
            verifiedAt: now
        )
    }
}
