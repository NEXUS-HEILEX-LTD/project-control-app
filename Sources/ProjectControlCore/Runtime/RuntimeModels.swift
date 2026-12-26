import Foundation

/// Lossless JSON values at the provider boundary. Provider payloads never execute as shell text.
public enum RuntimeJSON: Codable, Equatable, Sendable {
    case object([String: RuntimeJSON]), array([RuntimeJSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([RuntimeJSON].self) { self = .array(v) }
        else { self = .object(try value.decode([String: RuntimeJSON].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case let .object(v): try value.encode(v)
        case let .array(v): try value.encode(v)
        case let .string(v): try value.encode(v)
        case let .number(v): try value.encode(v)
        case let .bool(v): try value.encode(v)
        case .null: try value.encodeNil()
        }
    }

    public subscript(_ key: String) -> RuntimeJSON { objectValue?[key] ?? .null }
    public var objectValue: [String: RuntimeJSON]? { if case let .object(v) = self { v } else { nil } }
    public var arrayValue: [RuntimeJSON]? { if case let .array(v) = self { v } else { nil } }
    public var stringValue: String? { if case let .string(v) = self { v } else { nil } }
    public var intValue: Int? {
        if case let .number(v) = self, v.isFinite, v >= Double(Int.min), v < Double(Int.max) { Int(v) } else { nil }
    }
    public var boolValue: Bool? { if case let .bool(v) = self { v } else { nil } }
    public func encodedString() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
}

public enum AgentProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case codex, claude
    public var id: String { rawValue }
    public var displayName: String { self == .codex ? "Codex" : "Claude Code" }
    public var other: AgentProvider { self == .codex ? .claude : .codex }
}

/// What a stored conversation is for. `coding` is found only in checkpoints
/// written before sessions ran through `SessionConnection`; their sessions are
/// with the tools and in the session list.
public enum AgentExecutionMode: String, Codable, Sendable { case coding, planning }
public enum AgentRunStatus: String, Codable, Sendable { case queued, running, needsInput, succeeded, failed, interrupted, unknown }

public struct AgentReadiness: Codable, Equatable, Sendable {
    public var installed: Bool
    public var authenticated: Bool
    /// Only a sign-in is missing, which the owner can do from here.
    public var needsSignIn: Bool
    public var version: String?
    public var accountDescription: String?
    public var detail: String
    public init(installed: Bool, authenticated: Bool, needsSignIn: Bool = false, version: String? = nil, accountDescription: String? = nil, detail: String) {
        self.installed = installed; self.authenticated = authenticated; self.needsSignIn = needsSignIn; self.version = version
        self.accountDescription = accountDescription; self.detail = detail
    }
}

public struct AgentModel: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public init(id: String, displayName: String) { self.id = id; self.displayName = displayName }
}

/// A planning conversation to start or to go on with.
public struct AgentSessionRequest: Sendable {
    public var conversationID: String
    public var projectID: ProjectID?
    public var workspacePath: String
    public var nativeSessionID: String?
    public var model: String?
    public var outputSchema: RuntimeJSON?
    public var previousUsage: RuntimeTokenUsage?
    /// Whether the provider has recorded `nativeSessionID`; an unconfirmed
    /// ID must be created rather than resumed.
    public var nativeSessionConfirmed: Bool
    public init(conversationID: String, projectID: ProjectID? = nil, workspacePath: String, nativeSessionID: String? = nil, model: String? = nil, outputSchema: RuntimeJSON? = nil, previousUsage: RuntimeTokenUsage? = nil, nativeSessionConfirmed: Bool = true) {
        self.conversationID = conversationID; self.projectID = projectID
        self.workspacePath = workspacePath; self.nativeSessionID = nativeSessionID
        self.model = model; self.outputSchema = outputSchema; self.previousUsage = previousUsage
        self.nativeSessionConfirmed = nativeSessionConfirmed
    }
}

public struct AgentTurnRequest: Sendable {
    public var prompt: String
    public var runID: String
    public var model: String?
    public init(prompt: String, runID: String = UUID().uuidString, model: String? = nil) { self.prompt = prompt; self.runID = runID; self.model = model }
}

public struct AgentSessionBinding: Codable, Equatable, Identifiable, Sendable {
    public var conversationID: String
    public var provider: AgentProvider
    public var nativeSessionID: String
    public var workspacePath: String
    public var projectID: ProjectID?
    public var taskID: String?
    public var mode: AgentExecutionMode
    public var processID: Int32?
    public var isAppOwned: Bool?
    /// False while an app-created session ID has not yet been recorded by the
    /// provider (Claude creates the session only once it accepts a message).
    /// Nil for bindings that predate this field and for external sessions.
    public var nativeSessionConfirmed: Bool?
    public var id: String { conversationID }
    public init(conversationID: String, provider: AgentProvider, nativeSessionID: String, workspacePath: String, projectID: ProjectID? = nil, taskID: String? = nil, mode: AgentExecutionMode = .coding, isAppOwned: Bool? = nil, processID: Int32? = nil, nativeSessionConfirmed: Bool? = nil) {
        self.processID = processID
        self.isAppOwned = isAppOwned
        self.nativeSessionConfirmed = nativeSessionConfirmed
        self.conversationID = conversationID; self.provider = provider; self.nativeSessionID = nativeSessionID
        self.workspacePath = workspacePath; self.projectID = projectID; self.taskID = taskID; self.mode = mode
    }
}

public struct RuntimeTokenUsage: Codable, Equatable, Sendable {
    public var provider: AgentProvider
    public var nativeSessionID: String
    public var inputTokens: Int?
    public var cachedInputTokens: Int?
    public var outputTokens: Int?
    public var totalTokens: Int?
    public var observedAt: Date
    public init(provider: AgentProvider, nativeSessionID: String, inputTokens: Int? = nil, cachedInputTokens: Int? = nil, outputTokens: Int? = nil, totalTokens: Int? = nil, observedAt: Date = Date()) {
        self.provider = provider; self.nativeSessionID = nativeSessionID; self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens; self.outputTokens = outputTokens; self.totalTokens = totalTokens; self.observedAt = observedAt
    }
}

public enum AgentRuntimeEvent: Sendable {
    case binding(AgentSessionBinding)
    case runStarted(runID: String)
    case textDelta(runID: String, text: String)
    case textCompleted(runID: String, text: String)
    case usage(RuntimeTokenUsage)
    case completed(runID: String, status: AgentRunStatus, result: String?, structuredOutput: RuntimeJSON?)
    case diagnostic(String)
    /// The run failed because the sign-in was not taken.
    case signedOut
}

public struct RuntimeConversation: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var provider: AgentProvider
    public var projectID: ProjectID?
    public var taskID: String?
    public var workspacePath: String
    public var mode: AgentExecutionMode
    public var createdAt: Date
    public init(id: String = UUID().uuidString, title: String, provider: AgentProvider, projectID: ProjectID? = nil, taskID: String? = nil, workspacePath: String, mode: AgentExecutionMode = .coding, createdAt: Date = Date()) {
        self.id = id; self.title = title; self.provider = provider; self.projectID = projectID
        self.taskID = taskID; self.workspacePath = workspacePath; self.mode = mode; self.createdAt = createdAt
    }
}

public struct RuntimeRun: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var conversationID: String
    public var status: AgentRunStatus
    public var startedAt: Date
    public var completedAt: Date?
    public var result: String?
    public var structuredOutput: RuntimeJSON?
    public init(id: String = UUID().uuidString, conversationID: String, status: AgentRunStatus = .queued, startedAt: Date = Date()) {
        self.id = id; self.conversationID = conversationID; self.status = status; self.startedAt = startedAt
    }
}

public struct RuntimeMessage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var conversationID: String
    public var runID: String
    public var role: String
    public var text: String
    public var createdAt: Date
    public init(id: String = UUID().uuidString, conversationID: String, runID: String, role: String, text: String, createdAt: Date = Date()) {
        self.id = id; self.conversationID = conversationID; self.runID = runID; self.role = role; self.text = text; self.createdAt = createdAt
    }
}

public struct RuntimeState: Codable, Equatable, Sendable {
    public var conversations: [RuntimeConversation]
    public var runs: [RuntimeRun]
    public var messages: [RuntimeMessage]
    public var bindings: [AgentSessionBinding]
    public var provisionalUsage: [RuntimeTokenUsage]
    public init(conversations: [RuntimeConversation] = [], runs: [RuntimeRun] = [], messages: [RuntimeMessage] = [], bindings: [AgentSessionBinding] = [], provisionalUsage: [RuntimeTokenUsage] = []) {
        self.conversations = conversations; self.runs = runs; self.messages = messages
        self.bindings = bindings; self.provisionalUsage = provisionalUsage
    }
    /// Never replay an acknowledged or uncertain instruction during recovery.
    public mutating func recoverInterruptedRuns(now: Date = Date()) {
        for index in runs.indices where [.queued, .running, .needsInput].contains(runs[index].status) {
            runs[index].status = .unknown; runs[index].completedAt = now
            runs[index].result = "Project Control closed while this ran, so it ended without a confirmed result. Ask again."
        }
    }
}

/// Bounds on conversation history kept in the encrypted checkpoint.
public struct RuntimeHistoryLimits: Equatable, Sendable {
    public var maximumMessagesPerConversation: Int
    public var maximumMessages: Int
    public var maximumToolMessageBytes: Int
    public var maximumMessageBytes: Int
    public var maximumRunResultBytes: Int

    public init(
        maximumMessagesPerConversation: Int = 400,
        maximumMessages: Int = 4_000,
        maximumToolMessageBytes: Int = 32_768,
        maximumMessageBytes: Int = 262_144,
        maximumRunResultBytes: Int = 32_768
    ) {
        self.maximumMessagesPerConversation = maximumMessagesPerConversation
        self.maximumMessages = maximumMessages
        self.maximumToolMessageBytes = maximumToolMessageBytes
        self.maximumMessageBytes = maximumMessageBytes
        self.maximumRunResultBytes = maximumRunResultBytes
    }

    public static let `default` = RuntimeHistoryLimits()
}

extension RuntimeState {
    /// Run states whose messages and results are still changing.
    public static let activeRunStatuses: Set<AgentRunStatus> = [.queued, .running, .needsInput]

    /// Caps retained history: oversized finished text is truncated with a
    /// marker, then the oldest messages are dropped, first per conversation
    /// and then across all conversations. Messages and results of active runs
    /// are never changed. Returns whether anything was removed or shortened.
    @discardableResult
    public mutating func applyHistoryLimits(_ limits: RuntimeHistoryLimits = .default) -> Bool {
        let active = Set(runs.filter { Self.activeRunStatuses.contains($0.status) }.map(\.id))
        var changed = false
        for index in messages.indices where !active.contains(messages[index].runID) {
            let limit = messages[index].role == "tool" ? limits.maximumToolMessageBytes : limits.maximumMessageBytes
            if let shortened = Self.truncated(messages[index].text, toBytes: limit) {
                messages[index].text = shortened; changed = true
            }
        }
        for index in runs.indices where !active.contains(runs[index].id) {
            if let result = runs[index].result,
               let shortened = Self.truncated(result, toBytes: limits.maximumRunResultBytes) {
                runs[index].result = shortened; changed = true
            }
        }

        var remove = Set<String>()
        for messages in Dictionary(grouping: messages, by: \.conversationID).values {
            let removable = messages.filter { !active.contains($0.runID) }
            let excess = messages.count - limits.maximumMessagesPerConversation
            if excess > 0 { remove.formUnion(removable.prefix(excess).map(\.id)) }
        }
        let globalExcess = messages.count - remove.count - limits.maximumMessages
        if globalExcess > 0 {
            remove.formUnion(
                messages.filter { !active.contains($0.runID) && !remove.contains($0.id) }
                    .prefix(globalExcess).map(\.id)
            )
        }
        if !remove.isEmpty {
            messages.removeAll { remove.contains($0.id) }
            changed = true
        }
        return changed
    }

    /// Keeps the end of `text` (the latest output) within `limit` bytes,
    /// behind a marker that says how much was dropped.
    public static func truncated(_ text: String, toBytes limit: Int) -> String? {
        guard text.utf8.count > limit else { return nil }
        let omitted = text.utf8.count
        let marker = "[earlier output not retained; \(omitted) bytes in total] …\n"
        var kept = Substring(text)
        let budget = max(0, limit - marker.utf8.count)
        while kept.utf8.count > budget { kept = kept.dropFirst(max(1, (kept.utf8.count - budget) / 4)) }
        return marker + String(kept)
    }
}

public enum AgentRuntimeError: Error, LocalizedError, Sendable {
    case unavailable(String), protocolFailure(String), activeSession, workspaceMismatch, unsupportedSession, missingSession, activeRun, invalidApproval
    /// Nobody is signed in to the tool, so it can do nothing.
    case signedOut(AgentProvider)
    /// It took too long, which says nothing about the tool.
    case noAnswer(AgentProvider)
    public var errorDescription: String? {
        switch self {
        case let .unavailable(message), let .protocolFailure(message): message
        case .activeSession: "This conversation is in use somewhere else. Try again when it is finished there, or start a new one."
        case .workspaceMismatch: "This conversation belongs to another folder."
        case .unsupportedSession: "This conversation cannot go on here. Start a new one."
        case .missingSession: "This conversation has not started yet. Send it something first."
        case .activeRun: "This conversation is still working on what you sent last."
        case .invalidApproval: "This request is not open any more."
        case let .signedOut(provider): "You are not signed in to \(provider.displayName)" + (provider == .claude ? " with your Claude plan." : ".")
        case let .noAnswer(provider): "\(provider.displayName) did not answer in time. This Mac may be very busy."
        }
    }
}
