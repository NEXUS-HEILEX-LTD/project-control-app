import Foundation
import GRDB
import Testing
@testable import ProjectControlCore

@Suite("Encrypted planning persistence")
struct PlanningPersistenceTests {
    private let project = ProjectID("private-project")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test("planning, proposals, and audit history survive encrypted backup and restore")
    func encryptedPlanningBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("state.sqlite")
        let cipher = try AESGCMCipher(keyData: Data(repeating: 0x4D, count: 32))
        var planning = try ProjectPlanRepository().applying([
            .upsertPlan(ProjectPlan(id: project, goal: "Confidential launch goal")),
            .upsertTask(PlanningTask(
                id: "private-task", projectID: project, title: "Private milestone task",
                details: "Sensitive acceptance discussion", acceptanceCriteria: ["Internal customer signs off"]
            )),
        ], to: PlanningState(), now: now)
        planning.proposals = [ManagerProposal(
            baseRevision: planning.revision, summary: "Private AI recommendation", changes: []
        )]
        let state = DurableApplicationState(planningState: planning)
        let store = try ProjectControlStore(fileURL: databaseURL, cipher: cipher)
        try store.saveApplicationState(state, updatedAt: now)
        let backup = directory.appendingPathComponent("backup.sqlite")
        try store.createBackup(at: backup)
        for url in [databaseURL, backup] {
            let bytes = try Data(contentsOf: url)
            for sensitive in ["Confidential launch goal", "Private milestone task", "Sensitive acceptance discussion", "Private AI recommendation"] {
                #expect(bytes.range(of: Data(sensitive.utf8)) == nil)
            }
        }
        let restored = try ProjectControlStore.restoreBackup(
            from: backup, to: directory.appendingPathComponent("restored.sqlite"), cipher: cipher
        )
        #expect(try restored.applicationState() == state)
        #expect(try restored.applicationState()?.planningState.auditHistory.count == 1)
        try restored.validateIntegrity()
    }

    @Test("authenticated schema-one checkpoints upgrade without losing old portfolio state")
    func schemaOneUpgrade() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("state.sqlite")
        let cipher = try AESGCMCipher(keyData: Data(repeating: 0x4D, count: 32))
        do { _ = try ProjectControlStore(fileURL: databaseURL, cipher: cipher) }
        let oldPayload = Data(#"{"schemaVersion":1,"approvedRootPaths":["/private/retained-workspace"],"sourceCursors":{"codex":"retained-cursor"}}"#.utf8)
        let encrypted = try cipher.seal(oldPayload, authenticating: context(schemaVersion: 1))
        do {
            let database = try DatabaseQueue(path: databaseURL.path)
            try database.write { db in
                try db.execute(
                    sql: "INSERT INTO application_state (id, schema_version, encrypted_payload, updated_at) VALUES (1, 1, ?, ?)",
                    arguments: [encrypted, now.timeIntervalSince1970]
                )
            }
        }
        let store = try ProjectControlStore(fileURL: databaseURL, cipher: cipher)
        let upgraded = try #require(try store.applicationState())
        #expect(upgraded.schemaVersion == 2)
        #expect(upgraded.approvedRootPaths == ["/private/retained-workspace"])
        #expect(upgraded.sourceCursors["codex"] == "retained-cursor")
        #expect(upgraded.planningState == PlanningState())
        var next = upgraded
        next.planningState = try ProjectPlanRepository().applying(
            [.upsertPlan(ProjectPlan(id: project, goal: "New goal"))], to: upgraded.planningState, now: now
        )
        try store.saveApplicationState(next, updatedAt: now.addingTimeInterval(1))
        #expect(try store.applicationState() == next)
    }

    @Test("a schema-one checkpoint is backed up once before its one-way upgrade")
    func backupBeforeUpgrade() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("state.sqlite")
        let backups = directory.appendingPathComponent("Backups", isDirectory: true)
        let cipher = try AESGCMCipher(keyData: Data(repeating: 0x4D, count: 32))
        do { _ = try ProjectControlStore(fileURL: databaseURL, cipher: cipher) }
        let oldPayload = Data(#"{"schemaVersion":1,"approvedRootPaths":["/private/retained-workspace"]}"#.utf8)
        let encrypted = try cipher.seal(oldPayload, authenticating: context(schemaVersion: 1))
        do {
            let database = try DatabaseQueue(path: databaseURL.path)
            try database.write { db in
                try db.execute(
                    sql: "INSERT INTO application_state (id, schema_version, encrypted_payload, updated_at) VALUES (1, 1, ?, ?)",
                    arguments: [encrypted, now.timeIntervalSince1970]
                )
            }
        }
        let store = try ProjectControlStore(fileURL: databaseURL, cipher: cipher)
        #expect(try store.storedApplicationStateSchemaVersion() == 1)

        let backup = try #require(try store.backupBeforeCheckpointUpgrade(backupDirectory: backups, now: now))
        #expect(backup.lastPathComponent.hasPrefix("pre-schema-v2-from-v1-"))
        let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let preserved = try ProjectControlStore.restoreBackup(
            from: backup, to: directory.appendingPathComponent("restored.sqlite"), cipher: cipher
        )
        #expect(try preserved.storedApplicationStateSchemaVersion() == 1)
        #expect(try preserved.applicationState()?.approvedRootPaths == ["/private/retained-workspace"])

        // Once the upgraded checkpoint is written, no further backup is taken.
        let upgraded = try #require(try store.applicationState())
        try store.saveApplicationState(upgraded, updatedAt: now.addingTimeInterval(1))
        #expect(try store.storedApplicationStateSchemaVersion() == 2)
        #expect(try store.backupBeforeCheckpointUpgrade(backupDirectory: backups, now: now) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)

        let fresh = try ProjectControlStore(
            fileURL: directory.appendingPathComponent("fresh.sqlite"), cipher: cipher
        )
        #expect(try fresh.storedApplicationStateSchemaVersion() == nil)
        #expect(try fresh.backupBeforeCheckpointUpgrade(backupDirectory: backups, now: now) == nil)
    }

    @Test("unknown future checkpoint schemas are rejected instead of silently defaulting")
    func rejectFutureSchema() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("state.sqlite")
        let cipher = try AESGCMCipher(keyData: Data(repeating: 0x4D, count: 32))
        do { _ = try ProjectControlStore(fileURL: databaseURL, cipher: cipher) }
        let encrypted = try cipher.seal(Data(#"{"schemaVersion":99}"#.utf8), authenticating: context(schemaVersion: 99))
        do {
            let database = try DatabaseQueue(path: databaseURL.path)
            try database.write { db in
                try db.execute(
                    sql: "INSERT INTO application_state (id, schema_version, encrypted_payload, updated_at) VALUES (1, 99, ?, ?)",
                    arguments: [encrypted, now.timeIntervalSince1970]
                )
            }
        }
        let store = try ProjectControlStore(fileURL: databaseURL, cipher: cipher)
        #expect(throws: ProjectControlStoreError.unsupportedApplicationStateVersion(99)) {
            _ = try store.applicationState()
        }
    }

    private func context(schemaVersion: Int) -> Data {
        var context = Data("project-control-store:aad:v2".utf8)
        let fields = [
            "application_state", "encrypted_payload", "1", String(schemaVersion),
            String(now.timeIntervalSince1970.bitPattern, radix: 16),
        ]
        for field in fields {
            let bytes = Data(field.utf8)
            var length = UInt64(bytes.count).bigEndian
            Swift.withUnsafeBytes(of: &length) { context.append(contentsOf: $0) }
            context.append(bytes)
        }
        return context
    }
}
