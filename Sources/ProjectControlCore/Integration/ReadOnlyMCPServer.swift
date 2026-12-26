import Foundation

public actor ReadOnlyMCPServer {
    /// MCP revisions this tools-only server implements, newest first. Every
    /// listed revision accepts the same initialize, ping, tools/list, and
    /// tools/call exchange; the newer revisions only add optional features.
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// The newest supported revision, offered when a client requests one this
    /// server does not implement.
    public static let protocolVersion = supportedProtocolVersions[0]
    /// Reported as serverInfo.version; matches the app's CFBundleShortVersionString.
    public static let serverVersion = "0.2.0"
    public static let maximumPageSize = 100
    public static let maximumEvidencePageSize = 50
    public static let maximumPaginationOffset = 1_000_000
    public static let maximumRequestBytes = 1_048_576

    private let snapshotProvider: any SnapshotProviding
    private let requestByteLimit: Int
    /// Process-lifetime keying keeps IDs stable for one MCP session while
    /// preventing a crafted snapshot from forwarding a native UUID verbatim.
    private let privacyPolicy = AgentSnapshotPrivacyPolicy()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var lifecycle: Lifecycle = .awaitingInitialize

    public init(snapshotProvider: any SnapshotProviding) {
        self.snapshotProvider = snapshotProvider
        requestByteLimit = Self.maximumRequestBytes
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    init(
        snapshotProvider: any SnapshotProviding,
        maximumRequestBytes: Int
    ) {
        precondition(maximumRequestBytes > 0, "maximumRequestBytes must be positive")
        self.snapshotProvider = snapshotProvider
        requestByteLimit = maximumRequestBytes
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    public func run() {
        run(input: .standardInput, output: .standardOutput)
    }

    func run(input: FileHandle, output: FileHandle) {
        var reader = BoundedLineReader(
            input: input,
            maximumLineBytes: requestByteLimit
        )

        do {
            while let item = try reader.next() {
                let response: JSONRPCResponse?
                switch item {
                case let .line(data):
                    guard !data.isEmpty else {
                        continue
                    }
                    response = handle(data)
                case .oversized:
                    response = .error(
                        id: nil,
                        code: -32600,
                        message: "Invalid Request: request exceeds \(requestByteLimit) bytes"
                    )
                }

                if let response {
                    try write(response, to: output)
                }
            }
        } catch {
            try? write(
                .error(id: nil, code: -32603, message: "Internal error"),
                to: output
            )
        }
    }

    public func handle(_ data: Data) -> JSONRPCResponse? {
        guard data.count <= requestByteLimit else {
            return .error(
                id: nil,
                code: -32600,
                message: "Invalid Request: request exceeds \(requestByteLimit) bytes"
            )
        }

        let request: JSONRPCRequest
        do {
            request = try decoder.decode(JSONRPCRequest.self, from: data)
        } catch {
            return .error(id: nil, code: -32700, message: "Parse error")
        }

        guard request.jsonrpc == "2.0" else {
            return .error(id: request.id, code: -32600, message: "Invalid Request")
        }

        if request.method == "notifications/initialized" {
            guard request.id == nil else {
                return .error(id: request.id, code: -32600, message: "Invalid Request")
            }
            if lifecycle == .awaitingInitialized {
                lifecycle = .ready
            }
            return nil
        }

        if request.id == nil {
            return nil
        }

        switch request.method {
        case "initialize":
            return initialize(request)
        case "ping":
            return .success(id: request.id, result: .object([:]))
        case "tools/list":
            guard lifecycle == .ready else {
                return notInitialized(id: request.id)
            }
            return .success(
                id: request.id,
                result: .object([
                    "tools": .array(Self.toolDefinitions)
                ])
            )
        case "tools/call":
            guard lifecycle == .ready else {
                return notInitialized(id: request.id)
            }
            return handleToolCall(request)
        default:
            return .error(id: request.id, code: -32601, message: "Method not found")
        }
    }

    private func initialize(_ request: JSONRPCRequest) -> JSONRPCResponse {
        guard lifecycle == .awaitingInitialize else {
            return .error(id: request.id, code: -32600, message: "Invalid Request")
        }
        guard case let .object(parameters)? = request.params,
              case let .string(requestedVersion)? = parameters["protocolVersion"],
              !requestedVersion.isEmpty else {
            return .error(
                id: request.id,
                code: -32602,
                message: "Invalid params: protocolVersion is required"
            )
        }

        lifecycle = .awaitingInitialized
        return .success(
            id: request.id,
            result: .object([
                "protocolVersion": .string(Self.negotiatedProtocolVersion(for: requestedVersion)),
                "capabilities": .object([
                    "tools": .object([:])
                ]),
                "serverInfo": .object([
                    "name": .string("project-control"),
                    "version": .string(Self.serverVersion)
                ])
            ])
        )
    }

    /// MCP lifecycle negotiation: echo a requested revision this server
    /// supports; otherwise answer with the newest supported revision and let
    /// the client decide whether to disconnect. The requested value is never
    /// echoed unless it is one of the fixed supported strings.
    static func negotiatedProtocolVersion(for requestedVersion: String) -> String {
        supportedProtocolVersions.contains(requestedVersion)
            ? requestedVersion
            : protocolVersion
    }

    private func handleToolCall(_ request: JSONRPCRequest) -> JSONRPCResponse {
        guard case let .object(parameters)? = request.params,
              case let .string(name)? = parameters["name"] else {
            return .error(id: request.id, code: -32602, message: "Invalid tool call")
        }

        let arguments: [String: JSONValue]
        if parameters["arguments"] == nil {
            arguments = [:]
        } else if case let .object(value)? = parameters["arguments"] {
            arguments = value
        } else {
            return .error(id: request.id, code: -32602, message: "Invalid tool arguments")
        }

        do {
            let snapshot = try privacyPolicy.project(snapshotProvider.load())
            let payload: JSONValue

            switch name {
            case "project_control_list_projects":
                payload = try listProjects(snapshot: snapshot, arguments: arguments)
            case "project_control_get_project":
                payload = try getProject(snapshot: snapshot, arguments: arguments)
            case "project_control_list_attention":
                payload = try listAttention(snapshot: snapshot, arguments: arguments)
            case "project_control_get_evidence":
                payload = try getEvidence(snapshot: snapshot, arguments: arguments)
            default:
                return toolError(id: request.id, message: "Unknown read-only tool")
            }

            let payloadData = try encoder.encode(payload)
            let text = String(decoding: payloadData, as: UTF8.self)
            return .success(
                id: request.id,
                result: .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(text)
                        ])
                    ]),
                    "isError": .bool(false)
                ])
            )
        } catch {
            return toolError(id: request.id, message: sanitizedMessage(for: error))
        }
    }

    private func listProjects(
        snapshot: AgentSnapshot,
        arguments: [String: JSONValue]
    ) throws -> JSONValue {
        try validateArgumentKeys(arguments, allowed: ["offset", "limit"])
        let page = try Pagination(
            arguments: arguments,
            maximumPageSize: Self.maximumPageSize,
            maximumOffset: Self.maximumPaginationOffset
        )
        let sorted = snapshot.projects.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let slice = Array(sorted.dropFirst(page.offset).prefix(page.limit))

        return envelope(
            snapshot: snapshot,
            items: .array(slice.map(projectJSON)),
            nextOffset: page.nextOffset(total: sorted.count)
        )
    }

    private func getProject(
        snapshot: AgentSnapshot,
        arguments: [String: JSONValue]
    ) throws -> JSONValue {
        try validateArgumentKeys(arguments, allowed: ["project_id"])
        guard case let .string(rawID)? = arguments["project_id"],
              let id = UUID(uuidString: rawID),
              let project = snapshot.projects.first(where: { $0.id == id }) else {
            throw MCPServiceError.invalidArguments("A valid project_id is required")
        }

        return envelope(
            snapshot: snapshot,
            items: .array([projectJSON(project)]),
            nextOffset: nil
        )
    }

    private func listAttention(
        snapshot: AgentSnapshot,
        arguments: [String: JSONValue]
    ) throws -> JSONValue {
        try validateArgumentKeys(arguments, allowed: ["offset", "limit", "priority"])
        let page = try Pagination(
            arguments: arguments,
            maximumPageSize: Self.maximumPageSize,
            maximumOffset: Self.maximumPaginationOffset
        )
        let priority: String?
        if arguments["priority"] == nil {
            priority = nil
        } else if case let .string(value)? = arguments["priority"],
                  ["p1", "p2", "p3"].contains(value) {
            priority = value
        } else {
            throw MCPServiceError.invalidArguments(
                "priority must be one of p1, p2, or p3"
            )
        }

        let filtered = snapshot.attention
            .filter { priority == nil || $0.priority == priority }
            .sorted { $0.observedAt > $1.observedAt }
        let slice = Array(filtered.dropFirst(page.offset).prefix(page.limit))

        return envelope(
            snapshot: snapshot,
            items: .array(slice.map(attentionJSON)),
            nextOffset: page.nextOffset(total: filtered.count)
        )
    }

    private func getEvidence(
        snapshot: AgentSnapshot,
        arguments: [String: JSONValue]
    ) throws -> JSONValue {
        try validateArgumentKeys(
            arguments,
            allowed: ["project_id", "offset", "limit"]
        )
        guard case let .string(rawID)? = arguments["project_id"],
              let projectID = UUID(uuidString: rawID) else {
            throw MCPServiceError.invalidArguments("A valid project_id is required")
        }

        let page = try Pagination(
            arguments: arguments,
            maximumPageSize: Self.maximumEvidencePageSize,
            maximumOffset: Self.maximumPaginationOffset
        )
        let filtered = snapshot.evidence
            .filter { $0.projectID == projectID }
            .sorted { $0.observedAt > $1.observedAt }
        let slice = Array(filtered.dropFirst(page.offset).prefix(page.limit))

        return envelope(
            snapshot: snapshot,
            items: .array(slice.map(evidenceJSON)),
            nextOffset: page.nextOffset(total: filtered.count)
        )
    }

    private func envelope(
        snapshot: AgentSnapshot,
        items: JSONValue,
        nextOffset: Int?
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "schemaVersion": .string(snapshot.schemaVersion),
            "snapshotID": .string(snapshot.snapshotID.uuidString),
            "generatedAt": .string(ISO8601DateFormatter().string(from: snapshot.generatedAt)),
            "coverage": .object([
                "state": .string(snapshot.coverage.state),
                "completedSources": .number(Double(snapshot.coverage.completedSources)),
                "totalSources": .number(Double(snapshot.coverage.totalSources)),
                "warnings": .array(snapshot.coverage.warnings.map(JSONValue.string))
            ]),
            "items": items
        ]
        if let nextOffset {
            object["nextOffset"] = .number(Double(nextOffset))
        }
        return .object(object)
    }

    private func projectJSON(_ project: AgentProject) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(project.id.uuidString),
            "displayName": .string(project.displayName),
            "activity": .string(project.activity),
            "deliveryStage": .string(project.deliveryStage),
            "gateStatus": .string(project.gateStatus),
            "evidenceCurrent": .bool(project.evidenceCurrent),
            "observedAt": .string(ISO8601DateFormatter().string(from: project.observedAt))
        ]
        if let nextAction = project.nextAction {
            object["nextAction"] = .string(nextAction)
        }
        return .object(object)
    }

    private func attentionJSON(_ item: AgentAttention) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(item.id.uuidString),
            "priority": .string(item.priority),
            "ruleID": .string(item.ruleID),
            "title": .string(item.title),
            "explanation": .string(item.explanation),
            "observedAt": .string(ISO8601DateFormatter().string(from: item.observedAt))
        ]
        if let projectID = item.projectID {
            object["projectID"] = .string(projectID.uuidString)
        }
        return .object(object)
    }

    private func evidenceJSON(_ item: AgentEvidence) -> JSONValue {
        let object: [String: JSONValue] = [
            "id": .string(item.id.uuidString),
            "projectID": .string(item.projectID.uuidString),
            "kind": .string(item.kind),
            "outcome": .string(item.outcome),
            "trust": .string(item.trust),
            "isCurrent": .bool(item.isCurrent),
            "observedAt": .string(ISO8601DateFormatter().string(from: item.observedAt))
        ]
        return .object(object)
    }

    private func toolError(id: JSONValue?, message: String) -> JSONRPCResponse {
        .success(
            id: id,
            result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(message)
                    ])
                ]),
                "isError": .bool(true)
            ])
        )
    }

    private func validateArgumentKeys(
        _ arguments: [String: JSONValue],
        allowed: Set<String>
    ) throws {
        let unknown = Set(arguments.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else {
            throw MCPServiceError.invalidArguments(
                "Unknown tool argument\(unknown.count == 1 ? "" : "s"): \(unknown.joined(separator: ", "))"
            )
        }
    }

    private func notInitialized(id: JSONValue?) -> JSONRPCResponse {
        .error(id: id, code: -32002, message: "Server not initialized")
    }

    private func write(_ response: JSONRPCResponse, to output: FileHandle) throws {
        var encoded = try encoder.encode(response)
        encoded.append(0x0A)
        try output.write(contentsOf: encoded)
    }

    private func sanitizedMessage(for error: Error) -> String {
        if let error = error as? SnapshotStoreError {
            return error.localizedDescription
        }
        if let error = error as? MCPServiceError {
            return error.localizedDescription
        }
        return "The read-only Project Control request failed."
    }

    private static let toolDefinitions: [JSONValue] = [
        tool(
            name: "project_control_list_projects",
            description: "List redacted Project Control portfolio summaries.",
            properties: paginationProperties(maximumPageSize: maximumPageSize)
        ),
        tool(
            name: "project_control_get_project",
            description: "Get one redacted project truth summary by opaque project ID.",
            properties: [
                "project_id": .object([
                    "type": .string("string"),
                    "description": .string("Opaque Project Control project UUID.")
                ])
            ],
            required: ["project_id"]
        ),
        tool(
            name: "project_control_list_attention",
            description: "List explainable portfolio attention items.",
            properties: paginationProperties(maximumPageSize: maximumPageSize).merging([
                "priority": .object([
                    "type": .string("string"),
                    "enum": .array(["p1", "p2", "p3"].map(JSONValue.string))
                ])
            ]) { _, new in new }
        ),
        tool(
            name: "project_control_get_evidence",
            description: "List redacted evidence for one project.",
            properties: paginationProperties(maximumPageSize: maximumEvidencePageSize).merging([
                "project_id": .object([
                    "type": .string("string"),
                    "description": .string("Opaque Project Control project UUID.")
                ])
            ]) { _, new in new },
            required: ["project_id"]
        )
    ]

    private static func paginationProperties(
        maximumPageSize: Int
    ) -> [String: JSONValue] {
        [
            "offset": .object([
                "type": .string("integer"),
                "minimum": .number(0),
                "maximum": .number(Double(maximumPaginationOffset))
            ]),
            "limit": .object([
                "type": .string("integer"),
                "minimum": .number(1),
                "maximum": .number(Double(maximumPageSize))
            ])
        ]
    }

    private static func tool(
        name: String,
        description: String,
        properties: [String: JSONValue],
        required: [String] = []
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "additionalProperties": .bool(false),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(JSONValue.string))
        }
        return .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object(schema),
            "annotations": .object([
                "readOnlyHint": .bool(true),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(true),
                "openWorldHint": .bool(false)
            ])
        ])
    }
}

private enum Lifecycle {
    case awaitingInitialize
    case awaitingInitialized
    case ready
}

private enum BoundedLine {
    case line(Data)
    case oversized
}

private struct BoundedLineReader {
    private static let readChunkBytes = 64 * 1_024

    private let input: FileHandle
    private let maximumLineBytes: Int
    private var chunk = Data()
    private var cursor = 0
    private var lineBuffer = Data()
    private var reachedEnd = false
    private var discardingOversizedLine = false

    init(input: FileHandle, maximumLineBytes: Int) {
        self.input = input
        self.maximumLineBytes = maximumLineBytes
        lineBuffer.reserveCapacity(min(maximumLineBytes, Self.readChunkBytes))
    }

    mutating func next() throws -> BoundedLine? {
        while true {
            if cursor < chunk.endIndex {
                if let newline = chunk[cursor...].firstIndex(of: 0x0A) {
                    let segment = chunk[cursor..<newline]
                    cursor = chunk.index(after: newline)

                    if discardingOversizedLine {
                        discardingOversizedLine = false
                        lineBuffer.removeAll(keepingCapacity: true)
                        return .oversized
                    }

                    guard segment.count <= maximumLineBytes - lineBuffer.count else {
                        lineBuffer.removeAll(keepingCapacity: true)
                        return .oversized
                    }
                    lineBuffer.append(contentsOf: segment)
                    let completed = lineBuffer
                    lineBuffer.removeAll(keepingCapacity: true)
                    return .line(completed)
                }

                let segment = chunk[cursor...]
                cursor = chunk.endIndex
                if !discardingOversizedLine {
                    if segment.count <= maximumLineBytes - lineBuffer.count {
                        lineBuffer.append(contentsOf: segment)
                    } else {
                        discardingOversizedLine = true
                        lineBuffer.removeAll(keepingCapacity: true)
                    }
                }
                continue
            }

            if reachedEnd {
                if discardingOversizedLine {
                    discardingOversizedLine = false
                    return .oversized
                }
                guard !lineBuffer.isEmpty else {
                    return nil
                }
                let completed = lineBuffer
                lineBuffer.removeAll(keepingCapacity: true)
                return .line(completed)
            }

            chunk = try input.read(upToCount: Self.readChunkBytes) ?? Data()
            cursor = chunk.startIndex
            reachedEnd = chunk.isEmpty
        }
    }
}

public struct JSONRPCRequest: Codable, Sendable, Equatable {
    public let jsonrpc: String
    public let id: JSONValue?
    public let method: String
    public let params: JSONValue?
}

public struct JSONRPCResponse: Codable, Sendable, Equatable {
    public let jsonrpc: String
    public let id: JSONValue?
    public let result: JSONValue?
    public let error: JSONRPCError?

    public static func success(id: JSONValue?, result: JSONValue) -> JSONRPCResponse {
        JSONRPCResponse(jsonrpc: "2.0", id: id, result: result, error: nil)
    }

    public static func error(
        id: JSONValue?,
        code: Int,
        message: String
    ) -> JSONRPCResponse {
        JSONRPCResponse(
            jsonrpc: "2.0",
            id: id,
            result: nil,
            error: JSONRPCError(code: code, message: message)
        )
    }
}

public struct JSONRPCError: Codable, Sendable, Equatable {
    public let code: Int
    public let message: String
}

public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

private struct Pagination {
    let offset: Int
    let limit: Int

    init(
        arguments: [String: JSONValue],
        maximumPageSize: Int,
        maximumOffset: Int
    ) throws {
        if arguments["offset"] == nil {
            offset = 0
        } else {
            offset = try Self.integer(
                named: "offset",
                in: arguments,
                minimum: 0,
                maximum: maximumOffset
            )
        }

        if arguments["limit"] == nil {
            limit = min(50, maximumPageSize)
        } else {
            limit = try Self.integer(
                named: "limit",
                in: arguments,
                minimum: 1,
                maximum: maximumPageSize
            )
        }
    }

    func nextOffset(total: Int) -> Int? {
        let candidate = offset + limit
        return candidate < total ? candidate : nil
    }

    private static func integer(
        named name: String,
        in arguments: [String: JSONValue],
        minimum: Int,
        maximum: Int
    ) throws -> Int {
        guard case let .number(raw)? = arguments[name],
              raw.isFinite,
              raw.rounded(.towardZero) == raw,
              raw >= Double(minimum),
              raw <= Double(maximum) else {
            throw MCPServiceError.invalidArguments(
                "\(name) must be an integer from \(minimum) through \(maximum)"
            )
        }
        return Int(raw)
    }
}

private enum MCPServiceError: Error, LocalizedError {
    case invalidArguments(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArguments(message):
            message
        }
    }
}
