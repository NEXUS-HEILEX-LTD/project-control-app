import Darwin
import Foundation
import GRDB

public struct StoredProject: Equatable, Sendable {
    public let id: ProjectID
    public let displayName: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: ProjectID,
        displayName: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.displayName = displayName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Project metadata included in an atomic application commit.
///
/// Project rows are mutable labels for immutable observation/evidence streams.
/// Supplying a project that already exists updates only its encrypted display
/// name and timestamp; supplying a new project creates the parent row before
/// any append-only records are inserted.
public struct ApplicationCommitProject: Equatable, Sendable {
    public let id: ProjectID
    public let displayName: String

    public init(id: ProjectID, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public enum ProjectControlStoreError: Error, Equatable, Sendable {
    case invalidDatabaseURL
    case databaseTargetIsSymbolicLink
    case backupAlreadyExists
    case backupNotFound
    case backupTargetIsSymbolicLink
    case backupTooLarge(maximumBytes: Int)
    case backupChangedDuringRead
    case backupReadFailure
    case projectAlreadyExists(ProjectID)
    case projectNotFound(ProjectID)
    case duplicateObservationID(ObservationID)
    case duplicateEvidenceID(EvidenceID)
    case duplicateSourceScanID(ScanID)
    case unsupportedApplicationStateVersion(Int)
    case corruptRecord(table: String, id: String)
}

/// Thread-safe local storage for project metadata and immutable evidence.
///
/// Observation and evidence records are insert-only. Corrections must use the
/// domain model's supersession/retraction fields and append a new observation;
/// this type intentionally exposes no update, delete, replace, or upsert API
/// for either append-only table.
public final class ProjectControlStore: Sendable {
    public static let defaultMaximumBackupBytes = 512 * 1_024 * 1_024

    private let databaseQueue: DatabaseQueue
    private let cipher: any SensitiveValueCipher

    public init(fileURL: URL, cipher: any SensitiveValueCipher) throws {
        guard fileURL.isFileURL, !fileURL.path.isEmpty else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }

        let standardizedURL = fileURL.standardizedFileURL
        let fileManager = FileManager.default
        let databaseExists = fileManager.fileExists(atPath: standardizedURL.path)
        if databaseExists {
            let values = try standardizedURL.resourceValues(
                forKeys: [.isSymbolicLinkKey, .isDirectoryKey]
            )
            if values.isSymbolicLink == true {
                throw ProjectControlStoreError.databaseTargetIsSymbolicLink
            }
            if values.isDirectory == true {
                throw ProjectControlStoreError.invalidDatabaseURL
            }
        } else {
            try fileManager.createDirectory(
                at: standardizedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        if databaseExists {
            try Self.recoverRollbackJournal(nextTo: standardizedURL)
            try Self.preflightExistingDatabase(
                at: standardizedURL,
                cipher: cipher
            )
            try Self.rejectSQLiteSidecars(nextTo: standardizedURL)
        }
        let queue = try DatabaseQueue(
            path: standardizedURL.path,
            configuration: databaseExists
                ? Self.authenticatedDatabaseConfiguration(cipher: cipher)
                : Self.databaseConfiguration
        )
        try Self.migrate(queue)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: standardizedURL.path
        )

        self.databaseQueue = queue
        self.cipher = cipher
        try ensureKeySentinel()
    }

    /// Creates an isolated in-memory store, primarily for tests and previews.
    public init(inMemoryWithCipher cipher: any SensitiveValueCipher) throws {
        let queue = try DatabaseQueue(configuration: Self.databaseConfiguration)
        try Self.migrate(queue)
        self.databaseQueue = queue
        self.cipher = cipher
        try ensureKeySentinel()
    }

    public func createProject(
        id: ProjectID,
        displayName: String,
        createdAt: Date = Date()
    ) throws {
        let timestamp = createdAt.timeIntervalSince1970
        let encryptedDisplayName = try sealString(
            displayName,
            authenticatedData: Self.projectNameContext(
                id: id.rawValue,
                createdAt: timestamp,
                updatedAt: timestamp
            )
        )

        try databaseQueue.write { db in
            if try Self.recordExists(
                in: "projects",
                id: id.rawValue,
                database: db
            ) {
                throw ProjectControlStoreError.projectAlreadyExists(id)
            }

            try db.execute(
                sql: """
                    INSERT INTO projects (
                        id, encrypted_display_name, created_at, updated_at
                    ) VALUES (?, ?, ?, ?)
                    """,
                arguments: [
                    id.rawValue,
                    encryptedDisplayName,
                    timestamp,
                    timestamp,
                ]
            )
        }
    }

    /// Renames an existing project without replacing its database row.
    public func renameProject(
        id: ProjectID,
        displayName: String,
        updatedAt: Date = Date()
    ) throws {
        let createdAt = try databaseQueue.read { db -> Double in
            guard let createdAt = try Double.fetchOne(
                db,
                sql: "SELECT created_at FROM projects WHERE id = ?",
                arguments: [id.rawValue]
            ) else {
                throw ProjectControlStoreError.projectNotFound(id)
            }
            return createdAt
        }
        let updatedTimestamp = updatedAt.timeIntervalSince1970
        let encryptedDisplayName = try sealString(
            displayName,
            authenticatedData: Self.projectNameContext(
                id: id.rawValue,
                createdAt: createdAt,
                updatedAt: updatedTimestamp
            )
        )

        try databaseQueue.write { db in
            guard try Self.recordExists(
                in: "projects",
                id: id.rawValue,
                database: db
            ) else {
                throw ProjectControlStoreError.projectNotFound(id)
            }

            try db.execute(
                sql: """
                    UPDATE projects
                    SET encrypted_display_name = ?, updated_at = ?
                    WHERE id = ?
                    """,
                arguments: [
                    encryptedDisplayName,
                    updatedTimestamp,
                    id.rawValue,
                ]
            )
        }
    }

    public func project(id: ProjectID) throws -> StoredProject? {
        let row = try databaseQueue.read { db -> StoredProjectRow? in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, encrypted_display_name, created_at, updated_at
                    FROM projects
                    WHERE id = ?
                    """,
                arguments: [id.rawValue]
            ) else {
                return nil
            }
            return try StoredProjectRow(row: row)
        }

        guard let row else {
            return nil
        }
        return try decodeProject(row)
    }

    public func projects() throws -> [StoredProject] {
        let rows = try databaseQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, encrypted_display_name, created_at, updated_at
                    FROM projects
                    ORDER BY id
                    """
            ).map { try StoredProjectRow(row: $0) }
        }
        return try rows.map(decodeProject)
    }

    /// Atomically replaces the durable projection checkpoint. Immutable
    /// observations and evidence remain append-only in their own tables.
    public func saveApplicationState(
        _ state: DurableApplicationState,
        updatedAt: Date = Date()
    ) throws {
        guard state.schemaVersion == DurableApplicationState.currentSchemaVersion
        else {
            throw ProjectControlStoreError.unsupportedApplicationStateVersion(
                state.schemaVersion
            )
        }

        let timestamp = updatedAt.timeIntervalSince1970
        let encryptedPayload = try sealJSON(
            state,
            authenticatedData: Self.applicationStateContext(
                schemaVersion: state.schemaVersion,
                updatedAt: timestamp
            )
        )
        try databaseQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO application_state (
                        id, schema_version, encrypted_payload, updated_at
                    ) VALUES (1, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        schema_version = excluded.schema_version,
                        encrypted_payload = excluded.encrypted_payload,
                        updated_at = excluded.updated_at
                    """,
                arguments: [
                    state.schemaVersion,
                    encryptedPayload,
                    timestamp,
                ]
            )
        }
    }

    /// Atomically appends newly observed facts and publishes their projection.
    ///
    /// The transaction is intentionally idempotent for observations/evidence:
    /// replaying an identical provider event or scan receipt is a no-op, while
    /// reusing an existing identifier for different content fails closed. This
    /// lets adapters retry after interruption without advancing a cursor past
    /// facts that were not durably committed.
    public func commitApplicationState(
        _ state: DurableApplicationState,
        projects: [ApplicationCommitProject],
        observations: [ProjectObservation],
        evidence: [EvidenceItem],
        sourceScans: [SourceScanRecord] = [],
        updatedAt: Date = Date()
    ) throws {
        guard state.schemaVersion == DurableApplicationState.currentSchemaVersion
        else {
            throw ProjectControlStoreError.unsupportedApplicationStateVersion(
                state.schemaVersion
            )
        }

        let timestamp = updatedAt.timeIntervalSince1970
        let encryptedState = try sealJSON(
            state,
            authenticatedData: Self.applicationStateContext(
                schemaVersion: state.schemaVersion,
                updatedAt: timestamp
            )
        )

        try databaseQueue.write { db in
            for project in projects {
                try writeProject(
                    project,
                    updatedAt: timestamp,
                    database: db
                )
            }

            let availableProjectIDs = Set(
                try String.fetchAll(db, sql: "SELECT id FROM projects")
            )
            for observation in observations {
                guard availableProjectIDs.contains(observation.projectID.rawValue)
                else {
                    throw ProjectControlStoreError.projectNotFound(
                        observation.projectID
                    )
                }
                try writeObservationIdempotently(observation, database: db)
            }
            for item in evidence {
                guard availableProjectIDs.contains(item.projectID.rawValue) else {
                    throw ProjectControlStoreError.projectNotFound(item.projectID)
                }
                try writeEvidenceIdempotently(item, database: db)
            }
            for scan in sourceScans {
                try writeSourceScanIdempotently(scan, database: db)
            }

            try Self.writeApplicationState(
                state,
                encryptedPayload: encryptedState,
                updatedAt: timestamp,
                database: db
            )
        }
    }

    public func applicationState() throws -> DurableApplicationState? {
        let row = try databaseQueue.read { db -> StoredApplicationStateRow? in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT schema_version, encrypted_payload, updated_at
                    FROM application_state
                    WHERE id = 1
                    """
            ) else {
                return nil
            }
            return try StoredApplicationStateRow(row: row)
        }
        guard let row else {
            return nil
        }
        guard (1...DurableApplicationState.currentSchemaVersion).contains(row.schemaVersion)
        else {
            throw ProjectControlStoreError.unsupportedApplicationStateVersion(
                row.schemaVersion
            )
        }

        do {
            let state: DurableApplicationState = try openJSON(
                row.encryptedPayload,
                authenticatedData: Self.applicationStateContext(
                    schemaVersion: row.schemaVersion,
                    updatedAt: row.updatedAt
                )
            )
            guard state.schemaVersion == row.schemaVersion else {
                throw ProjectControlStoreError.corruptRecord(
                    table: "application_state",
                    id: "1"
                )
            }
            return state.upgradedForCurrentSchema()
        } catch let error as ProjectControlStoreError {
            throw error
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "application_state",
                id: "1"
            )
        }
    }

    /// The schema version of the stored checkpoint row, read without
    /// decrypting it. `applicationState()` upgrades an authenticated older
    /// checkpoint in memory, so only this tells whether the next save will
    /// rewrite it in the current schema. Nil when no checkpoint exists.
    public func storedApplicationStateSchemaVersion() throws -> Int? {
        try databaseQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT schema_version FROM application_state WHERE id = 1")
        }
    }

    /// Before a checkpoint in an older schema is rewritten in the current one
    /// (a one-way upgrade: older apps cannot read it), saves a transactionally
    /// consistent encrypted backup into `backupDirectory`. Returns the backup's
    /// location, or nil when no upgrade is pending. The backup needs the same
    /// Keychain key as the database; the upgrade does not change that key.
    public func backupBeforeCheckpointUpgrade(
        backupDirectory: URL,
        now: Date = Date()
    ) throws -> URL? {
        guard let stored = try storedApplicationStateSchemaVersion(),
              stored < DurableApplicationState.currentSchemaVersion else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let name = "pre-schema-v\(DurableApplicationState.currentSchemaVersion)-from-v\(stored)-"
            + formatter.string(from: now) + "-" + UUID().uuidString.prefix(8).lowercased() + ".sqlite"
        let destination = backupDirectory.appendingPathComponent(name, isDirectory: false)
        try createBackup(at: destination)
        return destination
    }

    /// Creates a transactionally consistent encrypted SQLite backup. Existing
    /// destinations are never overwritten.
    /// Writes a backup to a new file. It never replaces anything at the
    /// destination (a dangling symbolic link included): the backup is written
    /// to an exclusively created private file and published with an
    /// exclusive rename. A database larger than restore accepts is refused,
    /// so "backup created" always means "restorable".
    public func createBackup(at fileURL: URL) throws {
        let target = fileURL.standardizedFileURL
        let fileManager = FileManager.default
        guard target.isFileURL, !target.path.isEmpty else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }
        var existing = stat()
        guard lstat(target.path, &existing) != 0 else {
            throw ProjectControlStoreError.backupAlreadyExists
        }
        guard errno == ENOENT else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }
        let databaseBytes = try databaseQueue.read { db -> Int in
            let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
            return pages.multipliedReportingOverflow(by: pageSize).overflow ? .max : pages * pageSize
        }
        guard databaseBytes <= Self.defaultMaximumBackupBytes else {
            throw ProjectControlStoreError.backupTooLarge(maximumBytes: Self.defaultMaximumBackupBytes)
        }
        let parent = target.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let temporary = parent.appendingPathComponent(
            ".\(target.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }
        close(descriptor)
        defer {
            _ = unlink(temporary.path)
            _ = unlink(temporary.path + "-journal")
        }
        do {
            let destination = try DatabaseQueue(
                path: temporary.path,
                configuration: Self.databaseConfiguration
            )
            try databaseQueue.backup(to: destination)
            try destination.close()
        }
        guard renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw ProjectControlStoreError.backupAlreadyExists }
            // Volumes without exclusive rename: a hard link also never
            // replaces an existing name.
            guard link(temporary.path, target.path) == 0 else {
                throw errno == EEXIST
                    ? ProjectControlStoreError.backupAlreadyExists
                    : ProjectControlStoreError.invalidDatabaseURL
            }
            return
        }
    }

    /// Restores into a new destination and validates the result with the
    /// supplied encryption key. Existing databases are never overwritten.
    public static func restoreBackup(
        from backupURL: URL,
        to databaseURL: URL,
        cipher: any SensitiveValueCipher,
        maximumBytes: Int = ProjectControlStore.defaultMaximumBackupBytes
    ) throws -> ProjectControlStore {
        let sourceURL = backupURL.standardizedFileURL
        let targetURL = databaseURL.standardizedFileURL
        let fileManager = FileManager.default
        guard maximumBytes > 0 else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }
        guard !fileManager.fileExists(atPath: targetURL.path) else {
            throw ProjectControlStoreError.backupAlreadyExists
        }

        try fileManager.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let securedSourceURL = targetURL.deletingLastPathComponent()
            .appendingPathComponent(
                ".project-control-backup-input-\(UUID().uuidString).sqlite"
            )
        try SecureBackupInput.copyRegularFile(
            from: sourceURL,
            to: securedSourceURL,
            maximumBytes: maximumBytes
        )
        defer { try? fileManager.removeItem(at: securedSourceURL) }

        do {
            var sourceConfiguration = Self.databaseConfiguration
            sourceConfiguration.readonly = true
            let source = try DatabaseQueue(
                path: securedSourceURL.path,
                configuration: sourceConfiguration
            )
            let destination = try DatabaseQueue(
                path: targetURL.path,
                configuration: Self.databaseConfiguration
            )
            try source.backup(to: destination)
            let restored = try ProjectControlStore(
                fileURL: targetURL,
                cipher: cipher
            )
            try restored.validateIntegrity()
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: targetURL.path
            )
            return restored
        } catch {
            try? fileManager.removeItem(at: targetURL)
            throw error
        }
    }

    /// Authenticates the complete local store, including append-only records.
    /// This is intentionally stronger than loading the projection checkpoint:
    /// a backup with a valid checkpoint but tampered historical evidence must
    /// never be accepted as a known-good recovery source.
    public func validateIntegrity() throws {
        try validateKeySentinel()
        try databaseQueue.read { db in
            try Self.validateSchema(db, requireComplete: true)
            let integrity = try String.fetchAll(
                db,
                sql: "PRAGMA integrity_check"
            )
            guard integrity == ["ok"] else {
                throw ProjectControlStoreError.corruptRecord(
                    table: "database",
                    id: "integrity_check"
                )
            }
            let foreignKeyFailures = try Row.fetchAll(
                db,
                sql: "PRAGMA foreign_key_check"
            )
            guard foreignKeyFailures.isEmpty else {
                throw ProjectControlStoreError.corruptRecord(
                    table: "database",
                    id: "foreign_key_check"
                )
            }
        }

        let storedProjects = try projects()
        for project in storedProjects {
            _ = try observations(projectID: project.id)
            _ = try evidence(projectID: project.id)
        }
        _ = try sourceScans()
        _ = try applicationState()
    }

    public func appendObservation(_ observation: ProjectObservation) throws {
        let content = EncryptedObservationContent(
            payload: observation.payload,
            scanContext: observation.scanContext
        )
        let encryptedContent = try sealJSON(
            content,
            authenticatedData: Self.observationContentContext(
                id: observation.id.rawValue,
                projectID: observation.projectID.rawValue,
                workspaceID: observation.workspaceID?.rawValue,
                sessionID: observation.sessionID?.rawValue,
                sourceID: observation.sourceID.rawValue,
                trust: observation.trust.rawValue,
                observedAt: observation.observedAt.timeIntervalSince1970,
                effectiveAt: observation.effectiveAt.timeIntervalSince1970,
                sourceRevision: observation.sourceRevision,
                supersedesID: observation.supersedes?.rawValue,
                retractsID: observation.retracts?.rawValue,
                expiresAt: observation.expiresAt?.timeIntervalSince1970
            )
        )

        try databaseQueue.write { db in
            guard try Self.recordExists(
                in: "projects",
                id: observation.projectID.rawValue,
                database: db
            ) else {
                throw ProjectControlStoreError.projectNotFound(
                    observation.projectID
                )
            }
            if try Self.recordExists(
                in: "observations",
                id: observation.id.rawValue,
                database: db
            ) {
                throw ProjectControlStoreError.duplicateObservationID(
                    observation.id
                )
            }

            try db.execute(
                sql: """
                    INSERT INTO observations (
                        id,
                        project_id,
                        workspace_id,
                        session_id,
                        source_id,
                        trust,
                        encrypted_content,
                        observed_at,
                        effective_at,
                        source_revision,
                        supersedes_id,
                        retracts_id,
                        expires_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    observation.id.rawValue,
                    observation.projectID.rawValue,
                    observation.workspaceID?.rawValue,
                    observation.sessionID?.rawValue,
                    observation.sourceID.rawValue,
                    observation.trust.rawValue,
                    encryptedContent,
                    observation.observedAt.timeIntervalSince1970,
                    observation.effectiveAt.timeIntervalSince1970,
                    observation.sourceRevision,
                    observation.supersedes?.rawValue,
                    observation.retracts?.rawValue,
                    observation.expiresAt?.timeIntervalSince1970,
                ]
            )
        }
    }

    public func observations(projectID: ProjectID) throws -> [ProjectObservation] {
        let rows = try databaseQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT
                        id,
                        project_id,
                        workspace_id,
                        session_id,
                        source_id,
                        trust,
                        encrypted_content,
                        observed_at,
                        effective_at,
                        source_revision,
                        supersedes_id,
                        retracts_id,
                        expires_at
                    FROM observations
                    WHERE project_id = ?
                    ORDER BY effective_at, observed_at, id
                    """,
                arguments: [projectID.rawValue]
            ).map { try StoredObservationRow(row: $0) }
        }
        return try rows.map(decodeObservation)
    }

    public func appendEvidence(_ evidence: EvidenceItem) throws {
        let content = EncryptedEvidenceContent(
            summary: evidence.summary,
            reference: evidence.reference
        )
        let encryptedContent = try sealJSON(
            content,
            authenticatedData: Self.evidenceContentContext(
                id: evidence.id.rawValue,
                projectID: evidence.projectID.rawValue,
                sourceID: evidence.sourceID.rawValue,
                kind: evidence.kind.rawValue,
                trust: evidence.trust.rawValue,
                revision: evidence.revision,
                dirtyFingerprint: evidence.dirtyFingerprint,
                observedAt: evidence.observedAt.timeIntervalSince1970,
                expiresAt: evidence.expiresAt?.timeIntervalSince1970
            )
        )

        try databaseQueue.write { db in
            guard try Self.recordExists(
                in: "projects",
                id: evidence.projectID.rawValue,
                database: db
            ) else {
                throw ProjectControlStoreError.projectNotFound(
                    evidence.projectID
                )
            }
            if try Self.recordExists(
                in: "evidence",
                id: evidence.id.rawValue,
                database: db
            ) {
                throw ProjectControlStoreError.duplicateEvidenceID(evidence.id)
            }

            try db.execute(
                sql: """
                    INSERT INTO evidence (
                        id,
                        project_id,
                        source_id,
                        kind,
                        trust,
                        encrypted_content,
                        revision,
                        dirty_fingerprint,
                        observed_at,
                        expires_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    evidence.id.rawValue,
                    evidence.projectID.rawValue,
                    evidence.sourceID.rawValue,
                    evidence.kind.rawValue,
                    evidence.trust.rawValue,
                    encryptedContent,
                    evidence.revision,
                    evidence.dirtyFingerprint,
                    evidence.observedAt.timeIntervalSince1970,
                    evidence.expiresAt?.timeIntervalSince1970,
                ]
            )
        }
    }

    public func evidence(projectID: ProjectID) throws -> [EvidenceItem] {
        let rows = try databaseQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT
                        id,
                        project_id,
                        source_id,
                        kind,
                        trust,
                        encrypted_content,
                        revision,
                        dirty_fingerprint,
                        observed_at,
                        expires_at
                    FROM evidence
                    WHERE project_id = ?
                    ORDER BY observed_at, id
                    """,
                arguments: [projectID.rawValue]
            ).map { try StoredEvidenceRow(row: $0) }
        }
        return try rows.map(decodeEvidence)
    }

    public func sourceScans(sourceID: SourceID? = nil) throws -> [SourceScanRecord] {
        let rows = try databaseQueue.read { db in
            let selection = """
                SELECT
                    id, source_id, adapter_schema_version, started_at,
                    completed_at, health, coverage, discovered_count,
                    accepted_count, failed_count, encrypted_warnings
                FROM source_scans
                """
            let rows: [Row]
            if let sourceID {
                rows = try Row.fetchAll(
                    db,
                    sql: selection + " WHERE source_id = ? ORDER BY completed_at, id",
                    arguments: [sourceID.rawValue]
                )
            } else {
                rows = try Row.fetchAll(
                    db,
                    sql: selection + " ORDER BY completed_at, id"
                )
            }
            return try rows.map { try StoredSourceScanRow(row: $0) }
        }
        return try rows.map(decodeSourceScan)
    }

    private func writeProject(
        _ project: ApplicationCommitProject,
        updatedAt: Double,
        database db: Database
    ) throws {
        let existing = try Row.fetchOne(
            db,
            sql: """
                SELECT id, encrypted_display_name, created_at, updated_at
                FROM projects
                WHERE id = ?
                """,
            arguments: [project.id.rawValue]
        ).map { try StoredProjectRow(row: $0) }
        let createdAt = existing?.createdAt ?? updatedAt
        let encryptedDisplayName = try sealString(
            project.displayName,
            authenticatedData: Self.projectNameContext(
                id: project.id.rawValue,
                createdAt: createdAt,
                updatedAt: updatedAt
            )
        )

        if existing == nil {
            try db.execute(
                sql: """
                    INSERT INTO projects (
                        id, encrypted_display_name, created_at, updated_at
                    ) VALUES (?, ?, ?, ?)
                    """,
                arguments: [
                    project.id.rawValue,
                    encryptedDisplayName,
                    createdAt,
                    updatedAt,
                ]
            )
        } else {
            try db.execute(
                sql: """
                    UPDATE projects
                    SET encrypted_display_name = ?, updated_at = ?
                    WHERE id = ?
                    """,
                arguments: [
                    encryptedDisplayName,
                    updatedAt,
                    project.id.rawValue,
                ]
            )
        }
    }

    private func writeObservationIdempotently(
        _ observation: ProjectObservation,
        database db: Database
    ) throws {
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT
                    id, project_id, workspace_id, session_id, source_id,
                    trust, encrypted_content, observed_at, effective_at,
                    source_revision, supersedes_id, retracts_id, expires_at
                FROM observations
                WHERE id = ?
                """,
            arguments: [observation.id.rawValue]
        ) {
            let stored = try decodeObservation(StoredObservationRow(row: row))
            guard stored == observation else {
                throw ProjectControlStoreError.duplicateObservationID(
                    observation.id
                )
            }
            return
        }

        let content = EncryptedObservationContent(
            payload: observation.payload,
            scanContext: observation.scanContext
        )
        let encryptedContent = try sealJSON(
            content,
            authenticatedData: Self.observationContentContext(
                id: observation.id.rawValue,
                projectID: observation.projectID.rawValue,
                workspaceID: observation.workspaceID?.rawValue,
                sessionID: observation.sessionID?.rawValue,
                sourceID: observation.sourceID.rawValue,
                trust: observation.trust.rawValue,
                observedAt: observation.observedAt.timeIntervalSince1970,
                effectiveAt: observation.effectiveAt.timeIntervalSince1970,
                sourceRevision: observation.sourceRevision,
                supersedesID: observation.supersedes?.rawValue,
                retractsID: observation.retracts?.rawValue,
                expiresAt: observation.expiresAt?.timeIntervalSince1970
            )
        )
        try db.execute(
            sql: """
                INSERT INTO observations (
                    id, project_id, workspace_id, session_id, source_id,
                    trust, encrypted_content, observed_at, effective_at,
                    source_revision, supersedes_id, retracts_id, expires_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                observation.id.rawValue,
                observation.projectID.rawValue,
                observation.workspaceID?.rawValue,
                observation.sessionID?.rawValue,
                observation.sourceID.rawValue,
                observation.trust.rawValue,
                encryptedContent,
                observation.observedAt.timeIntervalSince1970,
                observation.effectiveAt.timeIntervalSince1970,
                observation.sourceRevision,
                observation.supersedes?.rawValue,
                observation.retracts?.rawValue,
                observation.expiresAt?.timeIntervalSince1970,
            ]
        )
    }

    private func writeEvidenceIdempotently(
        _ evidence: EvidenceItem,
        database db: Database
    ) throws {
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT
                    id, project_id, source_id, kind, trust,
                    encrypted_content, revision, dirty_fingerprint,
                    observed_at, expires_at
                FROM evidence
                WHERE id = ?
                """,
            arguments: [evidence.id.rawValue]
        ) {
            let stored = try decodeEvidence(StoredEvidenceRow(row: row))
            guard stored == evidence else {
                throw ProjectControlStoreError.duplicateEvidenceID(evidence.id)
            }
            return
        }

        let content = EncryptedEvidenceContent(
            summary: evidence.summary,
            reference: evidence.reference
        )
        let encryptedContent = try sealJSON(
            content,
            authenticatedData: Self.evidenceContentContext(
                id: evidence.id.rawValue,
                projectID: evidence.projectID.rawValue,
                sourceID: evidence.sourceID.rawValue,
                kind: evidence.kind.rawValue,
                trust: evidence.trust.rawValue,
                revision: evidence.revision,
                dirtyFingerprint: evidence.dirtyFingerprint,
                observedAt: evidence.observedAt.timeIntervalSince1970,
                expiresAt: evidence.expiresAt?.timeIntervalSince1970
            )
        )
        try db.execute(
            sql: """
                INSERT INTO evidence (
                    id, project_id, source_id, kind, trust,
                    encrypted_content, revision, dirty_fingerprint,
                    observed_at, expires_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                evidence.id.rawValue,
                evidence.projectID.rawValue,
                evidence.sourceID.rawValue,
                evidence.kind.rawValue,
                evidence.trust.rawValue,
                encryptedContent,
                evidence.revision,
                evidence.dirtyFingerprint,
                evidence.observedAt.timeIntervalSince1970,
                evidence.expiresAt?.timeIntervalSince1970,
            ]
        )
    }

    private func writeSourceScanIdempotently(
        _ scan: SourceScanRecord,
        database db: Database
    ) throws {
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT
                    id, source_id, adapter_schema_version, started_at,
                    completed_at, health, coverage, discovered_count,
                    accepted_count, failed_count, encrypted_warnings
                FROM source_scans
                WHERE id = ?
                """,
            arguments: [scan.id.rawValue]
        ) {
            let stored = try decodeSourceScan(StoredSourceScanRow(row: row))
            guard stored == scan else {
                throw ProjectControlStoreError.duplicateSourceScanID(scan.id)
            }
            return
        }
        let encryptedWarnings = try sealJSON(
            scan.warnings,
            authenticatedData: Self.sourceScanWarningsContext(
                id: scan.id.rawValue,
                sourceID: scan.sourceID.rawValue,
                adapterSchemaVersion: scan.adapterSchemaVersion,
                startedAt: scan.startedAt.timeIntervalSince1970,
                completedAt: scan.completedAt.timeIntervalSince1970,
                health: scan.health.rawValue,
                coverage: scan.coverage.rawValue,
                discoveredCount: scan.discoveredCount,
                acceptedCount: scan.acceptedCount,
                failedCount: scan.failedCount
            )
        )
        try db.execute(
            sql: """
                INSERT INTO source_scans (
                    id, source_id, adapter_schema_version, started_at,
                    completed_at, health, coverage, discovered_count,
                    accepted_count, failed_count, encrypted_warnings
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                scan.id.rawValue,
                scan.sourceID.rawValue,
                scan.adapterSchemaVersion,
                scan.startedAt.timeIntervalSince1970,
                scan.completedAt.timeIntervalSince1970,
                scan.health.rawValue,
                scan.coverage.rawValue,
                scan.discoveredCount,
                scan.acceptedCount,
                scan.failedCount,
                encryptedWarnings,
            ]
        )
    }

    private func decodeProject(_ row: StoredProjectRow) throws -> StoredProject {
        do {
            return StoredProject(
                id: ProjectID(row.id),
                displayName: try openString(
                    row.encryptedDisplayName,
                    authenticatedData: Self.projectNameContext(
                        id: row.id,
                        createdAt: row.createdAt,
                        updatedAt: row.updatedAt
                    )
                ),
                createdAt: Date(timeIntervalSince1970: row.createdAt),
                updatedAt: Date(timeIntervalSince1970: row.updatedAt)
            )
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "projects",
                id: row.id
            )
        }
    }

    private func decodeObservation(
        _ row: StoredObservationRow
    ) throws -> ProjectObservation {
        guard let trust = EvidenceTrust(rawValue: row.trust) else {
            throw ProjectControlStoreError.corruptRecord(
                table: "observations",
                id: row.id
            )
        }

        do {
            let content: EncryptedObservationContent = try openJSON(
                row.encryptedContent,
                authenticatedData: Self.observationContentContext(
                    id: row.id,
                    projectID: row.projectID,
                    workspaceID: row.workspaceID,
                    sessionID: row.sessionID,
                    sourceID: row.sourceID,
                    trust: row.trust,
                    observedAt: row.observedAt,
                    effectiveAt: row.effectiveAt,
                    sourceRevision: row.sourceRevision,
                    supersedesID: row.supersedesID,
                    retractsID: row.retractsID,
                    expiresAt: row.expiresAt
                )
            )
            let workspaceID = row.workspaceID.map { WorkspaceID($0) }
            let sessionID = row.sessionID.map { SessionID($0) }
            let supersedes = row.supersedesID.map { ObservationID($0) }
            let retracts = row.retractsID.map { ObservationID($0) }
            let expiresAt = row.expiresAt.map {
                Date(timeIntervalSince1970: $0)
            }
            return ProjectObservation(
                id: ObservationID(row.id),
                projectID: ProjectID(row.projectID),
                workspaceID: workspaceID,
                sessionID: sessionID,
                sourceID: SourceID(row.sourceID),
                trust: trust,
                payload: content.payload,
                observedAt: Date(timeIntervalSince1970: row.observedAt),
                effectiveAt: Date(timeIntervalSince1970: row.effectiveAt),
                sourceRevision: row.sourceRevision,
                supersedes: supersedes,
                retracts: retracts,
                expiresAt: expiresAt,
                scanContext: content.scanContext
            )
        } catch let error as ProjectControlStoreError {
            throw error
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "observations",
                id: row.id
            )
        }
    }

    private func decodeEvidence(_ row: StoredEvidenceRow) throws -> EvidenceItem {
        guard
            let kind = EvidenceKind(rawValue: row.kind),
            let trust = EvidenceTrust(rawValue: row.trust)
        else {
            throw ProjectControlStoreError.corruptRecord(
                table: "evidence",
                id: row.id
            )
        }

        do {
            let content: EncryptedEvidenceContent = try openJSON(
                row.encryptedContent,
                authenticatedData: Self.evidenceContentContext(
                    id: row.id,
                    projectID: row.projectID,
                    sourceID: row.sourceID,
                    kind: row.kind,
                    trust: row.trust,
                    revision: row.revision,
                    dirtyFingerprint: row.dirtyFingerprint,
                    observedAt: row.observedAt,
                    expiresAt: row.expiresAt
                )
            )
            let expiresAt = row.expiresAt.map {
                Date(timeIntervalSince1970: $0)
            }
            return EvidenceItem(
                id: EvidenceID(row.id),
                projectID: ProjectID(row.projectID),
                sourceID: SourceID(row.sourceID),
                kind: kind,
                trust: trust,
                summary: content.summary,
                reference: content.reference,
                revision: row.revision,
                dirtyFingerprint: row.dirtyFingerprint,
                observedAt: Date(timeIntervalSince1970: row.observedAt),
                expiresAt: expiresAt
            )
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "evidence",
                id: row.id
            )
        }
    }

    private func decodeSourceScan(
        _ row: StoredSourceScanRow
    ) throws -> SourceScanRecord {
        guard
            let health = SourceHealth(rawValue: row.health),
            let coverage = CoverageStatus(rawValue: row.coverage)
        else {
            throw ProjectControlStoreError.corruptRecord(
                table: "source_scans",
                id: row.id
            )
        }
        do {
            let warnings: [SourceWarning] = try openJSON(
                row.encryptedWarnings,
                authenticatedData: Self.sourceScanWarningsContext(
                    id: row.id,
                    sourceID: row.sourceID,
                    adapterSchemaVersion: row.adapterSchemaVersion,
                    startedAt: row.startedAt,
                    completedAt: row.completedAt,
                    health: row.health,
                    coverage: row.coverage,
                    discoveredCount: row.discoveredCount,
                    acceptedCount: row.acceptedCount,
                    failedCount: row.failedCount
                )
            )
            return SourceScanRecord(
                id: ScanID(row.id),
                sourceID: SourceID(row.sourceID),
                adapterSchemaVersion: row.adapterSchemaVersion,
                startedAt: Date(timeIntervalSince1970: row.startedAt),
                completedAt: Date(timeIntervalSince1970: row.completedAt),
                health: health,
                coverage: coverage,
                discoveredCount: row.discoveredCount,
                acceptedCount: row.acceptedCount,
                failedCount: row.failedCount,
                warnings: warnings
            )
        } catch let error as ProjectControlStoreError {
            throw error
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "source_scans",
                id: row.id
            )
        }
    }

    private func sealString(
        _ value: String,
        authenticatedData: Data
    ) throws -> Data {
        try cipher.seal(
            Data(value.utf8),
            authenticating: authenticatedData
        )
    }

    private func openString(
        _ value: Data,
        authenticatedData: Data
    ) throws -> String {
        let plaintext = try cipher.open(
            value,
            authenticating: authenticatedData
        )
        guard let decoded = String(data: plaintext, encoding: .utf8) else {
            throw SensitiveValueCipherError.malformedCiphertext
        }
        return decoded
    }

    private func sealJSON<T: Encodable>(
        _ value: T,
        authenticatedData: Data
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try cipher.seal(
            encoder.encode(value),
            authenticating: authenticatedData
        )
    }

    private func openJSON<T: Decodable>(
        _ value: Data,
        authenticatedData: Data
    ) throws -> T {
        let plaintext = try cipher.open(
            value,
            authenticating: authenticatedData
        )
        return try JSONDecoder().decode(T.self, from: plaintext)
    }

    private func ensureKeySentinel() throws {
        let existing = try databaseQueue.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT encrypted_payload FROM key_sentinel WHERE id = 1"
            )
        }
        if let existing {
            try authenticateKeySentinel(existing)
            return
        }

        // Databases created before the sentinel migration already contain
        // authenticated ciphertext. Verify at least one existing encrypted
        // surface before binding the database to a newly supplied key; a wrong
        // key must not be allowed to install a replacement sentinel.
        if try applicationState() != nil {
            // Decryption performed by applicationState() is the verification.
        } else {
            _ = try projects()
        }

        let encrypted = try cipher.seal(
            Data(Self.keySentinelPlaintext.utf8),
            authenticating: Self.keySentinelContext
        )
        try databaseQueue.write { db in
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO key_sentinel (id, encrypted_payload)
                    VALUES (1, ?)
                    """,
                arguments: [encrypted]
            )
        }
        try validateKeySentinel()
    }

    private func validateKeySentinel() throws {
        guard let encrypted = try databaseQueue.read({ db in
            try Data.fetchOne(
                db,
                sql: "SELECT encrypted_payload FROM key_sentinel WHERE id = 1"
            )
        }) else {
            throw ProjectControlStoreError.corruptRecord(
                table: "key_sentinel",
                id: "1"
            )
        }
        try authenticateKeySentinel(encrypted)
    }

    private func authenticateKeySentinel(_ encrypted: Data) throws {
        do {
            let plaintext = try cipher.open(
                encrypted,
                authenticating: Self.keySentinelContext
            )
            guard plaintext == Data(Self.keySentinelPlaintext.utf8) else {
                throw SensitiveValueCipherError.malformedCiphertext
            }
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: "key_sentinel",
                id: "1"
            )
        }
    }

    /// Versioned, length-prefixed AAD prevents encrypted values from being
    /// moved to another row or metadata context without detection.
    private static func authenticatedContext(_ fields: [String?]) -> Data {
        var context = Data("project-control-store:aad:v2".utf8)
        for field in fields {
            guard let field else {
                var missing = UInt64.max.bigEndian
                withUnsafeBytes(of: &missing) { context.append(contentsOf: $0) }
                continue
            }

            let bytes = Data(field.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { context.append(contentsOf: $0) }
            context.append(bytes)
        }
        return context
    }

    private static func canonicalNumber(_ value: Double) -> String {
        String(value.bitPattern, radix: 16)
    }

    private static func projectNameContext(
        id: String,
        createdAt: Double,
        updatedAt: Double
    ) -> Data {
        authenticatedContext([
            "projects",
            "encrypted_display_name",
            id,
            canonicalNumber(createdAt),
            canonicalNumber(updatedAt),
        ])
    }

    private static func observationContentContext(
        id: String,
        projectID: String,
        workspaceID: String?,
        sessionID: String?,
        sourceID: String,
        trust: String,
        observedAt: Double,
        effectiveAt: Double,
        sourceRevision: String?,
        supersedesID: String?,
        retractsID: String?,
        expiresAt: Double?
    ) -> Data {
        authenticatedContext([
            "observations",
            "encrypted_content",
            id,
            projectID,
            workspaceID,
            sessionID,
            sourceID,
            trust,
            canonicalNumber(observedAt),
            canonicalNumber(effectiveAt),
            sourceRevision,
            supersedesID,
            retractsID,
            expiresAt.map(canonicalNumber),
        ])
    }

    private static func evidenceContentContext(
        id: String,
        projectID: String,
        sourceID: String,
        kind: String,
        trust: String,
        revision: String,
        dirtyFingerprint: String,
        observedAt: Double,
        expiresAt: Double?
    ) -> Data {
        authenticatedContext([
            "evidence",
            "encrypted_content",
            id,
            projectID,
            sourceID,
            kind,
            trust,
            revision,
            dirtyFingerprint,
            canonicalNumber(observedAt),
            expiresAt.map(canonicalNumber),
        ])
    }

    private static func sourceScanWarningsContext(
        id: String,
        sourceID: String,
        adapterSchemaVersion: String,
        startedAt: Double,
        completedAt: Double,
        health: String,
        coverage: String,
        discoveredCount: Int,
        acceptedCount: Int,
        failedCount: Int
    ) -> Data {
        authenticatedContext([
            "source_scans",
            "encrypted_warnings",
            id,
            sourceID,
            adapterSchemaVersion,
            canonicalNumber(startedAt),
            canonicalNumber(completedAt),
            health,
            coverage,
            String(discoveredCount),
            String(acceptedCount),
            String(failedCount),
        ])
    }

    private static func applicationStateContext(
        schemaVersion: Int,
        updatedAt: Double
    ) -> Data {
        authenticatedContext([
            "application_state",
            "encrypted_payload",
            "1",
            String(schemaVersion),
            canonicalNumber(updatedAt),
        ])
    }

    private static let keySentinelPlaintext = "project-control-key-sentinel-v1"
    private static let keySentinelContext = authenticatedContext([
        "key_sentinel",
        "encrypted_payload",
        "1",
        "v1",
    ])

    private static var databaseConfiguration: Configuration {
        var configuration = Configuration()
        configuration.label = "ProjectControl.Persistence"
        configuration.foreignKeysEnabled = true
        configuration.busyMode = .timeout(5)
        // A database file can arrive from a backup, a recovery kit, or a
        // same-user process. Do not let its schema run functions with side
        // effects, and check every cell's size before trusting it.
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema = OFF")
            try db.execute(sql: "PRAGMA cell_size_check = ON")
        }
        return configuration
    }

    private struct SchemaObject: Hashable {
        let type: String
        let name: String
        let tableName: String
        let sql: String?
    }

    /// The schema Project Control's own migrations create, read from an
    /// in-memory database. The migrations only ever add objects, so a store
    /// at any earlier version holds a subset of these, and a current store
    /// holds exactly these.
    private static let expectedSchema: Result<Set<SchemaObject>, Error> = Result {
        let queue = try DatabaseQueue()
        try migrate(queue)
        return try queue.read { try schemaObjects($0) }
    }

    private static func schemaObjects(_ db: Database) throws -> Set<SchemaObject> {
        Set(try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master").map { row in
            let sql: String? = row["sql"]
            return SchemaObject(
                type: row["type"], name: row["name"], tableName: row["tbl_name"],
                sql: sql.map(normalizedSchemaSQL)
            )
        })
    }

    /// Formatting-insensitive schema text: whitespace runs collapse, and
    /// spaces beside parentheses and commas go, so only structure compares.
    private static func normalizedSchemaSQL(_ sql: String) -> String {
        sql.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "( ", with: "(")
            .replacingOccurrences(of: " )", with: ")")
            .replacingOccurrences(of: " ,", with: ",")
    }

    /// Refuses a database holding any schema object Project Control did not
    /// create: a trigger, view, virtual table, or unknown table or index
    /// would otherwise survive a restore and silently rewrite, drop, or block
    /// later writes. Runs before migration (where an older store may hold a
    /// subset) and again on the finished store (which must match exactly).
    private static func validateSchema(_ db: Database, requireComplete: Bool) throws {
        let expected = try expectedSchema.get()
        let actual = try schemaObjects(db)
        guard requireComplete ? actual == expected : actual.isSubset(of: expected) else {
            throw ProjectControlStoreError.corruptRecord(table: "database", id: "schema")
        }
    }

    /// Authenticates an existing store through an OS-enforced read-only
    /// connection before any read-write SQLite handle is opened. Candidate
    /// key probing therefore cannot run migrations, alter file permissions,
    /// or create rollback journals and other write sidecars.
    private static func preflightExistingDatabase(
        at fileURL: URL,
        cipher: any SensitiveValueCipher
    ) throws {
        try rejectSQLiteSidecars(nextTo: fileURL)
        var configuration = databaseConfiguration
        configuration.readonly = true
        configuration.label = "ProjectControl.Persistence.KeyPreflight"
        let queue = try DatabaseQueue(
            path: fileURL.path,
            configuration: configuration
        )
        try queue.read { db in
            try authenticateExistingDatabase(db, cipher: cipher)
        }
        try rejectSQLiteSidecars(nextTo: fileURL)
    }

    /// A crash, force quit, or power loss during any write leaves a hot
    /// rollback journal beside this `DatabaseQueue` (DELETE journal mode).
    /// SQLite must replay it before the main file is consistent, and the
    /// read-only key preflight cannot (SQLITE_READONLY_ROLLBACK), so the app's
    /// own database first gets one key-independent read-write read: SQLite
    /// rolls back to the last committed state and deletes a hot journal. A
    /// journal that is not hot is ignored by SQLite and replaced by the next
    /// write. Restore inputs are copied to private names first and never carry
    /// a journal, so this only ever recovers the store's own interrupted write.
    private static func recoverRollbackJournal(nextTo fileURL: URL) throws {
        var information = stat()
        guard Darwin.lstat(fileURL.path + "-journal", &information) == 0 else {
            guard errno == ENOENT else {
                throw ProjectControlStoreError.corruptRecord(
                    table: "database",
                    id: "sqlite_sidecar"
                )
            }
            return
        }
        guard (information.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectControlStoreError.corruptRecord(
                table: "database",
                id: "sqlite_sidecar"
            )
        }
        // WAL sidecars are never produced by this store; keep rejecting them
        // before any read-write handle exists.
        try rejectSQLiteSidecars(nextTo: fileURL)
        var configuration = databaseConfiguration
        configuration.label = "ProjectControl.Persistence.JournalRecovery"
        let queue = try DatabaseQueue(
            path: fileURL.path,
            configuration: configuration
        )
        try queue.inDatabase { db in
            _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master")
        }
        try queue.close()
    }

    /// Project Control uses rollback-journal `DatabaseQueue` storage and
    /// requires a checkpointed main file at every open/activation boundary.
    /// Rejecting WAL sidecars before the first SQLite read prevents even a
    /// read-only wrong-key probe from creating or modifying WAL shared memory.
    /// Rollback journals are recovered by `recoverRollbackJournal` instead.
    private static func rejectSQLiteSidecars(nextTo fileURL: URL) throws {
        for suffix in ["-wal", "-shm"] {
            var information = stat()
            let result = Darwin.lstat(fileURL.path + suffix, &information)
            if result == 0 {
                throw ProjectControlStoreError.corruptRecord(
                    table: "database",
                    id: "sqlite_sidecar"
                )
            }
            guard errno == ENOENT else {
                throw ProjectControlStoreError.corruptRecord(
                    table: "database",
                    id: "sqlite_sidecar"
                )
            }
        }
    }

    /// Repeats authentication on the exact connection that will migrate the
    /// database. `query_only` makes the preflight fail closed if this closure
    /// ever accidentally gains a write, and closes the path-substitution gap
    /// between the initial read-only check and migration.
    private static func authenticatedDatabaseConfiguration(
        cipher: any SensitiveValueCipher
    ) -> Configuration {
        var configuration = databaseConfiguration
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA query_only = ON")
            do {
                try authenticateExistingDatabase(db, cipher: cipher)
                try db.execute(sql: "PRAGMA query_only = OFF")
            } catch {
                try? db.execute(sql: "PRAGMA query_only = OFF")
                throw error
            }
        }
        return configuration
    }

    /// Proves possession of the database key without mutating the database.
    /// Current stores authenticate through their dedicated sentinel. Every
    /// encrypted row that exists is also authenticated before migration so a
    /// sentinel or legacy row moved from another database cannot authorize a
    /// mixed-key store. Stores from before the sentinel migration authenticate
    /// through their encrypted application and append-only records.
    /// A legacy store with no authenticated ciphertext is intentionally
    /// rejected: no implementation can distinguish its correct key from a
    /// wrong candidate without writing attacker-selected key material.
    private static func authenticateExistingDatabase(
        _ db: Database,
        cipher: any SensitiveValueCipher
    ) throws {
        try validateSchema(db, requireComplete: false)
        var authenticatedMaterial = false

        if try db.tableExists("key_sentinel", in: "main"),
           let encrypted = try Data.fetchOne(
               db,
               sql: "SELECT encrypted_payload FROM key_sentinel WHERE id = 1"
           ) {
            do {
                let plaintext = try cipher.open(
                    encrypted,
                    authenticating: keySentinelContext
                )
                guard plaintext == Data(keySentinelPlaintext.utf8) else {
                    throw SensitiveValueCipherError.malformedCiphertext
                }
                authenticatedMaterial = true
            } catch {
                throw ProjectControlStoreError.corruptRecord(
                    table: "key_sentinel",
                    id: "1"
                )
            }
        }

        if try db.tableExists("application_state", in: "main"),
           let row = try Row.fetchOne(
               db,
               sql: """
                   SELECT schema_version, encrypted_payload, updated_at
                   FROM application_state
                   WHERE id = 1
                   """
           ) {
            let stored = try StoredApplicationStateRow(row: row)
            try authenticateLegacyCiphertext(
                stored.encryptedPayload,
                context: applicationStateContext(
                    schemaVersion: stored.schemaVersion,
                    updatedAt: stored.updatedAt
                ),
                table: "application_state",
                id: "1",
                cipher: cipher
            )
            authenticatedMaterial = true
        }

        if try db.tableExists("projects", in: "main") {
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT id, encrypted_display_name, created_at, updated_at
                    FROM projects
                    ORDER BY id
                    """
            )
            while let row = try rows.next() {
                let stored = try StoredProjectRow(row: row)
                try authenticateLegacyCiphertext(
                    stored.encryptedDisplayName,
                    context: projectNameContext(
                        id: stored.id,
                        createdAt: stored.createdAt,
                        updatedAt: stored.updatedAt
                    ),
                    table: "projects",
                    id: stored.id,
                    cipher: cipher
                )
                authenticatedMaterial = true
            }
        }

        if try db.tableExists("observations", in: "main") {
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT id, project_id, workspace_id, session_id, source_id,
                           trust, encrypted_content, observed_at, effective_at,
                           source_revision, supersedes_id, retracts_id,
                           expires_at
                    FROM observations
                    ORDER BY id
                    """
            )
            while let row = try rows.next() {
                let stored = try StoredObservationRow(row: row)
                try authenticateLegacyCiphertext(
                    stored.encryptedContent,
                    context: observationContentContext(
                        id: stored.id,
                        projectID: stored.projectID,
                        workspaceID: stored.workspaceID,
                        sessionID: stored.sessionID,
                        sourceID: stored.sourceID,
                        trust: stored.trust,
                        observedAt: stored.observedAt,
                        effectiveAt: stored.effectiveAt,
                        sourceRevision: stored.sourceRevision,
                        supersedesID: stored.supersedesID,
                        retractsID: stored.retractsID,
                        expiresAt: stored.expiresAt
                    ),
                    table: "observations",
                    id: stored.id,
                    cipher: cipher
                )
                authenticatedMaterial = true
            }
        }

        if try db.tableExists("evidence", in: "main") {
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT id, project_id, source_id, kind, trust,
                           encrypted_content, revision, dirty_fingerprint,
                           observed_at, expires_at
                    FROM evidence
                    ORDER BY id
                    """
            )
            while let row = try rows.next() {
                let stored = try StoredEvidenceRow(row: row)
                try authenticateLegacyCiphertext(
                    stored.encryptedContent,
                    context: evidenceContentContext(
                        id: stored.id,
                        projectID: stored.projectID,
                        sourceID: stored.sourceID,
                        kind: stored.kind,
                        trust: stored.trust,
                        revision: stored.revision,
                        dirtyFingerprint: stored.dirtyFingerprint,
                        observedAt: stored.observedAt,
                        expiresAt: stored.expiresAt
                    ),
                    table: "evidence",
                    id: stored.id,
                    cipher: cipher
                )
                authenticatedMaterial = true
            }
        }

        if try db.tableExists("source_scans", in: "main") {
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT id, source_id, adapter_schema_version,
                           started_at, completed_at, health, coverage,
                           discovered_count, accepted_count, failed_count,
                           encrypted_warnings
                    FROM source_scans
                    ORDER BY id
                    """
            )
            while let row = try rows.next() {
                let stored = try StoredSourceScanRow(row: row)
                try authenticateLegacyCiphertext(
                    stored.encryptedWarnings,
                    context: sourceScanWarningsContext(
                        id: stored.id,
                        sourceID: stored.sourceID,
                        adapterSchemaVersion: stored.adapterSchemaVersion,
                        startedAt: stored.startedAt,
                        completedAt: stored.completedAt,
                        health: stored.health,
                        coverage: stored.coverage,
                        discoveredCount: stored.discoveredCount,
                        acceptedCount: stored.acceptedCount,
                        failedCount: stored.failedCount
                    ),
                    table: "source_scans",
                    id: stored.id,
                    cipher: cipher
                )
                authenticatedMaterial = true
            }
        }

        guard authenticatedMaterial else {
            throw ProjectControlStoreError.corruptRecord(
                table: "key_authentication",
                id: "unavailable"
            )
        }
    }

    private static func authenticateLegacyCiphertext(
        _ encrypted: Data,
        context: Data,
        table: String,
        id: String,
        cipher: any SensitiveValueCipher
    ) throws {
        do {
            _ = try cipher.open(encrypted, authenticating: context)
        } catch {
            throw ProjectControlStoreError.corruptRecord(
                table: table,
                id: id
            )
        }
    }

    private static func migrate(_ queue: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_encrypted_append_only_store") { db in
            try db.execute(
                sql: """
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
                """
            )
        }
        migrator.registerMigration("v2_durable_application_state") { db in
            try db.execute(
                sql: """
                    CREATE TABLE application_state (
                        id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
                        schema_version INTEGER NOT NULL,
                        encrypted_payload BLOB NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    """
            )
        }
        migrator.registerMigration("v3_authenticated_key_sentinel") { db in
            try db.execute(
                sql: """
                    CREATE TABLE key_sentinel (
                        id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
                        encrypted_payload BLOB NOT NULL
                    );
                    """
            )
        }
        migrator.registerMigration("v4_append_only_source_scans") { db in
            try db.execute(
                sql: """
                    CREATE TABLE source_scans (
                        id TEXT PRIMARY KEY NOT NULL,
                        source_id TEXT NOT NULL,
                        adapter_schema_version TEXT NOT NULL,
                        started_at REAL NOT NULL,
                        completed_at REAL NOT NULL,
                        health TEXT NOT NULL,
                        coverage TEXT NOT NULL,
                        discovered_count INTEGER NOT NULL,
                        accepted_count INTEGER NOT NULL,
                        failed_count INTEGER NOT NULL,
                        encrypted_warnings BLOB NOT NULL
                    );

                    CREATE INDEX source_scans_source_order
                        ON source_scans(source_id, completed_at);
                    """
            )
        }
        try migrator.migrate(queue)
    }

    private static func recordExists(
        in table: String,
        id: String,
        database: Database
    ) throws -> Bool {
        // `table` is selected only by private call sites, never from input.
        try Int.fetchOne(
            database,
            sql: "SELECT 1 FROM \(table) WHERE id = ? LIMIT 1",
            arguments: [id]
        ) != nil
    }

    private static func writeApplicationState(
        _ state: DurableApplicationState,
        encryptedPayload: Data,
        updatedAt: Double,
        database db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO application_state (
                    id, schema_version, encrypted_payload, updated_at
                ) VALUES (1, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    schema_version = excluded.schema_version,
                    encrypted_payload = excluded.encrypted_payload,
                    updated_at = excluded.updated_at
                """,
            arguments: [
                state.schemaVersion,
                encryptedPayload,
                updatedAt,
            ]
        )
    }
}

private struct StoredApplicationStateRow: Sendable {
    let schemaVersion: Int
    let encryptedPayload: Data
    let updatedAt: Double

    init(row: Row) throws {
        schemaVersion = try row.storedValue("schema_version", table: "application_state")
        encryptedPayload = try row.storedValue("encrypted_payload", table: "application_state")
        updatedAt = try row.storedValue("updated_at", table: "application_state")
    }
}

private struct EncryptedObservationContent: Codable, Sendable {
    let payload: ObservationPayload
    let scanContext: ScanContext?
}

private struct EncryptedEvidenceContent: Codable, Sendable {
    let summary: String
    let reference: String?
}

private struct StoredProjectRow: Sendable {
    let id: String
    let encryptedDisplayName: Data
    let createdAt: Double
    let updatedAt: Double

    init(row: Row) throws {
        id = try row.storedValue("id", table: "projects")
        encryptedDisplayName = try row.storedValue("encrypted_display_name", table: "projects")
        createdAt = try row.storedValue("created_at", table: "projects")
        updatedAt = try row.storedValue("updated_at", table: "projects")
    }
}

private struct StoredObservationRow: Sendable {
    let id: String
    let projectID: String
    let workspaceID: String?
    let sessionID: String?
    let sourceID: String
    let trust: String
    let encryptedContent: Data
    let observedAt: Double
    let effectiveAt: Double
    let sourceRevision: String?
    let supersedesID: String?
    let retractsID: String?
    let expiresAt: Double?

    init(row: Row) throws {
        id = try row.storedValue("id", table: "observations")
        projectID = try row.storedValue("project_id", table: "observations")
        workspaceID = try row.storedValue("workspace_id", table: "observations")
        sessionID = try row.storedValue("session_id", table: "observations")
        sourceID = try row.storedValue("source_id", table: "observations")
        trust = try row.storedValue("trust", table: "observations")
        encryptedContent = try row.storedValue("encrypted_content", table: "observations")
        observedAt = try row.storedValue("observed_at", table: "observations")
        effectiveAt = try row.storedValue("effective_at", table: "observations")
        sourceRevision = try row.storedValue("source_revision", table: "observations")
        supersedesID = try row.storedValue("supersedes_id", table: "observations")
        retractsID = try row.storedValue("retracts_id", table: "observations")
        expiresAt = try row.storedValue("expires_at", table: "observations")
    }
}

private struct StoredEvidenceRow: Sendable {
    let id: String
    let projectID: String
    let sourceID: String
    let kind: String
    let trust: String
    let encryptedContent: Data
    let revision: String
    let dirtyFingerprint: String
    let observedAt: Double
    let expiresAt: Double?

    init(row: Row) throws {
        id = try row.storedValue("id", table: "evidence")
        projectID = try row.storedValue("project_id", table: "evidence")
        sourceID = try row.storedValue("source_id", table: "evidence")
        kind = try row.storedValue("kind", table: "evidence")
        trust = try row.storedValue("trust", table: "evidence")
        encryptedContent = try row.storedValue("encrypted_content", table: "evidence")
        revision = try row.storedValue("revision", table: "evidence")
        dirtyFingerprint = try row.storedValue("dirty_fingerprint", table: "evidence")
        observedAt = try row.storedValue("observed_at", table: "evidence")
        expiresAt = try row.storedValue("expires_at", table: "evidence")
    }
}

private struct StoredSourceScanRow: Sendable {
    let id: String
    let sourceID: String
    let adapterSchemaVersion: String
    let startedAt: Double
    let completedAt: Double
    let health: String
    let coverage: String
    let discoveredCount: Int
    let acceptedCount: Int
    let failedCount: Int
    let encryptedWarnings: Data

    init(row: Row) throws {
        id = try row.storedValue("id", table: "source_scans")
        sourceID = try row.storedValue("source_id", table: "source_scans")
        adapterSchemaVersion = try row.storedValue("adapter_schema_version", table: "source_scans")
        startedAt = try row.storedValue("started_at", table: "source_scans")
        completedAt = try row.storedValue("completed_at", table: "source_scans")
        health = try row.storedValue("health", table: "source_scans")
        coverage = try row.storedValue("coverage", table: "source_scans")
        discoveredCount = try row.storedValue("discovered_count", table: "source_scans")
        acceptedCount = try row.storedValue("accepted_count", table: "source_scans")
        failedCount = try row.storedValue("failed_count", table: "source_scans")
        encryptedWarnings = try row.storedValue("encrypted_warnings", table: "source_scans")
    }
}

private extension Row {
    /// GRDB's non-optional `Row` subscripts decode with `try!`, so a NULL or
    /// mistyped column in an untrusted restore input would trap. Decode
    /// throwingly and report the row as corrupt instead.
    func storedValue<Value: DatabaseValueConvertible>(
        _ column: String,
        table: String
    ) throws -> Value {
        do {
            return try decode(Value.self, forColumn: column)
        } catch {
            throw ProjectControlStoreError.corruptRecord(table: table, id: column)
        }
    }
}

/// Creates a descriptor-bound private copy of a user-selected backup before
/// SQLite sees it. This closes the pathname-substitution window and prevents
/// SQLite from creating a journal beside or writing to an untrusted source.
private enum SecureBackupInput {
    static func copyRegularFile(
        from sourceURL: URL,
        to destinationURL: URL,
        maximumBytes: Int
    ) throws {
        guard sourceURL.isFileURL, !sourceURL.path.isEmpty,
              destinationURL.isFileURL, !destinationURL.path.isEmpty else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }

        let sourcePath = sourceURL.standardizedFileURL.path
        let destinationPath = destinationURL.standardizedFileURL.path
        var pathInformation = stat()
        guard Darwin.lstat(sourcePath, &pathInformation) == 0 else {
            if errno == ENOENT {
                throw ProjectControlStoreError.backupNotFound
            }
            throw ProjectControlStoreError.backupReadFailure
        }
        guard (pathInformation.st_mode & S_IFMT) != S_IFLNK else {
            throw ProjectControlStoreError.backupTargetIsSymbolicLink
        }
        guard (pathInformation.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }

        let sourceDescriptor = Darwin.open(
            sourcePath,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard sourceDescriptor >= 0 else {
            if errno == ELOOP {
                throw ProjectControlStoreError.backupTargetIsSymbolicLink
            }
            if errno == ENOENT {
                throw ProjectControlStoreError.backupNotFound
            }
            throw ProjectControlStoreError.backupReadFailure
        }
        defer { _ = Darwin.close(sourceDescriptor) }

        var openedInformation = stat()
        guard Darwin.fstat(sourceDescriptor, &openedInformation) == 0 else {
            throw ProjectControlStoreError.backupReadFailure
        }
        guard (openedInformation.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectControlStoreError.invalidDatabaseURL
        }
        guard openedInformation.st_dev == pathInformation.st_dev,
              openedInformation.st_ino == pathInformation.st_ino else {
            throw ProjectControlStoreError.backupChangedDuringRead
        }
        guard openedInformation.st_size >= 0,
              UInt64(openedInformation.st_size) <= UInt64(maximumBytes) else {
            throw ProjectControlStoreError.backupTooLarge(
                maximumBytes: maximumBytes
            )
        }

        let destinationDescriptor = Darwin.open(
            destinationPath,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard destinationDescriptor >= 0 else {
            throw ProjectControlStoreError.backupReadFailure
        }
        var removeDestination = true
        defer {
            _ = Darwin.close(destinationDescriptor)
            if removeDestination {
                _ = Darwin.unlink(destinationPath)
            }
        }

        var totalBytes = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(sourceDescriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw ProjectControlStoreError.backupReadFailure
            }
            if count == 0 { break }
            totalBytes += count
            guard totalBytes <= maximumBytes else {
                throw ProjectControlStoreError.backupTooLarge(
                    maximumBytes: maximumBytes
                )
            }
            try buffer.withUnsafeBytes { bytes in
                guard let baseAddress = bytes.baseAddress else { return }
                var offset = 0
                while offset < count {
                    let written = Darwin.write(
                        destinationDescriptor,
                        baseAddress.advanced(by: offset),
                        count - offset
                    )
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw ProjectControlStoreError.backupReadFailure
                    }
                    guard written > 0 else {
                        throw ProjectControlStoreError.backupReadFailure
                    }
                    offset += written
                }
            }
        }

        var finalInformation = stat()
        guard Darwin.fstat(sourceDescriptor, &finalInformation) == 0 else {
            throw ProjectControlStoreError.backupReadFailure
        }
        guard openedInformation.st_dev == finalInformation.st_dev,
              openedInformation.st_ino == finalInformation.st_ino,
              openedInformation.st_size == finalInformation.st_size,
              openedInformation.st_mtimespec.tv_sec
                == finalInformation.st_mtimespec.tv_sec,
              openedInformation.st_mtimespec.tv_nsec
                == finalInformation.st_mtimespec.tv_nsec,
              openedInformation.st_ctimespec.tv_sec
                == finalInformation.st_ctimespec.tv_sec,
              openedInformation.st_ctimespec.tv_nsec
                == finalInformation.st_ctimespec.tv_nsec,
              totalBytes == Int(finalInformation.st_size) else {
            throw ProjectControlStoreError.backupChangedDuringRead
        }
        guard Darwin.fsync(destinationDescriptor) == 0 else {
            throw ProjectControlStoreError.backupReadFailure
        }
        removeDestination = false
    }
}
