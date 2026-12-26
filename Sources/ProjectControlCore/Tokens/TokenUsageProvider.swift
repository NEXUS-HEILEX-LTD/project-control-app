import Foundation

/// The version of the token companion this app is built with, and the
/// metrics API version its adapter serves. A companion that reports anything
/// else is refused. Both values must equal those in
/// `Resources/TokenCompanion/MANIFEST.json`; `Scripts/verify-static.sh` checks it.
public enum TokenCompanionPin {
    public static let productVersion = "0.3.2"
    public static let apiVersion = "1"
}

public enum TokenUsageError: Error, LocalizedError, Sendable {
    case invalidEndpoint, httpFailure, invalidResponse, unsupportedVersion, incoherentScan
    case incompletePagination, boundsExceeded, noScan, trackingDisabled, companionUnavailable
    public var code: String {
        switch self {
        case .invalidEndpoint: "token_endpoint_invalid"
        case .httpFailure: "token_http_failed"
        case .invalidResponse: "token_response_invalid"
        case .unsupportedVersion: "token_version_unsupported"
        case .incoherentScan: "token_scan_changed"
        case .incompletePagination: "token_pagination_incomplete"
        case .boundsExceeded: "token_limit_exceeded"
        case .noScan: "token_no_completed_scan"
        case .trackingDisabled: "token_tracking_disabled"
        case .companionUnavailable: "token_companion_unavailable"
        }
    }
    public var errorDescription: String? { code }
}

public struct TokenHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public init(statusCode: Int, data: Data) { self.statusCode = statusCode; self.data = data }
}

public protocol TokenHTTPTransport: Sendable {
    func get(_ url: URL) async throws -> TokenHTTPResponse
}

private final class TokenRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct TokenURLSessionTransport: TokenHTTPTransport {
    public let maximumResponseBytes: Int
    /// The companion's per-launch token, sent as a bearer credential.
    public let bearerToken: String?
    public init(maximumResponseBytes: Int = 8 * 1024 * 1024, bearerToken: String? = nil) {
        self.maximumResponseBytes = maximumResponseBytes; self.bearerToken = bearerToken
    }
    public func get(_ url: URL) async throws -> TokenHTTPResponse {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5; config.timeoutIntervalForResource = 10
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: TokenRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearerToken { request.setValue("Bearer " + bearerToken, forHTTPHeaderField: "Authorization") }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw TokenUsageError.invalidResponse }
        guard response.expectedContentLength <= Int64(maximumResponseBytes) else { throw TokenUsageError.boundsExceeded }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else { throw TokenUsageError.boundsExceeded }
            data.append(byte)
        }
        return TokenHTTPResponse(statusCode: response.statusCode, data: data)
    }
}

/// Reads the pinned metrics-only loopback API. No mutation or conversation endpoint is used.
public struct TokenUsageProvider: Sendable {
    public let endpoint: URL
    private let transport: any TokenHTTPTransport
    private let pageSize: Int
    private let maximumRows: Int
    private let maximumHistoryProjects: Int
    public init(endpoint: URL, transport: any TokenHTTPTransport = TokenURLSessionTransport(),
                pageSize: Int = 200, maximumRows: Int = 10_000, maximumHistoryProjects: Int = 50) throws {
        guard let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              components.scheme == "http", components.host == "127.0.0.1",
              let port = components.port, (1...65535).contains(port),
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, ["", "/"].contains(components.path),
              (1...500).contains(pageSize), (1...100_000).contains(maximumRows),
              (0...500).contains(maximumHistoryProjects) else { throw TokenUsageError.invalidEndpoint }
        self.endpoint = endpoint; self.transport = transport; self.pageSize = pageSize
        self.maximumRows = maximumRows; self.maximumHistoryProjects = maximumHistoryProjects
    }

    /// Failed refreshes retain previous counters and mark them stale instead of replacing them with zeros.
    public func refresh(previous: TokenUsageSnapshot? = nil, now: Date = Date()) async throws -> TokenUsageSnapshot {
        do { return try await loadSnapshot(now: now).reconcilingPreviousScan(previous) }
        catch {
            guard var previous else { throw error }
            previous.health.isStale = true; previous.health.isPartial = true
            previous.health.status = "unavailable"
            previous.health.errorCode = (error as? TokenUsageError)?.code ?? "token_transport_unavailable"
            return previous
        }
    }

    public func loadSnapshot(now: Date = Date()) async throws -> TokenUsageSnapshot {
        let first: WireHealth = try await request("/api/v1/health")
        try validate(first)
        guard let scan = first.scan else { throw TokenUsageError.noScan }
        // More rows than the app keeps is a partial view, never a failure that
        // would leave every later refresh failing too.
        var rowsTruncated = false
        let projectPage = try await pages("/api/v1/projects", query: ["provider": "all"], scanID: scan.id)
        let projectRows = projectPage.rows; rowsTruncated = rowsTruncated || projectPage.truncated
        var entityRows: [WireRow] = []
        for provider in ["codex", "claude"] {
            let page = try await pages("/api/v1/entities", query: ["provider": provider, "group_by": "thread"], scanID: scan.id)
            guard page.rows.allSatisfy({ $0.provider == provider }) else { throw TokenUsageError.invalidResponse }
            entityRows += page.rows; rowsTruncated = rowsTruncated || page.truncated
            if entityRows.count > maximumRows {
                entityRows = Array(entityRows.prefix(maximumRows)); rowsTruncated = true
            }
        }
        let runPage = try await pages("/api/v1/agent-loop/runs", query: ["provider": "all"], scanID: scan.id)
        let runRows = runPage.rows; rowsTruncated = rowsTruncated || runPage.truncated
        var histories: [String: [TokenHistoryPoint]] = [:]
        var historyPartial = projectRows.count > maximumHistoryProjects
        for row in projectRows.prefix(maximumHistoryProjects) {
            let key = try boundedID(row.projectID ?? row.entityKey)
            let history: WireHistory = try await request("/api/v1/history", query: ["provider": "all", "group_by": "project",
                                                                                 "entity_key": key, "range": "30d"])
            guard history.scanID == scan.id, history.points.count <= 5_000 else { throw TokenUsageError.incoherentScan }
            historyPartial = historyPartial || history.truncated
            histories[key] = try history.points.map { point in
                guard let date = Self.date(point.observedAt) else { throw TokenUsageError.invalidResponse }
                return TokenHistoryPoint(observedAt: date, counters: point.counters,
                                         deltaTokens: point.deltaTokens, isStale: point.stale)
            }
        }
        let last: WireHealth = try await request("/api/v1/health")
        try validate(last)
        guard first.scan?.id == last.scan?.id else { throw TokenUsageError.incoherentScan }
        let providers = last.providers.map { TokenProviderHealth(provider: $0.provider, status: $0.status,
                                                                  observedAt: Self.date($0.observedAt)) }
        let scanDate = Self.date(scan.observedAt)
        let stale = scanDate.map { now.timeIntervalSince($0) > 120 || $0.timeIntervalSince(now) > 60 } ?? true
        let partial = scan.status != "ok" || last.collectorError != nil ||
                      providers.count != 2 || providers.contains { $0.status != "available" } || historyPartial
                      || rowsTruncated
        let projects = try projectRows.map { row in
            TokenUsageProject(projectKey: try boundedID(row.projectID ?? row.entityKey), projectRoot: try path(row.projectRoot),
                              counters: row.counters, threadCount: row.threadCount ?? 0, taskCount: row.taskCount ?? 0,
                              usageStatus: row.usageStatus ?? "unknown")
        }
        let entities = try entityRows.map { row in
            TokenUsageEntity(entityKey: try boundedID(row.entityKey), provider: row.provider ?? "unknown",
                             sessionID: try optionalID(row.sessionID), threadID: try optionalID(row.threadID),
                             taskID: try optionalID(row.taskID), projectKey: try optionalID(row.projectID),
                             workspacePath: try path(row.cwd), projectRoot: try path(row.projectRoot), counters: row.counters,
                             usageStatus: row.usageStatus ?? "unknown", monitorState: row.monitorState ?? "unknown",
                             isStale: row.stale ?? false, observedAt: Self.date(row.observedAt))
        }
        let runs = try runRows.map { row in
            AgentLoopTokenUsage(runID: try boundedID(row.runID), projectKey: try boundedID(row.projectID),
                                counters: row.counters, status: row.runStatus ?? "unknown",
                                telemetryStatus: row.telemetryStatus ?? "unknown")
        }
        return TokenUsageSnapshot(scanID: scan.id, capturedAt: now,
                                  health: TokenUsageHealth(status: scan.status, providers: providers, isStale: stale,
                                                           isPartial: partial || entities.contains { $0.usageStatus != "ok" || $0.isStale }),
                                  projects: projects, entities: entities, history: histories,
                                  agentLoopRuns: runs, historyIsPartial: historyPartial)
    }

    private func validate(_ health: WireHealth) throws {
        guard health.apiVersion == TokenCompanionPin.apiVersion,
              health.productVersion == TokenCompanionPin.productVersion, health.metricsOnly else {
            throw TokenUsageError.unsupportedVersion
        }
        guard !health.scanning else { throw TokenUsageError.incoherentScan }
        guard health.scan?.id ?? 0 > 0 else { throw TokenUsageError.noScan }
        guard health.providers.allSatisfy({ ["codex", "claude"].contains($0.provider) }) else { throw TokenUsageError.invalidResponse }
    }

    /// Reads every page of one coherent scan, up to `maximumRows`; a larger
    /// total returns the first `maximumRows` rows marked as truncated.
    private func pages(_ path: String, query: [String: String], scanID: Int64) async throws -> (rows: [WireRow], truncated: Bool) {
        var result: [WireRow] = []; var expectedTotal: Int?
        while true {
            var parameters = query
            parameters["offset"] = String(result.count); parameters["limit"] = String(pageSize)
            let page: WirePage = try await request(path, query: parameters)
            guard page.scanID == scanID else { throw TokenUsageError.incoherentScan }
            guard page.offset == result.count, page.limit == pageSize, page.count == page.rows.count,
                  page.rows.count <= pageSize, page.total >= result.count + page.rows.count
            else { throw TokenUsageError.incompletePagination }
            if let expectedTotal, page.total != expectedTotal { throw TokenUsageError.incoherentScan }
            expectedTotal = page.total
            guard page.rows.allSatisfy({ $0.scanID == nil || $0.scanID == scanID }) else { throw TokenUsageError.incoherentScan }
            result += page.rows
            if result.count == page.total { return (result, false) }
            if result.count >= maximumRows { return (Array(result.prefix(maximumRows)), true) }
            guard !page.rows.isEmpty else { throw TokenUsageError.incompletePagination }
        }
    }

    private func request<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.path = path
        components.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        guard let url = components.url else { throw TokenUsageError.invalidEndpoint }
        let response = try await transport.get(url)
        guard response.statusCode == 200 else { throw TokenUsageError.httpFailure }
        guard response.data.count <= 8 * 1024 * 1024 else { throw TokenUsageError.boundsExceeded }
        do { return try JSONDecoder().decode(T.self, from: response.data) }
        catch { throw TokenUsageError.invalidResponse }
    }

    private func boundedID(_ value: String?) throws -> String {
        guard let value, !value.isEmpty, value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw TokenUsageError.invalidResponse
        }
        return value
    }
    private func optionalID(_ value: String?) throws -> String? {
        guard let value, !value.isEmpty else { return nil }; return try boundedID(value)
    }
    private func path(_ value: String?) throws -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard value.hasPrefix("/"), value.utf8.count <= 4_096,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw TokenUsageError.invalidResponse
        }
        return TokenUsageSnapshot.canonicalPath(value)
    }
    static func date(_ value: String?) -> Date? {
        guard let value, value.utf8.count <= 64 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]; return formatter.date(from: value)
    }
}

private struct WireScan: Decodable { let id: Int64; let status: String; let observedAt: String?
    enum CodingKeys: String, CodingKey { case id, status; case observedAt = "observed_at" } }
private struct WireProvider: Decodable { let provider: String; let status: String; let observedAt: String?
    enum CodingKeys: String, CodingKey { case provider, status; case observedAt = "observed_at" } }
private struct WireHealth: Decodable {
    let apiVersion: String; let productVersion: String; let metricsOnly: Bool; let scanning: Bool
    let collectorError: String?; let scan: WireScan?; let providers: [WireProvider]
    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version", productVersion = "product_version", metricsOnly = "metrics_only"
        case collectorError = "collector_error", scanning, scan, providers
    }
}
private struct WirePage: Decodable {
    let scanID: Int64; let rows: [WireRow]; let count: Int; let total: Int; let limit: Int; let offset: Int
    enum CodingKeys: String, CodingKey { case scanID = "scan_id", rows, count, total, limit, offset }
}
private struct WireHistory: Decodable {
    let scanID: Int64; let points: [WirePoint]; let truncated: Bool
    enum CodingKeys: String, CodingKey { case scanID = "scan_id", points, truncated }
}
private struct WirePoint: Decodable {
    let observedAt: String; let counters: TokenCounters; let deltaTokens: Int64?; let stale: Bool
    enum CodingKeys: String, CodingKey { case observedAt = "observed_at", deltaTokens = "delta_tokens", stale }
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observedAt = try container.decode(String.self, forKey: .observedAt)
        deltaTokens = try container.decodeIfPresent(Int64.self, forKey: .deltaTokens)
        stale = try container.decode(Bool.self, forKey: .stale)
        counters = try TokenCounters(from: decoder)
    }
}
private struct WireRow: Decodable {
    let entityKey: String?; let provider: String?; let sessionID: String?; let threadID: String?; let taskID: String?
    let projectID: String?; let cwd: String?; let projectRoot: String?; let observedAt: String?; let scanID: Int64?
    let usageStatus: String?; let monitorState: String?; let stale: Bool?; let threadCount: Int?; let taskCount: Int?
    let runID: String?; let runStatus: String?; let telemetryStatus: String?; let counters: TokenCounters
    enum CodingKeys: String, CodingKey {
        case entityKey = "entity_key", provider, sessionID = "session_id", threadID = "thread_id", taskID = "task_id"
        case projectID = "project_id", cwd, projectRoot = "project_root", observedAt = "observed_at", scanID = "scan_id"
        case usageStatus = "usage_status", monitorState = "monitor_state", stale
        case threadCount = "thread_count", taskCount = "task_count", runID = "run_id", runStatus = "run_status"
        case telemetryStatus = "telemetry_status"
    }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entityKey = try c.decodeIfPresent(String.self, forKey: .entityKey); provider = try c.decodeIfPresent(String.self, forKey: .provider)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID); threadID = try c.decodeIfPresent(String.self, forKey: .threadID)
        taskID = try c.decodeIfPresent(String.self, forKey: .taskID); projectID = try c.decodeIfPresent(String.self, forKey: .projectID)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd); projectRoot = try c.decodeIfPresent(String.self, forKey: .projectRoot)
        observedAt = try c.decodeIfPresent(String.self, forKey: .observedAt); scanID = try c.decodeIfPresent(Int64.self, forKey: .scanID)
        usageStatus = try c.decodeIfPresent(String.self, forKey: .usageStatus); monitorState = try c.decodeIfPresent(String.self, forKey: .monitorState)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale); threadCount = try c.decodeIfPresent(Int.self, forKey: .threadCount)
        taskCount = try c.decodeIfPresent(Int.self, forKey: .taskCount); runID = try c.decodeIfPresent(String.self, forKey: .runID)
        runStatus = try c.decodeIfPresent(String.self, forKey: .runStatus); telemetryStatus = try c.decodeIfPresent(String.self, forKey: .telemetryStatus)
        counters = try TokenCounters(from: decoder)
    }
}
