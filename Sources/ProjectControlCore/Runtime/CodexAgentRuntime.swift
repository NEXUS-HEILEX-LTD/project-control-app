import Foundation

extension NativeAgentRuntime {
    func ensureCodex() async throws {
        if initialized, process?.isRunning == true { return }
        // Existing sessions are safest through the provider's shared daemon, which reports live status.
        // A missing daemon is a supported condition; own a stdio server for new conversations.
        do {
            try await connectCodex(arguments: ["app-server", "proxy"], shared: true, handshakeTimeout: 3)
            // A service reads the sign-in once, when it starts. One without any
            // may be out of date, so a fresh one is asked.
            if try await codexAccount().isSignedOut { throw AgentRuntimeError.signedOut(.codex) }
        } catch {
            process?.closeInput(); process?.terminate(); process = nil
            reader?.cancel(); reader = nil; initialized = false; failPending("The shared Codex connection is unavailable.")
            try await connectCodex(arguments: ["app-server", "--listen", "stdio://"], shared: false, handshakeTimeout: configuration.requestTimeoutSeconds)
        }
    }

    /// Codex may ask its maker's service about the account first, and that can
    /// fail while Codex itself works. Only a clear answer says that nobody is
    /// signed in; without one the first turn tells.
    func codexAccount() async throws -> (kind: String?, isSignedOut: Bool) {
        let answer: RuntimeJSON
        do { answer = try await rpc("account/read", .object(["refreshToken": .bool(false)]), timeout: min(10, configuration.requestTimeoutSeconds)) }
        catch AgentRuntimeError.protocolFailure { return (nil, false) }
        let kind = answer["account"]["type"].stringValue
        // Codex set up for another provider needs no account.
        return (kind, kind == nil && answer["requiresOpenaiAuth"].boolValue != false)
    }

    func connectCodex(arguments: [String], shared: Bool, handshakeTimeout: Double) async throws {
        try requireOpen()
        let process = RuntimeProcess()
        try process.launch(executable: configuration.executablePath, arguments: arguments, cwd: nil, environment: configuration.environment)
        attach(process)
        _ = try await rpc("initialize", .object([
            "clientInfo": .object(["name": .string("project_control"), "title": .string("Project Control"), "version": .string(ReadOnlyMCPServer.serverVersion)]),
            "capabilities": .object(["experimentalApi": .bool(false)])
        ]), timeout: handshakeTimeout)
        try process.write(.object(["method": .string("initialized"), "params": .object([:])]))
        initialized = true; sharedCodexConnection = shared
    }

    /// A planning conversation is always the app's own; it is never one the
    /// owner began in Codex.
    func startCodex(_ request: AgentSessionRequest) async throws -> AgentSessionBinding {
        try await ensureCodex()
        if try await codexAccount().isSignedOut { throw AgentRuntimeError.signedOut(.codex) }
        var parameters: [String: RuntimeJSON] = [
            "cwd": .string(request.workspacePath), "approvalPolicy": .string("never"), "sandbox": .string("read-only"),
            "developerInstructions": .string("You are the Manager of Project Control. You work only with what you are sent. Do not edit files, run commands, or act on anything outside this conversation. Answer in the requested form; the owner decides what comes of it.")
        ]
        if let model = request.model { parameters["model"] = .string(model) }
        // A filesystem sandbox does not constrain what a remote MCP server
        // writes. Every inherited server is off for this thread, through its
        // own configuration rather than by editing the owner's.
        let effective = try await rpc("config/read", .object(["includeLayers": .bool(false)]))
        var overrides: [String: RuntimeJSON] = ["features.shell_tool": .bool(false)]
        for name in (effective["config"]["mcp_servers"].objectValue ?? [:]).keys { overrides["mcp_servers.\(name).enabled"] = .bool(false) }
        parameters["config"] = .object(overrides)
        let method: String
        if let sessionID = request.nativeSessionID {
            let thread = try await rpc("thread/read", .object(["threadId": .string(sessionID), "includeTurns": .bool(false)]))["thread"]
            try validateWorkspace(thread, expected: request.workspacePath)
            guard thread["status"]["type"].stringValue != "active" else { throw AgentRuntimeError.activeSession }
            parameters["threadId"] = .string(sessionID); method = "thread/resume"
            // Full history in this answer is deprecated for paginated threads,
            // which Codex creates by default. Project Control keeps its own
            // messages and needs none of it.
            if thread["historyMode"].stringValue == "paginated" { parameters["excludeTurns"] = .bool(true) }
        } else { method = "thread/start" }
        let result = try await rpc(method, .object(parameters))
        guard let id = result["thread"]["id"].stringValue else { throw AgentRuntimeError.protocolFailure("Codex did not return a native thread identifier.") }
        let binding = AgentSessionBinding(conversationID: request.conversationID, provider: .codex, nativeSessionID: id, workspacePath: request.workspacePath, projectID: request.projectID, mode: .planning, isAppOwned: true, processID: process?.processIdentifier)
        sessionRequest = request; self.binding = binding; continuation.yield(.binding(binding))
        return binding
    }

    func sendCodex(_ request: AgentTurnRequest) async throws {
        guard let binding, let sessionRequest else { throw AgentRuntimeError.missingSession }
        var parameters: [String: RuntimeJSON] = [
            "threadId": .string(binding.nativeSessionID),
            "input": .array([.object(["type": .string("text"), "text": .string(request.prompt)])]),
            "cwd": .string(binding.workspacePath),
            "approvalPolicy": .string("never"),
            "sandboxPolicy": .object(["type": .string("readOnly")])
        ]
        if let model = sessionRequest.model { parameters["model"] = .string(model) }
        if let schema = sessionRequest.outputSchema { parameters["outputSchema"] = schema }
        let result = try await rpc("turn/start", .object(parameters))
        guard let turnID = result["turn"]["id"].stringValue else { throw AgentRuntimeError.protocolFailure("Codex did not confirm the question. Ask again.") }
        if activeRunID == request.runID { nativeTurnID = turnID }
    }

    func receiveCodex(_ value: RuntimeJSON) {
        if value["method"].stringValue == nil, let id = Self.rpcID(value["id"]), let pending = pendingRPC.removeValue(forKey: id) {
            if value["error"].objectValue != nil {
                pending.resume(throwing: AgentRuntimeError.protocolFailure(value["error"]["message"].stringValue ?? "Codex rejected the request."))
            } else { pending.resume(returning: value["result"]) }
            return
        }
        guard let method = value["method"].stringValue else { return }
        let parameters = value["params"]
        if value["id"] != .null { refuse(method, id: value["id"], thread: parameters["threadId"].stringValue); return }
        if let threadID = parameters["threadId"].stringValue, let binding, threadID != binding.nativeSessionID { return }
        switch method {
        case "turn/started": nativeTurnID = parameters["turn"]["id"].stringValue
        case "item/agentMessage/delta", "item/plan/delta":
            if let runID = activeRunID, let delta = parameters["delta"].stringValue {
                outputText += delta; continuation.yield(.textDelta(runID: runID, text: delta))
            }
        case "item/completed":
            let item = parameters["item"]
            if let runID = activeRunID, ["agentMessage", "plan"].contains(item["type"].stringValue), let text = item["text"].stringValue {
                outputText = text; continuation.yield(.textCompleted(runID: runID, text: text))
            }
        case "thread/tokenUsage/updated":
            guard let binding else { return }
            let usage = parameters["tokenUsage"]["total"]
            continuation.yield(.usage(RuntimeTokenUsage(provider: .codex, nativeSessionID: binding.nativeSessionID, inputTokens: usage["inputTokens"].intValue, cachedInputTokens: usage["cachedInputTokens"].intValue, outputTokens: usage["outputTokens"].intValue, totalTokens: usage["totalTokens"].intValue)))
        case "turn/completed":
            let turn = parameters["turn"]
            let status: AgentRunStatus = switch turn["status"].stringValue { case "completed": .succeeded; case "interrupted": .interrupted; case "failed": .failed; default: .unknown }
            if status == .failed, SignInNeeds.isCodex(turn["error"]) {
                finishSignedOut(SignInNeeds.message(.codex, words: turn["error"]["message"].stringValue)); return
            }
            let text = turn["error"]["message"].stringValue ?? outputText
            let structured = sessionRequest?.outputSchema != nil ? Self.decodeStructured(text) : nil
            finishRun(status: status, result: text.isEmpty ? nil : text, structuredOutput: structured)
        case "error": continuation.yield(.diagnostic(parameters["error"]["message"].stringValue ?? "Codex reported an error."))
        default: break
        }
    }

    /// Planning does nothing that needs a permission, and nobody watches it to
    /// give one: whatever its thread asks for is refused. What another thread
    /// on the shared connection asks is for the app that thread is open in.
    private func refuse(_ method: String, id: RuntimeJSON, thread: String?) {
        if let thread, thread != binding?.nativeSessionID { return }
        let answer: RuntimeJSON? = switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval": .object(["decision": .string("decline")])
        case "item/permissions/requestApproval": .object(["permissions": .object([:]), "scope": .string("turn")])
        case "mcpServer/elicitation/request": .object(["action": .string("decline"), "content": .null])
        default: nil
        }
        let error = RuntimeJSON.object(["code": .number(-32601), "message": .string("Planning in Project Control answers no requests.")])
        try? process?.write(.object(answer.map { ["id": id, "result": $0] } ?? ["id": id, "error": error]))
    }

    static func rpcID(_ value: RuntimeJSON) -> String? {
        value.stringValue ?? value.intValue.map(String.init)
    }

    static func decodeStructured(_ text: String) -> RuntimeJSON? {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = stripped.data(using: .utf8), let result = try? JSONDecoder().decode(RuntimeJSON.self, from: data) { return result }
        if stripped.hasPrefix("```"), let newline = stripped.firstIndex(of: "\n"), let end = stripped.range(of: "```", options: .backwards), end.lowerBound > newline {
            return try? JSONDecoder().decode(RuntimeJSON.self, from: Data(stripped[stripped.index(after: newline)..<end.lowerBound].utf8))
        }
        return nil
    }
}
