import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Read-only MCP service")
struct ReadOnlyMCPServerTests {
    @Test("publishes exactly four read-only tools")
    func listsTools() async throws {
        let provider = InMemorySnapshotProvider(snapshot: .fixture)
        let server = ReadOnlyMCPServer(snapshotProvider: provider)
        await makeReady(server)
        let request = """
        {"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
        """

        let response = await server.handle(Data(request.utf8))
        guard case let .object(result)? = response?.result,
              case let .array(tools)? = result["tools"] else {
            Issue.record("Missing tools response")
            return
        }

        #expect(tools.count == 4)
        for tool in tools {
            guard case let .object(object) = tool,
                  case let .object(annotations)? = object["annotations"] else {
                Issue.record("Missing tool annotations")
                continue
            }
            #expect(annotations["readOnlyHint"] == .bool(true))
            #expect(annotations["destructiveHint"] == .bool(false))
        }
    }

    @Test("project output uses an opaque label and fixed next-action marker")
    func listsRedactedProjects() async throws {
        let provider = InMemorySnapshotProvider(snapshot: .fixture)
        let server = ReadOnlyMCPServer(snapshotProvider: provider)
        await makeReady(server)
        let request = """
        {"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"project_control_list_projects","arguments":{"limit":10}}}
        """

        let response = await server.handle(Data(request.utf8))
        let payload = try toolPayload(from: response)
        guard case let .array(items)? = payload["items"],
              case let .object(project)? = items.first,
              case let .string(label)? = project["displayName"],
              case let .string(projectID)? = project["id"] else {
            Issue.record("Missing project result")
            return
        }
        let text = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)

        #expect(label.hasPrefix("Project "))
        #expect(project["nextAction"] == .string(
            "Review the next action in Project Control."
        ))
        #expect(projectID != "00000000-0000-0000-0000-000000000002")
        #expect(!text.contains("Example"))
        #expect(!text.contains("Verify"))
        #expect(!text.contains("/Users/"))
        #expect(!text.contains("session_id"))
        #expect(!text.contains("resume"))
    }

    @Test("crafted provider text and native UUIDs cannot cross any MCP tool")
    func craftedProviderIsReprojectedForEveryTool() async throws {
        let rawProjectID = UUID(
            uuidString: "11111111-2222-3333-4444-555555555555"
        )!
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: .adversarialFixture)
        )
        await makeReady(server)

        let listProjects = try await callTool(
            server,
            id: 60,
            name: "project_control_list_projects",
            arguments: #"{"limit":10}"#
        )
        guard case let .array(projectItems)? = listProjects["items"],
              case let .object(project)? = projectItems.first,
              case let .string(projectID)? = project["id"] else {
            Issue.record("Missing sanitized project")
            return
        }
        #expect(projectID != rawProjectID.uuidString)
        #expect(project["displayName"] == .string("Project \(projectID.prefix(8))"))
        #expect(project["nextAction"] == .string(
            "Review the next action in Project Control."
        ))

        let getProject = try await callTool(
            server,
            id: 61,
            name: "project_control_get_project",
            arguments: #"{"project_id":"\#(projectID)"}"#
        )
        let attention = try await callTool(
            server,
            id: 62,
            name: "project_control_list_attention",
            arguments: #"{"limit":10}"#
        )
        let evidence = try await callTool(
            server,
            id: 63,
            name: "project_control_get_evidence",
            arguments: #"{"project_id":"\#(projectID)","limit":10}"#
        )

        guard case let .array(attentionItems)? = attention["items"],
              case let .object(attentionItem)? = attentionItems.first,
              case let .array(evidenceItems)? = evidence["items"],
              case let .object(evidenceItem)? = evidenceItems.first else {
            Issue.record("Missing sanitized attention or evidence")
            return
        }
        #expect(attentionItem["ruleID"] == .string("stale_evidence"))
        #expect(attentionItem["title"] == .string("Evidence is not current"))
        #expect(attentionItem["explanation"] == .string(
            "Review evidence freshness in Project Control."
        ))
        #expect(evidenceItem["outcome"] == .string(
            "Non-current test evidence is available."
        ))
        #expect(evidenceItem["reference"] == nil)

        for payload in [listProjects, getProject, attention, evidence] {
            let text = String(
                decoding: try JSONEncoder().encode(JSONValue.object(payload)),
                as: UTF8.self
            )
            for secret in adversarialSnapshotSecrets {
                #expect(!text.contains(secret))
            }
            #expect(!text.contains(rawProjectID.uuidString))
        }
    }

    @Test("unknown categorical values fail closed without echoing attacker text")
    func invalidCategoricalChannelsFailClosed() async throws {
        let secret = "PRIVATE_CATEGORY_/Users/alice/transcript"
        let variants: [AgentSnapshot] = [
            .crafted(coverageState: secret),
            .crafted(activity: secret),
            .crafted(deliveryStage: secret),
            .crafted(gateStatus: secret),
            .crafted(priority: secret),
            .crafted(ruleID: secret),
            .crafted(evidenceKind: secret),
            .crafted(evidenceTrust: secret),
            .crafted(schemaVersion: secret),
        ]

        for (index, snapshot) in variants.enumerated() {
            let server = ReadOnlyMCPServer(
                snapshotProvider: InMemorySnapshotProvider(snapshot: snapshot)
            )
            await makeReady(server)
            let request = """
            {"jsonrpc":"2.0","id":\(80 + index),"method":"tools/call","params":{"name":"project_control_list_projects","arguments":{}}}
            """
            let response = await server.handle(Data(request.utf8))
            #expect(isToolError(response))
            let text = String(
                decoding: try JSONEncoder().encode(response),
                as: UTF8.self
            )
            #expect(!text.contains(secret))
            #expect(text.contains("read-only Project Control request failed"))
        }
    }

    @Test("oversized custom-provider collections fail closed before pagination")
    func oversizedProviderCollectionFailsClosed() async throws {
        let projectID = UUID()
        let evidence = AgentEvidence(
            id: UUID(),
            projectID: projectID,
            kind: "test",
            outcome: "generic input",
            trust: "structured_artifact",
            isCurrent: true,
            observedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let snapshot = AgentSnapshot(
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 1,
                totalSources: 1
            ),
            projects: [.fixture(id: projectID, displayName: "Example")],
            attention: [],
            evidence: Array(
                repeating: evidence,
                count: AgentSnapshotPrivacyPolicy.maximumEvidenceItems + 1
            )
        )
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: snapshot)
        )
        await makeReady(server)

        let request = """
        {"jsonrpc":"2.0","id":79,"method":"tools/call","params":{"name":"project_control_list_projects","arguments":{}}}
        """
        let response = await server.handle(Data(request.utf8))

        #expect(isToolError(response))
        let text = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        #expect(text.contains("read-only Project Control request failed"))
        #expect(!text.contains("generic input"))
    }

    @Test("invalid pagination and unknown arguments are rejected at runtime")
    func invalidToolArgumentsAreRejected() async throws {
        let provider = InMemorySnapshotProvider(snapshot: .fixture)
        let server = ReadOnlyMCPServer(snapshotProvider: provider)
        await makeReady(server)
        let invalidArguments = [
            #"{"offset":1.5}"#,
            #"{"offset":-1}"#,
            #"{"offset":1000001}"#,
            #"{"offset":1e100}"#,
            #"{"limit":0}"#,
            #"{"limit":101}"#,
            #"{"limit":"10"}"#,
            #"{"unexpected":true}"#,
        ]

        for (index, arguments) in invalidArguments.enumerated() {
            let request = """
            {"jsonrpc":"2.0","id":\(index + 10),"method":"tools/call","params":{"name":"project_control_list_projects","arguments":\(arguments)}}
            """
            let response = await server.handle(Data(request.utf8))
            #expect(isToolError(response))
        }

        let invalidPriority = """
        {"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"project_control_list_attention","arguments":{"priority":"urgent"}}}
        """
        let priorityResponse = await server.handle(Data(invalidPriority.utf8))
        #expect(isToolError(priorityResponse))
    }

    @Test("project pagination preserves sorted order and reports the next offset")
    func projectPagination() async throws {
        let snapshot = AgentSnapshot(
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 3,
                totalSources: 3
            ),
            projects: [
                .fixture(displayName: "Charlie"),
                .fixture(displayName: "Alpha"),
                .fixture(displayName: "Bravo"),
            ],
            attention: [],
            evidence: []
        )
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: snapshot)
        )
        await makeReady(server)

        let fullPayload = try await callTool(
            server,
            id: 39,
            name: "project_control_list_projects",
            arguments: #"{"offset":0,"limit":3}"#
        )
        guard case let .array(fullItems)? = fullPayload["items"] else {
            Issue.record("Missing full project page")
            return
        }
        let sortedLabels = fullItems.compactMap { item -> String? in
            guard case let .object(project) = item,
                  case let .string(label)? = project["displayName"] else {
                return nil
            }
            return label
        }
        #expect(sortedLabels.count == 3)

        let firstRequest = """
        {"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"project_control_list_projects","arguments":{"offset":1,"limit":1}}}
        """
        let firstPayload = try toolPayload(
            from: await server.handle(Data(firstRequest.utf8))
        )
        guard case let .array(firstItems)? = firstPayload["items"],
              case let .object(firstProject)? = firstItems.first else {
            Issue.record("Missing first project page")
            return
        }
        #expect(firstItems.count == 1)
        #expect(firstProject["displayName"] == .string(sortedLabels[1]))
        #expect(firstPayload["nextOffset"] == .number(2))

        let lastRequest = """
        {"jsonrpc":"2.0","id":41,"method":"tools/call","params":{"name":"project_control_list_projects","arguments":{"offset":2,"limit":1}}}
        """
        let lastPayload = try toolPayload(
            from: await server.handle(Data(lastRequest.utf8))
        )
        guard case let .array(lastItems)? = lastPayload["items"],
              case let .object(lastProject)? = lastItems.first else {
            Issue.record("Missing final project page")
            return
        }
        #expect(lastItems.count == 1)
        #expect(lastProject["displayName"] == .string(sortedLabels[2]))
        #expect(lastPayload["nextOffset"] == nil)
    }

    @Test("evidence pagination enforces its maximum and preserves newest-first order")
    func evidencePagination() async throws {
        let projectID = UUID()
        let evidence = (0...50).map { index in
            AgentEvidence(
                id: UUID(),
                projectID: projectID,
                kind: "test",
                outcome: "evidence-\(index)",
                trust: "structured_artifact",
                isCurrent: true,
                observedAt: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        let snapshot = AgentSnapshot(
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 1,
                totalSources: 1
            ),
            projects: [.fixture(id: projectID, displayName: "Evidence Project")],
            attention: [],
            evidence: evidence
        )
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: snapshot)
        )
        await makeReady(server)

        let projectsPayload = try await callTool(
            server,
            id: 49,
            name: "project_control_list_projects",
            arguments: #"{"limit":1}"#
        )
        guard case let .array(projectItems)? = projectsPayload["items"],
              case let .object(project)? = projectItems.first,
              case let .string(agentProjectID)? = project["id"] else {
            Issue.record("Missing opaque project ID")
            return
        }
        #expect(agentProjectID != projectID.uuidString)

        let firstRequest = """
        {"jsonrpc":"2.0","id":50,"method":"tools/call","params":{"name":"project_control_get_evidence","arguments":{"project_id":"\(agentProjectID)","offset":0,"limit":50}}}
        """
        let firstPayload = try toolPayload(
            from: await server.handle(Data(firstRequest.utf8))
        )
        guard case let .array(firstItems)? = firstPayload["items"],
              case let .object(firstEvidence)? = firstItems.first,
              case let .object(lastEvidence)? = firstItems.last else {
            Issue.record("Missing first evidence page")
            return
        }
        #expect(firstItems.count == ReadOnlyMCPServer.maximumEvidencePageSize)
        #expect(firstEvidence["outcome"] == .string(
            "Current test evidence is available."
        ))
        #expect(lastEvidence["outcome"] == .string(
            "Current test evidence is available."
        ))
        #expect(firstEvidence["observedAt"] == .string("1970-01-01T00:00:50Z"))
        #expect(lastEvidence["observedAt"] == .string("1970-01-01T00:00:01Z"))
        #expect(firstPayload["nextOffset"] == .number(50))

        let lastRequest = """
        {"jsonrpc":"2.0","id":51,"method":"tools/call","params":{"name":"project_control_get_evidence","arguments":{"project_id":"\(agentProjectID)","offset":50,"limit":50}}}
        """
        let lastPayload = try toolPayload(
            from: await server.handle(Data(lastRequest.utf8))
        )
        guard case let .array(lastItems)? = lastPayload["items"],
              case let .object(lastPageEvidence)? = lastItems.first else {
            Issue.record("Missing final evidence page")
            return
        }
        #expect(lastItems.count == 1)
        #expect(lastPageEvidence["observedAt"] == .string("1970-01-01T00:00:00Z"))
        #expect(lastPayload["nextOffset"] == nil)

        let oversizedRequest = """
        {"jsonrpc":"2.0","id":52,"method":"tools/call","params":{"name":"project_control_get_evidence","arguments":{"project_id":"\(agentProjectID)","limit":51}}}
        """
        let oversizedResponse = await server.handle(Data(oversizedRequest.utf8))
        #expect(isToolError(oversizedResponse))
    }

    @Test("initialize version and initialized notification gate tool access")
    func lifecycleIsEnforced() async throws {
        let provider = InMemorySnapshotProvider(snapshot: .fixture)
        let server = ReadOnlyMCPServer(snapshotProvider: provider)
        let toolsRequest = """
        {"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
        """

        let beforeInitialize = await server.handle(Data(toolsRequest.utf8))
        #expect(beforeInitialize?.error?.code == -32002)

        let missingVersion = """
        {"jsonrpc":"2.0","id":2,"method":"initialize","params":{"capabilities":{}}}
        """
        let missingVersionResponse = await server.handle(Data(missingVersion.utf8))
        #expect(missingVersionResponse?.error?.code == -32602)

        let initializeResponse = await server.handle(Data(initializeRequest.utf8))
        #expect(initializeResponse?.error == nil)
        #expect(negotiatedVersion(initializeResponse) == "2025-03-26")

        let beforeNotification = await server.handle(Data(toolsRequest.utf8))
        #expect(beforeNotification?.error?.code == -32002)

        let notificationResponse = await server.handle(Data(initializedNotification.utf8))
        #expect(notificationResponse == nil)

        let afterNotification = await server.handle(Data(toolsRequest.utf8))
        #expect(afterNotification?.error == nil)
    }

    @Test(
        "initialize echoes every supported protocol revision",
        arguments: ReadOnlyMCPServer.supportedProtocolVersions
    )
    func supportedVersionsAreEchoed(version: String) async throws {
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: .fixture)
        )
        let response = await server.handle(Data(makeInitializeRequest(version: version).utf8))
        #expect(response?.error == nil)
        #expect(negotiatedVersion(response) == version)
        guard case let .object(result)? = response?.result,
              case let .object(info)? = result["serverInfo"] else {
            Issue.record("initialize returned no serverInfo"); return
        }
        #expect(info["version"] == .string(ReadOnlyMCPServer.serverVersion))
    }

    @Test("the MCP helper reports the app's release version")
    func serverVersionMatchesBundle() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/ProjectControl-Info.plist")
        let info = try #require(NSDictionary(contentsOf: plist))
        #expect(info["CFBundleShortVersionString"] as? String == ReadOnlyMCPServer.serverVersion)
    }

    @Test(
        "initialize answers unsupported older or newer revisions with the newest supported one",
        arguments: ["2024-11-05", "2099-01-01", "draft"]
    )
    func unsupportedVersionsNegotiateToLatest(version: String) async throws {
        let server = ReadOnlyMCPServer(
            snapshotProvider: InMemorySnapshotProvider(snapshot: .fixture)
        )
        let response = await server.handle(Data(makeInitializeRequest(version: version).utf8))
        #expect(response?.error == nil)
        #expect(negotiatedVersion(response) == ReadOnlyMCPServer.protocolVersion)
        #expect(ReadOnlyMCPServer.protocolVersion == ReadOnlyMCPServer.supportedProtocolVersions.first)

        // The negotiated session still follows the normal lifecycle.
        let notification = await server.handle(Data(initializedNotification.utf8))
        #expect(notification == nil)
        let tools = await server.handle(
            Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#.utf8)
        )
        #expect(tools?.error == nil)

        // A second initialize on the same connection is still rejected.
        let repeated = await server.handle(Data(makeInitializeRequest(version: version).utf8))
        #expect(repeated?.error?.code == -32600)
    }

    @Test("oversized input emits an error and framing resumes at the next request")
    func oversizedInputRecovers() async throws {
        let provider = InMemorySnapshotProvider(snapshot: .fixture)
        let server = ReadOnlyMCPServer(
            snapshotProvider: provider,
            maximumRequestBytes: 128
        )
        let oversized = String(repeating: "x", count: 70_000)
        let ping = #"{"jsonrpc":"2.0","id":3,"method":"ping","params":{}}"#
        let input = [
            initializeRequest,
            initializedNotification,
            oversized,
            ping,
        ].joined(separator: "\n") + "\n"

        let responses = try await run(
            server: server,
            input: Data(input.utf8)
        )

        #expect(responses.count == 3)
        #expect(responses[0].id == .number(1))
        #expect(responses[0].error == nil)
        #expect(responses[1].id == nil)
        #expect(responses[1].error?.code == -32600)
        #expect(responses[2].id == .number(3))
        #expect(responses[2].error == nil)
    }
}

private let initializeRequest = makeInitializeRequest(version: "2025-03-26")

private func makeInitializeRequest(version: String) -> String {
    """
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\(version)"}}
    """
}

private func negotiatedVersion(_ response: JSONRPCResponse?) -> String? {
    guard case let .object(result)? = response?.result,
          case let .string(version)? = result["protocolVersion"] else {
        return nil
    }
    return version
}

private let initializedNotification = """
{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}
"""

private func makeReady(_ server: ReadOnlyMCPServer) async {
    let initializeResponse = await server.handle(Data(initializeRequest.utf8))
    #expect(initializeResponse?.error == nil)
    let notificationResponse = await server.handle(Data(initializedNotification.utf8))
    #expect(notificationResponse == nil)
}

private func isToolError(_ response: JSONRPCResponse?) -> Bool {
    guard response?.error == nil,
          case let .object(result)? = response?.result else {
        return false
    }
    return result["isError"] == .bool(true)
}

private enum MCPTestError: Error {
    case invalidToolPayload
}

private func toolPayload(
    from response: JSONRPCResponse?
) throws -> [String: JSONValue] {
    guard response?.error == nil,
          case let .object(result)? = response?.result,
          result["isError"] == .bool(false),
          case let .array(content)? = result["content"],
          case let .object(block)? = content.first,
          case let .string(text)? = block["text"] else {
        throw MCPTestError.invalidToolPayload
    }

    let decoded = try JSONDecoder().decode(
        JSONValue.self,
        from: Data(text.utf8)
    )
    guard case let .object(payload) = decoded else {
        throw MCPTestError.invalidToolPayload
    }
    return payload
}

private func callTool(
    _ server: ReadOnlyMCPServer,
    id: Int,
    name: String,
    arguments: String
) async throws -> [String: JSONValue] {
    let request = """
    {"jsonrpc":"2.0","id":\(id),"method":"tools/call","params":{"name":"\(name)","arguments":\(arguments)}}
    """
    return try toolPayload(from: await server.handle(Data(request.utf8)))
}

private func run(
    server: ReadOnlyMCPServer,
    input: Data
) async throws -> [JSONRPCResponse] {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("project-control-mcp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )
    defer {
        try? FileManager.default.removeItem(at: directory)
    }

    let inputURL = directory.appendingPathComponent("input.jsonl")
    let outputURL = directory.appendingPathComponent("output.jsonl")
    try input.write(to: inputURL)
    #expect(FileManager.default.createFile(atPath: outputURL.path, contents: nil))

    let inputHandle = try FileHandle(forReadingFrom: inputURL)
    let outputHandle = try FileHandle(forWritingTo: outputURL)
    await server.run(input: inputHandle, output: outputHandle)
    try inputHandle.close()
    try outputHandle.close()

    return try Data(contentsOf: outputURL)
        .split(separator: 0x0A)
        .map { try JSONDecoder().decode(JSONRPCResponse.self, from: Data($0)) }
}

private struct InMemorySnapshotProvider: SnapshotProviding {
    let snapshot: AgentSnapshot

    func load() throws -> AgentSnapshot {
        snapshot
    }
}

private let adversarialSnapshotSecrets = [
    "/Users/alice/秘密 Project",
    "../relative/private project",
    "C:\\Customers\\Acme\\repository",
    "innocent-looking pasted transcript sentence",
    "task_01PRIVATE",
    "private@example.test",
    "sk-live-secret-value",
    "99999999-8888-7777-6666-555555555555",
    "22222222-3333-4444-5555-666666666666",
    "33333333-4444-5555-6666-777777777777",
]

private extension AgentSnapshot {
    static var fixture: AgentSnapshot {
        AgentSnapshot(
            snapshotID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            coverage: SnapshotCoverage(
                state: "complete",
                completedSources: 1,
                totalSources: 1
            ),
            projects: [
                AgentProject(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                    displayName: "Example",
                    activity: "active",
                    deliveryStage: "working_mvp",
                    gateStatus: "go",
                    nextAction: "Verify",
                    evidenceCurrent: true,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            attention: [],
            evidence: []
        )
    }

    static var adversarialFixture: AgentSnapshot {
        crafted(
            ruleID: "stale-evidence:task_01PRIVATE",
            displayName: "/Users/alice/秘密 Project",
            nextAction: "innocent-looking pasted transcript sentence",
            coverageWarning: "sk-live-secret-value",
            attentionTitle: "../relative/private project",
            attentionExplanation: "private@example.test",
            evidenceOutcome: "innocent-looking pasted transcript sentence",
            evidenceReference: "C:\\Customers\\Acme\\repository"
        )
    }

    static func crafted(
        schemaVersion: String = AgentSnapshot.currentSchemaVersion,
        coverageState: String = "complete",
        activity: String = "active",
        deliveryStage: String = "working_mvp",
        gateStatus: String = "go",
        priority: String = "p1",
        ruleID: String = "stale_evidence",
        evidenceKind: String = "test",
        evidenceTrust: String = "provider_claim",
        displayName: String = "Unsafe Project Name",
        nextAction: String? = "Unsafe next action",
        coverageWarning: String = "Unsafe coverage warning",
        attentionTitle: String = "Unsafe attention title",
        attentionExplanation: String = "Unsafe attention explanation",
        evidenceOutcome: String = "Unsafe evidence outcome",
        evidenceReference: String? = "Unsafe native reference"
    ) -> AgentSnapshot {
        let projectID = UUID(
            uuidString: "11111111-2222-3333-4444-555555555555"
        )!
        return AgentSnapshot(
            schemaVersion: schemaVersion,
            snapshotID: UUID(
                uuidString: "99999999-8888-7777-6666-555555555555"
            )!,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            coverage: SnapshotCoverage(
                state: coverageState,
                completedSources: 1,
                totalSources: 1,
                warnings: [coverageWarning]
            ),
            projects: [
                AgentProject(
                    id: projectID,
                    displayName: displayName,
                    activity: activity,
                    deliveryStage: deliveryStage,
                    gateStatus: gateStatus,
                    nextAction: nextAction,
                    evidenceCurrent: false,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            attention: [
                AgentAttention(
                    id: UUID(
                        uuidString: "22222222-3333-4444-5555-666666666666"
                    )!,
                    projectID: projectID,
                    priority: priority,
                    ruleID: ruleID,
                    title: attentionTitle,
                    explanation: attentionExplanation,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            evidence: [
                AgentEvidence(
                    id: UUID(
                        uuidString: "33333333-4444-5555-6666-777777777777"
                    )!,
                    projectID: projectID,
                    kind: evidenceKind,
                    outcome: evidenceOutcome,
                    trust: evidenceTrust,
                    isCurrent: false,
                    observedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    reference: evidenceReference
                )
            ]
        )
    }
}

private extension AgentProject {
    static func fixture(
        id: UUID = UUID(),
        displayName: String
    ) -> AgentProject {
        AgentProject(
            id: id,
            displayName: displayName,
            activity: "active",
            deliveryStage: "working_mvp",
            gateStatus: "go",
            nextAction: nil,
            evidenceCurrent: true,
            observedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}
