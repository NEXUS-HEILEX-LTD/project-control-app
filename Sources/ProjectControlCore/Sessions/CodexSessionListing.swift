import Foundation

/// Reads `thread/list`, `thread/turns/list`, and `account/rateLimits/read`
/// answers from Codex's app server. Codex keeps its own index of threads, so
/// this never opens a session file.
public enum CodexSessionListing {
    static let pageSize = 100
    static let maximumThreads = 1_000
    /// Threads whose last turn is looked up on each refresh.
    static let maximumTurnLookups = 12
    /// Without a live connection to the process that runs a thread, a turn
    /// that has recorded nothing for this long is not presented as running.
    static let runningSilenceLimit: TimeInterval = 15 * 60

    static func listParameters(cursor: String?) -> RuntimeJSON {
        var parameters: [String: RuntimeJSON] = [
            "limit": .number(Double(pageSize)),
            "sortKey": .string("recency_at"),
            // Codex's own index; no session file is scanned or repaired.
            "useStateDbOnly": .bool(true),
            // Threads a person started; subagent threads are left out.
            "sourceKinds": .array(["cli", "vscode", "exec", "appServer"].map(RuntimeJSON.string)),
        ]
        if let cursor { parameters["cursor"] = .string(cursor) }
        return .object(parameters)
    }

    static func turnParameters(threadID: String) -> RuntimeJSON {
        .object(["threadId": .string(threadID), "limit": .number(1), "itemsView": .string("notLoaded")])
    }

    /// The status of a thread's newest turn and when it ended.
    struct LastTurn: Equatable, Sendable {
        var status: String
        var startedAt: Date?
        var completedAt: Date?
    }

    static func lastTurn(_ answer: RuntimeJSON) -> LastTurn? {
        guard let turn = answer["data"].arrayValue?.first, let status = turn["status"].stringValue else { return nil }
        return LastTurn(status: status, startedAt: ClaudeSessionListing.date(turn["startedAt"]),
            completedAt: ClaudeSessionListing.date(turn["completedAt"]))
    }

    /// One page of threads. `readStates` is keyed by thread; a missing entry
    /// means Codex does not track whether that thread was read.
    static func records(fromPage page: RuntimeJSON) -> [AgentSessionRecord] {
        let readStates = page["readStates"].objectValue
        return (page["data"].arrayValue ?? []).compactMap { thread in
            guard let id = thread["id"].stringValue, isThreadID(id),
                  let folder = thread["cwd"].stringValue, folder.hasPrefix("/"),
                  thread["ephemeral"].boolValue != true,
                  thread["parentThreadId"].stringValue == nil else { return nil }
            let unread = readStates?[id].map { $0["firstUnread"] != .null }
            let status = activity(status: thread["status"], unread: unread)
            let git = thread["gitInfo"]
            return AgentSessionRecord(
                provider: .codex,
                nativeID: id,
                title: AgentSessionRecord.displayTitle(thread["name"].stringValue ?? thread["preview"].stringValue,
                    fallback: AgentSessionRecord.untitled),
                folder: URL(fileURLWithPath: folder).standardizedFileURL.path,
                activity: status.activity,
                waitingFor: status.waitingFor,
                startedAt: ClaudeSessionListing.date(thread["createdAt"]),
                lastActivityAt: ClaudeSessionListing.date(thread["recencyAt"]) ?? ClaudeSessionListing.date(thread["updatedAt"]),
                branch: git["branch"].stringValue,
                originURL: git["originUrl"].stringValue,
                isOpen: thread["status"]["type"].stringValue == "active",
                hasNativeReadState: unread != nil
            )
        }
    }

    static func activity(status: RuntimeJSON, unread: Bool?) -> (activity: AgentSessionActivity, waitingFor: String?) {
        switch status["type"].stringValue {
        case "active":
            let flags = Set((status["activeFlags"].arrayValue ?? []).compactMap(\.stringValue))
            if flags.contains("waitingOnApproval") { return (.needsAnswer, "Asks for permission") }
            if flags.contains("waitingOnUserInput") { return (.needsAnswer, "Asks you a question") }
            return (.working, nil)
        case "systemError": return (.failed, nil)
        default: return (unread == true ? .finished : .past, nil)
        }
    }

    /// Codex answers `notLoaded` for a thread that another process runs, for
    /// example the desktop app. The newest turn then shows whether it is still
    /// in progress, failed, or finished.
    static func applying(_ turn: LastTurn, to record: AgentSessionRecord, now: Date) -> AgentSessionRecord {
        guard record.activity == .past || record.activity == .finished else { return record }
        var record = record
        switch turn.status {
        case "inProgress":
            let newest = [record.lastActivityAt, turn.startedAt].compactMap { $0 }.max() ?? .distantPast
            if now.timeIntervalSince(newest) <= runningSilenceLimit {
                record.activity = .working; record.isOpen = true
            }
        case "failed" where record.activity == .finished || !record.hasNativeReadState: record.activity = .failed
        // Codex versions that do not report read state: the caller compares
        // the time of the result with what the owner has seen here.
        case "completed" where !record.hasNativeReadState: record.activity = .finished
        default: break
        }
        if let completedAt = turn.completedAt, completedAt > (record.lastActivityAt ?? .distantPast) {
            record.lastActivityAt = completedAt
        }
        return record
    }

    static func limits(_ answer: RuntimeJSON) -> [AgentPlanLimit] {
        let snapshot = answer["rateLimits"]
        return [snapshot["primary"], snapshot["secondary"]].compactMap { window in
            guard case let .number(used) = window["usedPercent"], used.isFinite, used >= 0 else { return nil }
            return AgentPlanLimit(usedPercent: min(used, 100), windowMinutes: window["windowDurationMins"].intValue,
                resetsAt: ClaudeSessionListing.date(window["resetsAt"]))
        }
    }

    /// The link that opens a thread in the ChatGPT app.
    public static func link(toThread id: String) -> URL? { isThreadID(id) ? URL(string: "codex://threads/\(id)") : nil }

    /// Thread IDs go into a `codex://` link, so only the documented ID
    /// characters pass.
    static func isThreadID(_ value: String) -> Bool {
        (8...128).contains(value.utf8.count)
            && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
}

extension NativeAgentRuntime {
    /// Every thread the owner started, newest first. Read-only: no thread is
    /// loaded, resumed, or sent anything.
    func codexThreads(now: Date = Date()) async throws -> [AgentSessionRecord] {
        guard configuration.provider == .codex else { throw AgentRuntimeError.unsupportedSession }
        try await ensureCodex()
        var records: [AgentSessionRecord] = [], seen = Set<String>(), cursor: String?
        repeat {
            let page = try await rpc("thread/list", CodexSessionListing.listParameters(cursor: cursor))
            records += CodexSessionListing.records(fromPage: page).filter { seen.insert($0.nativeID).inserted }
            let next = page["nextCursor"].stringValue
            cursor = next == cursor ? nil : next
        } while cursor != nil && records.count < CodexSessionListing.maximumThreads

        // Only recent or unread threads can be running or newly finished.
        let recent = records.indices.filter { index in
            records[index].activity == .finished
                || now.timeIntervalSince(records[index].lastActivityAt ?? .distantPast) < 86_400
        }.prefix(CodexSessionListing.maximumTurnLookups)
        for index in recent {
            guard let answer = try? await rpc("thread/turns/list",
                CodexSessionListing.turnParameters(threadID: records[index].nativeID)),
                let turn = CodexSessionListing.lastTurn(answer) else { continue }
            records[index] = CodexSessionListing.applying(turn, to: records[index], now: now)
        }
        return records
    }

    /// How much of the plan's allowance is used. Codex asks OpenAI's servers
    /// for this, so callers space these reads out.
    func codexPlanLimits() async throws -> [AgentPlanLimit] {
        guard configuration.provider == .codex else { throw AgentRuntimeError.unsupportedSession }
        try await ensureCodex()
        return CodexSessionListing.limits(try await rpc("account/rateLimits/read", .object([:]), timeout: 10))
    }
}
