import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Token companion integration")
struct TokenUsageTests {
    @Test("Unknown counters remain unknown and cached/reasoning are not added twice")
    func counters() {
        #expect(TokenCounters.aggregate([TokenCounters(totalTokens: 20), TokenCounters()]).totalTokens == nil)
        #expect(TokenCounters.aggregate([TokenCounters(inputTokens: 100, cachedInputTokens: 80, outputTokens: 10, reasoningOutputTokens: 5, totalTokens: 110)]).totalTokens == 110)
    }
    @Test("Every launch gets a fresh 256-bit token")
    func freshTokens() throws {
        let first = try TokenCompanionService.makeAccessToken(), second = try TokenCompanionService.makeAccessToken()
        #expect(first.count == 64 && second.count == 64 && first != second)
        #expect(first.allSatisfy { "0123456789abcdef".contains($0) })
    }
    @Test("An app has the companion only when it was built with it, and one that is broken cannot start")
    func bundled() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pc-bundle-\(UUID().uuidString).bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let resources = folder.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let app = try #require(Bundle(url: folder))
        #expect(!TokenCompanionService.Configuration.isBundled(in: app))
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("TokenCompanion"), withIntermediateDirectories: false)
        #expect(TokenCompanionService.Configuration.isBundled(in: app))
        #expect(throws: TokenUsageError.self) { try TokenCompanionService.Configuration.bundled(bundle: app, stateDirectory: folder) }
    }
    @Test("Worktrees and both providers share a project without duplicate native sessions")
    func attribution() throws {
        let project = ProjectID("stable")
        let rows = [row("one", provider: "codex", native: "a", path: "/repo", count: 10),
            row("duplicate", provider: "codex", native: "a", path: "/repo", count: 10),
            row("two", provider: "claude", native: "b", path: "/worktree", count: 20)]
        let snapshot = TokenUsageSnapshot(scanID: 1, capturedAt: Date(), health: TokenUsageHealth(status: "ok"), entities: rows,
            agentLoopRuns: [AgentLoopTokenUsage(runID: "overlap", projectKey: "root", counters: TokenCounters(totalTokens: 100), status: "done", telemetryStatus: "ok")])
        let assigned = try #require(snapshot.assignedProjects(bindings: [.init(projectID: project, canonicalWorkspacePath: "/repo"), .init(projectID: project, canonicalWorkspacePath: "/worktree")]).first)
        #expect(assigned.threadCount == 2)
        #expect(assigned.counters.totalTokens == 30)
        #expect(snapshot.totalCounters.totalTokens == 30)
    }
    @Test("Ambiguous identities are unassigned and provisional usage replaces matching totals")
    func ambiguousAndProvisional() {
        let snapshot = TokenUsageSnapshot(scanID: 1, capturedAt: Date(), health: TokenUsageHealth(status: "ok"),
            entities: [row("source", provider: "codex", native: "native", path: "/repo", count: 10)])
        let assigned = snapshot.assignedProjects(bindings: [.init(projectID: ProjectID("one"), canonicalWorkspacePath: "/repo"), .init(projectID: ProjectID("two"), canonicalWorkspacePath: "/repo")])
        #expect(assigned[0].projectID == nil)
        let next = snapshot.reconciling(nativeUsage: [.init(provider: "codex", sessionID: "native", counters: TokenCounters(totalTokens: 20), observedAt: Date().addingTimeInterval(1))])
        #expect(next.entities.count == 1)
        #expect(next.totalCounters.totalTokens == 20)
        #expect(next.entities[0].isProvisional)
    }
    @Test("HTTP reads coherent pages and keeps stale predecessor on failure")
    func paginationAndStale() async throws {
        let transport = MetricsFixture(changing: false)
        let provider = try TokenUsageProvider(endpoint: URL(string: "http://127.0.0.1:1234")!, transport: transport, pageSize: 1)
        let snapshot = try await provider.loadSnapshot()
        #expect(snapshot.entities.count == 2)
        #expect(snapshot.totalCounters.totalTokens == 30)
        #expect(snapshot.history["project"]?.first?.deltaTokens == 0)
        let failing = try TokenUsageProvider(endpoint: URL(string: "http://127.0.0.1:1234")!, transport: MetricsFixture(changing: true), pageSize: 1)
        let retained = try await failing.refresh(previous: snapshot)
        #expect(retained.health.isStale)
        #expect(retained.totalCounters == snapshot.totalCounters)
    }
    @Test("More rows than the app keeps make a partial snapshot instead of a failed refresh")
    func rowCapIsPartial() async throws {
        let provider = try TokenUsageProvider(endpoint: URL(string: "http://127.0.0.1:1234")!,
            transport: MetricsFixture(changing: false), pageSize: 1, maximumRows: 1)
        let snapshot = try await provider.loadSnapshot()
        #expect(snapshot.entities.count == 1)
        #expect(snapshot.health.isPartial)
    }

    @Test("Only loopback endpoints are accepted, tracking defaults off")
    func boundary() throws {
        #expect(!TokenTrackingState().isEnabled)
        #expect(throws: TokenUsageError.invalidEndpoint) { _ = try TokenUsageProvider(endpoint: URL(string: "https://example.com")!) }
        #expect(throws: TokenUsageError.invalidEndpoint) { _ = try TokenUsageProvider(endpoint: URL(string: "http://localhost:1234")!) }
    }
    @Test("Reset runtime counters are reconciled without adding sessions or lowering recorded peaks")
    func resetCounters() {
        let observed = TokenUsageSnapshot(scanID: 1, capturedAt: Date(), health: TokenUsageHealth(status: "ok"),
            entities: [row("one", provider: "codex", native: "session", path: "/repo", count: 100)])
        let reset = NativeTokenUsage(provider: "codex", sessionID: "session", counters: TokenCounters(totalTokens: 5), observedAt: Date())
        let result = observed.reconciling(nativeUsage: [reset, reset])
        #expect(result.entities.count == 1)
        #expect(result.totalCounters.totalTokens == 100)
        #expect(TokenCounters.aggregate([TokenCounters(totalTokens: .max), TokenCounters(totalTokens: 1)]).totalTokens == nil)
    }
    @Test("Missing usage counters make attributed totals unknown and coverage partial")
    func missingCounters() throws {
        let snapshot = TokenUsageSnapshot(scanID: 1, capturedAt: Date(), health: TokenUsageHealth(status: "ok"),
            entities: [TokenUsageEntity(entityKey: "missing", provider: "claude", sessionID: "session", workspacePath: "/repo")])
        let usage = try #require(snapshot.assignedProjects(bindings: [.init(projectID: ProjectID("project"), canonicalWorkspacePath: "/repo")]).first)
        #expect(usage.counters.totalTokens == nil)
        #expect(usage.unknownThreadCount == 1)
        #expect(usage.isPartial)
    }
    @Test("Counter resets across scans retain peaks and a persistent coverage warning")
    func scanReset() async throws {
        let first = try TokenUsageProvider(endpoint: URL(string: "http://127.0.0.1:1234")!, transport: MetricsFixture(changing: false, codexTotal: 100), pageSize: 1)
        let previous = try await first.loadSnapshot()
        let resetProvider = try TokenUsageProvider(endpoint: URL(string: "http://127.0.0.1:1234")!, transport: MetricsFixture(changing: false, codexTotal: 5), pageSize: 1)
        let reset = try await resetProvider.refresh(previous: previous)
        #expect(reset.totalCounters.totalTokens == 120)
        #expect(reset.health.isPartial)
        #expect(reset.health.errorCode == "counter_reset_detected")
        let later = try await first.refresh(previous: reset)
        #expect(later.entities.first { $0.provider == "codex" }?.counterResetDetected == true)
        #expect(later.health.isPartial)
    }
    @Test("Negative counters reject the response while missing fields remain nil")
    func negativeCounter() throws {
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(TokenCounters.self, from: Data("{\"total_tokens\":-1}".utf8)) }
        #expect(try JSONDecoder().decode(TokenCounters.self, from: Data("{}".utf8)).totalTokens == nil)
    }
    private func row(_ key: String, provider: String, native: String, path: String, count: Int64) -> TokenUsageEntity {
        TokenUsageEntity(entityKey: key, provider: provider, sessionID: native, workspacePath: path, counters: TokenCounters(totalTokens: count), observedAt: Date(timeIntervalSince1970: 100))
    }
}
private actor MetricsFixture: TokenHTTPTransport {
    let changing: Bool
    let codexTotal: Int
    var healthReads = 0
    init(changing: Bool, codexTotal: Int = 10) { self.changing = changing; self.codexTotal = codexTotal }
    func get(_ url: URL) async throws -> TokenHTTPResponse {
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let time = ISO8601DateFormatter().string(from: Date())
        let body: [String: Any]
        if url.path == "/api/v1/health" {
            healthReads += 1
            body = ["api_version": TokenCompanionPin.apiVersion, "product_version": TokenCompanionPin.productVersion,
                "metrics_only":true, "scanning":false,
                "scan":["id":changing && healthReads > 1 ? 2 : 1,"status":"ok","observed_at":time],
                "providers":[["provider":"codex","status":"available"],["provider":"claude","status":"available"]]]
        } else if url.path == "/api/v1/history" {
            body = ["scan_id":1,"truncated":false,"points":[["observed_at":time,"delta_tokens":0,"total_tokens":30,"stale":false]]]
        } else {
            let offset = Int(query["offset"] ?? "0") ?? 0
            let rows: [[String: Any]]
            if url.path == "/api/v1/projects" { rows = [["project_id":"project", "project_root":"/repo", "thread_count":2,"task_count":2,"total_tokens":30]] }
            else if url.path == "/api/v1/entities" {
                let provider = query["provider"] ?? "codex"
                rows = [["entity_key":provider,"provider":provider,"session_id":provider,"project_id":"project","cwd":"/repo","total_tokens":provider == "codex" ? codexTotal : 20,"usage_status":"ok"]]
            } else { rows = [] }
            let page = Array(rows.dropFirst(offset).prefix(1))
            body = ["scan_id":1,"offset":offset,"limit":1,"count":page.count,"total":rows.count,"rows":page]
        }
        return TokenHTTPResponse(statusCode: 200, data: try JSONSerialization.data(withJSONObject: body))
    }
}
