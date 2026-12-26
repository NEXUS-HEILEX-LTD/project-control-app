import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Agent snapshot store")
struct SnapshotStoreTests {
    @Test("round trips a bounded versioned snapshot through stable reprojection")
    func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let provider = FileSnapshotProvider(directoryURL: directory, currentTime: { Date(timeIntervalSince1970: 1_700_000_000) })
        let snapshot = unprotectedFixture()

        try provider.write(snapshot)
        let firstLoad = try provider.load()
        let secondLoad = try provider.load()

        #expect(firstLoad == secondLoad)
        #expect(firstLoad.schemaVersion == snapshot.schemaVersion)
        #expect(firstLoad.generatedAt == snapshot.generatedAt)
        #expect(firstLoad.projects.count == snapshot.projects.count)
        #expect(firstLoad.attention.count == snapshot.attention.count)
        #expect(firstLoad.evidence.count == snapshot.evidence.count)
        #expect(firstLoad.snapshotID != snapshot.snapshotID)
        #expect(firstLoad.projects[0].id != snapshot.projects[0].id)
        #expect(firstLoad.projects[0].displayName ==
            "Project \(firstLoad.projects[0].id.uuidString.prefix(8))")
        #expect(firstLoad.projects[0].nextAction ==
            "Review the next action in Project Control.")
        #expect(firstLoad.attention[0].title == "Evidence is not current")
        #expect(firstLoad.evidence[0].outcome ==
            "Current test evidence is available.")
        #expect(firstLoad.evidence[0].reference == nil)
    }

    @Test("sanitizes generic text and native identifiers before writing")
    func sanitizesUnsafeWrite() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let provider = FileSnapshotProvider(directoryURL: directory, currentTime: { Date(timeIntervalSince1970: 1_700_000_000) })
        let snapshot = unprotectedFixture(
            displayName: "/Users/alice/Private Project",
            nextAction: "innocent-looking pasted transcript sentence"
        )

        try provider.write(snapshot)

        let storedText = String(
            decoding: try Data(contentsOf: provider.snapshotURL),
            as: UTF8.self
        )
        #expect(!storedText.contains("/Users/alice/Private Project"))
        #expect(!storedText.contains("innocent-looking pasted transcript sentence"))
        #expect(!storedText.contains("legacy attention transcript"))
        #expect(!storedText.contains("/Users/alice/legacy-evidence"))
        #expect(!storedText.contains(snapshot.snapshotID.uuidString))
        #expect(!storedText.contains(snapshot.projects[0].id.uuidString))
        #expect(!storedText.contains(snapshot.attention[0].id.uuidString))
        #expect(!storedText.contains(snapshot.evidence[0].id.uuidString))

        let loaded = try provider.load()
        #expect(loaded.projects[0].displayName ==
            "Project \(loaded.projects[0].id.uuidString.prefix(8))")
        #expect(loaded.projects[0].nextAction ==
            "Review the next action in Project Control.")
        #expect(loaded.attention[0].title == "Evidence is not current")
        #expect(loaded.attention[0].explanation ==
            "Review evidence freshness in Project Control.")
        #expect(loaded.evidence[0].outcome ==
            "Current test evidence is available.")
        #expect(loaded.evidence[0].reference == nil)
    }

    @Test("safely migrates a legacy v1 snapshot that bypassed the writer")
    func sanitizesLegacyRead() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let provider = FileSnapshotProvider(directoryURL: directory)
        let unsafe = unprotectedFixture(
            displayName: "../relative/秘密 project",
            nextAction: "private@example.test"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(unsafe)
        #expect(String(decoding: bytes, as: UTF8.self).contains("private@example.test"))
        try bytes.write(to: provider.snapshotURL)

        let loaded = try provider.load()
        #expect(loaded.snapshotID != unsafe.snapshotID)
        #expect(loaded.projects[0].id != unsafe.projects[0].id)
        #expect(loaded.projects[0].displayName ==
            "Project \(loaded.projects[0].id.uuidString.prefix(8))")
        #expect(loaded.projects[0].nextAction ==
            "Review the next action in Project Control.")
    }

    @Test("rekeys safe-looking caller identifiers before publication")
    func rekeysSafeLookingCallerIDs() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let snapshotID = UUID(
            uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        )!
        let projectID = UUID(
            uuidString: "11111111-2222-3333-4444-555555555555"
        )!
        let attentionID = UUID(
            uuidString: "22222222-3333-4444-5555-666666666666"
        )!
        let evidenceID = UUID(
            uuidString: "33333333-4444-5555-6666-777777777777"
        )!
        let snapshot = AgentSnapshot(
            snapshotID: snapshotID,
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 1,
                totalSources: 1
            ),
            projects: [
                AgentProject(
                    id: projectID,
                    displayName: "Project \(projectID.uuidString.prefix(8))",
                    activity: "active",
                    deliveryStage: "working_mvp",
                    gateStatus: "go",
                    nextAction: "Review the next action in Project Control.",
                    evidenceCurrent: false,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            attention: [
                AgentAttention(
                    id: attentionID,
                    projectID: projectID,
                    priority: "p1",
                    ruleID: "stale_evidence",
                    title: "Evidence is not current",
                    explanation: "Review evidence freshness in Project Control.",
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            evidence: [
                AgentEvidence(
                    id: evidenceID,
                    projectID: projectID,
                    kind: "test",
                    outcome: "Non-current test evidence is available.",
                    trust: "structured_artifact",
                    isCurrent: false,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ]
        )
        let provider = FileSnapshotProvider(directoryURL: directory)

        try provider.write(snapshot)

        let storedText = String(
            decoding: try Data(contentsOf: provider.snapshotURL),
            as: UTF8.self
        )
        for nativeID in [snapshotID, projectID, attentionID, evidenceID] {
            #expect(!storedText.contains(nativeID.uuidString))
        }

        let loaded = try provider.load()
        let loadedIDs = [
            loaded.snapshotID,
            loaded.projects[0].id,
            loaded.attention[0].id,
            loaded.evidence[0].id,
        ]
        for nativeID in [snapshotID, projectID, attentionID, evidenceID] {
            #expect(!loadedIDs.contains(nativeID))
        }
    }

    @Test("rejects a snapshot symlink")
    func rejectsSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let safeDirectory = root.appendingPathComponent("safe", isDirectory: true)
        let otherDirectory = root.appendingPathComponent("other", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(
            at: safeDirectory,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: otherDirectory,
            withIntermediateDirectories: true
        )

        let external = otherDirectory.appendingPathComponent("snapshot.json")
        try Data("{}".utf8).write(to: external)
        let provider = FileSnapshotProvider(
            directoryURL: safeDirectory,
            filename: "snapshot.json"
        )
        try FileManager.default.createSymbolicLink(
            at: provider.snapshotURL,
            withDestinationURL: external
        )

        #expect(throws: SnapshotStoreError.self) {
            try provider.load()
        }
    }

    @Test("rejects a filename that escapes the private directory")
    func rejectsEscapingFilename() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let provider = FileSnapshotProvider(
            directoryURL: root.appendingPathComponent("safe", isDirectory: true),
            filename: "../escaped.json"
        )
        let snapshot = AgentSnapshot(
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 0,
                totalSources: 0
            ),
            projects: [],
            attention: [],
            evidence: []
        )

        #expect(throws: SnapshotStoreError.self) {
            try provider.write(snapshot)
        }
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent("escaped.json").path
        ))
    }

    @Test("rejects a snapshot larger than five MiB before publication")
    func rejectsOversizedWrite() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let provider = FileSnapshotProvider(directoryURL: directory)
        let rawProjectID = UUID()
        let evidence = (0..<30_000).map { _ in
            AgentEvidence(
                id: UUID(),
                projectID: rawProjectID,
                kind: "test",
                outcome: "generic input that must be replaced",
                trust: "structured_artifact",
                isCurrent: true,
                observedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        let raw = AgentSnapshot(
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 1,
                totalSources: 1
            ),
            projects: [
                AgentProject(
                    id: rawProjectID,
                    displayName: "generic input that must be replaced",
                    activity: "active",
                    deliveryStage: "working_mvp",
                    gateStatus: "go",
                    nextAction: nil,
                    evidenceCurrent: true,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            attention: [],
            evidence: evidence
        )
        let snapshot = try AgentSnapshotPrivacyPolicy().project(raw)

        #expect(throws: SnapshotStoreError.oversized) {
            try provider.write(snapshot)
        }
        #expect(!FileManager.default.fileExists(atPath: provider.snapshotURL.path))
    }

    @Test("rejects a snapshot file larger than five MiB before decoding")
    func rejectsOversizedRead() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let provider = FileSnapshotProvider(directoryURL: directory)
        try Data(
            repeating: 0x78,
            count: FileSnapshotProvider.maximumBytes + 1
        ).write(to: provider.snapshotURL)

        #expect(throws: SnapshotStoreError.oversized) {
            try provider.load()
        }
    }
}

private extension SnapshotStoreTests {
    func unprotectedFixture(
        displayName: String = "Example",
        nextAction: String? = "Verify current revision"
    ) -> AgentSnapshot {
        let projectID = UUID()
        return AgentSnapshot(
            snapshotID: UUID(),
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 3,
                totalSources: 3,
                warnings: ["legacy/source/warning"]
            ),
            projects: [
                AgentProject(
                    id: projectID,
                    displayName: displayName,
                    activity: "active",
                    deliveryStage: "working_mvp",
                    gateStatus: "conditional",
                    nextAction: nextAction,
                    evidenceCurrent: true,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            attention: [
                AgentAttention(
                    id: UUID(),
                    projectID: projectID,
                    priority: "p1",
                    ruleID: "stale-evidence:legacy-native-id",
                    title: "legacy attention transcript",
                    explanation: "private@example.test",
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            evidence: [
                AgentEvidence(
                    id: UUID(),
                    projectID: projectID,
                    kind: "test",
                    outcome: "legacy evidence transcript",
                    trust: "structured_artifact",
                    isCurrent: true,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    reference: "/Users/alice/legacy-evidence"
                )
            ]
        )
    }
}
