import Foundation

/// A live Claude Code session over the channel that Anthropic's own Agent SDK
/// uses: one `claude` process that reads and writes one JSON message per line.
///
/// Claude Code keeps the conversation. This process ends when the session has
/// been quiet for a while, and the next prompt resumes it from there.
public actor ClaudeSessionConnection: SessionConnection {
    public nonisolated let updates: AsyncStream<SessionUpdate>
    private let continuation: AsyncStream<SessionUpdate>.Continuation
    private let configuration: AgentRuntimeConfiguration
    private let home: URL
    private let quietTime: Duration
    private var target: SessionTarget
    /// The ID the session has, or will have once Claude Code stores it.
    private var sessionID: String

    private var process: RuntimeProcess?
    private var generation = 0
    private var listening: Task<Void, Never>?
    private var preparation: Task<Void, any Error>?
    private var sleeping: Task<Void, Never>?
    private var answers = PendingAnswers()
    private var reader = ClaudeTimelineReader()
    private var asks: [String: RuntimeJSON] = [:]
    /// Prompts Claude Code has not read yet.
    private var unread: [String: SessionPrompt] = [:]
    private var isWorking = false
    private var hasBackgroundWork = false
    private var isClosed = false
    private var isEnding = false
    /// The process may still use an earlier sign-in. It takes no new prompt and
    /// ends as soon as it is quiet.
    private var isStale = false
    private var errorText = ""

    /// `home` is Claude Code's folder (`~/.claude`, or `CLAUDE_CONFIG_DIR`).
    public init(configuration: AgentRuntimeConfiguration, home: URL, target: SessionTarget, quietTime: Duration = .seconds(600)) {
        let pair = AsyncStream<SessionUpdate>.makeStream()
        updates = pair.stream; continuation = pair.continuation
        self.configuration = configuration; self.home = home; self.target = target; self.quietTime = quietTime
        sessionID = switch target.start {
        case .new, .copy: UUID().uuidString.lowercased()
        case let .resume(id): id
        }
    }

    // MARK: Starting

    public func prepare() async throws {
        if let preparation { return try await preparation.value }
        if process?.isRunning == true, !isStale || !isQuiet { return }
        let task = Task { try await self.start() }
        preparation = task
        defer { preparation = nil }
        try await task.value
    }

    public func ready() async throws { try await prepare() }

    public func renew() async {
        try? await preparation?.value
        guard process != nil else { return }
        isStale = true
        if !isWorking { await sleepIfQuiet() }
    }

    /// Whether a process runs now. For tests.
    var isAwake: Bool { process?.isRunning == true }

    private func start() async throws {
        await sleep()
        guard !isClosed else { throw AgentRuntimeError.unavailable("This session was closed.") }
        let overrides = NativeAgentRuntime.claudeAPIOverrides(in: configuration.environment)
        guard overrides.isEmpty else {
            throw AgentRuntimeError.unavailable("Project Control uses your Claude plan. These settings would bill an API account instead: \(overrides.joined(separator: ", ")). Remove them and open Project Control again.")
        }
        // These become arguments: nothing that reads as an option may stand in
        // their place.
        let identifiers: [String] = switch target.start {
        case .new: []
        case let .resume(id): [id]
        case let .copy(original, place): [original, place ?? original]
        }
        guard identifiers.allSatisfy({ UUID(uuidString: $0) != nil }) else {
            throw AgentRuntimeError.unavailable("Claude Code no longer has this session.")
        }
        guard target.settings.level != .full || target.allowsFullAccess else {
            throw AgentRuntimeError.unavailable("Full access is switched off in Settings.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AgentRuntimeError.unavailable("The folder of this session is not there any more: \(target.folder)")
        }
        // Once Claude Code has stored it, the session goes on under its ID.
        if target.start == .new || isCopy, ClaudeTranscript.file(sessionID: sessionID, home: home) != nil { target.start = .resume(sessionID) }

        if !isWorking { continuation.yield(.phase(.starting)) }
        errorText = ""; isEnding = false; isStale = false
        let process = RuntimeProcess(maximumLine: 64 << 20)
        var wanted = target
        if wanted.settings.model == nil { wanted.settings.model = usualModel }
        do {
            try process.launch(executable: configuration.executablePath, arguments: Self.arguments(for: wanted, sessionID: sessionID),
                cwd: target.folder, environment: Self.environment(configuration.environment))
        } catch {
            continuation.yield(.phase(.idle))
            throw error
        }
        listen(to: process)
        do {
            var hello: [String: RuntimeJSON] = ["subtype": .string("initialize"), "perTaskStopAffordance": .bool(true)]
            if let words = target.instructions { hello["appendSystemPrompt"] = .string(words) }
            let answer = try await ask(hello, timeout: 90)
            if Self.needsSignIn(answer["account"]) { throw AgentRuntimeError.signedOut(.claude) }
            if let other = Self.otherAccount(answer["account"]) {
                throw AgentRuntimeError.unavailable("This session would not use your Claude plan: Claude Code found \(other). Remove it, or sign in to Claude Code with your plan. Then send this again.")
            }
            continuation.yield(.commands(ClaudeTimelineReader.commands(answer["commands"])))
            continuation.yield(.models((answer["models"].arrayValue ?? []).compactMap(SessionModelChoice.claude)))
        } catch {
            stopProcess()
            continuation.yield(.phase(.idle))
            throw error
        }
        if !isWorking { continuation.yield(.phase(.idle)); rest() }
    }

    private var isCopy: Bool { if case .copy = target.start { true } else { false } }

    /// What counts where no model was chosen here, if Claude Code does not find
    /// that by itself: a session that only reads does not see the owner's own
    /// settings.
    private var usualModel: String? {
        target.reading == nil || configuration.environment["ANTHROPIC_MODEL"]?.isEmpty == false ? nil : ReadingOnly.claudeModel(home: home)
    }

    static func arguments(for target: SessionTarget, sessionID: String) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--replay-user-messages"]
        if let folders = target.reading { arguments += ReadingOnly.claude(folders.filter(isThere)) }
        else { arguments += ["--permission-prompt-tool", "stdio", "--permission-mode", target.settings.level.claudeMode] }
        switch target.start {
        case .new: arguments += ["--session-id", sessionID]
        case let .resume(id): arguments += ["--resume", id]
        case let .copy(original, place):
            arguments += ["--resume", original, "--fork-session", "--session-id", sessionID]
            if let place { arguments += ["--resume-session-at", place] }
        }
        if let model = target.settings.model { arguments += ["--model", model] }
        if let effort = target.settings.effort { arguments += ["--effort", effort] }
        guard target.reading == nil else { return arguments }
        // Without this Claude Code refuses to switch to full access later.
        if target.allowsFullAccess { arguments.append("--allow-dangerously-skip-permissions") }
        // Settings, hooks, and servers of a folder nobody vouched for could
        // run programs before the first question.
        if !target.isTrusted { arguments += ["--setting-sources", "user"] }
        // One that is gone would keep Claude Code from starting.
        for folder in target.folders where isThere(folder) { arguments += ["--add-dir", folder] }
        return arguments
    }

    private static func isThere(_ folder: String) -> Bool { folder.hasPrefix("/") && FileManager.default.fileExists(atPath: folder) }

    /// Claude Code says as it starts that nobody is signed in, or that somebody
    /// is with a Claude Console account, which would be billed. A sign-in that
    /// is not taken any more shows only when it is used.
    static func needsSignIn(_ account: RuntimeJSON) -> Bool {
        switch account["apiKeySource"].stringValue ?? "none" {
        case "/login managed key": true
        case "none": account["tokenSource"].stringValue == "none" && (account["apiProvider"].stringValue ?? "firstParty") == "firstParty"
        default: false
        }
    }

    /// Not only the environment decides who pays. A setting or a helper program
    /// can make Claude Code bill an API account, and it says so before the
    /// first prompt.
    static func otherAccount(_ account: RuntimeJSON) -> String? {
        switch account["apiKeySource"].stringValue ?? "none" {
        case "none", "oauth": break
        case "apiKeyHelper": return "an API key from “apiKeyHelper” in its settings"
        case let source: return "an API key in " + ApprovalDisplay.visible(String(source.prefix(80))).text
        }
        if account["tokenSource"].stringValue == "ANTHROPIC_AUTH_TOKEN" { return "an access token in ANTHROPIC_AUTH_TOKEN" }
        // A gateway is an organization's own way to its Claude plan.
        guard let provider = account["apiProvider"].stringValue, !["firstParty", "gateway"].contains(provider) else { return nil }
        return "a setting that sends requests to another provider, " + ApprovalDisplay.visible(String(provider.prefix(80))).text
    }

    static func environment(_ base: [String: String]) -> [String: String] {
        // What a surrounding Claude Code session would leave behind.
        var environment = base.filter { !["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT", "CLAUDE_CODE_SESSION_ID"].contains($0.key) }
        environment["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] = "1"
        return environment
    }

    // MARK: Talking to the process

    private func listen(to process: RuntimeProcess) {
        self.process = process
        generation += 1
        let generation = generation
        listening = Task { [weak self] in
            for await event in process.events { await self?.receive(event, generation: generation) }
        }
    }

    private func ask(_ request: [String: RuntimeJSON], timeout: Double = 20) async throws -> RuntimeJSON {
        guard let process else { throw AgentRuntimeError.unavailable("Claude Code is not running.") }
        let id = answers.next()
        return try await withCheckedThrowingContinuation { waiting in
            answers.add(id, waiting)
            do {
                try process.post(.object(["type": .string("control_request"), "request_id": .string(id), "request": .object(request)]))
            } catch { answers.resolve(id, .failure(error)); return }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                self.expire(id)
            }
        }
    }

    private func expire(_ id: String) {
        answers.resolve(id, .failure(AgentRuntimeError.protocolFailure("Claude Code did not answer in time.")))
    }

    private func receive(_ event: RuntimeProcessEvent, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case let .line(line): if let message = try? RuntimeJSON.parse(line) { read(message) }
        case let .diagnostic(data): errorText = String((errorText + String(decoding: data, as: UTF8.self)).suffix(8_192))
        case .invalidOutput: errorText = "Claude Code sent a message that is too large."
        case let .exited(code): ended(code)
        }
    }

    private func read(_ message: RuntimeJSON) {
        switch message["type"].stringValue {
        case "control_response":
            let response = message["response"]
            guard let id = response["request_id"].stringValue else { return }
            if response["subtype"].stringValue == "success" { answers.resolve(id, .success(response["response"])) }
            else { answers.resolve(id, .failure(AgentRuntimeError.protocolFailure(TerminalText.plain(response["error"].stringValue ?? "Claude Code refused.")))) }
            // Questions that were open when this process took over.
            for pending in response["pending_permission_requests"].arrayValue ?? [] { asked(pending) }
        case "control_request": asked(message)
        case "control_cancel_request":
            guard let id = message["request_id"].stringValue, asks.removeValue(forKey: id) != nil else { return }
            continuation.yield(.requestGone(id: id))
        default:
            for update in reader.read(message) { tell(update) }
            unread = unread.filter { reader.outgoing[$0.key] != nil }
        }
    }

    private func tell(_ update: SessionUpdate) {
        switch update {
        case let .phase(phase):
            isWorking = phase.isWorking
            if !isWorking { rest() }
        case let .identity(id):
            // `/clear` goes on under a new ID.
            sessionID = id
            target.start = .resume(id)
        case let .level(level): target.settings.level = level
        case let .background(tasks): hasBackgroundWork = !tasks.isEmpty
        // The next prompt starts Claude Code again, which reads the sign-in.
        case .signedOut: isStale = true
        default: break
        }
        continuation.yield(update)
    }

    private func asked(_ message: RuntimeJSON) {
        guard let id = message["request_id"].stringValue else { return }
        let raw = message["request"]
        // One that only reads asks for nothing, and nobody is there to allow it.
        guard target.reading == nil, let request = ClaudeRequests.request(id, raw, folder: target.folder) else {
            // A dialog this app cannot show must stay unanswered, as documented.
            guard raw["subtype"].stringValue != "request_user_dialog" else { return }
            try? process?.post(.object(["type": .string("control_response"), "response": .object([
                "subtype": .string("error"), "request_id": .string(id), "error": .string("Project Control does not support this request.")
            ])]))
            return
        }
        guard asks.updateValue(raw, forKey: id) == nil else { return }
        continuation.yield(.request(request))
    }

    // MARK: The owner's side

    public func send(_ prompt: SessionPrompt) async {
        sleeping?.cancel()
        let isWaiting = isWorking
        do { try prompt.check() } catch { return fail(prompt, error) }
        continuation.yield(.entry(TimelineEntry(id: prompt.id, date: Date(), content: .prompt(prompt.entry(isWaiting ? .waiting : .sending)))))
        do {
            try await prepare()
            guard let process else { throw AgentRuntimeError.unavailable("Claude Code is not running.") }
            reader.outgoing[prompt.id] = prompt.entry(isWaiting ? .waiting : .sending)
            unread[prompt.id] = prompt
            try process.post(Self.message(prompt))
            guard !isWorking else { return }
            let now = Date()
            reader.startTurn(at: now)
            tell(.phase(.working(since: now)))
        } catch {
            unread[prompt.id] = nil; reader.outgoing[prompt.id] = nil
            fail(prompt, error)
        }
    }

    private func fail(_ prompt: SessionPrompt, _ error: any Error) {
        continuation.yield(.entry(TimelineEntry(id: prompt.id, date: Date(), content: .prompt(prompt.entry(.failed(error.localizedDescription))))))
    }

    static func message(_ prompt: SessionPrompt) -> RuntimeJSON {
        // The prompt itself stays last: only there does Claude Code look for a
        // command such as /compact.
        var content = ((prompt.facts.map { [SessionFacts.wrapped($0)] } ?? []) + prompt.runs.map(\.claudeText)).map { RuntimeJSON.object(["type": .string("text"), "text": .string($0)]) }
        content += prompt.pictures.map { picture in
            RuntimeJSON.object(["type": .string("image"), "source": .object([
                "type": .string("base64"), "media_type": .string(picture.type), "data": .string(picture.data.base64EncodedString())
            ])])
        }
        if !prompt.text.isEmpty { content.append(.object(["type": .string("text"), "text": .string(prompt.text)])) }
        return .object([
            "type": .string("user"), "uuid": .string(prompt.id), "session_id": .string(""), "parent_tool_use_id": .null,
            "origin": .object(["kind": .string("human")]), "priority": .string(prompt.timing.rawValue),
            "message": .object(["role": .string("user"), "content": .array(content)])
        ])
    }

    public func withdraw(_ promptID: String) async -> Bool {
        guard unread[promptID] != nil,
              let answer = try? await ask(["subtype": .string("cancel_async_message"), "message_uuid": .string(promptID)], timeout: 5),
              answer["cancelled"].boolValue == true else { return false }
        // Unless it came back meanwhile, because the owner stopped it all.
        if let prompt = unread.removeValue(forKey: promptID) { reader.outgoing[promptID] = nil; continuation.giveBack([prompt]) }
        return true
    }

    public func answer(_ requestID: String, _ answer: SessionAnswer) async throws {
        guard let raw = asks[requestID], let process else { throw AgentRuntimeError.invalidApproval }
        if case let .startPlan(level) = answer, level == .full, !target.allowsFullAccess {
            throw AgentRuntimeError.unavailable("Full access is switched off in Settings.")
        }
        let response = try ClaudeRequests.response(to: raw, with: answer)
        try process.post(.object(["type": .string("control_response"), "response": .object([
            "subtype": .string("success"), "request_id": .string(requestID), "response": response
        ])]))
        asks[requestID] = nil
        if response["behavior"].stringValue == "deny", let step = raw["tool_use_id"].stringValue { reader.refused.insert(step) }
        if response["interrupt"].boolValue == true { reader.wasStopped = true }
        if case let .startPlan(level) = answer { tell(.level(level)) }
        continuation.yield(.requestGone(id: requestID))
    }

    public func stop() async {
        guard let process, isWorking || !unread.isEmpty else { return }
        reader.wasStopped = true
        let generation = generation
        let answer = try? await ask(["subtype": .string("interrupt"), "cancel_queued": .bool(true)], timeout: 5)
        var returned: [SessionPrompt] = []
        for id in (answer?["cancelled"].arrayValue ?? []).compactMap(\.stringValue) {
            guard let prompt = unread.removeValue(forKey: id) else { continue }
            reader.outgoing[id] = nil
            returned.append(prompt)
        }
        continuation.giveBack(returned)
        // If it does not stop when asked, it is stopped.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(answer == nil ? 1 : 8))
            guard await self?.isStillWorking(generation) == true else { return }
            process.interrupt()
            try? await Task.sleep(for: .seconds(4))
            guard await self?.isStillWorking(generation) == true else { return }
            process.terminate()
        }
    }

    private func isStillWorking(_ generation: Int) -> Bool { generation == self.generation && isWorking && reader.wasStopped }

    public func change(_ settings: SessionSettings) async throws {
        var settings = settings
        let old = target.settings
        if target.reading != nil { settings.level = old.level }
        guard settings != old else { return }
        guard settings.level != .full || target.allowsFullAccess else {
            throw AgentRuntimeError.unavailable("Full access is switched off in Settings.")
        }
        if let preparation { try? await preparation.value }
        guard process?.isRunning == true else { target.settings = settings; return }
        if settings.level != old.level {
            _ = try await ask(["subtype": .string("set_permission_mode"), "mode": .string(settings.level.claudeMode)])
            target.settings.level = settings.level
        }
        if settings.model != old.model {
            _ = try await ask(["subtype": .string("set_model"), "model": .string(settings.model ?? usualModel ?? "default")])
            target.settings.model = settings.model
        }
        if settings.effort != old.effort {
            _ = try await ask(["subtype": .string("apply_flag_settings"),
                "settings": .object(["effortLevel": settings.effort.map(RuntimeJSON.string) ?? .null])])
            target.settings.effort = settings.effort
        }
    }

    /// What the owner decided in Settings or about the folder since. It counts
    /// from the next start on, so a quiet process ends now.
    public func allow(fullAccess: Bool, trust: Bool) async {
        guard target.reading == nil, target.allowsFullAccess != fullAccess || target.isTrusted != trust else { return }
        target.allowsFullAccess = fullAccess; target.isTrusted = trust
        if !fullAccess, target.settings.level == .full { try? await change(SessionSettings(model: target.settings.model, effort: target.settings.effort, level: .ask)) }
        if !isWorking { await sleep() }
    }

    /// Claude Code takes these folders when it starts, so it starts again.
    public func read(in folders: [String]) async {
        try? await preparation?.value
        guard target.reading != nil, target.reading != folders else { return }
        target.reading = folders
        guard process != nil else { return }
        isStale = true
        if !isWorking { await sleepIfQuiet() }
    }

    public func rename(_ title: String) async throws {
        try await prepare()
        _ = try await ask(["subtype": .string("rename_session"), "title": .string(title), "source": .string("host")])
        continuation.yield(.title(title))
        rest()
    }

    public func stopBackground(_ taskID: String) async throws {
        _ = try await ask(["subtype": .string("stop_task"), "task_id": .string(taskID)])
    }

    // MARK: Ending

    /// Ends the process after a quiet time. Nothing is lost: the session is in
    /// Claude Code's store.
    private func rest() {
        sleeping?.cancel()
        sleeping = Task { [weak self, quietTime = isStale ? .milliseconds(500) : quietTime] in
            try? await Task.sleep(for: quietTime)
            guard !Task.isCancelled else { return }
            await self?.sleepIfQuiet()
        }
    }

    private var isQuiet: Bool { !isWorking && !hasBackgroundWork && asks.isEmpty && unread.isEmpty }

    private func sleepIfQuiet() async {
        guard process != nil else { return }
        guard isQuiet, preparation == nil else { return rest() }
        await sleep()
    }

    private func sleep() async {
        guard let process, process.isRunning else { return }
        isEnding = true
        process.finishInput()
        for _ in 0..<60 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { process.terminate() }
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        sleeping?.cancel()
        if isWorking { await stop() }
        for _ in 0..<40 where isWorking && process != nil { try? await Task.sleep(for: .milliseconds(50)) }
        await sleep()
        for _ in 0..<40 where process != nil { try? await Task.sleep(for: .milliseconds(50)) }
        stopProcess()
        continuation.finish()
    }

    private func stopProcess() {
        generation += 1
        process?.closeInput(); process?.terminate(); process = nil
        listening = nil
        answers.failAll(AgentRuntimeError.unavailable("Claude Code was stopped."))
    }

    private func ended(_ code: Int32) {
        process = nil; generation += 1; listening = nil
        let reason = Self.reason(errorText, code: code)
        answers.failAll(AgentRuntimeError.unavailable(reason))
        for id in asks.keys { continuation.yield(.requestGone(id: id)) }
        asks = [:]
        for prompt in unread.values { fail(prompt, AgentRuntimeError.unavailable("Claude Code stopped before it read this.")) }
        unread = [:]; reader.outgoing = [:]
        let wasWorking = isWorking
        isWorking = false; hasBackgroundWork = false
        continuation.yield(.background([]))
        if wasWorking {
            let end = reader.wasStopped ? TimelineTurnEnd(.stopped) : TimelineTurnEnd(.failed, message: reason)
            continuation.yield(.entry(TimelineEntry(id: UUID().uuidString, date: Date(), content: .turnEnd(end))))
        }
        reader = ClaudeTimelineReader()
        continuation.yield(.phase(.idle))
        // A start that failed tells whoever asked for it.
        continuation.yield(.closed(message: isEnding || preparation != nil || wasWorking ? nil : reason))
    }

    static func reason(_ errorText: String, code: Int32) -> String {
        let text = TerminalText.plain(errorText).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("No conversation found with session ID") { return "Claude Code no longer has this session." }
        if text.contains("No message found with message.uuid") { return "Claude Code cannot go back to this place in the session any more. Choose a later prompt." }
        if text.contains("is already in use") { return "Claude Code says that this session is already open somewhere else." }
        let last = text.split(separator: "\n").suffix(4).joined(separator: "\n")
        return last.isEmpty ? "Claude Code ended unexpectedly (exit \(code))." : "Claude Code ended (exit \(code)): " + last
    }
}
