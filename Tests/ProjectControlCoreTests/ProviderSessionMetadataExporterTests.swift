import Foundation
import Testing
@testable import ProjectControlCore

/// Every fixture is synthetic and written to a temporary directory. These
/// tests never read a real `~/.codex` or `~/.claude` folder.
@Suite("Provider session metadata export")
struct ProviderSessionMetadataExporterTests {
    // After every fixture event, so the adapter's clock-skew guard is quiet.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let secret = "SECRET-TRANSCRIPT-TEXT"

    @Test("Codex rollouts export metadata only and bind to the approved workspace")
    func codexExportBindsToWorkspace() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions/2026/11/01", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)

        try write(sessions.appendingPathComponent("rollout-a.jsonl"), lines: [
            codexMeta(id: "thread-a", cwd: "/approved/repository/Sources", at: "2026-11-01T10:00:00.000Z"),
            #"{"timestamp":"2026-11-01T10:00:05.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\#(secret)"}]}}"#,
            #"{"timestamp":"2026-11-01T10:07:30.250Z","type":"event_msg","payload":{"type":"agent_message","message":"\#(secret)"}}"#,
        ])
        // A resumed thread writes a second rollout; the newest activity wins.
        try write(sessions.appendingPathComponent("rollout-a-resumed.jsonl"), lines: [
            codexMeta(id: "thread-a", cwd: "/approved/repository", at: "2026-11-01T11:00:00.000Z"),
            #"{"timestamp":"2026-11-01T11:30:00.000Z","type":"event_msg","payload":{"type":"token_count"}}"#,
        ])
        try write(sessions.appendingPathComponent("rollout-subagent.jsonl"), lines: [
            #"{"timestamp":"2026-11-01T10:01:00.000Z","type":"session_meta","payload":{"id":"thread-sub","cwd":"/approved/repository","thread_source":"subagent","parent_thread_id":"thread-a"}}"#,
        ])
        try write(sessions.appendingPathComponent("rollout-elsewhere.jsonl"), lines: [
            codexMeta(id: "thread-private", cwd: "/Users/someone/unapproved", at: "2026-11-01T09:00:00.000Z"),
        ])
        try write(sessions.appendingPathComponent("rollout-broken.jsonl"), lines: ["not json"])
        try Data("ignored".utf8).write(to: sessions.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(
            at: sessions.appendingPathComponent("rollout-link.jsonl"),
            withDestinationURL: sessions.appendingPathComponent("rollout-a.jsonl")
        )

        let local = localFixture()
        let export = try ProviderSessionMetadataExporter(provider: .codex).export(
            root: root,
            workspaces: local.plan.state.workspaceIdentities,
            exportedAt: now
        )

        #expect(export.summary.sessionFilesFound == 5)
        #expect(export.summary.exportedSessions == 1)
        #expect(export.summary.subagentSessionsSkipped == 1)
        #expect(export.summary.outsideApprovedWorkspaces == 1)
        #expect(export.summary.unreadableFiles == 1)
        #expect(!export.summary.isComplete)

        let text = String(decoding: export.data, as: UTF8.self)
        #expect(!text.contains(secret))
        #expect(!text.contains("unapproved"))
        #expect(!text.contains("/approved/repository/Sources"))
        for key in ["\"prompt\"", "\"response\"", "\"transcript\"", "\"instructions\""] {
            #expect(!text.contains(key))
        }

        let document = try #require(try JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        #expect(document["schemaVersion"] as? String == "project-control.codex-export.v1")
        let records = try #require(document["records"] as? [[String: Any]])
        let record = try #require(records.first)
        #expect(record["sessionID"] as? String == "thread-a")
        #expect(record["observedAt"] as? String == "2026-11-01T11:30:00.000Z")
        #expect(record["sessionLifecycle"] as? String == "unknown")
        let workspace = try #require(record["workspace"] as? [String: Any])
        #expect(workspace["path"] as? String == "/approved/repository")
        #expect(workspace["gitCommonDirectory"] as? String == "/approved/repository/.git")
        #expect(workspace["repositoryFingerprint"] as? String == "identity-fingerprint")

        // The bounded adapter accepts the document and the planner binds the
        // session to the existing project without running Git.
        let envelope = CodexExplicitExportAdapter().scan(
            export.data,
            sourceID: SourceID("codex-explicit-export"),
            scanID: ScanID("session-import"),
            importedAt: now,
            limits: .default
        )
        #expect(envelope.coverage == .partial)
        #expect(envelope.observations.count == 1)
        #expect(envelope.statistics.acceptedRecords == 1)
        let priorProject = try #require(local.plan.state.projects.first)
        let plan = ProviderIngestionPlanner().plan(
            envelope: envelope,
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )
        let snapshot = try #require(plan.state.projects.first { $0.id == priorProject.id })
        #expect(snapshot.sessions.count == 1)
        #expect(snapshot.sessions.first?.lifecycle == .unknown)
        #expect(plan.state.projects.count == 1)
    }

    @Test("identical session folders export identical, idempotent documents")
    func exportIsDeterministic() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions/2026/11/02", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try write(sessions.appendingPathComponent("rollout.jsonl"), lines: [
            codexMeta(id: "thread-b", cwd: "/approved/repository", at: "2026-11-02T08:00:00Z"),
        ])
        let workspaces = localFixture().plan.state.workspaceIdentities
        let exporter = ProviderSessionMetadataExporter(provider: .codex)

        let first = try exporter.export(root: root, workspaces: workspaces, exportedAt: now)
        let second = try exporter.export(root: root, workspaces: workspaces, exportedAt: now)
        #expect(first.data == second.data)
        #expect(first.summary.isComplete)
        let envelope = CodexExplicitExportAdapter().scan(
            first.data,
            sourceID: SourceID("codex-explicit-export"),
            scanID: ScanID("scan"),
            importedAt: now,
            limits: .default
        )
        #expect(envelope.coverage == .complete)
        #expect(envelope.health == .healthy)
    }

    @Test("Claude transcripts export root sessions only and skip subagent folders")
    func claudeExport() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("projects/-approved-repository", isDirectory: true)
        let sessionID = "8B0C1A52-6F55-4E3A-9C41-3F7E52A0D111"
        let subagents = project.appendingPathComponent("\(sessionID)/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)

        try write(project.appendingPathComponent("\(sessionID).jsonl"), lines: [
            #"{"type":"summary","summary":"\#(secret)","leafUuid":"leaf"}"#,
            #"{"type":"user","sessionId":"\#(sessionID)","cwd":"/approved/repository","timestamp":"2026-11-03T09:00:00.000Z","message":{"role":"user","content":"\#(secret)"}}"#,
            #"{"type":"assistant","sessionId":"\#(sessionID)","cwd":"/approved/repository","timestamp":"2026-11-03T09:12:00.000Z","message":{"content":[{"type":"text","text":"\#(secret)"}]}}"#,
        ])
        try write(subagents.appendingPathComponent("agent-1.jsonl"), lines: [
            #"{"type":"user","sessionId":"agent-1","cwd":"/approved/repository","timestamp":"2026-11-03T09:05:00.000Z"}"#,
        ])

        let local = localFixture()
        let export = try ProviderSessionMetadataExporter(provider: .claude).export(
            root: root,
            workspaces: local.plan.state.workspaceIdentities,
            exportedAt: now
        )
        #expect(export.summary.sessionFilesFound == 1)
        #expect(export.summary.exportedSessions == 1)
        #expect(export.summary.isComplete)
        let text = String(decoding: export.data, as: UTF8.self)
        #expect(!text.contains(secret))

        let envelope = ClaudeExplicitExportAdapter().scan(
            export.data,
            sourceID: SourceID("claude-explicit-export"),
            scanID: ScanID("claude-scan"),
            importedAt: now,
            limits: .default
        )
        #expect(envelope.coverage == .complete)
        let priorProject = try #require(local.plan.state.projects.first)
        let plan = ProviderIngestionPlanner().plan(
            envelope: envelope,
            priorState: local.plan.state,
            histories: [priorProject.id: local.history]
        )
        let snapshot = try #require(plan.state.projects.first { $0.id == priorProject.id })
        #expect(snapshot.sessions.count == 1)
        let session = try #require(snapshot.sessions.first)
        #expect(session.observedAt == ISO8601DateFormatter().date(from: "2026-11-03T09:12:00Z"))
    }

    @Test("bounded windows fall back to the file time when the tail has no complete event")
    func tailFallsBackToModificationTime() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout.jsonl")
        try write(file, lines: [
            codexMeta(id: "thread-c", cwd: "/approved/repository", at: "2026-11-04T08:00:00Z"),
            #"{"timestamp":"2026-11-04T08:30:00Z","type":"event_msg","payload":{"type":"agent_message","message":""# + String(repeating: "x", count: 4_096) + #""}}"#,
        ])
        let modified = Date(timeIntervalSince1970: 1_780_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)

        let export = try ProviderSessionMetadataExporter(
            provider: .codex,
            limits: .init(headBytes: 1_024, tailBytes: 512)
        ).export(root: root, workspaces: localFixture().plan.state.workspaceIdentities, exportedAt: now)

        let document = try #require(try JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        let record = try #require((document["records"] as? [[String: Any]])?.first)
        #expect(record["observedAt"] as? String == ProviderSessionMetadataExporter.timestamp(modified))
    }

    @Test("too many files truncate to the newest and mark the export partial")
    func fileLimitTruncates() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for (index, offset) in [0.0, 100.0].enumerated() {
            let file = sessions.appendingPathComponent("rollout-\(index).jsonl")
            try write(file, lines: [codexMeta(id: "thread-\(index)", cwd: "/approved/repository", at: "2026-11-05T08:00:00Z")])
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(offset)],
                ofItemAtPath: file.path
            )
        }

        let export = try ProviderSessionMetadataExporter(
            provider: .codex,
            limits: .init(maximumSessionFiles: 1)
        ).export(root: root, workspaces: localFixture().plan.state.workspaceIdentities, exportedAt: now)

        #expect(export.summary.truncated)
        #expect(export.summary.exportedSessions == 1)
        let document = try #require(try JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        let exportInfo = try #require(document["export"] as? [String: Any])
        #expect(exportInfo["coverage"] as? String == "partial")
        #expect(exportInfo["truncated"] as? Bool == true)
        #expect((document["records"] as? [[String: Any]])?.first?["sessionID"] as? String == "thread-1")
    }

    @Test("an unreadable session folder makes the export partial, never complete")
    func unreadableFolderIsPartial() throws {
        let root = try temporaryDirectory()
        let locked = root.appendingPathComponent("sessions/2026/11/03", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        let readable = root.appendingPathComponent("sessions/2026/11/02", isDirectory: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try write(readable.appendingPathComponent("rollout.jsonl"), lines: [
            codexMeta(id: "thread-a", cwd: "/approved/repository", at: "2026-11-02T08:00:00Z"),
        ])
        try write(locked.appendingPathComponent("rollout.jsonl"), lines: [
            codexMeta(id: "thread-hidden", cwd: "/approved/repository", at: "2026-11-03T08:00:00Z"),
        ])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let export = try ProviderSessionMetadataExporter(provider: .codex)
            .export(root: root, workspaces: localFixture().plan.state.workspaceIdentities, exportedAt: now)
        #expect(!export.summary.isComplete)
        let document = try #require(try JSONSerialization.jsonObject(with: export.data) as? [String: Any])
        let exportInfo = try #require(document["export"] as? [String: Any])
        #expect(exportInfo["coverage"] as? String == "partial")
    }

    @Test("a symbolic-link or missing root is rejected")
    func rootMustBeARealDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let exporter = ProviderSessionMetadataExporter(provider: .codex)

        #expect(throws: ProviderSessionMetadataExporter.ExportError.rootIsSymbolicLink) {
            _ = try exporter.export(root: link, workspaces: [], exportedAt: now)
        }
        #expect(throws: ProviderSessionMetadataExporter.ExportError.rootUnavailable) {
            _ = try exporter.export(root: root.appendingPathComponent("missing"), workspaces: [], exportedAt: now)
        }
    }

    @Test("the most specific approved workspace wins")
    func nestedWorkspaceMatch() {
        let outer = PersistedWorkspaceIdentity(
            id: WorkspaceID("outer"), projectID: ProjectID("outer"), currentPath: "/approved/mono",
            gitCommonDirectory: "/approved/mono/.git", repositoryFingerprints: ["outer"], lastSeenAt: now
        )
        let inner = PersistedWorkspaceIdentity(
            id: WorkspaceID("inner"), projectID: ProjectID("inner"), currentPath: "/approved/mono/packages/app",
            gitCommonDirectory: "/approved/mono/packages/app/.git", repositoryFingerprints: ["inner"], lastSeenAt: now
        )
        let sibling = PersistedWorkspaceIdentity(
            id: WorkspaceID("sibling"), projectID: ProjectID("sibling"), currentPath: "/approved/mono-other",
            gitCommonDirectory: "/approved/mono-other/.git", repositoryFingerprints: ["sibling"], lastSeenAt: now
        )
        let all = [outer, inner, sibling]
        #expect(ProviderSessionMetadataExporter.workspace(containing: "/approved/mono/packages/app/src", in: all)?.id == inner.id)
        #expect(ProviderSessionMetadataExporter.workspace(containing: "/approved/mono/docs", in: all)?.id == outer.id)
        #expect(ProviderSessionMetadataExporter.workspace(containing: "/approved/mono-other", in: all)?.id == sibling.id)
        #expect(ProviderSessionMetadataExporter.workspace(containing: "/approved", in: all) == nil)
    }

    // MARK: - Fixtures

    private func codexMeta(id: String, cwd: String, at timestamp: String) -> String {
        #"{"timestamp":"\#(timestamp)","type":"session_meta","payload":{"id":"\#(id)","timestamp":"\#(timestamp)","cwd":"\#(cwd)","originator":"fixture","cli_version":"0.0.0","instructions":"\#(secret)","git":{"commit_hash":"abc123","branch":"main"}}}"#
    }

    private func write(_ url: URL, lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pc-session-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func localFixture() -> (plan: LocalGitRefreshPlan, history: ProjectHistory) {
        let repository = DiscoveredRepository(
            workspaceURL: URL(fileURLWithPath: "/approved/repository"),
            markerKind: .directory
        )
        let plan = LocalGitRefreshPlanner().plan(
            approvedRoots: [URL(fileURLWithPath: "/approved")],
            results: [
                RepositoryInspectionResult(
                    repository: repository,
                    metadata: GitRepositoryMetadata(
                        topLevel: repository.workspaceURL.path,
                        gitDirectory: "/approved/repository/.git",
                        gitCommonDirectory: "/approved/repository/.git",
                        head: "abc123",
                        branch: "main",
                        isDirty: false,
                        dirtyFingerprint: "clean",
                        statusWasTruncated: false,
                        originURL: nil,
                        identityFingerprint: "identity-fingerprint",
                        isLinkedWorktree: false,
                        worktrees: []
                    )
                )
            ],
            scanID: ScanID("local-scan"),
            observedAt: now,
            priorState: DurableApplicationState(),
            histories: [:]
        )
        let snapshot = plan.state.projects[0]
        return (
            plan,
            ProjectHistory(
                project: StoredProject(
                    id: snapshot.id,
                    displayName: snapshot.displayName,
                    createdAt: now,
                    updatedAt: now
                ),
                observations: plan.observations,
                evidence: plan.evidence
            )
        )
    }
}
