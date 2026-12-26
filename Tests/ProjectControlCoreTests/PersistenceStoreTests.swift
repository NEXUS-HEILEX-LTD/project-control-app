import CryptoKit
import Foundation
import GRDB
import Testing
@testable import ProjectControlCore

@Suite("Encrypted persistence")
struct PersistenceStoreTests {
    private let projectID = ProjectID("project-1")
    private let cipher = TestCipher(key: 0xA7)
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    @Test("round trips encrypted project, observation, and evidence")
    func roundTrip() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        try store.createProject(
            id: projectID,
            displayName: "Private Project",
            createdAt: now
        )
        let observation = makeObservation()
        let evidence = makeEvidence()

        try store.appendObservation(observation)
        try store.appendEvidence(evidence)

        #expect(
            try store.project(id: projectID)
                == StoredProject(
                    id: projectID,
                    displayName: "Private Project",
                    createdAt: now,
                    updatedAt: now
                )
        )
        #expect(try store.observations(projectID: projectID) == [observation])
        #expect(try store.evidence(projectID: projectID) == [evidence])
    }

    @Test("owner decisions and relationship assertions round trip encrypted")
    func ownerDecisionRoundTrip() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        try store.createProject(id: projectID, displayName: "Private Project", createdAt: now)
        let decisions = [
            OwnerDecision.gate(.holdForOwner),
            .blocker(.external),
            .relationship(
                ProjectRelationshipAssertion(
                    kind: .dependsOn,
                    targetProjectID: ProjectID("project-2"),
                    holds: true
                )
            ),
        ].enumerated().map { index, decision in
            decision.observation(
                projectID: projectID,
                recordedAt: now.addingTimeInterval(TimeInterval(index)),
                id: ObservationID("decision-\(index)")
            )
        }
        for decision in decisions {
            try store.appendObservation(decision)
        }

        #expect(try store.observations(projectID: projectID) == decisions)
    }

    @Test("application commit atomically appends facts and checkpoint")
    func atomicApplicationCommit() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        let state = DurableApplicationState(
            approvedRootPaths: ["/private/approved"],
            lastScanAt: now
        )

        try store.commitApplicationState(
            state,
            projects: [
                ApplicationCommitProject(
                    id: projectID,
                    displayName: "Private Project"
                )
            ],
            observations: [makeObservation()],
            evidence: [makeEvidence()],
            sourceScans: [makeSourceScan()],
            updatedAt: now
        )

        #expect(try store.project(id: projectID)?.displayName == "Private Project")
        #expect(try store.observations(projectID: projectID) == [makeObservation()])
        #expect(try store.evidence(projectID: projectID) == [makeEvidence()])
        #expect(try store.sourceScans() == [makeSourceScan()])
        #expect(try store.applicationState() == state)

        // An exact replay is idempotent rather than duplicating provider facts.
        try store.commitApplicationState(
            state,
            projects: [
                ApplicationCommitProject(
                    id: projectID,
                    displayName: "Private Project"
                )
            ],
            observations: [makeObservation()],
            evidence: [makeEvidence()],
            sourceScans: [makeSourceScan()],
            updatedAt: now
        )
        #expect(try store.observations(projectID: projectID).count == 1)
        #expect(try store.evidence(projectID: projectID).count == 1)
        #expect(try store.sourceScans().count == 1)
    }

    @Test("a source scan identifier cannot be reused for different content")
    func sourceScanIsAppendOnly() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        let state = DurableApplicationState(lastScanAt: now)
        try store.commitApplicationState(
            state,
            projects: [],
            observations: [],
            evidence: [],
            sourceScans: [makeSourceScan()],
            updatedAt: now
        )
        let collision = SourceScanRecord(
            id: makeSourceScan().id,
            sourceID: SourceID("claude"),
            adapterSchemaVersion: "different",
            startedAt: now,
            completedAt: now,
            health: .failed,
            coverage: .failed,
            discoveredCount: 1,
            acceptedCount: 0,
            failedCount: 1
        )
        let replacement = DurableApplicationState(
            approvedRootPaths: ["/must-not-commit"],
            lastScanAt: now
        )

        #expect(
            throws: ProjectControlStoreError.duplicateSourceScanID(collision.id)
        ) {
            try store.commitApplicationState(
                replacement,
                projects: [],
                observations: [],
                evidence: [],
                sourceScans: [collision],
                updatedAt: now
            )
        }
        #expect(try store.sourceScans() == [makeSourceScan()])
        #expect(try store.applicationState() == state)
    }

    @Test("a conflicting replay rolls back project and checkpoint changes")
    func atomicApplicationCommitRollsBack() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        let firstState = DurableApplicationState(
            approvedRootPaths: ["/private/first"],
            lastScanAt: now
        )
        try store.commitApplicationState(
            firstState,
            projects: [
                ApplicationCommitProject(
                    id: projectID,
                    displayName: "Original Name"
                )
            ],
            observations: [makeObservation()],
            evidence: [],
            updatedAt: now
        )

        let collision = ProjectObservation(
            id: makeObservation().id,
            projectID: projectID,
            sourceID: SourceID("collision"),
            trust: .providerClaim,
            payload: .activity(.finished),
            observedAt: now,
            effectiveAt: now
        )
        let replacementState = DurableApplicationState(
            approvedRootPaths: ["/private/replacement"],
            lastScanAt: now.addingTimeInterval(1)
        )

        #expect(
            throws: ProjectControlStoreError.duplicateObservationID(collision.id)
        ) {
            try store.commitApplicationState(
                replacementState,
                projects: [
                    ApplicationCommitProject(
                        id: projectID,
                        displayName: "Must Roll Back"
                    )
                ],
                observations: [collision],
                evidence: [],
                updatedAt: now.addingTimeInterval(1)
            )
        }

        #expect(try store.project(id: projectID)?.displayName == "Original Name")
        #expect(try store.applicationState() == firstState)
        #expect(try store.observations(projectID: projectID) == [makeObservation()])
    }

    @Test("duplicate observation IDs fail without replacing the original")
    func observationIsAppendOnly() throws {
        let store = try makeStore()
        let original = makeObservation()
        let replacement = ProjectObservation(
            id: original.id,
            projectID: projectID,
            sourceID: SourceID("other-source"),
            trust: .manualAssertion,
            payload: .activity(.finished),
            observedAt: now.addingTimeInterval(100),
            effectiveAt: now.addingTimeInterval(100)
        )

        try store.appendObservation(original)
        #expect(
            throws: ProjectControlStoreError.duplicateObservationID(original.id)
        ) {
            try store.appendObservation(replacement)
        }
        #expect(try store.observations(projectID: projectID) == [original])
    }

    @Test("duplicate evidence IDs fail without replacing the original")
    func evidenceIsAppendOnly() throws {
        let store = try makeStore()
        let original = makeEvidence()
        let replacement = EvidenceItem(
            id: original.id,
            projectID: projectID,
            sourceID: SourceID("other-source"),
            kind: .manual,
            trust: .manualAssertion,
            summary: "Replacement must not win",
            revision: "different",
            dirtyFingerprint: "different",
            observedAt: now.addingTimeInterval(100)
        )

        try store.appendEvidence(original)
        #expect(
            throws: ProjectControlStoreError.duplicateEvidenceID(original.id)
        ) {
            try store.appendEvidence(replacement)
        }
        #expect(try store.evidence(projectID: projectID) == [original])
    }

    @Test("file storage survives migration replay and hides sensitive text")
    func filePersistenceAndEncryption() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let databaseURL = directory.appendingPathComponent("control.sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let store = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: cipher
            )
            try store.createProject(
                id: projectID,
                displayName: "Unmistakable Secret Name",
                createdAt: now
            )
            try store.appendObservation(makeObservation())
            try store.appendEvidence(makeEvidence())
        }

        let storedBytes = try Data(contentsOf: databaseURL)
        #expect(
            storedBytes.range(of: Data("Unmistakable Secret Name".utf8)) == nil
        )
        #expect(
            storedBytes.range(of: Data("Run the private checks".utf8)) == nil
        )
        #expect(
            storedBytes.range(of: Data("Private build passed".utf8)) == nil
        )

        let reopened = try ProjectControlStore(
            fileURL: databaseURL,
            cipher: cipher
        )
        #expect(
            try reopened.project(id: projectID)?.displayName
                == "Unmistakable Secret Name"
        )
        #expect(
            try reopened.observations(projectID: projectID)
                == [makeObservation()]
        )
        #expect(try reopened.evidence(projectID: projectID) == [makeEvidence()])

        let permissions = try FileManager.default.attributesOfItem(
            atPath: databaseURL.path
        )[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test("records cannot reference an unknown project")
    func rejectsOrphans() throws {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)

        #expect(throws: ProjectControlStoreError.projectNotFound(projectID)) {
            try store.appendObservation(makeObservation())
        }
        #expect(throws: ProjectControlStoreError.projectNotFound(projectID)) {
            try store.appendEvidence(makeEvidence())
        }
    }

    @Test("AES-GCM authenticates and randomizes sealed values")
    func aesGCMCipher() throws {
        let aes = try AESGCMCipher(keyData: Data(repeating: 0x42, count: 32))
        let plaintext = Data("sensitive".utf8)
        let context = Data("projects:name:one".utf8)
        let first = try aes.seal(plaintext, authenticating: context)
        let second = try aes.seal(plaintext, authenticating: context)

        #expect(first != second)
        #expect(try aes.open(first, authenticating: context) == plaintext)
        #expect(throws: (any Error).self) {
            _ = try aes.open(
                first,
                authenticating: Data("projects:name:two".utf8)
            )
        }
        #expect(throws: (any Error).self) {
            var tampered = first
            tampered[tampered.startIndex] ^= 0x01
            _ = try aes.open(tampered, authenticating: context)
        }
    }

    @Test("encrypted evidence cannot be swapped between database rows")
    func encryptedRowsAreBoundToContext() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let databaseURL = directory.appendingPathComponent("control.sqlite")
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstProject = ProjectID("project-a")
        let secondProject = ProjectID("project-b")
        let firstEvidence = EvidenceItem(
            id: EvidenceID("evidence-a"),
            projectID: firstProject,
            sourceID: SourceID("codex"),
            kind: .test,
            trust: .structuredArtifact,
            summary: "First private result",
            revision: "revision-a",
            dirtyFingerprint: "clean",
            observedAt: now
        )
        let secondEvidence = EvidenceItem(
            id: EvidenceID("evidence-b"),
            projectID: secondProject,
            sourceID: SourceID("claude"),
            kind: .build,
            trust: .localObservation,
            summary: "Second private result",
            revision: "revision-b",
            dirtyFingerprint: "dirty:1",
            observedAt: now
        )
        let aes = try AESGCMCipher(
            keyData: Data(repeating: 0x5C, count: 32)
        )

        do {
            let store = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: aes
            )
            try store.createProject(
                id: firstProject,
                displayName: "First",
                createdAt: now
            )
            try store.createProject(
                id: secondProject,
                displayName: "Second",
                createdAt: now
            )
            try store.appendEvidence(firstEvidence)
            try store.appendEvidence(secondEvidence)
        }

        let rawDatabase = try DatabaseQueue(path: databaseURL.path)
        let ciphertexts: [String: Data] = try rawDatabase.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, encrypted_content
                    FROM evidence
                    WHERE id IN (?, ?)
                    """,
                arguments: [
                    firstEvidence.id.rawValue,
                    secondEvidence.id.rawValue,
                ]
            )
            return Dictionary(
                uniqueKeysWithValues: rows.map {
                    ($0["id"] as String, $0["encrypted_content"] as Data)
                }
            )
        }
        let firstCiphertext = try #require(
            ciphertexts[firstEvidence.id.rawValue]
        )
        let secondCiphertext = try #require(
            ciphertexts[secondEvidence.id.rawValue]
        )
        try rawDatabase.write { db in
            try db.execute(
                sql: "UPDATE evidence SET encrypted_content = ? WHERE id = ?",
                arguments: [secondCiphertext, firstEvidence.id.rawValue]
            )
            try db.execute(
                sql: "UPDATE evidence SET encrypted_content = ? WHERE id = ?",
                arguments: [firstCiphertext, secondEvidence.id.rawValue]
            )
        }

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "evidence",
                id: firstEvidence.id.rawValue
            )
        ) {
            let reopened = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: aes
            )
            _ = try reopened.evidence(projectID: firstProject)
        }
    }

    @Test("project timestamps cannot be changed without the encryption key")
    func projectMetadataIsAuthenticated() throws {
        let fixture = try makeFileStoreFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        try fixture.database.write { db in
            try db.execute(
                sql: "UPDATE projects SET updated_at = updated_at + 1"
            )
        }

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "projects",
                id: projectID.rawValue
            )
        ) {
            let reopened = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            _ = try reopened.project(id: projectID)
        }
    }

    @Test("all projection-significant observation metadata is authenticated")
    func observationMetadataIsAuthenticated() throws {
        let mutations: [(String, (Database) throws -> Void)] = [
            ("workspace_id", { db in
                try db.execute(
                    sql: "UPDATE observations SET workspace_id = 'other'"
                )
            }),
            ("session_id", { db in
                try db.execute(
                    sql: "UPDATE observations SET session_id = 'other'"
                )
            }),
            ("source_id", { db in
                try db.execute(
                    sql: "UPDATE observations SET source_id = 'other'"
                )
            }),
            ("trust", { db in
                try db.execute(
                    sql: """
                        UPDATE observations
                        SET trust = 'manual_assertion'
                        """
                )
            }),
            ("observed_at", { db in
                try db.execute(
                    sql: "UPDATE observations SET observed_at = observed_at + 1"
                )
            }),
            ("effective_at", { db in
                try db.execute(
                    sql: """
                        UPDATE observations
                        SET effective_at = effective_at + 1
                        """
                )
            }),
            ("source_revision", { db in
                try db.execute(
                    sql: "UPDATE observations SET source_revision = 'other'"
                )
            }),
            ("supersedes_id", { db in
                try db.execute(
                    sql: "UPDATE observations SET supersedes_id = 'other'"
                )
            }),
            ("retracts_id", { db in
                try db.execute(
                    sql: "UPDATE observations SET retracts_id = 'other'"
                )
            }),
            ("expires_at", { db in
                try db.execute(
                    sql: "UPDATE observations SET expires_at = expires_at + 1"
                )
            }),
        ]

        for (_, mutation) in mutations {
            try assertObservationMutationIsDetected(mutation)
        }
    }

    @Test("all projection-significant evidence metadata is authenticated")
    func evidenceMetadataIsAuthenticated() throws {
        let mutations: [(String, (Database) throws -> Void)] = [
            ("source_id", { db in
                try db.execute(sql: "UPDATE evidence SET source_id = 'other'")
            }),
            ("kind", { db in
                try db.execute(sql: "UPDATE evidence SET kind = 'build'")
            }),
            ("trust", { db in
                try db.execute(
                    sql: "UPDATE evidence SET trust = 'manual_assertion'"
                )
            }),
            ("revision", { db in
                try db.execute(sql: "UPDATE evidence SET revision = 'other'")
            }),
            ("dirty_fingerprint", { db in
                try db.execute(
                    sql: """
                        UPDATE evidence
                        SET dirty_fingerprint = 'tampered'
                        """
                )
            }),
            ("observed_at", { db in
                try db.execute(
                    sql: "UPDATE evidence SET observed_at = observed_at + 1"
                )
            }),
            ("expires_at", { db in
                try db.execute(
                    sql: "UPDATE evidence SET expires_at = expires_at + 1"
                )
            }),
        ]

        for (_, mutation) in mutations {
            try assertEvidenceMutationIsDetected(mutation)
        }
    }

    private func assertObservationMutationIsDetected(
        _ mutation: (Database) throws -> Void
    ) throws {
        let fixture = try makeFileStoreFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.appendObservation(makeObservation())
        }
        try fixture.database.write(mutation)

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "observations",
                id: makeObservation().id.rawValue
            )
        ) {
            let reopened = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            _ = try reopened.observations(projectID: projectID)
        }
    }

    private func assertEvidenceMutationIsDetected(
        _ mutation: (Database) throws -> Void
    ) throws {
        let fixture = try makeFileStoreFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.appendEvidence(makeEvidence())
        }
        try fixture.database.write(mutation)

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "evidence",
                id: makeEvidence().id.rawValue
            )
        ) {
            let reopened = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            _ = try reopened.evidence(projectID: projectID)
        }
    }

    private func makeFileStoreFixture() throws -> (
        directory: URL,
        databaseURL: URL,
        database: DatabaseQueue,
        cipher: AESGCMCipher
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let databaseURL = directory.appendingPathComponent("control.sqlite")
        let aes = try AESGCMCipher(
            keyData: Data(repeating: 0x6D, count: 32)
        )
        do {
            let store = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: aes
            )
            try store.createProject(
                id: projectID,
                displayName: "Private Project",
                createdAt: now
            )
        }
        return (
            directory,
            databaseURL,
            try DatabaseQueue(path: databaseURL.path),
            aes
        )
    }

    private func makeStore() throws -> ProjectControlStore {
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        try store.createProject(
            id: projectID,
            displayName: "Private Project",
            createdAt: now
        )
        return store
    }

    private func makeObservation() -> ProjectObservation {
        ProjectObservation(
            id: ObservationID("observation-1"),
            projectID: projectID,
            workspaceID: WorkspaceID("workspace-1"),
            sessionID: SessionID("session-1"),
            sourceID: SourceID("codex"),
            trust: .localObservation,
            payload: .nextAction("Run the private checks"),
            observedAt: now,
            effectiveAt: now.addingTimeInterval(-5),
            sourceRevision: "abc123",
            supersedes: ObservationID("older-observation"),
            expiresAt: now.addingTimeInterval(600),
            scanContext: ScanContext(
                scanID: ScanID("scan-1"),
                completedAt: now,
                coverage: .complete,
                isCurrent: true
            )
        )
    }

    private func makeEvidence() -> EvidenceItem {
        EvidenceItem(
            id: EvidenceID("evidence-1"),
            projectID: projectID,
            sourceID: SourceID("tests"),
            kind: .test,
            trust: .structuredArtifact,
            summary: "Private build passed",
            reference: "/private/result.json",
            revision: "abc123",
            dirtyFingerprint: "clean",
            observedAt: now,
            expiresAt: now.addingTimeInterval(600)
        )
    }

    private func makeSourceScan() -> SourceScanRecord {
        SourceScanRecord(
            id: ScanID("scan-record-1"),
            sourceID: SourceID("codex"),
            adapterSchemaVersion: "project-control.passive-adapter.v1",
            startedAt: now.addingTimeInterval(-1),
            completedAt: now,
            health: .healthy,
            coverage: .complete,
            discoveredCount: 2,
            acceptedCount: 2,
            failedCount: 0,
            warnings: [
                SourceWarning(
                    code: "bounded_notice",
                    detail: "Private import details were sanitized."
                )
            ]
        )
    }
}

private enum TestCipherError: Error {
    case invalidCiphertext
}

private struct TestCipher: SensitiveValueCipher {
    let key: UInt8

    func seal(
        _ plaintext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data {
        let tag = authenticationTag(
            plaintext: plaintext,
            authenticatedData: authenticatedData
        )
        var output = Data([0x50, 0x43, key])
        output.append(tag)
        output.append(contentsOf: plaintext.map { $0 ^ key })
        return output
    }

    func open(
        _ ciphertext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data {
        guard
            ciphertext.count >= 35,
            ciphertext[ciphertext.startIndex] == 0x50,
            ciphertext[ciphertext.startIndex + 1] == 0x43,
            ciphertext[ciphertext.startIndex + 2] == key
        else {
            throw TestCipherError.invalidCiphertext
        }

        let storedTag = Data(ciphertext.dropFirst(3).prefix(32))
        let plaintext = Data(ciphertext.dropFirst(35).map { $0 ^ key })
        guard
            storedTag == authenticationTag(
                plaintext: plaintext,
                authenticatedData: authenticatedData
            )
        else {
            throw TestCipherError.invalidCiphertext
        }
        return plaintext
    }

    private func authenticationTag(
        plaintext: Data,
        authenticatedData: Data
    ) -> Data {
        var input = Data([key])
        input.append(authenticatedData)
        input.append(plaintext)
        return Data(SHA256.hash(data: input))
    }
}
