import Foundation

/// Runs the Manager's planning conversations, tells whether a tool is ready to
/// be used, and carries the questions of the session list. Planning gets its
/// context from Project Control and has no tools: nothing here can change a
/// file, run a command, or grant a permission. The sessions the owner works in
/// run through `SessionConnection` instead.
public actor NativeAgentRuntime {
    let configuration: AgentRuntimeConfiguration
    let eventStream: AsyncStream<AgentRuntimeEvent>
    let continuation: AsyncStream<AgentRuntimeEvent>.Continuation
    var process: RuntimeProcess?
    var processGeneration = UUID()
    var reader: Task<Void, Never>?
    var sessionRequest: AgentSessionRequest?
    var binding: AgentSessionBinding?
    var activeRunID: String?
    var nativeTurnID: String?
    var outputText = ""
    var interrupted = false
    var initialized = false
    /// Set by `shutdown()`. A closed runtime never starts a process: one that
    /// was about to launch when it closed would have nobody left to stop it.
    private var isClosed = false
    var sharedCodexConnection = false
    var requestSequence = 0
    var pendingRPC: [String: CheckedContinuation<RuntimeJSON, any Error>] = [:]
    var claudeHasStarted = false
    var claudeCumulativeUsage: RuntimeTokenUsage?
    /// How a run ends that Claude Code turned down for want of a sign-in.
    var refusedSignIn: String?

    public init(configuration: AgentRuntimeConfiguration) {
        self.configuration = configuration
        let pair = AsyncStream<AgentRuntimeEvent>.makeStream()
        eventStream = pair.stream; continuation = pair.continuation
    }

    public func events() -> AsyncStream<AgentRuntimeEvent> { eventStream }

    public func readiness() async throws -> AgentReadiness {
        guard FileManager.default.isExecutableFile(atPath: configuration.executablePath) else {
            return AgentReadiness(installed: false, authenticated: false, detail: "Install \(configuration.provider.displayName), then choose its official executable in Settings.")
        }
        if configuration.provider == .claude { return try await claudeReadiness() }
        let version = try await RuntimeProcessProbe.run(executable: configuration.executablePath, arguments: ["--version"], environment: configuration.environment)
        try await ensureCodex()
        let account = try await codexAccount()
        return AgentReadiness(installed: true, authenticated: !account.isSignedOut, needsSignIn: account.isSignedOut,
            version: version.1.trimmingCharacters(in: .whitespacesAndNewlines), accountDescription: account.kind,
            detail: account.isSignedOut ? "You are not signed in to Codex." : "Ready. The sign-in stays with Codex.")
    }

    public func models() async throws -> [AgentModel] {
        guard configuration.provider == .codex else { return [] }
        try await ensureCodex()
        var models: [AgentModel] = [], cursor: String?
        repeat {
            var parameters: [String: RuntimeJSON] = ["limit": .number(100)]
            if let cursor { parameters["cursor"] = .string(cursor) }
            let result = try await rpc("model/list", .object(parameters))
            models += (result["data"].arrayValue ?? []).compactMap { model in
                guard let id = model["model"].stringValue ?? model["id"].stringValue else { return nil }
                return AgentModel(id: id, displayName: model["displayName"].stringValue ?? id)
            }
            cursor = result["nextCursor"].stringValue
        } while cursor != nil && models.count < 2_000
        return models
    }

    public func start(_ request: AgentSessionRequest) async throws -> AgentSessionBinding {
        guard activeRunID == nil else { throw AgentRuntimeError.activeRun }
        var request = request
        request.workspacePath = Self.canonical(request.workspacePath)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.workspacePath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AgentRuntimeError.unavailable("The folder planning runs in is missing.")
        }
        if configuration.provider == .codex { return try await startCodex(request) }
        return try await startClaude(request)
    }

    public func send(_ request: AgentTurnRequest) async throws -> String {
        guard !request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentRuntimeError.protocolFailure("Write something first.") }
        guard request.prompt.utf8.count <= 2_000_000 else { throw AgentRuntimeError.protocolFailure("The text is too long to send.") }
        guard activeRunID == nil else { throw AgentRuntimeError.activeRun }
        guard binding != nil else { throw AgentRuntimeError.missingSession }
        if var sessionRequest, sessionRequest.model != request.model {
            sessionRequest.model = request.model; self.sessionRequest = sessionRequest
            if configuration.provider == .claude {
                processGeneration = UUID(); reader?.cancel(); reader = nil
                process?.closeInput(); process?.terminate(); process = nil
            }
        }
        activeRunID = request.runID; outputText = ""; interrupted = false; nativeTurnID = nil; refusedSignIn = nil
        continuation.yield(.runStarted(runID: request.runID))
        do {
            if configuration.provider == .codex { try await sendCodex(request) }
            else { try await sendClaude(request) }
        } catch {
            finishRun(status: .failed, result: error.localizedDescription)
            throw error
        }
        return request.runID
    }

    public func interrupt() async throws {
        guard activeRunID != nil else { return }
        interrupted = true
        // Let an in-flight turn/start return its native identity before interrupting.
        if configuration.provider == .codex, nativeTurnID == nil {
            for _ in 0..<20 {
                if nativeTurnID != nil || activeRunID == nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard activeRunID != nil else { return }
        if configuration.provider == .codex, let binding, let nativeTurnID {
            _ = try await rpc("turn/interrupt", .object(["threadId": .string(binding.nativeSessionID), "turnId": .string(nativeTurnID)]))
        } else if sharedCodexConnection {
            process?.closeInput(); process?.terminate()
            finishRun(status: .unknown, result: "Codex did not confirm that it stopped.")
        } else { process?.interrupt() }
        let generation = processGeneration
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.interruptFallback(generation: generation)
        }
    }

    public func shutdown() async {
        isClosed = true
        if activeRunID != nil {
            try? await interrupt()
            for _ in 0..<50 { if activeRunID == nil { break }; try? await Task.sleep(for: .milliseconds(100)) }
            finishRun(status: sharedCodexConnection ? .unknown : .interrupted, result: "Project Control stopped this plan.")
        }
        process?.closeInput(); process?.terminate(); process = nil
        reader?.cancel(); reader = nil
        failPending("The runtime was closed.")
        initialized = false
        continuation.finish()
    }

    func requireOpen() throws {
        guard !isClosed else { throw AgentRuntimeError.unavailable("The runtime was closed.") }
    }

    static func canonical(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }

    func attach(_ process: RuntimeProcess) {
        self.process = process; processGeneration = UUID()
        let generation = processGeneration
        reader = Task { [weak self] in
            for await event in process.events {
                guard !Task.isCancelled else { return }
                await self?.receive(event, generation: generation)
            }
        }
    }

    func receive(_ event: RuntimeProcessEvent, generation: UUID) {
        guard generation == processGeneration else { return }
        switch event {
        case let .line(data):
            do {
                let value = try JSONDecoder().decode(RuntimeJSON.self, from: data)
                if configuration.provider == .codex { receiveCodex(value) } else { receiveClaude(value) }
            } catch { continuation.yield(.diagnostic("The tool sent a message that Project Control does not understand.")) }
        case let .diagnostic(data): continuation.yield(.diagnostic(String(decoding: data, as: UTF8.self)))
        case .invalidOutput: finishRun(status: .failed, result: "The tool sent a message that is too large."); failPending("The tool sent a message that is too large.")
        case let .exited(code):
            failPending("The tool ended (exit \(code)).")
            if activeRunID != nil { finishRun(status: interrupted && !sharedCodexConnection ? .interrupted : .unknown, result: "The tool ended without a confirmed result (exit \(code)). Ask again.") }
            initialized = false; process = nil
        }
    }

    func finishRun(status: AgentRunStatus, result: String?, structuredOutput: RuntimeJSON? = nil) {
        guard let runID = activeRunID else { return }
        continuation.yield(.completed(runID: runID, status: status, result: result, structuredOutput: structuredOutput))
        activeRunID = nil; nativeTurnID = nil
    }

    func finishSignedOut(_ message: String) {
        continuation.yield(.signedOut)
        finishRun(status: .failed, result: message)
    }

    func interruptFallback(generation: UUID) {
        guard generation == processGeneration, activeRunID != nil, interrupted else { return }
        process?.terminate(); finishRun(status: sharedCodexConnection ? .unknown : .interrupted, result: "The connection was stopped.")
    }

    func failPending(_ message: String) {
        let pending = pendingRPC; pendingRPC.removeAll()
        for continuation in pending.values { continuation.resume(throwing: AgentRuntimeError.protocolFailure(message)) }
    }

    func rpc(_ method: String, _ parameters: RuntimeJSON, timeout: Double? = nil) async throws -> RuntimeJSON {
        guard let process else { throw AgentRuntimeError.unavailable("The tool is not running.") }
        requestSequence += 1
        let id = String(requestSequence)
        return try await withCheckedThrowingContinuation { continuation in
            pendingRPC[id] = continuation
            do { try process.write(.object(["id": .number(Double(requestSequence)), "method": .string(method), "params": parameters])) }
            catch { pendingRPC.removeValue(forKey: id)?.resume(throwing: error); return }
            let timeout = timeout ?? configuration.requestTimeoutSeconds
            Task {
                try? await Task.sleep(for: .seconds(max(0.1, timeout)))
                self.expireRPC(id)
            }
        }
    }

    func expireRPC(_ id: String) { pendingRPC.removeValue(forKey: id)?.resume(throwing: AgentRuntimeError.protocolFailure("The tool did not answer in time.")) }

    func validateWorkspace(_ thread: RuntimeJSON, expected: String) throws {
        guard let cwd = thread["cwd"].stringValue else { throw AgentRuntimeError.unsupportedSession }
        guard Self.canonical(cwd) == Self.canonical(expected) else { throw AgentRuntimeError.workspaceMismatch }
    }
}
