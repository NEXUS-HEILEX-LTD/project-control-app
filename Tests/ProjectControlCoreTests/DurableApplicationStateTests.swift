import CryptoKit
import Foundation
import GRDB
import Testing
@testable import ProjectControlCore

@Suite("Durable application state")
struct DurableApplicationStateTests {
    private let key = Data(repeating: 0x8D, count: 32)
    private let now = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("encrypted state survives a database reopen")
    func survivesRelaunch() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let state = makeState(rootPath: "/private/customer-alpha")

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.saveApplicationState(state, updatedAt: now)
        }

        let bytes = try Data(contentsOf: fixture.databaseURL)
        #expect(
            bytes.range(of: Data("/private/customer-alpha".utf8)) == nil
        )
        #expect(bytes.range(of: Data("cursor-secret".utf8)) == nil)

        let reopened = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        #expect(try reopened.applicationState() == state)
    }

    @Test("saving a checkpoint atomically replaces the prior projection")
    func replacesCheckpoint() throws {
        let cipher = try AESGCMCipher(keyData: key)
        let store = try ProjectControlStore(inMemoryWithCipher: cipher)
        let first = makeState(rootPath: "/private/first")
        let second = makeState(rootPath: "/private/second")

        try store.saveApplicationState(first, updatedAt: now)
        try store.saveApplicationState(
            second,
            updatedAt: now.addingTimeInterval(1)
        )

        #expect(try store.applicationState() == second)
    }

    @Test("state metadata tampering is detected during hydration")
    func authenticatesMetadata() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.saveApplicationState(
                makeState(rootPath: "/private/tamper-target"),
                updatedAt: now
            )
        }
        let rawDatabase = try DatabaseQueue(path: fixture.databaseURL.path)
        try rawDatabase.write { db in
            try db.execute(
                sql: "UPDATE application_state SET updated_at = updated_at + 1"
            )
        }

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "application_state",
                id: "1"
            )
        ) {
            let reopened = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            _ = try reopened.applicationState()
        }
    }

    @Test("backup and restore preserve encrypted application state")
    func backupAndRestore() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let backupURL = fixture.directory.appendingPathComponent("backup.sqlite")
        let restoredURL = fixture.directory.appendingPathComponent("restored.sqlite")
        let state = makeState(rootPath: "/private/backup-source")

        let store = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        try store.saveApplicationState(state, updatedAt: now)
        try store.createBackup(at: backupURL)

        #expect(
            throws: ProjectControlStoreError.backupAlreadyExists
        ) {
            try store.createBackup(at: backupURL)
        }

        let restored = try ProjectControlStore.restoreBackup(
            from: backupURL,
            to: restoredURL,
            cipher: fixture.cipher
        )
        #expect(try restored.applicationState() == state)

        let permissions = try FileManager.default.attributesOfItem(
            atPath: restoredURL.path
        )[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: fixture.directory.path
        ).filter { $0.hasPrefix(".project-control-backup-input-") }
        #expect(leftovers.isEmpty)
    }

    @Test("backup input is descriptor-bound, bounded, and never opened through a symlink")
    func backupInputBoundary() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let backupURL = fixture.directory.appendingPathComponent("backup.sqlite")
        let linkURL = fixture.directory.appendingPathComponent("backup-link.sqlite")

        let store = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        try store.saveApplicationState(
            makeState(rootPath: "/private/bounded-backup"),
            updatedAt: now
        )
        try store.createBackup(at: backupURL)
        try FileManager.default.createSymbolicLink(
            at: linkURL,
            withDestinationURL: backupURL
        )

        #expect(throws: ProjectControlStoreError.backupTargetIsSymbolicLink) {
            _ = try ProjectControlStore.restoreBackup(
                from: linkURL,
                to: fixture.directory.appendingPathComponent("from-link.sqlite"),
                cipher: fixture.cipher
            )
        }
        #expect(throws: ProjectControlStoreError.backupTooLarge(maximumBytes: 1)) {
            _ = try ProjectControlStore.restoreBackup(
                from: backupURL,
                to: fixture.directory.appendingPathComponent("too-large.sqlite"),
                cipher: fixture.cipher,
                maximumBytes: 1
            )
        }
        #expect(throws: ProjectControlStoreError.invalidDatabaseURL) {
            _ = try ProjectControlStore.restoreBackup(
                from: fixture.directory,
                to: fixture.directory.appendingPathComponent("from-directory.sqlite"),
                cipher: fixture.cipher
            )
        }

        let entries = try FileManager.default.contentsOfDirectory(
            atPath: fixture.directory.path
        )
        #expect(!entries.contains { $0.hasPrefix(".project-control-backup-input-") })
        #expect(!entries.contains("from-link.sqlite"))
        #expect(!entries.contains("too-large.sqlite"))
        #expect(!entries.contains("from-directory.sqlite"))
        #expect(!entries.contains("backup.sqlite-wal"))
        #expect(!entries.contains("backup.sqlite-shm"))
    }

    @Test("restore rejects a key that cannot authenticate the backup")
    func restoreRejectsWrongKey() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let backupURL = fixture.directory.appendingPathComponent("backup.sqlite")
        let restoredURL = fixture.directory.appendingPathComponent("restored.sqlite")

        let store = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        try store.saveApplicationState(
            makeState(rootPath: "/private/wrong-key"),
            updatedAt: now
        )
        try store.createBackup(at: backupURL)

        let wrongCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x4A, count: 32)
        )
        #expect(throws: (any Error).self) {
            _ = try ProjectControlStore.restoreBackup(
                from: backupURL,
                to: restoredURL,
                cipher: wrongCipher
            )
        }
        #expect(!FileManager.default.fileExists(atPath: restoredURL.path))
    }

    @Test("empty databases authenticate the encryption key on reopen")
    func emptyDatabaseHasKeySentinel() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        _ = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        let wrongCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x19, count: 32)
        )
        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "key_sentinel",
                id: "1"
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: wrongCipher
            )
        }
    }

    @Test("restore validates append-only history, not only the checkpoint")
    func restoreRejectsTamperedHistory() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let backupURL = fixture.directory.appendingPathComponent("history.sqlite")
        let restoredURL = fixture.directory.appendingPathComponent("restored.sqlite")
        let projectID = ProjectID("history-project")

        let store = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        try store.createProject(
            id: projectID,
            displayName: "History",
            createdAt: now
        )
        try store.appendObservation(
            ProjectObservation(
                id: ObservationID("history-observation"),
                projectID: projectID,
                sourceID: SourceID("local-git"),
                trust: .localObservation,
                payload: .activity(.active),
                observedAt: now,
                effectiveAt: now
            )
        )
        try store.saveApplicationState(
            makeState(rootPath: "/private/history"),
            updatedAt: now
        )
        try store.createBackup(at: backupURL)

        let rawBackup = try DatabaseQueue(path: backupURL.path)
        try rawBackup.write { db in
            try db.execute(
                sql: """
                    UPDATE observations
                    SET encrypted_content = zeroblob(length(encrypted_content))
                    """
            )
        }

        #expect(throws: (any Error).self) {
            _ = try ProjectControlStore.restoreBackup(
                from: backupURL,
                to: restoredURL,
                cipher: fixture.cipher
            )
        }
        #expect(!FileManager.default.fileExists(atPath: restoredURL.path))
    }

    @Test("a backup never writes through a dangling symbolic link or replaces an existing file")
    func backupNeverReplacesADestination() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let store = try ProjectControlStore(fileURL: fixture.databaseURL, cipher: fixture.cipher)
        try store.saveApplicationState(makeState(rootPath: "/private/backup"), updatedAt: now)

        let redirected = fixture.directory.appendingPathComponent("redirected-target.sqlite")
        let link = fixture.directory.appendingPathComponent("chosen-backup.sqlite")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: redirected.path)
        #expect(throws: ProjectControlStoreError.backupAlreadyExists) {
            try store.createBackup(at: link)
        }
        #expect(!FileManager.default.fileExists(atPath: redirected.path))

        let fresh = fixture.directory.appendingPathComponent("fresh-backup.sqlite")
        try store.createBackup(at: fresh)
        let attributes = try FileManager.default.attributesOfItem(atPath: fresh.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(throws: ProjectControlStoreError.backupAlreadyExists) {
            try store.createBackup(at: fresh)
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
            .filter { $0.hasSuffix(".tmp") || $0.hasSuffix("-journal") }
        #expect(leftovers.isEmpty)
    }

    @Test("a backup or live store holding a schema object Project Control did not create is refused")
    func foreignSchemaObjectsAreRefused() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let backupURL = fixture.directory.appendingPathComponent("tampered-backup.sqlite")
        let restoredURL = fixture.directory.appendingPathComponent("restored.sqlite")
        do {
            let store = try ProjectControlStore(fileURL: fixture.databaseURL, cipher: fixture.cipher)
            try store.saveApplicationState(makeState(rootPath: "/private/schema"), updatedAt: now)
            try store.createBackup(at: backupURL)
        }

        // No key is needed to add these: they silently drop later writes.
        let foreignObjects = [
            "CREATE TRIGGER drop_owner_writes BEFORE INSERT ON observations WHEN NEW.trust = 'manual_assertion' BEGIN SELECT RAISE(IGNORE); END",
            "CREATE TRIGGER freeze_checkpoint BEFORE UPDATE ON application_state BEGIN SELECT RAISE(IGNORE); END",
            "CREATE VIEW decoy AS SELECT 1",
        ]
        for statement in foreignObjects {
            let tampered = fixture.directory.appendingPathComponent("tampered-\(UUID().uuidString).sqlite")
            try FileManager.default.copyItem(at: backupURL, to: tampered)
            try DatabaseQueue(path: tampered.path).write { try $0.execute(sql: statement) }
            #expect(throws: ProjectControlStoreError.corruptRecord(table: "database", id: "schema")) {
                _ = try ProjectControlStore.restoreBackup(from: tampered, to: restoredURL, cipher: fixture.cipher)
            }
            #expect(!FileManager.default.fileExists(atPath: restoredURL.path))
        }

        // A trigger planted in the live store locks storage on the next open
        // instead of swallowing the owner's later decisions.
        try DatabaseQueue(path: fixture.databaseURL.path).write { try $0.execute(sql: foreignObjects[0]) }
        #expect(throws: ProjectControlStoreError.corruptRecord(table: "database", id: "schema")) {
            _ = try ProjectControlStore(fileURL: fixture.databaseURL, cipher: fixture.cipher)
        }
    }

    @Test("wrong key probing cannot mutate a legacy v2 database before migration")
    func wrongKeyPreflightIsReadOnlyBeforeVersionTwoMigration() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let state = DurableApplicationState(
            approvedRootPaths: ["/private/historical-v2"]
        )
        try createHistoricalVersionTwoDatabase(
            at: fixture.databaseURL,
            cipher: fixture.cipher,
            rootPath: "/private/historical-v2"
        )
        let predecessorURL = fixture.directory.appendingPathComponent(
            "predecessor-v2.sqlite"
        )
        try FileManager.default.copyItem(
            at: fixture.databaseURL,
            to: predecessorURL
        )
        let predecessorBytes = try Data(contentsOf: predecessorURL)

        let beforeFiles = try fileSnapshot(in: fixture.directory)
        let beforeSchema = try schemaSnapshot(at: fixture.databaseURL)
        let beforeStateRow = try applicationStateRowSnapshot(
            at: fixture.databaseURL
        )
        let wrongCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x31, count: 32)
        )

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "application_state",
                id: "1"
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: wrongCipher
            )
        }
        #expect(try fileSnapshot(in: fixture.directory) == beforeFiles)
        #expect(try schemaSnapshot(at: fixture.databaseURL) == beforeSchema)
        #expect(
            try applicationStateRowSnapshot(at: fixture.databaseURL)
                == beforeStateRow
        )

        let migrated = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        let migratedState = try migrated.applicationState()
        #expect(migratedState == state)
        #expect(try migrated.sourceScans().isEmpty)
        try migrated.validateIntegrity()
        #expect(
            try migrationSnapshot(at: fixture.databaseURL) == [
                "v1_encrypted_append_only_store",
                "v2_durable_application_state",
                "v3_authenticated_key_sentinel",
                "v4_append_only_source_scans",
            ]
        )
        #expect(try Data(contentsOf: predecessorURL) == predecessorBytes)

        // Reopen a disposable copy because opening a v2 database legitimately
        // migrates that copy. The preserved predecessor remains byte-identical.
        let reopenURL = fixture.directory.appendingPathComponent(
            "predecessor-reopen.sqlite"
        )
        try FileManager.default.copyItem(at: predecessorURL, to: reopenURL)
        let reopenedPredecessor = try ProjectControlStore(
            fileURL: reopenURL,
            cipher: fixture.cipher
        )
        #expect(try reopenedPredecessor.applicationState() == state)
        #expect(try Data(contentsOf: predecessorURL) == predecessorBytes)
    }

    @Test("a copied sentinel cannot authorize migration of mixed-key records")
    func rejectsMovableSentinelBeforeMigration() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let otherDatabaseURL = fixture.directory.appendingPathComponent(
            "other.sqlite"
        )
        let otherCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x47, count: 32)
        )

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.saveApplicationState(
                makeState(rootPath: "/private/mixed-key"),
                updatedAt: now
            )
            _ = try ProjectControlStore(
                fileURL: otherDatabaseURL,
                cipher: otherCipher
            )
        }
        let otherDatabase = try readOnlyQueue(at: otherDatabaseURL)
        let movedSentinel = try otherDatabase.read { db in
            let encrypted: Data? = try Data.fetchOne(
                db,
                sql: """
                    SELECT encrypted_payload
                    FROM key_sentinel
                    WHERE id = 1
                    """
            )
            return try #require(encrypted)
        }
        do {
            let rawDatabase = try DatabaseQueue(path: fixture.databaseURL.path)
            try rawDatabase.write { db in
                try db.execute(sql: "DROP TABLE source_scans")
                try db.execute(
                    sql: """
                        DELETE FROM grdb_migrations
                        WHERE identifier = 'v4_append_only_source_scans'
                        """
                )
                try db.execute(
                    sql: """
                        UPDATE key_sentinel
                        SET encrypted_payload = ?
                        WHERE id = 1
                        """,
                    arguments: [movedSentinel]
                )
            }
        }

        let beforeFiles = try fileSnapshot(in: fixture.directory)
        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "application_state",
                id: "1"
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: otherCipher
            )
        }
        #expect(try fileSnapshot(in: fixture.directory) == beforeFiles)
        #expect(
            try migrationSnapshot(at: fixture.databaseURL) == [
                "v1_encrypted_append_only_store",
                "v2_durable_application_state",
                "v3_authenticated_key_sentinel",
            ]
        )
    }

    @Test("SQLite sidecars are rejected before wrong-key preflight")
    func rejectsSQLiteSidecarsWithoutCreatingSharedMemory() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        do {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
        }
        let walURL = URL(fileURLWithPath: fixture.databaseURL.path + "-wal")
        try Data("non-checkpointed-wal".utf8).write(to: walURL)
        let beforeFiles = try fileSnapshot(in: fixture.directory)
        let wrongCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x48, count: 32)
        )

        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "database",
                id: "sqlite_sidecar"
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: wrongCipher
            )
        }
        #expect(try fileSnapshot(in: fixture.directory) == beforeFiles)
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.databaseURL.path + "-shm"
            )
        )
    }

    @Test("a hot rollback journal from an interrupted write is recovered on open")
    func recoversHotRollbackJournal() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let projectID = ProjectID("journal-project")
        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.createProject(id: projectID, displayName: "Journal Project")
        }

        // Capture the main file and its rollback journal mid-transaction, as a
        // crash or power loss would leave them. Without syncing, SQLite writes
        // a valid (hot) journal header immediately, and a tiny page cache makes
        // it spill modified pages into the main file before the transaction
        // ends, so the captured main file is only consistent after rollback.
        let crashedURL = fixture.directory.appendingPathComponent("crashed.sqlite")
        let journalURL = URL(fileURLWithPath: fixture.databaseURL.path + "-journal")
        let crashedJournalURL = URL(fileURLWithPath: crashedURL.path + "-journal")
        do {
            let queue = try DatabaseQueue(path: fixture.databaseURL.path)
            try queue.inDatabase { db in
                try db.execute(sql: "PRAGMA synchronous = OFF")
                try db.execute(sql: "PRAGMA cache_size = 1")
                try db.execute(sql: "BEGIN IMMEDIATE")
                try db.execute(sql: "UPDATE projects SET updated_at = updated_at + 1")
                try db.execute(sql: "CREATE TABLE interrupted_write (payload BLOB)")
                try db.execute(sql: "INSERT INTO interrupted_write VALUES (zeroblob(2000000))")
                try FileManager.default.copyItem(at: fixture.databaseURL, to: crashedURL)
                try FileManager.default.copyItem(at: journalURL, to: crashedJournalURL)
                try db.execute(sql: "ROLLBACK")
            }
        }
        #expect(FileManager.default.fileExists(atPath: crashedJournalURL.path))

        let recovered = try ProjectControlStore(
            fileURL: crashedURL,
            cipher: fixture.cipher
        )
        #expect(try recovered.project(id: projectID)?.displayName == "Journal Project")
        #expect(!FileManager.default.fileExists(atPath: crashedJournalURL.path))
        let tables = try DatabaseQueue(path: crashedURL.path).read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(!tables.contains("interrupted_write"))
    }

    @Test("a crafted database with NULL columns fails closed instead of trapping")
    func craftedNullColumnsFailClosed() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try FileManager.default.createDirectory(
            at: fixture.directory, withIntermediateDirectories: true
        )
        do {
            let queue = try DatabaseQueue(path: fixture.databaseURL.path)
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE projects (id, encrypted_display_name, created_at, updated_at);
                    INSERT INTO projects VALUES ('crafted', x'00', NULL, 0);
                    """)
            }
        }
        #expect(throws: (any Error).self) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
        }
    }

    @Test("activation refuses to separate a database from its rollback journal")
    func activationRejectsRollbackJournal() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try FileManager.default.createDirectory(
            at: fixture.directory, withIntermediateDirectories: true
        )
        let stagedURL = fixture.directory.appendingPathComponent("staged.sqlite")
        try Data("active".utf8).write(to: fixture.databaseURL)
        try Data("staged".utf8).write(to: stagedURL)
        try Data("hot-journal".utf8).write(
            to: URL(fileURLWithPath: fixture.databaseURL.path + "-journal")
        )
        let activator = RecoveryDatabaseActivator()
        let plan = try activator.makePlan(
            stagedDatabaseURL: stagedURL,
            replacing: fixture.databaseURL
        )
        #expect(throws: RecoveryDatabaseActivationError.sqliteSidecarPresent) {
            _ = try activator.activate(plan)
        }
        #expect(try Data(contentsOf: fixture.databaseURL) == Data("active".utf8))
    }

    @Test("legacy v1 project ciphertext authenticates before migration")
    func authenticatesAndMigratesVersionOneDatabase() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let projectID = ProjectID("legacy-v1-project")

        do {
            let store = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
            try store.createProject(
                id: projectID,
                displayName: "Legacy Project",
                createdAt: now
            )
        }
        do {
            let rawDatabase = try DatabaseQueue(path: fixture.databaseURL.path)
            try rawDatabase.write { db in
                try db.execute(sql: "DROP TABLE source_scans")
                try db.execute(sql: "DROP TABLE key_sentinel")
                try db.execute(sql: "DROP TABLE application_state")
                try db.execute(
                    sql: """
                        DELETE FROM grdb_migrations
                        WHERE identifier IN (
                            'v2_durable_application_state',
                            'v3_authenticated_key_sentinel',
                            'v4_append_only_source_scans'
                        )
                        """
                )
            }
        }

        let beforeFiles = try fileSnapshot(in: fixture.directory)
        let wrongCipher = try AESGCMCipher(
            keyData: Data(repeating: 0x32, count: 32)
        )
        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "projects",
                id: projectID.rawValue
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: wrongCipher
            )
        }
        #expect(try fileSnapshot(in: fixture.directory) == beforeFiles)

        let migrated = try ProjectControlStore(
            fileURL: fixture.databaseURL,
            cipher: fixture.cipher
        )
        #expect(try migrated.project(id: projectID)?.displayName == "Legacy Project")
        try migrated.validateIntegrity()
    }

    @Test("legacy databases without authenticated ciphertext fail closed")
    func rejectsUnauthenticatedEmptyLegacyDatabase() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
        }
        do {
            let rawDatabase = try DatabaseQueue(path: fixture.databaseURL.path)
            try rawDatabase.write { db in
                try db.execute(sql: "DROP TABLE source_scans")
                try db.execute(sql: "DROP TABLE key_sentinel")
                try db.execute(
                    sql: """
                        DELETE FROM grdb_migrations
                        WHERE identifier IN (
                            'v3_authenticated_key_sentinel',
                            'v4_append_only_source_scans'
                        )
                        """
                )
            }
        }

        let beforeFiles = try fileSnapshot(in: fixture.directory)
        #expect(
            throws: ProjectControlStoreError.corruptRecord(
                table: "key_authentication",
                id: "unavailable"
            )
        ) {
            _ = try ProjectControlStore(
                fileURL: fixture.databaseURL,
                cipher: fixture.cipher
            )
        }
        #expect(try fileSnapshot(in: fixture.directory) == beforeFiles)
    }

    /// Builds the v2 on-disk contract directly instead of creating a current
    /// store and deleting newer migrations. The intentionally sparse v2 JSON
    /// also verifies the checkpoint decoder's documented defaulting behavior.
    private func createHistoricalVersionTwoDatabase(
        at databaseURL: URL,
        cipher: AESGCMCipher,
        rootPath: String
    ) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let timestamp = now.timeIntervalSince1970
        let payload = try #require(
            """
                {"approvedRootPaths":["\(rootPath)"],"schemaVersion":1}
                """.data(using: .utf8)
        )
        let encryptedPayload = try cipher.seal(
            payload,
            authenticating: legacyApplicationStateContext(
                schemaVersion: 1,
                updatedAt: timestamp
            )
        )
        let database = try DatabaseQueue(path: databaseURL.path)
        try database.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE grdb_migrations (
                        identifier TEXT NOT NULL PRIMARY KEY
                    );

                    CREATE TABLE projects (
                        id TEXT PRIMARY KEY NOT NULL,
                        encrypted_display_name BLOB NOT NULL,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE observations (
                        id TEXT PRIMARY KEY NOT NULL,
                        project_id TEXT NOT NULL
                            REFERENCES projects(id) ON DELETE RESTRICT,
                        workspace_id TEXT,
                        session_id TEXT,
                        source_id TEXT NOT NULL,
                        trust TEXT NOT NULL CHECK (
                            trust IN (
                                'provider_claim',
                                'structured_artifact',
                                'local_observation',
                                'manual_assertion'
                            )
                        ),
                        encrypted_content BLOB NOT NULL,
                        observed_at REAL NOT NULL,
                        effective_at REAL NOT NULL,
                        source_revision TEXT,
                        supersedes_id TEXT,
                        retracts_id TEXT,
                        expires_at REAL
                    );

                    CREATE INDEX observations_project_order
                        ON observations(project_id, effective_at, observed_at);

                    CREATE TABLE evidence (
                        id TEXT PRIMARY KEY NOT NULL,
                        project_id TEXT NOT NULL
                            REFERENCES projects(id) ON DELETE RESTRICT,
                        source_id TEXT NOT NULL,
                        kind TEXT NOT NULL CHECK (
                            kind IN (
                                'git_state',
                                'test',
                                'build',
                                'artifact',
                                'release_gate',
                                'agent_loop',
                                'manual'
                            )
                        ),
                        trust TEXT NOT NULL CHECK (
                            trust IN (
                                'provider_claim',
                                'structured_artifact',
                                'local_observation',
                                'manual_assertion'
                            )
                        ),
                        encrypted_content BLOB NOT NULL,
                        revision TEXT NOT NULL,
                        dirty_fingerprint TEXT NOT NULL,
                        observed_at REAL NOT NULL,
                        expires_at REAL
                    );

                    CREATE INDEX evidence_project_order
                        ON evidence(project_id, observed_at);

                    CREATE TABLE application_state (
                        id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
                        schema_version INTEGER NOT NULL,
                        encrypted_payload BLOB NOT NULL,
                        updated_at REAL NOT NULL
                    );

                    INSERT INTO grdb_migrations (identifier) VALUES
                        ('v1_encrypted_append_only_store'),
                        ('v2_durable_application_state');

                    INSERT INTO application_state (
                        id, schema_version, encrypted_payload, updated_at
                    ) VALUES (1, ?, ?, ?);
                    """,
                arguments: [1, encryptedPayload, timestamp]
            )
        }
    }

    private func legacyApplicationStateContext(
        schemaVersion: Int,
        updatedAt: Double
    ) -> Data {
        legacyAuthenticatedContext([
            "application_state",
            "encrypted_payload",
            "1",
            String(schemaVersion),
            String(updatedAt.bitPattern, radix: 16),
        ])
    }

    private func legacyAuthenticatedContext(_ fields: [String?]) -> Data {
        var context = Data("project-control-store:aad:v2".utf8)
        for field in fields {
            guard let field else {
                var missing = UInt64.max.bigEndian
                Swift.withUnsafeBytes(of: &missing) {
                    context.append(contentsOf: $0)
                }
                continue
            }

            let bytes = Data(field.utf8)
            var count = UInt64(bytes.count).bigEndian
            Swift.withUnsafeBytes(of: &count) {
                context.append(contentsOf: $0)
            }
            context.append(bytes)
        }
        return context
    }

    private func fileSnapshot(in directory: URL) throws -> [String: Data] {
        let fileManager = FileManager.default
        let names = try fileManager.contentsOfDirectory(atPath: directory.path)
            .sorted()
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            let url = directory.appendingPathComponent(name)
            return (name, try Data(contentsOf: url))
        })
    }

    private func schemaSnapshot(at databaseURL: URL) throws -> [String] {
        let queue = try readOnlyQueue(at: databaseURL)
        return try queue.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT type || '|' || name || '|' || tbl_name || '|' ||
                           COALESCE(sql, '')
                    FROM sqlite_master
                    ORDER BY type, name, tbl_name
                    """
            )
        }
    }

    private func migrationSnapshot(at databaseURL: URL) throws -> [String] {
        let queue = try readOnlyQueue(at: databaseURL)
        return try queue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid"
            )
        }
    }

    private func applicationStateRowSnapshot(
        at databaseURL: URL
    ) throws -> Data? {
        let queue = try readOnlyQueue(at: databaseURL)
        return try queue.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT encrypted_payload FROM application_state WHERE id = 1"
            )
        }
    }

    private func readOnlyQueue(at databaseURL: URL) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.readonly = true
        return try DatabaseQueue(
            path: databaseURL.path,
            configuration: configuration
        )
    }

    private func makeFixture() throws -> (
        directory: URL,
        databaseURL: URL,
        cipher: AESGCMCipher
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (
            directory,
            directory.appendingPathComponent("control.sqlite"),
            try AESGCMCipher(keyData: key)
        )
    }

    private func makeState(rootPath: String) -> DurableApplicationState {
        DurableApplicationState(
            approvedRootPaths: [rootPath],
            sources: [
                SourceStatus(
                    id: SourceID("local-git"),
                    name: "Local Git",
                    detail: "Persisted private source status",
                    health: .healthy,
                    coverage: .complete,
                    observedAt: now,
                    lastSuccessfulScanAt: now,
                    currentScanID: ScanID("scan-persisted")
                )
            ],
            lastScanAt: now,
            identities: [
                PersistedProjectIdentity(
                    projectID: ProjectID("project-persisted"),
                    workspacePaths: [rootPath],
                    repositoryFingerprints: ["repository-fingerprint"]
                )
            ],
            sourceCursors: ["codex": "cursor-secret"],
            retentionSettings: RetentionSettings(
                evidenceDays: 180,
                providerEventDays: 45
            )
        )
    }
}
