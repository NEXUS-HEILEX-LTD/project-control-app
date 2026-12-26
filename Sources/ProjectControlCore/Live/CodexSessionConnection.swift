import Foundation

/// A live Codex thread, reached through the shared service.
public actor CodexSessionConnection: SessionConnection {
    public nonisolated let updates: AsyncStream<SessionUpdate>
    private let continuation: AsyncStream<SessionUpdate>.Continuation
    private let hub: CodexHub
    private var target: SessionTarget
    private var threadID: String?
    private var isLoaded = false
    private var listening: Task<Void, Never>?
    private var preparation: Task<Void, any Error>?
    private var reader = CodexTimelineReader()
    private var asks: [String: (id: RuntimeJSON, method: String, values: RuntimeJSON)] = [:]
    /// What Codex was not given yet, in the order it was written: for after the
    /// turn, or until one is open.
    private var queue: [SessionPrompt] = []
    /// Gives it to Codex, one thing after the other.
    private var handing: Task<Void, Never>?
    /// A turn that takes no words, such as a review.
    private var deafTurn: String?
    /// The owner stopped the turn that runs. What they write now is for the next.
    private var isStopping = false
    /// Prompts Codex has not confirmed yet.
    private var unread: [String: SessionPrompt] = [:]
    /// Those that Codex took into the turn that runs, in order. It reads the
    /// first at once and others after a step, and drops what it has not read
    /// when the turn is stopped.
    private var taken: [SessionPrompt] = []
    private var isWorking = false
    /// The turn is over, and what waited for that is on its way into the next
    /// one. Nobody hears of a rest until it is clear that there is one.
    private var isBetween = false
    private var isClosed = false
    /// How often the owner stopped the session. What was on its way into a turn
    /// by then starts none of its own any more.
    private var stops = 0
    private var endedTurn: String?
    /// The model in use, which plan mode has to name.
    private var model: String?
    /// Commands of the owner that stand in the thread, by their IDs.
    private var told: Set<String> = []

    public init(hub: CodexHub, target: SessionTarget) {
        let pair = AsyncStream<SessionUpdate>.makeStream()
        updates = pair.stream; continuation = pair.continuation
        self.hub = hub; self.target = target
        if case let .resume(id) = target.start { threadID = id }
    }

    // MARK: Starting

    /// A new thread is made only with its first prompt, so that opening and
    /// closing a page leaves nothing behind in Codex.
    public func prepare() async throws {
        let commands = target.reading == nil ? await hub.commands(folder: target.folder) : CodexHub.commands.filter { $0.name == "compact" }
        continuation.yield(.commands(commands))
        continuation.yield(.models(try await hub.models()))
        try await ready()
    }

    public func ready() async throws {
        if await hub.lacksSignIn() { throw AgentRuntimeError.signedOut(.codex) }
    }

    /// The service has the sign-in, or reads it before the next prompt.
    public func renew() {}

    private func load() async throws -> String {
        if let preparation { try await preparation.value }
        if isLoaded, let threadID { return threadID }
        let task = Task { try await self.open() }
        preparation = task
        defer { preparation = nil }
        try await task.value
        guard let threadID else { throw AgentRuntimeError.missingSession }
        return threadID
    }

    private func open() async throws {
        guard !isClosed else { throw AgentRuntimeError.unavailable("This session was closed.") }
        try checkFullAccess()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AgentRuntimeError.unavailable("The folder of this session is not there any more: \(target.folder)")
        }
        continuation.yield(.phase(.starting))
        do {
            let access = target.settings.level.codexAccess
            var values: [String: RuntimeJSON] = [
                "cwd": .string(target.folder), "sandbox": .string(access.sandbox), "approvalPolicy": .string(access.approval),
                "approvalsReviewer": .string(access.reviewer)
            ]
            if let folders = target.reading {
                values["sandbox"] = nil; values["approvalPolicy"] = .string("never")
                values["permissions"] = .string(ReadingOnly.codexRules); values["runtimeWorkspaceRoots"] = roots(folders)
                values["config"] = ReadingOnly.codex(servers: try await hub.servers())
            }
            if let model = target.settings.model { values["model"] = .string(model) }
            if let words = target.instructions { values["developerInstructions"] = .string(words) }
            // Only the owner's own yes makes Codex load a project's settings.
            if !target.isTrusted { values["disableImplicitProjectTrust"] = .bool(true) }
            let result: RuntimeJSON
            switch target.start {
            case .new: result = try await hub.request("thread/start", .object(values), timeout: 60)
            case let .resume(id):
                try await listen(to: id)
                values["threadId"] = .string(id); values["excludeTurns"] = .bool(true)
                result = try await hub.request("thread/resume", .object(values), timeout: 60)
            case let .copy(original, place):
                values["threadId"] = .string(original); values["excludeTurns"] = .bool(true)
                if let place { values["lastTurnId"] = .string(place) }
                result = try await hub.request("thread/fork", .object(values), timeout: 60)
            }
            guard let id = result["thread"]["id"].stringValue else { throw AgentRuntimeError.protocolFailure("Codex did not say which session it opened.") }
            guard target.reading == nil || ReadingOnly.holds(result) else {
                throw AgentRuntimeError.unavailable("This version of Codex cannot be kept to reading in your projects. Update Codex, or choose Claude Code for this.")
            }
            if threadID != id || listening == nil { try await listen(to: id) }
            threadID = id; target.start = .resume(id); isLoaded = true
            continuation.yield(.identity(id))
            model = result["model"].stringValue
            if let model { continuation.yield(.model(model)) }
            if let effort = result["reasoningEffort"].stringValue { continuation.yield(.effort(effort)) }
            if result["thread"]["status"]["type"].stringValue == "active" { isWorking = true; continuation.yield(.phase(.working(since: Date()))) }
            else { continuation.yield(.phase(.idle)) }
        } catch {
            continuation.yield(.phase(.idle))
            throw error
        }
    }

    private func roots(_ folders: [String]) -> RuntimeJSON { .array(([target.folder] + folders).map(RuntimeJSON.string)) }

    private func listen(to id: String) async throws {
        try await hub.connect()
        let events = await hub.events(of: id)
        listening?.cancel()
        listening = Task { [weak self] in
            for await event in events { await self?.receive(event) }
        }
    }

    private func checkFullAccess() throws {
        guard target.settings.level != .full || target.allowsFullAccess else {
            throw AgentRuntimeError.unavailable("Full access is switched off in Settings.")
        }
    }

    // MARK: What the service reports

    private func receive(_ event: CodexEvent) {
        if event.method == CodexEvent.disconnected { return disconnected(event.values.stringValue ?? "Codex ended unexpectedly.") }
        // The next prompt opens the thread again.
        if event.method == CodexEvent.restarted { isLoaded = false; return }
        if let id = event.requestID {
            let key = id.compactText
            // One that only reads asks for nothing, and nobody is there to allow it.
            guard target.reading == nil, let request = CodexRequests.request(key, event.method, event.values, step: event.values["itemId"].stringValue.flatMap { reader.running[$0] },
                                                      folder: target.folder, asker: event.agent) else {
                // Nobody can say what it asks for, so nobody can allow it.
                let hub = hub
                Task { await hub.refuse(id) }
                return
            }
            asks[key] = (id, event.method, event.values)
            return tell(.request(request))
        }
        if event.method == "serverRequest/resolved" {
            let key = event.values["requestId"].compactText
            if asks.removeValue(forKey: key) != nil { tell(.requestGone(id: key)) }
            return
        }
        for update in reader.read(event.method, event.values) { tell(update) }
        unread = unread.filter { reader.outgoing[$0.key] != nil }
        if event.method == "turn/completed" { turnEnded(event.values["turn"]) }
        // What came while Codex was opening the turn is read on the way too.
        if event.method == "turn/completed" || event.method == "turn/started", !queue.isEmpty { Task { await handOver() } }
    }

    private func tell(_ update: SessionUpdate) {
        switch update {
        case let .phase(phase):
            isWorking = phase.isWorking
            isBetween = !isWorking && (handing != nil || !queue.isEmpty)
            if isBetween { return }
        case let .model(name): model = name
        case .signedOut:
            // The next turn would end the same way.
            let waiting = queue
            queue = []
            for prompt in waiting { reader.outgoing[prompt.id] = nil }
            continuation.yield(.signedOut(waiting))
            return
        default: break
        }
        continuation.yield(update)
    }

    private func turnEnded(_ turn: RuntimeJSON) {
        endedTurn = turn["id"].stringValue
        for id in asks.keys { continuation.yield(.requestGone(id: id)) }
        asks = [:]
        if turn["status"].stringValue == "interrupted" { giveBack(taken.filter { unread[$0.id] != nil }) }
        taken = []; isStopping = false
    }

    private func giveBack(_ prompts: [SessionPrompt]) {
        for prompt in prompts { reader.outgoing[prompt.id] = nil; unread[prompt.id] = nil }
        continuation.giveBack(prompts)
    }

    private func disconnected(_ reason: String) {
        isLoaded = false
        for id in asks.keys { continuation.yield(.requestGone(id: id)) }
        asks = [:]
        for prompt in unread.values { fail(prompt, AgentRuntimeError.unavailable("Codex stopped before it read this.")) }
        for prompt in queue { fail(prompt, AgentRuntimeError.unavailable("Codex stopped before it read this.")) }
        unread = [:]; queue = []; taken = []; isStopping = false
        if isWorking {
            continuation.yield(.entry(TimelineEntry(id: UUID().uuidString, date: Date(), content: .turnEnd(TimelineTurnEnd(.failed, message: reason)))))
        }
        isWorking = false; isBetween = false
        reader = CodexTimelineReader()
        continuation.yield(.phase(.idle))
        continuation.yield(.closed(message: reason))
    }

    // MARK: The owner's side

    public func send(_ prompt: SessionPrompt) async {
        do { try prompt.check() } catch { return fail(prompt, error) }
        show(prompt, isWorking || handing != nil ? .waiting : .sending)
        queue.append(prompt)
        await handOver()
    }

    private func show(_ prompt: SessionPrompt, _ delivery: TimelinePrompt.Delivery) {
        let entry = prompt.entry(delivery)
        reader.outgoing[prompt.id] = entry
        continuation.yield(.entry(TimelineEntry(id: prompt.id, date: Date(), content: .prompt(entry))))
    }

    /// Gives Codex what can go now. Only one thing is on its way at a time, so
    /// that Codex reads the prompts in the order they were written, whatever
    /// happens meanwhile.
    private func handOver() async {
        let task = handing ?? Task { await self.goThroughQueue() }
        handing = task
        await task.value
    }

    private func goThroughQueue() async {
        defer {
            handing = nil
            // Nothing began: it was taken back meanwhile, or could not start.
            if isBetween { isBetween = false; continuation.yield(.phase(.idle)) }
        }
        while let first = queue.first {
            guard isWorking else {
                // Everything that waited goes into one turn.
                await startTurn(Self.isRequest(first) ? [first] : queue.prefix { !Self.isRequest($0) })
                continue
            }
            // What is not for later is read on the way.
            guard !isStopping, let turn = reader.turnID, turn != deafTurn,
                  let place = queue.firstIndex(where: { $0.timing == .next && !Self.isRequest($0) }) else { return }
            let earlier = Set(queue[..<place].map(\.id)), prompt = queue.remove(at: place)
            if await !steer(prompt, turn) {
                deafTurn = turn
                queue.insert(prompt, at: queue.prefix { earlier.contains($0.id) }.count)
            }
        }
    }

    /// `/compact` and `/review` are requests of their own in Codex. In a turn
    /// they would only be words for the model.
    private static func isRequest(_ prompt: SessionPrompt) -> Bool { !SessionPrompt.listens(.codex, to: prompt.text) }

    /// What the owner ran stands before the prompt, in the form Codex itself
    /// gives it. It stays there when the prompt comes back, so it goes in once.
    /// A Codex that does not know the request gets it with the prompt.
    private func tell(_ runs: [ShellRun], in threadID: String) async throws -> [RuntimeJSON] {
        let runs = runs.filter { !told.contains($0.tellingID) }
        guard !runs.isEmpty else { return [] }
        func text(_ run: ShellRun, _ type: String) -> RuntimeJSON { .object(["type": .string(type), "text": .string(run.codexText)]) }
        let items = runs.map { RuntimeJSON.object(["type": .string("message"), "role": .string("user"), "content": .array([text($0, "input_text")])]) }
        do {
            _ = try await hub.request("thread/inject_items", .object(["threadId": .string(threadID), "items": .array(items)]))
            told.formUnion(runs.map(\.tellingID))
            continuation.yield(.told(runs.map(\.tellingID)))
            return []
        } catch AgentRuntimeError.protocolFailure { return runs.map { text($0, "text") } }
    }

    /// Adds a prompt to the turn that runs. Returns false if that takes no more
    /// words and the prompt is for the next one.
    private func steer(_ prompt: SessionPrompt, _ turn: String) async -> Bool {
        let stops = stops
        reader.outgoing[prompt.id] = prompt.entry(.waiting); unread[prompt.id] = prompt
        do {
            let runs = try await tell(prompt.runs, in: threadID ?? "")
            _ = try await hub.request("turn/steer", .object([
                "threadId": .string(threadID ?? ""), "expectedTurnId": .string(turn), "input": .array(runs + (try Self.input(prompt))),
                "clientUserMessageId": .string(prompt.id)
            ]))
            // Perhaps it was read, or the turn is over, before this answer.
            guard unread[prompt.id] != nil else { return true }
            if turn == endedTurn { giveBack([prompt]) } else { taken.append(prompt) }
        } catch {
            // Read after all, or marked already when the service ended.
            guard unread.removeValue(forKey: prompt.id) != nil else { return true }
            // The turn just ended, or is one that takes no words, such as a
            // review, unless the owner stopped it all.
            if case AgentRuntimeError.protocolFailure = error {
                guard stops != self.stops else { return false }
                giveBack([prompt])
            } else {
                // Codex may have it, and nothing goes out twice by itself.
                reader.outgoing[prompt.id] = nil
                fail(prompt, error)
            }
        }
        return true
    }

    /// Starts a turn with these. They stay in the queue, where the owner can
    /// take them back, until Codex has opened the conversation.
    private func startTurn(_ due: [SessionPrompt]) async {
        let now = Date(), ids = Set(due.map(\.id))
        let opened: Result<String, any Error>
        do { opened = .success(try await load()) } catch { opened = .failure(error) }
        let prompts = queue.filter { ids.contains($0.id) }
        queue.removeAll { ids.contains($0.id) }
        guard !prompts.isEmpty else { return }
        for prompt in prompts { unread[prompt.id] = prompt }
        do {
            let threadID = try opened.get()
            tell(.phase(.working(since: now)))
            let runs = try await tell(prompts.flatMap(\.runs), in: threadID), first = prompts[0]
            if Self.isRequest(first) {
                guard target.reading == nil || !first.text.hasPrefix("/review") else { throw AgentRuntimeError.unavailable("There are no changes to review here. Ask a session of the project for it.") }
                // Codex does not echo these.
                continuation.yield(.read(first.entry(.sent), id: first.id, at: Date()))
                try await run(first, in: threadID)
                reader.outgoing[first.id] = nil; unread[first.id] = nil
                return
            }
            var values = turnValues(threadID)
            values["input"] = .array(runs + (try prompts.flatMap(Self.input)))
            // One turn has one message, and that is what Codex echoes.
            values["clientUserMessageId"] = .string(first.id)
            reader.together[first.id] = prompts.dropFirst().map(\.id)
            taken = prompts
            _ = try await hub.request("turn/start", .object(values), timeout: 60)
        } catch {
            taken = []; reader.together = [:]
            // Unless it was read after all, or has come back already.
            for prompt in prompts where unread.removeValue(forKey: prompt.id) != nil {
                reader.outgoing[prompt.id] = nil
                fail(prompt, error)
            }
            if reader.turnID == nil { tell(.phase(.idle)) }
        }
    }

    private func run(_ prompt: SessionPrompt, in threadID: String) async throws {
        let words = prompt.text.split(maxSplits: 1) { $0.isWhitespace }
        if words.first == "/review" {
            let wishes = words.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let target: RuntimeJSON = wishes.isEmpty ? .object(["type": .string("uncommittedChanges")])
                : .object(["type": .string("custom"), "instructions": .string(wishes)])
            _ = try await hub.request("review/start", .object(["threadId": .string(threadID), "target": target]), timeout: 60)
        } else {
            _ = try await hub.request("thread/compact/start", .object(["threadId": .string(threadID)]), timeout: 60)
        }
    }

    private func turnValues(_ threadID: String) -> [String: RuntimeJSON] {
        let settings = target.settings, access = settings.level.codexAccess
        var values: [String: RuntimeJSON] = [
            "threadId": .string(threadID), "cwd": .string(target.folder),
            "approvalPolicy": .string(access.approval), "approvalsReviewer": .string(access.reviewer),
            "sandboxPolicy": settings.level.codexSandboxPolicy(folder: target.folder, others: target.folders)
        ]
        if let folders = target.reading {
            // The rules came with the thread. A policy here would replace them.
            values["sandboxPolicy"] = nil; values["approvalPolicy"] = .string("never"); values["runtimeWorkspaceRoots"] = roots(folders)
        }
        if let model = settings.model { values["model"] = .string(model) }
        if let effort = settings.effort { values["effort"] = .string(effort) }
        // Codex stays in a mode until told otherwise.
        if let model = settings.model ?? model {
            values["collaborationMode"] = .object([
                "mode": .string(settings.level == .plan && target.reading == nil ? "plan" : "default"),
                "settings": .object(["model": .string(model), "reasoning_effort": settings.effort.map(RuntimeJSON.string) ?? .null, "developer_instructions": .null])
            ])
        }
        return values
    }

    static func input(_ prompt: SessionPrompt) throws -> [RuntimeJSON] {
        var input = prompt.pictures.map { picture in
            RuntimeJSON.object(["type": .string("image"), "url": .string("data:\(picture.type);base64," + picture.data.base64EncodedString())])
        }
        if let facts = prompt.facts { input.insert(.object(["type": .string("text"), "text": .string(SessionFacts.wrapped(facts))]), at: 0) }
        if !prompt.text.isEmpty { input.append(.object(["type": .string("text"), "text": .string(prompt.text)])) }
        input += prompt.skills.compactMap { skill in
            skill.skillPath.map { .object(["type": .string("skill"), "name": .string(skill.name), "path": .string($0)]) }
        }
        return input
    }

    private func fail(_ prompt: SessionPrompt, _ error: any Error) {
        continuation.yield(.entry(TimelineEntry(id: prompt.id, date: Date(), content: .prompt(prompt.entry(.failed(error.localizedDescription))))))
    }

    public func withdraw(_ promptID: String) async -> Bool {
        guard let index = queue.firstIndex(where: { $0.id == promptID }) else { return false }
        giveBack([queue.remove(at: index)])
        return true
    }

    public func answer(_ requestID: String, _ answer: SessionAnswer) async throws {
        guard let ask = asks[requestID] else { throw AgentRuntimeError.invalidApproval }
        try await hub.reply(to: ask.id, CodexRequests.response(to: ask.method, ask.values, with: answer))
        asks[requestID] = nil
        continuation.yield(.requestGone(id: requestID))
        if case let .deny(message) = answer, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await send(SessionPrompt(text: message))
        }
    }

    public func stop() async {
        stops += 1
        let waiting = queue
        queue = []
        giveBack(waiting)
        guard isWorking, let threadID else { return }
        isStopping = true
        // The turn may only just have been asked for.
        let ended = endedTurn
        for _ in 0..<40 where reader.turnID == nil && isWorking { try? await Task.sleep(for: .milliseconds(50)) }
        guard ended == endedTurn else { return }
        guard let turn = reader.turnID else { isStopping = false; return }
        do {
            _ = try await hub.request("turn/interrupt", .object(["threadId": .string(threadID), "turnId": .string(turn)]), timeout: 10)
        } catch {
            isStopping = false
            continuation.yield(.entry(TimelineEntry(id: UUID().uuidString, date: Date(),
                content: .notice(TimelineNotice("Codex did not confirm that it stopped.", level: .warning, detail: error.localizedDescription)))))
            await handOver()
        }
    }

    /// Codex takes these with the next turn.
    public func change(_ settings: SessionSettings) async throws {
        guard settings.level != .full || target.allowsFullAccess else {
            throw AgentRuntimeError.unavailable("Full access is switched off in Settings.")
        }
        target.settings = settings
    }

    /// Every turn names the folders anew.
    public func read(in folders: [String]) { if target.reading != nil { target.reading = folders } }

    public func allow(fullAccess: Bool, trust: Bool) async {
        guard target.reading == nil else { return }
        target.allowsFullAccess = fullAccess; target.isTrusted = trust
        if !fullAccess, target.settings.level == .full {
            target.settings.level = .ask
            continuation.yield(.level(.ask))
        }
    }

    public func rename(_ title: String) async throws {
        guard let threadID else { throw AgentRuntimeError.missingSession }
        try await hub.rename(threadID, title)
        continuation.yield(.title(title))
    }

    public func stopBackground(_ taskID: String) async throws {}

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        if isWorking || handing != nil { await stop() }
        for _ in 0..<40 where isWorking { try? await Task.sleep(for: .milliseconds(50)) }
        listening?.cancel(); listening = nil
        if let threadID, isLoaded { await hub.leave(threadID) }
        continuation.finish()
    }
}
