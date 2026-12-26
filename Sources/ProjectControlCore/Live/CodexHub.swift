import Foundation

/// Something the Codex service reports about one thread.
struct CodexEvent: Sendable {
    var method: String
    var values: RuntimeJSON
    /// Set when the service waits for an answer.
    var requestID: RuntimeJSON?
    /// The agent of the thread it came from, when that is not the thread
    /// itself.
    var agent: String?
    static let disconnected = "disconnected"
    /// This app started the service again, for a sign-in it did not know.
    static let restarted = "restarted"
}

/// The one Codex service behind every Codex session here: the app server of
/// the Codex the owner installed. Threads stay in Codex's own store.
public actor CodexHub {
    private let configuration: AgentRuntimeConfiguration
    private var process: RuntimeProcess?
    private var generation = 0
    private var starting: Task<Void, any Error>?
    private var answers = PendingAnswers()
    private var threads: [String: AsyncStream<CodexEvent>.Continuation] = [:]
    /// Threads that agents work in, with the thread that started them.
    private var parents: [String: (thread: String, name: String)] = [:]
    /// Threads with a turn under way, those of agents too.
    private var busy: Set<String> = []
    /// Whether nobody is signed in, as the service said last.
    private var isSignedOut: Bool?
    /// Sessions that start together share one question.
    private var accountQuestion: Task<Bool, Never>?
    /// The sign-in it has was not taken.
    private var wasRefused = false
    /// Whoever waits for the end of a sign-in.
    private var newsReader: (id: Int, continuation: AsyncStream<CodexEvent>.Continuation)?
    private var newsCount = 0
    private var isClosed = false
    private var errorText = ""

    public init(configuration: AgentRuntimeConfiguration) { self.configuration = configuration }

    // MARK: The service

    func connect() async throws {
        if let starting { return try await starting.value }
        if process?.isRunning == true { return }
        let task = Task { try await self.start() }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    private func start() async throws {
        guard !isClosed else { throw AgentRuntimeError.unavailable("The Codex service was closed.") }
        let process = RuntimeProcess(maximumLine: 64 << 20)
        try process.launch(executable: configuration.executablePath, arguments: ["app-server", "--listen", "stdio://"], cwd: nil, environment: configuration.environment)
        self.process = process; generation += 1; errorText = ""
        let generation = generation
        Task { [weak self] in
            for await event in process.events { await self?.receive(event, generation: generation) }
        }
        do {
            _ = try await post("initialize", .object([
                "clientInfo": .object(["name": .string("project_control"), "title": .string("Project Control"), "version": .string(Self.version)]),
                // Plan mode and questions are still marked experimental.
                "capabilities": .object(["experimentalApi": .bool(true)])
            ]))
            try process.post(.object(["method": .string("initialized"), "params": .object([:])]))
        } catch {
            process.closeInput(); process.terminate(); self.process = nil
            throw error
        }
    }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// Sends one request and returns its result.
    /// Throws `protocolFailure` when Codex says no. With any other error nobody
    /// knows whether it did what it was asked.
    func request(_ method: String, _ values: RuntimeJSON, timeout: Double? = nil) async throws -> RuntimeJSON {
        try await connect()
        return try await post(method, values, timeout: timeout)
    }

    private func post(_ method: String, _ values: RuntimeJSON, timeout: Double? = nil) async throws -> RuntimeJSON {
        guard let process else { throw AgentRuntimeError.unavailable("Codex is not running.") }
        let id = answers.next()
        return try await withCheckedThrowingContinuation { waiting in
            answers.add(id, waiting)
            do { try process.post(.object(["id": .string(id), "method": .string(method), "params": values])) }
            catch { answers.resolve(id, .failure(error)); return }
            Task {
                try? await Task.sleep(for: .seconds(timeout ?? configuration.requestTimeoutSeconds))
                self.expire(id)
            }
        }
    }

    private func expire(_ id: String) {
        answers.resolve(id, .failure(AgentRuntimeError.unavailable("Codex did not answer in time.")))
    }

    func reply(to requestID: RuntimeJSON, _ result: RuntimeJSON) throws {
        guard let process else { throw AgentRuntimeError.invalidApproval }
        try process.post(.object(["id": requestID, "result": result]))
    }

    func refuse(_ requestID: RuntimeJSON) {
        try? process?.post(.object(["id": requestID, "error": .object(["code": .number(-32_601), "message": .string("Project Control does not support this request.")])]))
    }

    // MARK: Threads

    /// The events of one thread, in order. A second call for the same thread
    /// ends the first stream.
    func events(of threadID: String) -> AsyncStream<CodexEvent> {
        let pair = AsyncStream<CodexEvent>.makeStream()
        threads.updateValue(pair.continuation, forKey: threadID)?.finish()
        return pair.stream
    }

    func leave(_ threadID: String) async {
        threads.removeValue(forKey: threadID)?.finish()
        parents = parents.filter { $0.value.thread != threadID }
        guard process?.isRunning == true else { return }
        // Lets the service unload a thread nobody watches.
        _ = try? await post("thread/unsubscribe", .object(["threadId": .string(threadID)]), timeout: 5)
    }

    // MARK: The sign-in

    /// What the service says about the account while a sign-in runs.
    struct AccountNews: Sendable {
        let id: Int
        let events: AsyncStream<CodexEvent>
    }

    /// One sign-in runs at a time: a second one ends the first, in Codex too.
    func accountNews() -> AccountNews {
        newsReader?.continuation.finish()
        newsCount += 1
        let pair = AsyncStream<CodexEvent>.makeStream()
        newsReader = (newsCount, pair.continuation)
        return AccountNews(id: newsCount, events: pair.stream)
    }

    func end(_ news: AccountNews) {
        guard newsReader?.id == news.id else { return }
        newsReader?.continuation.finish()
        newsReader = nil
    }

    /// Whether nobody is signed in to Codex, so that a turn could only fail.
    ///
    /// The service reads the sign-in once, when it starts. One without a good
    /// one starts again before it is believed: the owner may have signed in
    /// elsewhere since.
    public func lacksSignIn() async -> Bool {
        guard await readAccount() || wasRefused else { return false }
        if busy.isEmpty, newsReader == nil, answers.isEmpty { await restart() }
        return await readAccount()
    }

    private func readAccount() async -> Bool {
        if let isSignedOut { return isSignedOut }
        if let accountQuestion { return await accountQuestion.value }
        let question = Task { await askForAccount() }
        accountQuestion = question
        defer { accountQuestion = nil }
        return await question.value
    }

    /// Codex may ask its maker's service first, and that can fail while Codex
    /// itself works. Then the first turn tells.
    private func askForAccount() async -> Bool {
        guard let answer = try? await request("account/read", .object(["refreshToken": .bool(false)]), timeout: min(10, configuration.requestTimeoutSeconds)) else { return false }
        // Codex set up for another provider needs no account.
        let isOut = answer["account"]["type"].stringValue == nil && answer["requiresOpenaiAuth"].boolValue == true
        isSignedOut = isOut
        return isOut
    }

    /// The next request starts the service again.
    private func restart() async {
        guard let process else { return }
        self.process = nil; generation += 1
        forget()
        for thread in threads.values { thread.yield(CodexEvent(method: CodexEvent.restarted, values: .null)) }
        process.finishInput()
        for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        process.terminate()
    }

    /// What is known only while one service runs.
    private func forget() { parents = [:]; busy = []; isSignedOut = nil; wasRefused = false }

    private func receive(_ event: RuntimeProcessEvent, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case let .line(line): if let message = try? RuntimeJSON.parse(line) { read(message) }
        case let .diagnostic(data): errorText = String((errorText + String(decoding: data, as: UTF8.self)).suffix(8_192))
        case .invalidOutput: errorText = "Codex sent a message that is too large."
        case let .exited(code):
            process = nil; self.generation += 1; forget()
            let last = TerminalText.plain(errorText).split(separator: "\n").suffix(3).joined(separator: "\n")
            let reason = "Codex ended unexpectedly (exit \(code))." + (last.isEmpty ? "" : " " + last)
            answers.failAll(AgentRuntimeError.unavailable(reason))
            let end = CodexEvent(method: CodexEvent.disconnected, values: .string(reason))
            for thread in threads.values { thread.yield(end) }
            newsReader?.continuation.yield(end)
        }
    }

    private func read(_ message: RuntimeJSON) {
        guard let method = message["method"].stringValue else {
            guard let id = message["id"].stringValue else { return }
            if message["error"].objectValue != nil {
                answers.resolve(id, .failure(AgentRuntimeError.protocolFailure(message["error"]["message"].stringValue ?? "Codex refused.")))
            } else { answers.resolve(id, .success(message["result"])) }
            return
        }
        let values = message["params"], requestID = message["id"] == .null ? nil : message["id"]
        if method == "thread/started", let id = values["thread"]["id"].stringValue, let parent = Self.parent(of: values["thread"]) {
            parents[id] = (parent, values["thread"]["agentNickname"].stringValue ?? "An agent")
        }
        guard let threadID = values["threadId"].stringValue else {
            // Limits and warnings concern every session.
            if requestID != nil { refuse(message["id"]) }
            else if ["account/rateLimits/updated", "warning"].contains(method) {
                for thread in threads.values { thread.yield(CodexEvent(method: method, values: values)) }
            } else if method.hasPrefix("account/") {
                isSignedOut = nil; wasRefused = false
                newsReader?.continuation.yield(CodexEvent(method: method, values: values))
            }
            return
        }
        switch method {
        case "turn/started": busy.insert(threadID)
        case "turn/completed":
            busy.remove(threadID)
            if SignInNeeds.isCodex(values["turn"]["error"]) { wasRefused = true }
        case "thread/closed": busy.remove(threadID)
        default: break
        }
        if let thread = threads[threadID] {
            thread.yield(CodexEvent(method: method, values: values, requestID: requestID))
            return
        }
        // Only what an agent asks concerns the session it works for; its steps
        // are its own. Anything else would wait forever, so it is refused.
        guard let requestID else {
            if method == "serverRequest/resolved", let root = root(of: threadID), let thread = threads[root.thread] {
                thread.yield(CodexEvent(method: method, values: values))
            }
            return
        }
        if CodexRequests.methods.contains(method), let root = root(of: threadID), let thread = threads[root.thread] {
            thread.yield(CodexEvent(method: method, values: values, requestID: requestID, agent: root.name))
        } else { refuse(requestID) }
    }

    private static func parent(of thread: RuntimeJSON) -> String? {
        thread["parentThreadId"].stringValue ?? thread["source"]["subAgent"]["thread_spawn"]["parent_thread_id"].stringValue
    }

    /// The watched thread an agent works for, however deep it was started.
    private func root(of threadID: String) -> (thread: String, name: String)? {
        guard var parent = parents[threadID] else { return nil }
        let name = parent.name
        for _ in 0..<16 {
            if threads[parent.thread] != nil { return (parent.thread, name) }
            guard let next = parents[parent.thread] else { return nil }
            parent = next
        }
        return nil
    }

    // MARK: What Codex offers

    public func models() async throws -> [SessionModelChoice] {
        var models: [SessionModelChoice] = [], cursor: String?
        repeat {
            var values: [String: RuntimeJSON] = ["limit": .number(100)]
            if let cursor { values["cursor"] = .string(cursor) }
            let result = try await request("model/list", .object(values))
            models += (result["data"].arrayValue ?? []).compactMap(SessionModelChoice.codex)
            cursor = result["nextCursor"].stringValue
        } while cursor != nil && models.count < 500
        return models
    }

    /// Skills and Project Control's own names for what the Codex app offers in
    /// its menu.
    public func commands(folder: String) async -> [SessionCommand] {
        let result = try? await request("skills/list", .object(["cwds": .array([.string(folder)])]))
        let skills = (result?["data"].arrayValue ?? []).flatMap { $0["skills"].arrayValue ?? [] }.compactMap { row -> SessionCommand? in
            guard let name = row["name"].stringValue, let path = row["path"].stringValue, row["enabled"].boolValue != false else { return nil }
            return SessionCommand(name: name, detail: row["interface"]["shortDescription"].stringValue ?? row["description"].stringValue ?? "", skillPath: path)
        }
        var seen = Set<String>()
        return Self.commands + skills.filter { seen.insert($0.id).inserted }
    }

    static let commands = [
        SessionCommand(name: "compact", detail: "Summarise the conversation so far to make room"),
        SessionCommand(name: "review", detail: "Review the changes that are not committed yet", argument: "[what to look for]")
    ]

    /// The servers that the owner set up in Codex. Without an answer nobody could
    /// say which of them to switch off.
    func servers() async throws -> [String] {
        let result = try await request("config/read", .object(["includeLayers": .bool(false)]))
        return (result["config"]["mcp_servers"].objectValue ?? [:]).keys.sorted()
    }

    /// Folders the owner trusted in Codex itself.
    public func trustedFolders() async -> [String] {
        let result = try? await request("config/read", .object(["includeLayers": .bool(false)]))
        return (result?["config"]["projects"].objectValue ?? [:]).filter { $0.value["trust_level"].stringValue == "trusted" }.map(\.key)
    }

    /// The newest part of a thread. `cursor` continues where an earlier part
    /// began.
    public func history(of threadID: String, before cursor: String? = nil) async throws -> (history: SessionHistory, cursor: String?) {
        var values: [String: RuntimeJSON] = ["threadId": .string(threadID), "limit": .number(100), "sortDirection": .string("desc")]
        var items: [RuntimeJSON] = [], next = cursor
        // Three pages show a good part of a long day.
        for _ in 0..<3 {
            if let next { values["cursor"] = .string(next) }
            let page = try await request("thread/items/list", .object(values))
            items += page["data"].arrayValue ?? []
            next = page["nextCursor"].stringValue
            if next == nil { break }
        }
        let turns = try? await request("thread/turns/list", .object([
            "threadId": .string(threadID), "limit": .number(100), "itemsView": .string("notLoaded")
        ]))
        return (CodexTimelineReader.history(items: items, turns: turns?["data"].arrayValue ?? [], hasEarlier: next != nil), next)
    }

    /// The turn before the one that a prompt began.
    public func cut(before promptID: String, in threadID: String) async throws -> SessionCut {
        var cursor: String?, turn: String?
        for _ in 0..<60 {
            var values: [String: RuntimeJSON] = ["threadId": .string(threadID), "limit": .number(100), "sortDirection": .string("desc")]
            if let cursor { values["cursor"] = .string(cursor) }
            let page = try await request("thread/items/list", .object(values))
            for row in page["data"].arrayValue ?? [] {
                let item = row["item"], isPrompt = item["type"].stringValue == "userMessage"
                guard let turn else {
                    if isPrompt, (item["clientId"].stringValue ?? item["id"].stringValue) == promptID { turn = row["turnId"].stringValue }
                    continue
                }
                if let earlier = row["turnId"].stringValue, earlier != turn { return .after(earlier) }
                // The turn had begun with another prompt, and this one was
                // read on the way.
                if isPrompt { throw SessionCut.missing(.codex) }
            }
            cursor = page["nextCursor"].stringValue
            if cursor == nil { break }
        }
        guard turn != nil, cursor == nil else { throw SessionCut.missing(.codex) }
        return .start
    }

    /// Whether another Codex app works in this thread right now, as far as the
    /// store shows it.
    public func isRunning(_ threadID: String) async -> Bool {
        let turns = try? await request("thread/turns/list", .object(["threadId": .string(threadID), "limit": .number(1), "itemsView": .string("notLoaded")]))
        return turns?["data"].arrayValue?.first?["status"].stringValue == "inProgress"
    }

    public func rename(_ threadID: String, _ title: String) async throws {
        _ = try await request("thread/name/set", .object(["threadId": .string(threadID), "name": .string(title)]))
    }

    public func close() async {
        isClosed = true
        guard let process else { return }
        // From here on its end is no surprise.
        self.process = nil; generation += 1
        process.finishInput()
        for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        process.terminate()
        answers.failAll(AgentRuntimeError.unavailable("The Codex service was closed."))
        for thread in threads.values { thread.finish() }
        newsReader?.continuation.finish()
        threads = [:]; newsReader = nil
    }
}
