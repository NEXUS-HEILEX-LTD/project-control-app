import Foundation

/// Turns what Claude Code writes, live on its stream or stored in a
/// transcript, into timeline updates. It decides nothing and sends nothing.
struct ClaudeTimelineReader {
    /// A piece of a message that is still being written.
    private struct Draft {
        enum Kind { case text, thinking, call }
        var kind: Kind
        var entryID: String
        var tool = ""
        var json = ""
        var hasEntry = false
        var isFinal = false
    }

    private var messageID = ""
    private var drafts: [Int: Draft] = [:]
    private var finalPieces = 0
    /// Steps without a result yet.
    private var running: [String: TimelineStep] = [:]
    private var plans: Set<String> = []
    private var quiet: Set<String> = []
    private(set) var board = ClaudePlanBoard()
    /// Prompts this app sent, by the ID they were sent with.
    var outgoing: [String: TimelinePrompt] = [:]
    /// Steps the owner refused.
    var refused: Set<String> = []
    /// Set when the owner stopped the turn.
    var wasStopped = false
    private(set) var turnStartedAt: Date?
    private var hasAnswered = false
    /// Whether a prompt was read in the turn that runs, and until then the
    /// first thing that came of the turn.
    private var hasRead = false
    private var opening: String?
    /// The command the owner ran last. In a terminal its output follows as a
    /// message of its own.
    private var lastRun: (id: String, run: ShellRun)?
    /// What Claude Code said when it did not take the sign-in.
    private var refusedSignIn: String?
    private var window: Int?

    // MARK: Live messages

    mutating func read(_ message: RuntimeJSON, at now: Date = Date()) -> [SessionUpdate] {
        let updates = updates(of: message, at: now)
        switch (message["type"].stringValue, message["subtype"].stringValue) {
        case ("result", _): hasRead = false; opening = nil
        // A turn begins, and what came since the last one is not of it.
        case ("system", "init"), ("system", "session_state_changed"): if !hasRead { opening = nil }
        default: if !hasRead, opening == nil { opening = updates.lazy.compactMap(\.newEntry).first?.id }
        }
        return updates
    }

    private mutating func updates(of message: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        switch message["type"].stringValue {
        case "stream_event":
            guard message["parent_tool_use_id"].stringValue == nil else { return [] }
            return stream(message["event"], at: now)
        case "assistant": return assistant(message, at: now)
        case "user": return user(message, at: now)
        case "system": return system(message, at: now)
        case "result": return result(message, at: now)
        case "rate_limit_event": return limit(message["rate_limit_info"])
        case "conversation_reset":
            running = [:]; drafts = [:]; board.clear()
            var updates: [SessionUpdate] = [.cleared, .plan([])]
            if let id = message["new_conversation_id"].stringValue { updates.append(.identity(id.lowercased())) }
            updates.append(.entry(TimelineEntry(id: message["uuid"].stringValue ?? UUID().uuidString, date: now,
                content: .notice(TimelineNotice("A new conversation starts here. The one before stays in your list.")))))
            return updates
        default: return []
        }
    }

    mutating func startTurn(at date: Date) { if turnStartedAt == nil { turnStartedAt = date } }

    private mutating func stream(_ event: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        switch event["type"].stringValue {
        case "message_start":
            messageID = event["message"]["id"].stringValue ?? UUID().uuidString
            drafts = [:]; finalPieces = 0
            return []
        case "content_block_start":
            guard let index = event["index"].intValue else { return [] }
            let block = event["content_block"]
            switch block["type"].stringValue {
            case "text": drafts[index] = Draft(kind: .text, entryID: "\(messageID)/\(index)")
            case "thinking": drafts[index] = Draft(kind: .thinking, entryID: "\(messageID)/\(index)")
            case "tool_use":
                guard let id = block["id"].stringValue, let name = block["name"].stringValue else { return [] }
                drafts[index] = Draft(kind: .call, entryID: id, tool: name)
                guard !isQuiet(name) else { return [] }
                let step = TimelineStep(kind: ClaudeTools.kind(name), tool: ClaudeTools.title(name), subject: "", startedAt: now)
                running[id] = step
                drafts[index]?.hasEntry = true
                return [.entry(TimelineEntry(id: id, date: now, content: .step(step)))]
            default: break
            }
            return []
        case "content_block_delta":
            guard let index = event["index"].intValue, var draft = drafts[index], !draft.isFinal else { return [] }
            defer { drafts[index] = draft }
            let delta = event["delta"]
            switch draft.kind {
            case .text, .thinking:
                guard let text = delta["text"].stringValue ?? delta["thinking"].stringValue, !text.isEmpty else { return [] }
                if draft.hasEntry { return [.text(id: draft.entryID, text)] }
                draft.hasEntry = true
                return [.entry(TimelineEntry(id: draft.entryID, date: now,
                    content: draft.kind == .text ? .answer(text) : .thinking(text), isStreaming: true))]
            case .call:
                guard draft.hasEntry, let piece = delta["partial_json"].stringValue else { return [] }
                // The name of the file or the command comes first; a long text
                // after it need not be searched again and again.
                guard var step = running[draft.entryID], step.subject.isEmpty, draft.json.utf8.count < 16_384 else { return [] }
                draft.json += piece
                guard let subject = ClaudeTools.early(ClaudeTools.earlyNames(draft.tool), in: draft.json) else { return [] }
                step.subject = subject
                running[draft.entryID] = step
                return [.entry(TimelineEntry(id: draft.entryID, date: now, content: .step(step)))]
            }
        default: return []
        }
    }

    private func isQuiet(_ tool: String) -> Bool {
        ClaudeTools.planKeeping.contains(tool) || tool == "ExitPlanMode" || tool == "EnterPlanMode"
    }

    /// The entry a finished piece belongs to: the one that streamed it, or a
    /// new one when nothing was streamed.
    private mutating func entryID(for kind: Draft.Kind, of message: String, fallback: String) -> String {
        if message == messageID,
           let index = drafts.keys.sorted().first(where: { drafts[$0]?.kind == kind && drafts[$0]?.isFinal == false }) {
            drafts[index]?.isFinal = true
            return drafts[index]?.entryID ?? fallback
        }
        finalPieces += 1
        return fallback + "/\(finalPieces)"
    }

    private mutating func assistant(_ message: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        let content = message["message"]["content"].arrayValue ?? []
        if let parent = message["parent_tool_use_id"].stringValue { return inner(content, of: parent, at: now) }
        let id = message["message"]["id"].stringValue ?? message["uuid"].stringValue ?? UUID().uuidString
        var updates: [SessionUpdate] = []
        if message["error"].stringValue != nil || message["message"]["model"].stringValue == "<synthetic>" {
            let text = content.compactMap { $0["text"].stringValue }.joined(separator: "\n")
            // The end of the turn tells it.
            if SignInNeeds.isClaude(message) { refusedSignIn = text; hasAnswered = true; return [] }
            guard !text.isEmpty, text != "No response requested." else { return [] }
            hasAnswered = true
            let isFailure = message["error"].stringValue != nil
            return [.entry(TimelineEntry(id: message["uuid"].stringValue ?? id, date: now,
                content: isFailure ? .notice(TimelineNotice(text, level: .failure)) : .answer(text)))]
        }
        for block in content {
            switch block["type"].stringValue {
            case "text":
                guard let text = block["text"].stringValue, !text.isEmpty else { continue }
                hasAnswered = true
                updates.append(.entry(TimelineEntry(id: entryID(for: .text, of: id, fallback: id), date: now, content: .answer(text))))
            case "thinking":
                let entry = entryID(for: .thinking, of: id, fallback: id)
                guard let text = block["thinking"].stringValue, !text.isEmpty else { continue }
                updates.append(.entry(TimelineEntry(id: entry, date: now, content: .thinking(text))))
            case "tool_use": updates += call(block, at: now)
            default: continue
            }
        }
        if let use = contextUse(message["message"]["usage"]) { updates.append(.context(use)) }
        return updates
    }

    func contextUse(_ usage: RuntimeJSON) -> SessionContextUse? {
        let parts = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].map { usage[$0].intValue ?? 0 }
        let total = parts.reduce(0, +)
        return total > 0 ? SessionContextUse(tokens: total, window: window) : nil
    }

    mutating func call(_ block: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        guard let id = block["id"].stringValue, let name = block["name"].stringValue else { return [] }
        let input = block["input"]
        if ClaudeTools.planKeeping.contains(name) {
            quiet.insert(id)
            return board.call(name, id: id, input: input) ? [.plan(board.items)] : []
        }
        if name == "EnterPlanMode" { quiet.insert(id); return [] }
        if name == "ExitPlanMode" {
            plans.insert(id)
            guard let plan = input["plan"].stringValue, !plan.isEmpty else { return [] }
            return [.entry(TimelineEntry(id: id, date: now, content: .proposal(plan)))]
        }
        let step = ClaudeTools.step(name, input, startedAt: running[id]?.startedAt ?? now)
        running[id] = step
        return [.entry(TimelineEntry(id: id, date: now, content: .step(step)))]
    }

    /// Work an agent does for one step of the session.
    private mutating func inner(_ content: [RuntimeJSON], of parent: String, at now: Date) -> [SessionUpdate] {
        guard var step = running[parent] else { return [] }
        for block in content where block["type"].stringValue == "tool_use" {
            guard let name = block["name"].stringValue else { continue }
            step.innerSteps += 1
            let inner = ClaudeTools.step(name, block["input"])
            step.innerLatest = [inner.tool, inner.subject.split(separator: "\n").first.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard step != running[parent] else { return [] }
        running[parent] = step
        return [.entry(TimelineEntry(id: parent, content: .step(step)))]
    }

    private mutating func user(_ message: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        guard message["parent_tool_use_id"].stringValue == nil else { return [] }
        let content = message["message"]["content"]
        if message["isReplay"].boolValue == true {
            guard let id = message["uuid"].stringValue, let prompt = outgoing.removeValue(forKey: id) else { return [] }
            // It echoes a prompt as it reads it, but a command of its own only
            // after what that said.
            return [read(prompt, id: id, after: prompt.text.hasPrefix("/"), at: now)]
        }
        var updates: [SessionUpdate] = []
        var texts: [String] = []
        for block in content.arrayValue ?? [] {
            switch block["type"].stringValue {
            case "tool_result":
                updates += finish(block, structured: message["tool_use_result"], denial: nil, at: now)
            case "text": if let text = block["text"].stringValue { texts.append(text) }
            default: continue
            }
        }
        if let text = content.stringValue { texts.append(text) }
        guard message["isSynthetic"].boolValue != true || message["origin"]["kind"].stringValue != nil else { return updates }
        let id = message["uuid"].stringValue ?? UUID().uuidString
        // A stop is noted here, and the end of the turn follows as a message of its own.
        return updates + written(texts, origin: message["origin"]["kind"].stringValue, id: id, at: now).filter {
            if case let .entry(entry) = $0, case .turnEnd = entry.content { false } else { true }
        }
    }

    /// What the owner's side of a message says. A command they ran stands in a
    /// block of its own beside what they wrote.
    mutating func written(_ texts: [String], attachments: Int = 0, origin: String?, id: String, at date: Date?) -> [SessionUpdate] {
        var updates: [SessionUpdate] = [], words: [String] = []
        for (position, text) in texts.enumerated() {
            guard origin == nil || origin == "human", let parts = ShellRun.parts(of: text) else { words.append(text); continue }
            var known = lastRun
            if let command = parts.command {
                // Its own name is the message's only when nothing else is in it.
                let id = texts.count == 1 && attachments == 0 ? id : "\(id)/run-\(position)"
                known = (id, ShellRun(id: id, command: command, status: .ended, startedAt: date, sharing: .told))
            }
            guard var run = known else {
                // Its command stands before the part that was read.
                if let output = parts.output, !output.isEmpty { updates.append(.entry(TimelineEntry(id: id, date: date, content: .answer(output)))) }
                continue
            }
            if let output = parts.output { run.run.output = output; run.run.exitCode = parts.exitCode }
            lastRun = parts.output == nil ? run : nil
            updates.append(.entry(TimelineEntry(id: run.id, date: date, content: .shell(run.run))))
        }
        guard !words.isEmpty || attachments > 0 else { return updates }
        return updates + ClaudeUserText.entries(words.joined(separator: "\n"), attachments: attachments, origin: origin, id: id, at: date).map(SessionUpdate.entry)
    }

    /// `after` says that the echo comes only when the turn has said something.
    private mutating func read(_ prompt: TimelinePrompt, id: String, after: Bool, at now: Date) -> SessionUpdate {
        defer { hasRead = true; opening = nil }
        return .read(prompt, id: id, at: now, before: after ? opening : nil)
    }

    // MARK: Results of steps

    mutating func finish(_ block: RuntimeJSON, structured: RuntimeJSON, denial: String?, at now: Date?) -> [SessionUpdate] {
        guard let id = block["tool_use_id"].stringValue else { return [] }
        if quiet.remove(id) != nil { return board.result(id, structured) ? [.plan(board.items)] : [] }
        let isError = block["is_error"].boolValue == true
        let text = Self.text(of: block["content"])
        if plans.remove(id) != nil { return decided(plan: id, structured: structured, isError: isError, text: text, at: now) }
        guard var step = running.removeValue(forKey: id) else { return [] }
        step.endedAt = now
        let wasRefused = refused.remove(id) != nil || denial != nil
            || text.hasPrefix("The user doesn't want to proceed with this tool use") || structured.stringValue == "User rejected tool use"
        step.status = wasRefused ? .declined : (structured["interrupted"].boolValue == true ? .stopped : (isError ? .failed : .succeeded))
        if let changes = ClaudeTools.changes(result: structured) { step.changes = changes }
        else if step.status != .succeeded, step.kind == .edit { step.changes = [] }

        var output = text
        switch step.kind {
        case .command:
            if structured["stdout"] != .null || structured["stderr"] != .null {
                output = [structured["stdout"].stringValue, structured["stderr"].stringValue]
                    .compactMap { $0?.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
                if output.isEmpty { output = structured["returnCodeInterpretation"].stringValue ?? "" }
                if structured["backgroundTaskId"].stringValue != nil { output += (output.isEmpty ? "" : "\n") + "Goes on in the background." }
            } else if isError, let code = Self.exitCode(text) {
                step.exitCode = code.value
                output = String(code.rest)
            }
        case .edit: if step.status == .succeeded { output = "" }
        case .question:
            if let answers = structured["answers"].objectValue, !answers.isEmpty {
                output = answers.sorted { $0.key < $1.key }.map { question, answer in
                    question + "\n→ " + (answer.stringValue ?? (answer.arrayValue ?? []).compactMap(\.stringValue).joined(separator: ", "))
                }.joined(separator: "\n")
            }
        case .agent:
            step.innerSteps = max(step.innerSteps, structured["totalToolUseCount"].intValue ?? 0)
            step.innerLatest = nil
        case .read, .search, .web, .other: break
        }
        step.output = ""
        step.appendOutput(TerminalText.plain(output))
        return [.entry(TimelineEntry(id: id, date: now, content: .step(step)))]
    }

    private mutating func decided(plan id: String, structured: RuntimeJSON, isError: Bool, text: String, at now: Date?) -> [SessionUpdate] {
        var updates: [SessionUpdate] = []
        if let plan = structured["plan"].stringValue, !plan.isEmpty {
            updates.append(.entry(TimelineEntry(id: id, date: now, content: .proposal(plan))))
        }
        let wasRefused = refused.remove(id) != nil || isError
        updates.append(.entry(TimelineEntry(id: id + "/decision", date: now,
            content: .notice(TimelineNotice(wasRefused ? "You kept it planning." : "You approved the plan.")))))
        return updates
    }

    static func text(of content: RuntimeJSON) -> String {
        if let text = content.stringValue { return text }
        return (content.arrayValue ?? []).compactMap { block in
            switch block["type"].stringValue {
            case "text": block["text"].stringValue
            case "image": "[image]"
            default: nil
            }
        }.joined(separator: "\n")
    }

    static func exitCode(_ text: String) -> (value: Int, rest: Substring)? {
        guard text.hasPrefix("Exit code ") else { return nil }
        let digits = text.dropFirst(10).prefix { $0.isNumber }
        guard let value = Int(digits) else { return nil }
        return (value, text.dropFirst(10 + digits.count).drop { $0.isNewline })
    }

    // MARK: Everything around the conversation

    private mutating func system(_ message: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        let id = message["uuid"].stringValue ?? UUID().uuidString
        func notice(_ text: String, _ level: TimelineNotice.Level = .information, detail: String? = nil) -> [SessionUpdate] {
            [.entry(TimelineEntry(id: id, date: now, content: .notice(TimelineNotice(text, level: level, detail: detail))))]
        }
        switch message["subtype"].stringValue {
        case "init":
            var updates: [SessionUpdate] = []
            if let session = message["session_id"].stringValue { updates.append(.identity(session.lowercased())) }
            if let model = message["model"].stringValue { updates.append(.model(model)) }
            if let effort = message["effort"].stringValue { updates.append(.effort(effort)) }
            if let level = message["permissionMode"].stringValue.flatMap(PermissionLevel.init(claudeMode:)) { updates.append(.level(level)) }
            startTurn(at: now)
            return updates
        case "status":
            var updates: [SessionUpdate] = []
            if let level = message["permissionMode"].stringValue.flatMap(PermissionLevel.init(claudeMode:)) { updates.append(.level(level)) }
            if message["compact_result"].stringValue == "failed" {
                updates += notice("The conversation could not be summarised. " + (message["compact_error"].stringValue ?? ""), .warning)
            }
            switch message["status"].stringValue {
            case "compacting": updates.append(.phase(.holding(since: turnStartedAt ?? now, reason: "Summarising the conversation to make room")))
            case "requesting": if let turnStartedAt { updates.append(.phase(.working(since: turnStartedAt))) }
            default: break
            }
            return updates
        case "session_state_changed":
            switch message["state"].stringValue {
            case "running", "requires_action":
                startTurn(at: now)
                return [.phase(.working(since: turnStartedAt ?? now))]
            case "idle":
                turnStartedAt = nil
                return [.phase(.idle)]
            default: return []
            }
        case "api_retry":
            let wait = max(1, (message["retry_delay_ms"].intValue ?? 0) / 1_000)
            let reason: String = if let reset = ClaudeSessionListing.date(message["usage_limit"]["resets_at"]) {
                "Your plan's limit is reached. It goes on at \(reset.formatted(date: .omitted, time: .shortened))"
            } else {
                "No answer from Claude. Trying again in \(wait) s (\(message["attempt"].intValue ?? 1) of \(message["max_retries"].intValue ?? 1))"
            }
            return [.phase(.holding(since: turnStartedAt ?? now, reason: reason))]
        case "compact_boundary":
            return notice("The conversation so far was summarised to make room.")
        case "local_command_output":
            let text = message["content"].stringValue ?? ""
            hasAnswered = true
            return text.isEmpty ? [] : [.entry(TimelineEntry(id: id, date: now, content: .answer(TerminalText.plain(text))))]
        case "informational":
            guard let text = message["content"].stringValue, !text.isEmpty, message["level"].stringValue != "info" else { return [] }
            return notice(TerminalText.plain(text), message["level"].stringValue == "warning" ? .warning : .information)
        case "notification":
            guard let text = message["text"].stringValue, !text.isEmpty, ["high", "immediate"].contains(message["priority"].stringValue) else { return [] }
            return notice(TerminalText.plain(text))
        case "permission_denied":
            guard let step = message["tool_use_id"].stringValue else { return [] }
            refused.insert(step)
            let reason = message["decision_reason"].stringValue ?? message["message"].stringValue ?? ""
            return notice("Stopped before it ran: " + (message["tool_name"].stringValue.map(ClaudeTools.title) ?? "an action"), .warning,
                detail: reason.isEmpty ? nil : reason)
        case "background_tasks_changed":
            return [.background((message["tasks"].arrayValue ?? []).filter { $0["ambient"].boolValue != true }.compactMap { task in
                task["task_id"].stringValue.map { SessionBackgroundTask(id: $0, title: task["description"].stringValue ?? "Background work") }
            })]
        case "task_notification":
            guard let summary = message["summary"].stringValue, !summary.isEmpty else { return [] }
            return notice(summary, message["status"].stringValue == "failed" ? .warning : .information)
        case "task_progress":
            guard let parent = message["tool_use_id"].stringValue, var step = running[parent] else { return [] }
            step.innerSteps = max(step.innerSteps, message["usage"]["tool_uses"].intValue ?? 0)
            if let latest = message["summary"].stringValue ?? message["last_tool_name"].stringValue { step.innerLatest = latest }
            guard step != running[parent] else { return [] }
            running[parent] = step
            return [.entry(TimelineEntry(id: parent, content: .step(step)))]
        case "commands_changed":
            return [.commands(Self.commands(message["commands"]))]
        case "session_writes_lost":
            return notice("The disk is full: Claude Code could not save part of this conversation.", .failure)
        default: return []
        }
    }

    static func commands(_ rows: RuntimeJSON) -> [SessionCommand] {
        (rows.arrayValue ?? []).compactMap { row in
            guard let name = row["name"].stringValue, !name.isEmpty, !name.hasPrefix("_") else { return nil }
            return SessionCommand(name: name, detail: row["description"].stringValue ?? "", argument: row["argumentHint"].stringValue ?? "",
                aliases: (row["aliases"].arrayValue ?? []).compactMap(\.stringValue))
        }
    }

    private mutating func result(_ message: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        var updates: [SessionUpdate] = []
        // The window of the model that did most of the talking.
        let windows = (message["modelUsage"].objectValue ?? [:]).values.sorted { ($0["outputTokens"].intValue ?? 0) > ($1["outputTokens"].intValue ?? 0) }
        if let size = windows.first?["contextWindow"].intValue, size > 0 { window = size }
        let report = SessionUseReport(soFar: .claude(models: message["modelUsage"]), last: .claude(message["usage"]))
        if report != SessionUseReport() { updates.append(.used(report)) }
        for id in (message["user_message_uuids"].arrayValue ?? []).compactMap(\.stringValue) {
            guard let prompt = outgoing.removeValue(forKey: id) else { continue }
            updates.append(read(prompt, id: id, after: true, at: now))
        }

        let reason = message["terminal_reason"].stringValue ?? ""
        let isSuccess = message["subtype"].stringValue == "success" && message["is_error"].boolValue != true
        let end: TimelineTurnEnd
        let seconds = message["duration_ms"].doubleValue.map { $0 / 1_000 }
        if wasStopped || reason.hasPrefix("aborted") { end = TimelineTurnEnd(.stopped, seconds: seconds) }
        else if isSuccess { end = TimelineTurnEnd(.finished, seconds: seconds) }
        else if let refusedSignIn {
            end = TimelineTurnEnd(.failed, seconds: seconds, message: SignInNeeds.message(.claude, words: refusedSignIn))
        } else {
            let messages = (message["errors"].arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
            let text = messages.isEmpty ? message["result"].stringValue : messages.joined(separator: "\n")
            end = TimelineTurnEnd(.failed, seconds: seconds, message: Self.failure(message["subtype"].stringValue, reason: reason) ?? text)
        }
        // A command that answers at once leaves its text only here.
        if isSuccess, !hasAnswered, let text = message["result"].stringValue, !text.isEmpty {
            updates.append(.entry(TimelineEntry(id: UUID().uuidString, date: now, content: .answer(TerminalText.plain(text)))))
        }
        updates.append(.entry(TimelineEntry(id: message["uuid"].stringValue ?? UUID().uuidString, date: now, content: .turnEnd(end))))
        if refusedSignIn != nil, end.outcome == .failed { updates.append(.signedOut([])) }
        running = [:]; drafts = [:]; plans = []; quiet = []; refused = []
        hasAnswered = false; wasStopped = false; turnStartedAt = nil; refusedSignIn = nil
        let waiting = message["queued_turn_count"].intValue ?? 0
        updates.append(.phase(waiting > 0 ? .working(since: now) : .idle))
        return updates
    }

    private static func failure(_ subtype: String?, reason: String) -> String? {
        switch (subtype, reason) {
        case ("error_max_turns", _): "It reached the number of steps allowed for one turn."
        case ("error_max_budget_usd", _): "It reached the budget set for this session."
        case (_, "prompt_too_long"): "The conversation is too long for this model. Use /compact, or start a new session."
        default: nil
        }
    }

    private func limit(_ info: RuntimeJSON) -> [SessionUpdate] {
        guard info["status"].stringValue != nil else { return [] }
        let resets = ClaudeSessionListing.date(info["resetsAt"])
        var updates: [SessionUpdate] = []
        let isRejected = info["status"].stringValue == "rejected"
        if let used = info["utilization"].doubleValue ?? (isRejected ? 1 : nil), used >= 0 {
            let minutes: Int? = switch info["rateLimitType"].stringValue {
            case "five_hour": 300
            case .some(let type) where type.hasPrefix("seven_day"): 10_080
            default: nil
            }
            // Written as a share of one here, unlike in the usage answer.
            updates.append(.limits([AgentPlanLimit(usedPercent: min(100, used <= 1 ? used * 100 : used), windowMinutes: minutes, resetsAt: resets)]))
        }
        if isRejected {
            let until = resets.map { " It opens again " + $0.formatted(date: .abbreviated, time: .shortened) + "." } ?? ""
            updates.append(.entry(TimelineEntry(id: "limit", date: Date(),
                content: .notice(TimelineNotice("Your Claude plan's limit is reached." + until, level: .warning)))))
        }
        return updates
    }
}

/// What a user row of a session says. Claude Code writes much more there than
/// what the owner typed: reports of background work, output of commands, notes
/// to the model. Those are shown as what they are, or not at all.
enum ClaudeUserText {
    static func entries(_ raw: String, attachments: Int = 0, origin: String?, id: String, at date: Date?) -> [TimelineEntry] {
        func notice(_ text: String, detail: String? = nil) -> [TimelineEntry] {
            [TimelineEntry(id: id, date: date, content: .notice(TimelineNotice(text, detail: detail)))]
        }
        let text = SessionFacts.removed(from: removing("system-reminder", from: raw)).trimmingCharacters(in: .whitespacesAndNewlines)
        switch origin {
        case "task-notification":
            return notice(inside("summary", of: text) ?? "Background work finished.")
        case "peer": return notice("A message from another session arrived.", detail: text)
        case "auto-continuation", "observability": return []
        default: break
        }
        if text.hasPrefix("[Request interrupted by user") {
            return [TimelineEntry(id: id, date: date, content: .turnEnd(TimelineTurnEnd(.stopped)))]
        }
        if text.hasPrefix("<task-notification") { return notice(inside("summary", of: text) ?? "Background work finished.") }
        if text.hasPrefix("<local-command-caveat") { return [] }
        if let output = inside("local-command-stdout", of: text) {
            let plain = TerminalText.plain(output).trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? [] : [TimelineEntry(id: id, date: date, content: .answer(plain))]
        }
        if let command = inside("command-name", of: text) {
            let argument = inside("command-args", of: text) ?? ""
            return prompt((command + " " + argument).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text.isEmpty && attachments == 0 ? [] : prompt(withoutPasteTags(text))

        func prompt(_ text: String) -> [TimelineEntry] {
            [TimelineEntry(id: id, date: date, content: .prompt(TimelinePrompt(text: text, attachments: attachments)))]
        }
    }

    static func inside(_ tag: String, of text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"), let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    static func removing(_ tag: String, from text: String) -> String {
        var text = text
        while let open = text.range(of: "<\(tag)>"), let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return text
    }

    /// Pasted text is the owner's; the marks Claude Code puts around it are not.
    static func withoutPasteTags(_ text: String) -> String {
        guard text.contains("<pasted_content") else { return text }
        return text.replacing(#/<\/?pasted_content[^>]{0,80}>\n?/#, with: "")
    }
}
