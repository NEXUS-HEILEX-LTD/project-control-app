import Foundation

extension NativeAgentRuntime {
    func claudeReadiness() async throws -> AgentReadiness {
        let answer = try await RuntimeProcessProbe.ask(configuration, ["--version"])
        let version = answer.1.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.supportsClaudeVersion(version) else {
            return AgentReadiness(installed: true, authenticated: false, version: version, detail: "Update Claude Code to version 2.1.259 or later.")
        }
        let overrides = Self.claudeAPIOverrides(in: configuration.environment)
        guard overrides.isEmpty else {
            return AgentReadiness(installed: true, authenticated: false, version: version, detail: "Project Control uses your Claude plan. These settings would bill an API account instead: \(overrides.joined(separator: ", ")). Remove them from the environment Project Control starts in, then sign in with Claude Code.")
        }
        let status = try await RuntimeProcessProbe.ask(configuration, ["auth", "status"])
        guard let value = try? JSONDecoder().decode(RuntimeJSON.self, from: Data(status.1.utf8)) else {
            return AgentReadiness(installed: true, authenticated: false, needsSignIn: true, version: version, detail: "Claude Code did not say whether you are signed in.")
        }
        let isSignedIn = status.0 == 0 && value["loggedIn"].boolValue == true
        guard isSignedIn, value["authMethod"].stringValue == "claude.ai" else {
            return AgentReadiness(installed: true, authenticated: false, needsSignIn: true, version: version, detail: isSignedIn
                ? "Claude Code uses another kind of account now. Sign in with your Claude plan: Project Control uses no API keys."
                : "You are not signed in to Claude Code.")
        }
        return AgentReadiness(installed: true, authenticated: true, version: version, accountDescription: value["subscriptionType"].stringValue,
            detail: "Ready. The sign-in stays with Claude Code.")
    }

    /// Why planning cannot begin with a tool that is not ready.
    static func obstacle(_ readiness: AgentReadiness, _ provider: AgentProvider) -> AgentRuntimeError {
        readiness.needsSignIn ? .signedOut(provider) : .unavailable(readiness.detail)
    }

    /// A planning conversation is always the app's own; it is never one the
    /// owner began in Claude Code.
    func startClaude(_ request: AgentSessionRequest) async throws -> AgentSessionBinding {
        let readiness = try await claudeReadiness()
        guard readiness.authenticated else { throw Self.obstacle(readiness, .claude) }
        claudeCumulativeUsage = request.previousUsage
        process?.closeInput(); process?.terminate(); process = nil; reader?.cancel(); reader = nil
        claudeHasStarted = false
        let binding = AgentSessionBinding(conversationID: request.conversationID, provider: .claude, nativeSessionID: request.nativeSessionID ?? UUID().uuidString.lowercased(), workspacePath: request.workspacePath, projectID: request.projectID, mode: .planning, isAppOwned: true,
            nativeSessionConfirmed: request.nativeSessionID != nil && request.nativeSessionConfirmed)
        sessionRequest = request; self.binding = binding; continuation.yield(.binding(binding))
        return binding
    }

    func sendClaude(_ request: AgentTurnRequest) async throws {
        guard let sessionRequest, let binding else { throw AgentRuntimeError.missingSession }
        // Recheck the effective provider account before each owned process starts; never silently
        // replace subscription authentication with an inherited API key.
        if process?.isRunning != true {
            let readiness = try await claudeReadiness()
            guard readiness.authenticated else { throw Self.obstacle(readiness, .claude) }
            var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--replay-user-messages"]
            // Resume only a session Claude has recorded. A canceled or failed
            // first run can leave an app-created ID that was never written, and
            // `--resume` of it fails on every later send.
            if claudeHasStarted || binding.nativeSessionConfirmed != false { arguments += ["--resume", binding.nativeSessionID] }
            else { arguments += ["--session-id", binding.nativeSessionID] }
            if let model = sessionRequest.model { arguments += ["--model", model] }
            if let schema = sessionRequest.outputSchema { arguments += ["--json-schema", try schema.encodedString()] }
            arguments += Self.claudePlanningArguments
            try requireOpen()
            let process = RuntimeProcess()
            try process.launch(executable: configuration.executablePath, arguments: arguments, cwd: binding.workspacePath, environment: configuration.environment)
            attach(process)
            var ownedBinding = binding; ownedBinding.processID = process.processIdentifier
            self.binding = ownedBinding; continuation.yield(.binding(ownedBinding))
        }
        try process?.write(.object([
            "type": .string("user"), "session_id": .string(binding.nativeSessionID),
            "message": .object(["role": .string("user"), "content": .array([.object(["type": .string("text"), "text": .string(request.prompt)])])]),
            "parent_tool_use_id": .null
        ]))
    }

    /// Planning gets its context from Project Control: no tools, no servers, no
    /// hooks, no settings of any folder, and nobody to answer a permission.
    static let claudePlanningArguments = [
        "--permission-mode", "plan", "--restricted", "--tools", "", "--disallowedTools", "mcp__*", "--disable-slash-commands",
        "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--settings", "{\"disableAllHooks\":true}", "--permission-prompts", "none"
    ]

    func receiveClaude(_ value: RuntimeJSON) {
        if value["parent_tool_use_id"] != .null { return }
        let type = value["type"].stringValue
        if let nativeID = value["session_id"].stringValue, var binding, nativeID != binding.nativeSessionID {
            binding.nativeSessionID = nativeID; self.binding = binding; continuation.yield(.binding(binding))
        }
        // An echoed user message, an assistant message, or a successful result
        // means Claude has recorded the session, so later processes resume it.
        let recordsSession = type == "user" || type == "assistant"
            || (type == "result" && value["is_error"].boolValue != true
                && value["subtype"].stringValue == "success")
        if recordsSession, var binding, binding.nativeSessionConfirmed == false {
            claudeHasStarted = true
            binding.nativeSessionConfirmed = true; self.binding = binding; continuation.yield(.binding(binding))
        }
        guard let runID = activeRunID else { return }
        switch type {
        case "stream_event":
            let event = value["event"]
            if event["delta"]["type"].stringValue == "text_delta", let delta = event["delta"]["text"].stringValue {
                outputText += delta; continuation.yield(.textDelta(runID: runID, text: delta))
            }
        case "assistant":
            let content = value["message"]["content"].arrayValue ?? []
            let text = content.filter { $0["type"].stringValue == "text" }.compactMap { $0["text"].stringValue }.joined(separator: "\n")
            if SignInNeeds.isClaude(value) { refusedSignIn = SignInNeeds.message(.claude, words: text); return }
            if !text.isEmpty { outputText = text; continuation.yield(.textCompleted(runID: runID, text: text)) }
        case "result":
            if let binding {
                let usage = value["usage"]
                let direct = usage["input_tokens"].intValue
                let read = usage["cache_read_input_tokens"].intValue
                let creation = usage["cache_creation_input_tokens"].intValue
                func add(_ values: [Int?]) -> Int? {
                    var total = 0
                    for value in values { guard let value, value >= 0 else { return nil }; let next = total.addingReportingOverflow(value); guard !next.overflow else { return nil }; total = next.partialValue }
                    return total
                }
                let input = add([direct, read, creation])
                let output = usage["output_tokens"].intValue
                let total = add([input, output])
                let previous = claudeCumulativeUsage
                let cumulative = RuntimeTokenUsage(provider: .claude, nativeSessionID: binding.nativeSessionID,
                    inputTokens: add([previous == nil ? 0 : previous?.inputTokens, input]),
                    cachedInputTokens: add([previous == nil ? 0 : previous?.cachedInputTokens, read]),
                    outputTokens: add([previous == nil ? 0 : previous?.outputTokens, output]),
                    totalTokens: add([previous == nil ? 0 : previous?.totalTokens, total]))
                claudeCumulativeUsage = cumulative
                continuation.yield(.usage(cumulative))
            }
            let result = value["result"].stringValue ?? outputText
            let failed = value["is_error"].boolValue == true || value["subtype"].stringValue != "success"
            let error = (value["errors"].arrayValue ?? []).compactMap(\.stringValue).joined(separator: "\n")
            let structured = value["structured_output"] != .null ? value["structured_output"] : (sessionRequest?.outputSchema != nil ? Self.decodeStructured(result) : nil)
            if failed, let refusedSignIn { finishSignedOut(refusedSignIn); return }
            finishRun(status: interrupted ? .interrupted : (failed ? .failed : .succeeded), result: error.isEmpty ? result : error, structuredOutput: structured)
        case "system":
            if let message = value["message"].stringValue { continuation.yield(.diagnostic(message)) }
        default: break
        }
    }

    static func supportsClaudeVersion(_ version: String) -> Bool {
        let pieces = version.split(whereSeparator: { !$0.isNumber && $0 != "." }).first?.split(separator: ".").compactMap { Int($0) } ?? []
        guard pieces.count >= 3 else { return false }
        return pieces[0] > 2 || (pieces[0] == 2 && (pieces[1] > 1 || (pieces[1] == 1 && pieces[2] >= 259)))
    }

    static func claudeAPIOverrides(in environment: [String: String]) -> [String] {
        ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"].filter {
            if $0.hasPrefix("CLAUDE_CODE_USE_") { return environment[$0] == "1" || environment[$0] == "true" }
            return !(environment[$0] ?? "").isEmpty
        }
    }
}
