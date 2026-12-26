import Foundation

/// Local transcript counters are usage evidence, never provider billing or quota.
public struct TokenCounters: Codable, Hashable, Sendable {
    public var inputTokens: Int64?
    public var cachedInputTokens: Int64?
    public var uncachedInputTokens: Int64?
    public var cacheCreationInputTokens: Int64?
    public var cacheReadInputTokens: Int64?
    public var outputTokens: Int64?
    public var reasoningOutputTokens: Int64?
    public var totalTokens: Int64?
    public var contextTokens: Int64?
    public var remainingTokens: Int64?
    public var modelContextWindow: Int64?

    public init(inputTokens: Int64? = nil, cachedInputTokens: Int64? = nil,
                uncachedInputTokens: Int64? = nil, cacheCreationInputTokens: Int64? = nil,
                cacheReadInputTokens: Int64? = nil, outputTokens: Int64? = nil,
                reasoningOutputTokens: Int64? = nil, totalTokens: Int64? = nil,
                contextTokens: Int64? = nil, remainingTokens: Int64? = nil,
                modelContextWindow: Int64? = nil) {
        self.inputTokens = inputTokens; self.cachedInputTokens = cachedInputTokens
        self.uncachedInputTokens = uncachedInputTokens; self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens; self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens; self.totalTokens = totalTokens
        self.contextTokens = contextTokens; self.remainingTokens = remainingTokens
        self.modelContextWindow = modelContextWindow
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens", cachedInputTokens = "cached_input_tokens"
        case uncachedInputTokens = "uncached_input_tokens", cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens", outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens", totalTokens = "total_tokens"
        case contextTokens = "context_tokens", remainingTokens = "remaining_tokens"
        case modelContextWindow = "model_context_window"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func counter(_ key: CodingKeys) throws -> Int64? {
            let value = try container.decodeIfPresent(Int64.self, forKey: key)
            if let value, value < 0 { throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Usage counters must be nonnegative.") }
            return value
        }
        self.init(inputTokens: try counter(.inputTokens), cachedInputTokens: try counter(.cachedInputTokens),
            uncachedInputTokens: try counter(.uncachedInputTokens), cacheCreationInputTokens: try counter(.cacheCreationInputTokens),
            cacheReadInputTokens: try counter(.cacheReadInputTokens), outputTokens: try counter(.outputTokens),
            reasoningOutputTokens: try counter(.reasoningOutputTokens), totalTokens: try counter(.totalTokens),
            contextTokens: try counter(.contextTokens), remainingTokens: try counter(.remainingTokens), modelContextWindow: try counter(.modelContextWindow))
    }

    mutating func retainRecordedPeaks(from previous: TokenCounters) -> Bool {
        let keys: [WritableKeyPath<TokenCounters, Int64?>] = [\.inputTokens, \.cachedInputTokens, \.uncachedInputTokens,
            \.cacheCreationInputTokens, \.cacheReadInputTokens, \.outputTokens, \.reasoningOutputTokens, \.totalTokens]
        var decreased = false
        for key in keys {
            if let current = self[keyPath: key], let old = previous[keyPath: key], current < old {
                self[keyPath: key] = old; decreased = true
            }
        }
        return decreased
    }

    public var hasReportedUsage: Bool { totalTokens != nil || inputTokens != nil || outputTokens != nil }

    /// A subtotal is unknown when any contributing thread lacks that counter.
    public static func aggregate(_ values: [TokenCounters]) -> TokenCounters {
        func sum(_ key: KeyPath<TokenCounters, Int64?>) -> Int64? {
            guard !values.isEmpty else { return nil }
            var total: Int64 = 0
            for value in values {
                guard let counter = value[keyPath: key], counter >= 0 else { return nil }
                let result = total.addingReportingOverflow(counter)
                guard !result.overflow else { return nil }
                total = result.partialValue
            }
            return total
        }
        return TokenCounters(inputTokens: sum(\.inputTokens), cachedInputTokens: sum(\.cachedInputTokens),
                             uncachedInputTokens: sum(\.uncachedInputTokens),
                             cacheCreationInputTokens: sum(\.cacheCreationInputTokens),
                             cacheReadInputTokens: sum(\.cacheReadInputTokens), outputTokens: sum(\.outputTokens),
                             reasoningOutputTokens: sum(\.reasoningOutputTokens), totalTokens: sum(\.totalTokens))
    }

    func reconciled(with newer: TokenCounters) -> TokenCounters {
        func maximum(_ old: Int64?, _ new: Int64?) -> Int64? {
            switch (old, new) { case let (a?, b?): max(a, b); case let (a?, nil): a; case let (nil, b?): b; default: nil }
        }
        return TokenCounters(inputTokens: maximum(inputTokens, newer.inputTokens),
                             cachedInputTokens: maximum(cachedInputTokens, newer.cachedInputTokens),
                             uncachedInputTokens: maximum(uncachedInputTokens, newer.uncachedInputTokens),
                             cacheCreationInputTokens: maximum(cacheCreationInputTokens, newer.cacheCreationInputTokens),
                             cacheReadInputTokens: maximum(cacheReadInputTokens, newer.cacheReadInputTokens),
                             outputTokens: maximum(outputTokens, newer.outputTokens),
                             reasoningOutputTokens: maximum(reasoningOutputTokens, newer.reasoningOutputTokens),
                             totalTokens: maximum(totalTokens, newer.totalTokens), contextTokens: newer.contextTokens ?? contextTokens,
                             remainingTokens: newer.remainingTokens ?? remainingTokens,
                             modelContextWindow: newer.modelContextWindow ?? modelContextWindow)
    }
}

public struct TokenProviderHealth: Codable, Hashable, Sendable {
    public let provider: String
    public let status: String
    public let observedAt: Date?
    public init(provider: String, status: String, observedAt: Date? = nil) {
        self.provider = provider; self.status = status; self.observedAt = observedAt
    }
}

public struct TokenUsageHealth: Codable, Hashable, Sendable {
    public var status: String
    public var providers: [TokenProviderHealth]
    public var isStale: Bool
    public var isPartial: Bool
    public var errorCode: String?
    public init(status: String, providers: [TokenProviderHealth] = [], isStale: Bool = false,
                isPartial: Bool = false, errorCode: String? = nil) {
        self.status = status; self.providers = providers; self.isStale = isStale
        self.isPartial = isPartial; self.errorCode = errorCode
    }
}

public struct TokenUsageEntity: Identifiable, Codable, Hashable, Sendable {
    public let entityKey: String
    public let provider: String
    public let sessionID: String?
    public let threadID: String?
    public let taskID: String?
    public let projectKey: String?
    public let workspacePath: String?
    public let projectRoot: String?
    public var counters: TokenCounters
    public let usageStatus: String
    public let monitorState: String
    public var isStale: Bool
    public var isProvisional: Bool
    public var counterResetDetected: Bool?
    public let observedAt: Date?
    public var id: String { provider + ":" + entityKey }

    public init(entityKey: String, provider: String, sessionID: String? = nil, threadID: String? = nil,
                taskID: String? = nil, projectKey: String? = nil, workspacePath: String? = nil,
                projectRoot: String? = nil, counters: TokenCounters = TokenCounters(), usageStatus: String = "ok",
                monitorState: String = "idle", isStale: Bool = false, isProvisional: Bool = false,
                observedAt: Date? = nil, counterResetDetected: Bool? = nil) {
        self.entityKey = entityKey; self.provider = provider; self.sessionID = sessionID
        self.threadID = threadID; self.taskID = taskID; self.projectKey = projectKey
        self.workspacePath = workspacePath; self.projectRoot = projectRoot; self.counters = counters
        self.usageStatus = usageStatus; self.monitorState = monitorState; self.isStale = isStale
        self.isProvisional = isProvisional; self.observedAt = observedAt
        self.counterResetDetected = counterResetDetected
    }
}

public struct TokenUsageProject: Identifiable, Codable, Hashable, Sendable {
    public let projectKey: String
    public let projectRoot: String?
    public let counters: TokenCounters
    public let threadCount: Int
    public let taskCount: Int
    public let usageStatus: String
    public var id: String { projectKey }
    public init(projectKey: String, projectRoot: String?, counters: TokenCounters, threadCount: Int,
                taskCount: Int, usageStatus: String = "ok") {
        self.projectKey = projectKey; self.projectRoot = projectRoot; self.counters = counters
        self.threadCount = threadCount; self.taskCount = taskCount; self.usageStatus = usageStatus
    }
}

public struct TokenHistoryPoint: Codable, Hashable, Sendable {
    public let observedAt: Date
    public let counters: TokenCounters
    public let deltaTokens: Int64?
    public let isStale: Bool
    public init(observedAt: Date, counters: TokenCounters, deltaTokens: Int64?, isStale: Bool) {
        self.observedAt = observedAt; self.counters = counters; self.deltaTokens = deltaTokens; self.isStale = isStale
    }
}

public struct AgentLoopTokenUsage: Identifiable, Codable, Hashable, Sendable {
    public let runID: String
    public let projectKey: String
    public let counters: TokenCounters
    public let status: String
    public let telemetryStatus: String
    public var id: String { projectKey + ":" + runID }
    public init(runID: String, projectKey: String, counters: TokenCounters, status: String, telemetryStatus: String) {
        self.runID = runID; self.projectKey = projectKey; self.counters = counters
        self.status = status; self.telemetryStatus = telemetryStatus
    }
}

public struct TokenWorkspaceBinding: Codable, Hashable, Sendable {
    public let projectID: ProjectID
    public let canonicalWorkspacePath: String
    public init(projectID: ProjectID, canonicalWorkspacePath: String) {
        self.projectID = projectID; self.canonicalWorkspacePath = canonicalWorkspacePath
    }
}

public struct NativeTokenUsage: Codable, Hashable, Sendable {
    public let provider: String
    public let sessionID: String
    public let workspacePath: String?
    public let counters: TokenCounters
    public let observedAt: Date
    public init(provider: String, sessionID: String, workspacePath: String? = nil,
                counters: TokenCounters, observedAt: Date) {
        self.provider = provider; self.sessionID = sessionID; self.workspacePath = workspacePath
        self.counters = counters; self.observedAt = observedAt
    }
}

public struct AssignedTokenUsage: Codable, Hashable, Sendable {
    public let projectID: ProjectID?
    public let counters: TokenCounters
    public let threadCount: Int
    public let taskCount: Int
    public let unknownThreadCount: Int
    public let isPartial: Bool
    public let isProvisional: Bool
    public let entities: [TokenUsageEntity]
}

public struct TokenUsageSnapshot: Codable, Hashable, Sendable {
    public let scanID: Int64
    public let capturedAt: Date
    public var health: TokenUsageHealth
    public let projects: [TokenUsageProject]
    public var entities: [TokenUsageEntity]
    public var history: [String: [TokenHistoryPoint]]
    /// What an agent loop reports is kept separate and never added to transcript totals.
    public let agentLoopRuns: [AgentLoopTokenUsage]
    public let historyIsPartial: Bool

    public init(scanID: Int64, capturedAt: Date, health: TokenUsageHealth, projects: [TokenUsageProject] = [],
                entities: [TokenUsageEntity] = [], history: [String: [TokenHistoryPoint]] = [:],
                agentLoopRuns: [AgentLoopTokenUsage] = [], historyIsPartial: Bool = false) {
        self.scanID = scanID; self.capturedAt = capturedAt; self.health = health; self.projects = projects
        self.entities = Self.deduplicated(entities); self.history = history
        self.agentLoopRuns = agentLoopRuns; self.historyIsPartial = historyIsPartial
    }

    public var totalCounters: TokenCounters { TokenCounters.aggregate(Self.deduplicated(entities).map(\.counters)) }

    /// Decreased cumulative session counters are incomplete evidence. Retain recorded peaks,
    /// preserve missing fields, and keep the warning through later scans of that native session.
    public func reconcilingPreviousScan(_ previous: TokenUsageSnapshot?) -> TokenUsageSnapshot {
        guard let previous else { return self }
        var result = self
        for index in result.entities.indices {
            let entity = result.entities[index]
            let identity = entity.threadID ?? entity.sessionID ?? entity.entityKey
            guard let old = previous.entities.first(where: {
                $0.provider == entity.provider && ($0.threadID ?? $0.sessionID ?? $0.entityKey) == identity
            }) else { continue }
            let decreased = result.entities[index].counters.retainRecordedPeaks(from: old.counters)
            if decreased || old.counterResetDetected == true {
                result.entities[index].counterResetDetected = true
                result.entities[index].isProvisional = true
                result.health.isPartial = true
                result.health.errorCode = "counter_reset_detected"
            }
        }
        return result
    }

    public func assignedProjects(bindings: [TokenWorkspaceBinding]) -> [AssignedTokenUsage] {
        let byPath = Dictionary(grouping: bindings, by: { Self.canonicalPath($0.canonicalWorkspacePath) })
        var groups: [ProjectID: [TokenUsageEntity]] = [:]
        var unassigned: [TokenUsageEntity] = []
        for entity in Self.deduplicated(entities) {
            // A concrete workspace takes precedence over the companion's root aggregation.
            let path = entity.workspacePath ?? entity.projectRoot
            let matches = path.map { Set((byPath[Self.canonicalPath($0)] ?? []).map(\.projectID)) } ?? []
            if matches.count == 1, let project = matches.first { groups[project, default: []].append(entity) }
            else { unassigned.append(entity) }
        }
        func summary(_ project: ProjectID?, _ rows: [TokenUsageEntity]) -> AssignedTokenUsage {
            let tasks = Set(rows.compactMap { row in row.taskID.map { row.provider + ":" + $0 } })
            let unknown = rows.filter { !$0.counters.hasReportedUsage }.count
            return AssignedTokenUsage(projectID: project, counters: TokenCounters.aggregate(rows.map(\.counters)),
                                      threadCount: rows.count, taskCount: tasks.count, unknownThreadCount: unknown,
                                      isPartial: health.isPartial || health.isStale || unknown > 0 || rows.contains {
                                          $0.isStale || $0.usageStatus != "ok" || $0.counterResetDetected == true
                                      }, isProvisional: rows.contains(where: \.isProvisional), entities: rows)
        }
        var result = groups.keys.sorted().map { summary($0, groups[$0]!) }
        if !unassigned.isEmpty { result.append(summary(nil, unassigned)) }
        return result
    }

    public func reconciling(nativeUsage: [NativeTokenUsage]) -> TokenUsageSnapshot {
        var result = self
        for native in nativeUsage where ["codex", "claude"].contains(native.provider) && !native.sessionID.isEmpty {
            if let index = result.entities.firstIndex(where: {
                $0.provider == native.provider && ($0.sessionID == native.sessionID || $0.threadID == native.sessionID)
            }) {
                let existing = result.entities[index]
                guard existing.observedAt.map({ native.observedAt > $0 }) ?? true else { continue }
                let merged = existing.counters.reconciled(with: native.counters)
                if merged != existing.counters {
                    result.entities[index].counters = merged
                    result.entities[index].isProvisional = true
                }
            } else {
                result.entities.append(TokenUsageEntity(entityKey: "native:" + native.sessionID, provider: native.provider,
                    sessionID: native.sessionID, threadID: native.sessionID, taskID: native.sessionID,
                    workspacePath: native.workspacePath, counters: native.counters, usageStatus: "provisional",
                    monitorState: "native_runtime", isProvisional: true, observedAt: native.observedAt))
            }
        }
        result.entities = Self.deduplicated(result.entities)
        return result
    }

    public static func canonicalPath(_ path: String) -> String {
        // Standardize lexical paths only; matching never probes or scans the owner's folders.
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func deduplicated(_ entities: [TokenUsageEntity]) -> [TokenUsageEntity] {
        var unique: [String: TokenUsageEntity] = [:]
        for entity in entities {
            let native = entity.threadID ?? entity.sessionID ?? entity.entityKey
            let key = entity.provider + ":" + native
            if let previous = unique[key] {
                if (entity.observedAt ?? .distantPast) > (previous.observedAt ?? .distantPast) { unique[key] = entity }
            } else { unique[key] = entity }
        }
        return unique.keys.sorted().compactMap { unique[$0] }
    }
}

public struct TokenTrackingState: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var snapshot: TokenUsageSnapshot?
    public var lastErrorCode: String?
    public init(isEnabled: Bool = false, snapshot: TokenUsageSnapshot? = nil, lastErrorCode: String? = nil) {
        self.isEnabled = isEnabled; self.snapshot = snapshot; self.lastErrorCode = lastErrorCode
    }
}
