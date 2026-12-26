import Foundation

/// Turns what Codex's app server reports about one thread, live or stored,
/// into timeline updates. It decides nothing and sends nothing.
struct CodexTimelineReader {
    /// Steps without a result yet, also for the cards that ask about them.
    private(set) var running: [String: TimelineStep] = [:]
    private(set) var turnID: String?
    private(set) var turnStartedAt: Date?
    /// Prompts this app sent, by the ID they were sent with.
    var outgoing: [String: TimelinePrompt] = [:]
    /// Prompts that went along in the message of another one, by the ID of that.
    var together: [String: [String]] = [:]
    private var streamed: Set<String> = []
    private var failure: String?
    private var lostSignIn = false

    // MARK: Live notifications

    mutating func read(_ method: String, _ values: RuntimeJSON, at now: Date = Date()) -> [SessionUpdate] {
        switch method {
        case "turn/started":
            turnID = values["turn"]["id"].stringValue
            turnStartedAt = now; failure = nil; lostSignIn = false
            return [.phase(.working(since: now))]
        case "turn/completed":
            let updates = ended(values["turn"], at: now)
            return updates + [.phase(.idle)]
        case "item/started": return item(values["item"], isDone: false, at: Self.date(values["startedAtMs"]) ?? now)
        case "item/completed": return item(values["item"], isDone: true, at: Self.date(values["completedAtMs"]) ?? now)
        case "item/agentMessage/delta": return delta(values, at: now) { .answer($0) }
        case "item/plan/delta": return delta(values, at: now) { .proposal($0) }
        case "item/reasoning/summaryTextDelta": return delta(values, at: now) { .thinking($0) }
        case "item/reasoning/summaryPartAdded":
            guard let id = values["itemId"].stringValue, streamed.contains(id) else { return [] }
            return [.text(id: id, "\n\n")]
        case "item/commandExecution/outputDelta":
            guard let id = values["itemId"].stringValue, var step = running[id], let text = values["delta"].stringValue else { return [] }
            step.appendOutput(TerminalText.plain(text))
            running[id] = step
            return [.text(id: id, TerminalText.plain(text))]
        case "item/fileChange/patchUpdated":
            guard let id = values["itemId"].stringValue, var step = running[id] else { return [] }
            step.changes = Self.changes(values["changes"]); step.subject = Self.paths(step.changes)
            running[id] = step
            return [.entry(TimelineEntry(id: id, date: now, content: .step(step)))]
        case "turn/plan/updated":
            return [.plan((values["plan"].arrayValue ?? []).enumerated().compactMap { index, row in
                guard let text = row["step"].stringValue else { return nil }
                let status: SessionPlanItem.Status = switch row["status"].stringValue { case "inProgress": .active; case "completed": .done; default: .open }
                return SessionPlanItem(id: String(index), text: text, status: status)
            })]
        case "thread/tokenUsage/updated":
            // Before a turn begins it only tells again what was used earlier.
            let use = values["tokenUsage"], report = SessionUseReport(soFar: .codex(use["total"]), last: turnID == nil ? SessionUse() : .codex(use["last"]))
            guard let tokens = use["last"]["totalTokens"].intValue, tokens > 0 else { return [] }
            return [.context(SessionContextUse(tokens: tokens, window: use["modelContextWindow"].intValue)), .used(report)]
        case "thread/name/updated": return values["threadName"].stringValue.map { [.title($0)] } ?? []
        case "thread/settings/updated": return Self.settings(values["threadSettings"])
        case "account/rateLimits/updated":
            let limits = CodexSessionListing.limits(values)
            return limits.isEmpty ? [] : [.limits(limits)]
        case "error":
            let text = values["error"]["message"].stringValue ?? "Codex reported an error."
            if values["willRetry"].boolValue == true {
                return [.phase(.holding(since: turnStartedAt ?? now, reason: "The connection to Codex failed. Trying again"))]
            }
            // The end of the turn repeats it.
            failure = text
            lostSignIn = SignInNeeds.isCodex(values["error"])
            return []
        case "warning", "guardianWarning":
            return Self.notice(values["message"].stringValue ?? "", .warning, id: UUID().uuidString, at: now)
        case "item/autoApprovalReview/completed":
            guard ["denied", "timedOut"].contains(values["review"]["status"].stringValue) else { return [] }
            return Self.notice("A second model stopped this step before it ran.", .warning, id: values["reviewId"].stringValue ?? UUID().uuidString,
                at: now, detail: values["review"]["rationale"].stringValue)
        case "thread/closed": return [.closed(message: nil)]
        default: return []
        }
    }

    private static func notice(_ text: String, _ level: TimelineNotice.Level = .information, id: String, at date: Date?, detail: String? = nil) -> [SessionUpdate] {
        text.isEmpty ? [] : [.entry(TimelineEntry(id: id, date: date, content: .notice(TimelineNotice(text, level: level, detail: detail))))]
    }

    private mutating func delta(_ values: RuntimeJSON, at now: Date, as content: (String) -> TimelineEntry.Content) -> [SessionUpdate] {
        guard let id = values["itemId"].stringValue, let text = values["delta"].stringValue, !text.isEmpty else { return [] }
        if streamed.insert(id).inserted { return [.entry(TimelineEntry(id: id, date: now, content: content(text), isStreaming: true))] }
        return [.text(id: id, text)]
    }

    static func date(_ value: RuntimeJSON) -> Date? {
        value.doubleValue.map { Date(timeIntervalSince1970: $0 / 1_000) }
    }

    /// Model, effort, and permissions as the thread now has them.
    static func settings(_ values: RuntimeJSON) -> [SessionUpdate] {
        var updates: [SessionUpdate] = []
        if let model = values["model"].stringValue { updates.append(.model(model)) }
        if let effort = values["effort"].stringValue ?? values["reasoningEffort"].stringValue { updates.append(.effort(effort)) }
        if let level = level(values) { updates.append(.level(level)) }
        return updates
    }

    static func level(_ values: RuntimeJSON) -> PermissionLevel? {
        if values["collaborationMode"]["mode"].stringValue == "plan" { return .plan }
        let policy = values["sandboxPolicy"]["type"].stringValue ?? values["sandbox"]["type"].stringValue
        switch policy {
        case "dangerFullAccess": return .full
        case "workspaceWrite": return ["auto_review", "guardian_subagent"].contains(values["approvalsReviewer"].stringValue) ? .auto : .edit
        case "readOnly": return .ask
        default: return nil
        }
    }

    private mutating func ended(_ turn: RuntimeJSON, at now: Date) -> [SessionUpdate] {
        let message = turn["error"]["message"].stringValue ?? failure
        let needsSignIn = turn["status"].stringValue == "failed" && (lostSignIn || SignInNeeds.isCodex(turn["error"]))
        let entry = Self.turnEnd(turn, startedAt: turnStartedAt, at: now, message: needsSignIn ? SignInNeeds.message(.codex, words: message) : message)
        turnID = nil; turnStartedAt = nil; failure = nil; lostSignIn = false; running = [:]
        return needsSignIn ? [.entry(entry), .signedOut([])] : [.entry(entry)]
    }

    static func turnEnd(_ turn: RuntimeJSON, startedAt: Date?, at date: Date?, message: String?) -> TimelineEntry {
        let outcome: TimelineTurnEnd.Outcome = switch turn["status"].stringValue {
        case "completed": .finished
        case "interrupted": .stopped
        default: .failed
        }
        let seconds = turn["durationMs"].doubleValue.map { $0 / 1_000 } ?? startedAt.flatMap { start in date.map { $0.timeIntervalSince(start) } }
        return TimelineEntry(id: (turn["id"].stringValue ?? UUID().uuidString) + "/end", date: date,
            content: .turnEnd(TimelineTurnEnd(outcome, seconds: seconds, message: outcome == .failed ? message : nil)))
    }

    // MARK: Items

    mutating func item(_ item: RuntimeJSON, isDone: Bool, at date: Date?) -> [SessionUpdate] {
        guard let id = item["id"].stringValue else { return [] }
        func entry(_ content: TimelineEntry.Content, id: String = id) -> [SessionUpdate] {
            [.entry(TimelineEntry(id: id, date: date, content: content))]
        }
        switch item["type"].stringValue {
        case "userMessage":
            let input = item["content"].arrayValue ?? []
            let own = item["clientId"].stringValue
            // What was typed here is shown as typed.
            if let own, outgoing[own] != nil {
                return ([own] + (together.removeValue(forKey: own) ?? [])).compactMap { id in
                    outgoing.removeValue(forKey: id).map { .read($0, id: id, at: date) }
                }
            }
            // An older Codex has what the owner ran as a part of the prompt.
            var words: [String] = [], runs: [SessionUpdate] = []
            for (position, text) in input.compactMap({ $0["text"].stringValue }).enumerated() {
                if let run = ShellRun.codex(text, id: "\(own ?? id)/run-\(position)", at: date) { runs += entry(.shell(run), id: run.id) } else { words.append(SessionFacts.removed(from: text)) }
            }
            words.removeAll(where: \.isEmpty)
            let prompt = TimelinePrompt(text: words.joined(separator: "\n"), attachments: input.count { ["image", "localImage", "localAudio"].contains($0["type"].stringValue) })
            // The service reports it twice, when it starts and when it is done.
            return runs + (words.isEmpty && prompt.attachments == 0 && !runs.isEmpty ? [] : entry(.prompt(prompt), id: own ?? id))
        case "agentMessage":
            guard let text = item["text"].stringValue, !text.isEmpty else { return [] }
            streamed.insert(id)
            return entry(.answer(text))
        case "plan":
            guard let text = item["text"].stringValue, !text.isEmpty else { return [] }
            streamed.insert(id)
            return entry(.proposal(text))
        case "reasoning":
            let summary = (item["summary"].arrayValue ?? []).compactMap(\.stringValue).joined(separator: "\n\n")
            guard !summary.isEmpty else { return [] }
            streamed.insert(id)
            return entry(.thinking(summary))
        case "enteredReviewMode":
            return isDone ? [] : entry(.notice(TimelineNotice("A review started: " + (item["review"].stringValue ?? "your changes") + ".")))
        case "exitedReviewMode":
            return item["review"].stringValue.map { $0.isEmpty ? [] : entry(.answer($0)) } ?? []
        case "contextCompaction":
            return isDone ? entry(.notice(TimelineNotice("The conversation so far was summarised to make room."))) : []
        // What the owner typed after "!" in Codex itself.
        case "commandExecution" where item["source"].stringValue == "userShell":
            return entry(.shell(Self.run(item, id: id, at: date)))
        case "functionCallOutput":
            let text = Self.text(of: item["output"])
            return text.isEmpty ? [] : entry(.notice(TimelineNotice("A message that was not typed by you arrived.", detail: text)))
        case "hookPrompt": return []
        default:
            guard var step = Self.step(item) else { return [] }
            step.startedAt = running[id]?.startedAt ?? Self.date(item["startedAtMs"]) ?? (isDone ? nil : date)
            if isDone {
                step.endedAt = Self.date(item["completedAtMs"]) ?? date
                if let length = item["durationMs"].doubleValue, let end = step.endedAt { step.startedAt = end.addingTimeInterval(-length / 1_000) }
                if step.status == .running { step.status = .succeeded }
                running[id] = nil
            } else { running[id] = step }
            return entry(.step(step))
        }
    }

    private static func run(_ item: RuntimeJSON, id: String, at date: Date?) -> ShellRun {
        let command = item["command"].stringValue ?? "", code = item["exitCode"].intValue, isOver = !["inProgress", nil].contains(item["status"].stringValue)
        var output = TerminalText.plain(item["aggregatedOutput"].stringValue ?? "")
        while output.last?.isNewline == true { output.removeLast() }
        let end = isOver ? Self.date(item["completedAtMs"]) ?? date : nil
        return ShellRun(id: id, command: ShellText.inner(command) ?? command, output: output, status: !isOver ? .running : (code ?? -1) < 0 ? .stopped : .ended,
            exitCode: code.flatMap { $0 < 0 ? nil : $0 },
            startedAt: end.flatMap { end in item["durationMs"].doubleValue.map { end.addingTimeInterval(-$0 / 1_000) } } ?? date, endedAt: end, sharing: .told)
    }

    private static func look(_ action: RuntimeJSON) -> (kind: TimelineStep.Kind, subject: String)? {
        func said(_ name: String) -> String? { action[name].stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        let place = said("path").map { " in " + $0 } ?? ""
        return switch action["type"].stringValue {
        case "read": (said("path") ?? said("name")).map { (.read, $0) }
        case "search": said("query").map { (.search, $0 + place) }
        case "listFiles": (.search, "files" + place)
        default: nil
        }
    }

    static func step(_ item: RuntimeJSON) -> TimelineStep? {
        let status: TimelineStep.Status = switch item["status"].stringValue {
        case "completed": .succeeded
        case "failed": .failed
        case "declined": .declined
        case nil: item["completedAtMs"].doubleValue == nil ? .running : .succeeded
        default: .running
        }
        switch item["type"].stringValue {
        case "commandExecution":
            let command = item["command"].stringValue ?? ""
            var step = TimelineStep(kind: .command, tool: "Shell", subject: ShellText.inner(command) ?? command, status: status,
                exitCode: item["exitCode"].intValue)
            // Codex says which commands only look at files. Their line names the
            // file, and what ran stands below it.
            let actions = item["commandActions"].arrayValue ?? []
            if actions.count == 1, let look = look(actions[0]) {
                step.kind = look.kind; step.note = step.subject; step.subject = look.subject
            }
            step.appendOutput(TerminalText.plain(item["aggregatedOutput"].stringValue ?? ""))
            return step
        case "fileChange":
            let changes = changes(item["changes"])
            return TimelineStep(kind: .edit, tool: "Edit", subject: paths(changes), status: status, changes: changes)
        case "mcpToolCall", "dynamicToolCall":
            let owner = item["server"].stringValue ?? item["namespace"].stringValue
            var step = TimelineStep(kind: .other, tool: [owner, item["tool"].stringValue].compactMap { $0 }.joined(separator: ": "),
                subject: item["arguments"].objectValue?.isEmpty == false ? item["arguments"].compactText : "", status: status)
            step.appendOutput(item["error"]["message"].stringValue ?? text(of: item["result"] == .null ? item["contentItems"] : item["result"]["content"]))
            return step
        case "webSearch":
            let action = item["action"]
            let subject = action["url"].stringValue ?? action["query"].stringValue ?? action["queries"].arrayValue?.first?.stringValue ?? item["query"].stringValue
            return TimelineStep(kind: .web, tool: "Web", subject: subject ?? "", status: status)
        case "imageView": return TimelineStep(kind: .read, tool: "Image", subject: item["path"].stringValue ?? "", status: status)
        case "sleep": return TimelineStep(kind: .other, tool: "Wait", subject: "\(max(1, (item["durationMs"].intValue ?? 0) / 1_000)) s", status: status)
        case "imageGeneration", "imageGenerationCall": return TimelineStep(kind: .other, tool: "Make an image", subject: item["revisedPrompt"].stringValue ?? "", status: status)
        case "collabAgentToolCall":
            return TimelineStep(kind: .agent, tool: agentAction(item["tool"].stringValue), subject: item["prompt"].stringValue ?? "", status: status)
        case "subAgentActivity":
            let name = item["agentPath"].stringValue.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "Agent"
            return TimelineStep(kind: .agent, tool: agentAction(item["kind"].stringValue), subject: name, status: status)
        default: return nil
        }
    }

    private static func agentAction(_ raw: String?) -> String {
        switch raw {
        case "spawnAgent", "started": "Starts an agent"
        case "wait": "Waits for an agent"
        case "closeAgent", "completed": "An agent finished"
        case "interruptAgent", "interrupted": "Stops an agent"
        case "listAgents": "Looks at its agents"
        default: "Talks to an agent"
        }
    }

    static func changes(_ rows: RuntimeJSON) -> [FileChange] {
        (rows.arrayValue ?? []).compactMap { row in
            guard let path = row["path"].stringValue else { return nil }
            let diff = row["diff"].stringValue ?? ""
            switch row["kind"]["type"].stringValue ?? row["kind"].stringValue {
            // A new or deleted file comes as its whole text.
            case "add": return FileChange(path: path, kind: .added, diff: diff.hasPrefix("@@") ? diff : DiffText.whole(diff, isAdded: true))
            case "delete": return FileChange(path: path, kind: .deleted, diff: diff.hasPrefix("@@") ? diff : DiffText.whole(diff, isAdded: false))
            default:
                let target = row["kind"]["move_path"].stringValue
                return FileChange(path: path, kind: target == nil ? .edited : .moved, diff: diff, movedTo: target)
            }
        }
    }

    static func paths(_ changes: [FileChange]) -> String { changes.map(\.path).joined(separator: "\n") }

    static func text(of content: RuntimeJSON) -> String {
        if let text = content.stringValue { return text }
        return (content.arrayValue ?? []).compactMap { block in
            block["text"].stringValue ?? (block["type"].stringValue?.lowercased().contains("image") == true ? "[image]" : nil)
        }.joined(separator: "\n")
    }

    // MARK: Stored threads

    /// Items come newest first, as `thread/items/list` pages them; turns tell
    /// how each turn ended.
    static func history(items: [RuntimeJSON], turns: [RuntimeJSON], hasEarlier: Bool) -> SessionHistory {
        var history = SessionHistory(), reader = CodexTimelineReader()
        let byID = Dictionary(turns.compactMap { turn in turn["id"].stringValue.map { ($0, turn) } }, uniquingKeysWith: { first, _ in first })
        func end(of id: String?) -> [SessionUpdate] {
            guard let id, worked.contains(id), let turn = byID[id], turn["status"].stringValue != "inProgress" else { return [] }
            let date = turn["completedAt"].doubleValue.map { Date(timeIntervalSince1970: $0) }
            return [.entry(turnEnd(turn, startedAt: nil, at: date, message: turn["error"]["message"].stringValue))]
        }
        var current: String?
        // A command the owner ran is a turn to Codex, but no work of its own.
        let worked = Set(items.filter { $0["item"]["source"].stringValue != "userShell" }.compactMap { $0["turnId"].stringValue })
        for row in items.reversed() {
            let turn = row["turnId"].stringValue
            if turn != current { history.apply(end(of: current)); current = turn }
            let date = Self.date(row["completedAtMs"]) ?? Self.date(row["startedAtMs"]) ?? Self.date(row["item"]["completedAtMs"])
                ?? Self.date(row["item"]["startedAtMs"]) ?? turn.flatMap { byID[$0]?["startedAt"].doubleValue }.map { Date(timeIntervalSince1970: $0) }
            let isRunning = row["item"]["status"].stringValue == "inProgress"
            history.apply(reader.item(row["item"], isDone: !isRunning, at: date))
        }
        history.apply(end(of: current))
        history.timeline.hasEarlier = hasEarlier
        return history
    }
}

/// Reads a command as a shell would split it, only to show it without the
/// shell that Codex starts around it.
enum ShellText {
    /// The script inside `/bin/zsh -lc '…'`, or nil for any other command.
    static func inner(_ command: String) -> String? {
        guard let words = words(command), words.count == 3, ["-lc", "-c", "-ic", "-lic"].contains(words[1]),
              ["zsh", "bash", "sh"].contains(words[0].split(separator: "/").last.map(String.init) ?? "") else { return nil }
        return words[2]
    }

    /// Nil when a quote is left open.
    static func words(_ command: String) -> [String]? {
        var words: [String] = [], word = "", isInWord = false, quote: Character?
        var characters = command.makeIterator()
        while let character = characters.next() {
            switch (quote, character) {
            case ("'", "'"), ("\"", "\""): quote = nil
            case ("'", _): word.append(character)
            case ("\"", "\\"):
                guard let next = characters.next() else { return nil }
                if next == "\n" { continue }
                if !"\"\\$`".contains(next) { word.append("\\") }
                word.append(next)
            case ("\"", _): word.append(character)
            case (_, "'"), (_, "\""): quote = character; isInWord = true
            case (_, "\\"):
                guard let next = characters.next() else { return nil }
                word.append(next); isInWord = true
            case (_, " "), (_, "\t"), (_, "\n"):
                if isInWord { words.append(word); word = ""; isInWord = false }
            default: word.append(character); isInWord = true
            }
        }
        guard quote == nil else { return nil }
        if isInWord { words.append(word) }
        return words
    }
}
