import Foundation

public struct ContinuityProjectContext: Hashable, Sendable {
    public let snapshot: ProjectSnapshot
    public let repositoryState: RepositoryState?

    public init(
        snapshot: ProjectSnapshot,
        repositoryState: RepositoryState?
    ) {
        self.snapshot = snapshot
        self.repositoryState = repositoryState
    }
}

public enum ContinuityContextGap: String, Codable, CaseIterable, Sendable {
    case repositoryBindingMissing = "repository_binding_missing"
    case currentRevisionEvidenceMissing = "current_revision_evidence_missing"
    case staleProjection = "stale_projection"
    case incompleteCoverage = "incomplete_coverage"

    public var ruleID: String {
        "continuity.context.\(rawValue).v1"
    }
}

public enum ContinuitySuggestionPriority: Int, Codable, Comparable, Sendable {
    case p1 = 1
    case p2 = 2
    case p3 = 3

    public static func < (
        lhs: ContinuitySuggestionPriority,
        rhs: ContinuitySuggestionPriority
    ) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ContinuitySessionEvent: Codable, Equatable, Sendable {
    public let sessionID: SessionID
    public let sourceID: SourceID
    public let lifecycle: SessionLifecycle
    public let observedAt: Date

    public init(
        sessionID: SessionID,
        sourceID: SourceID,
        lifecycle: SessionLifecycle,
        observedAt: Date
    ) {
        self.sessionID = sessionID
        self.sourceID = sourceID
        self.lifecycle = lifecycle
        self.observedAt = observedAt
    }
}

/// Provider-neutral continuity data. Events are ordered oldest-first so the
/// handoff between sources remains intelligible without exposing transcripts.
public struct CrossProviderSessionContinuity: Codable, Equatable, Sendable {
    public let events: [ContinuitySessionEvent]
    public let sourceCount: Int

    public init(events: [ContinuitySessionEvent], sourceCount: Int) {
        self.events = events
        self.sourceCount = sourceCount
    }
}

public struct ContinuitySuggestion: Identifiable, Codable, Equatable, Sendable {
    public let projectID: ProjectID
    public let priority: ContinuitySuggestionPriority
    public let ruleID: String
    public let title: String
    public let explanation: String
    public let recommendedAction: String
    public let contextGaps: [ContinuityContextGap]
    public let continuity: CrossProviderSessionContinuity
    public let requiresExplicitConfirmation: Bool

    public init(
        projectID: ProjectID,
        priority: ContinuitySuggestionPriority,
        ruleID: String,
        title: String,
        explanation: String,
        recommendedAction: String,
        contextGaps: [ContinuityContextGap],
        continuity: CrossProviderSessionContinuity
    ) {
        self.projectID = projectID
        self.priority = priority
        self.ruleID = ruleID
        self.title = title
        self.explanation = explanation
        self.recommendedAction = recommendedAction
        self.contextGaps = contextGaps
        self.continuity = continuity
        // Confirmation is a contract invariant, not a caller preference.
        self.requiresExplicitConfirmation = true
    }

    public var id: String { "\(projectID.rawValue):\(ruleID)" }
    public var isContextComplete: Bool { contextGaps.isEmpty }

    /// Suggestions are advisory. There is deliberately no dispatch closure,
    /// command, URL, or provider mutation token in this value.
    public var allowsAutomaticDispatch: Bool { false }
}

public struct ContinuitySuggestionReport: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let suggestions: [ContinuitySuggestion]

    public init(generatedAt: Date, suggestions: [ContinuitySuggestion]) {
        self.generatedAt = generatedAt
        self.suggestions = suggestions
    }
}

/// Produces one deterministic, explainable next-work suggestion per eligible
/// project. Input order never affects output order or rule selection.
public struct ContinuitySuggestionEngine: Sendable {
    public enum RuleID {
        public static let refreshContext = "continuity.selection.refresh-context.v1"
        public static let ownerDecision = "continuity.selection.owner-decision.v1"
        public static let sessionNeedsInput =
            "continuity.selection.session-needs-input.v1"
        public static let resolveBlocker = "continuity.selection.resolve-blocker.v1"
        public static let explicitNextAction =
            "continuity.selection.explicit-next-action.v1"
        public static let resumeActiveWork =
            "continuity.selection.resume-active-work.v1"
        public static let reviewDormantWork =
            "continuity.selection.review-dormant-work.v1"
    }

    public init() {}

    public func suggest(
        from contexts: [ContinuityProjectContext],
        generatedAt: Date = Date()
    ) -> ContinuitySuggestionReport {
        let unique = latestContexts(contexts)
        let suggestions = unique
            .compactMap(makeSuggestion)
            .sorted(by: suggestionComesFirst)
        return ContinuitySuggestionReport(
            generatedAt: generatedAt,
            suggestions: suggestions
        )
    }
}

private extension ContinuitySuggestionEngine {
    func latestContexts(
        _ contexts: [ContinuityProjectContext]
    ) -> [ContinuityProjectContext] {
        var latest: [ProjectID: ContinuityProjectContext] = [:]
        for context in contexts {
            let id = context.snapshot.id
            guard let existing = latest[id] else {
                latest[id] = context
                continue
            }
            if context.snapshot.asOf > existing.snapshot.asOf
                || (context.snapshot.asOf == existing.snapshot.asOf
                    && contextTieKey(context) > contextTieKey(existing)) {
                latest[id] = context
            }
        }
        return latest.values.sorted { $0.snapshot.id < $1.snapshot.id }
    }

    func contextTieKey(_ context: ContinuityProjectContext) -> String {
        [
            context.snapshot.displayName,
            context.snapshot.activity.rawValue,
            context.snapshot.deliveryStage.rawValue,
            context.snapshot.gateStatus.rawValue,
            context.snapshot.blocker.rawValue,
            context.repositoryState?.revision ?? "",
            context.repositoryState?.dirtyFingerprint ?? "",
        ].joined(separator: "\u{1f}")
    }

    func makeSuggestion(
        _ context: ContinuityProjectContext
    ) -> ContinuitySuggestion? {
        let snapshot = context.snapshot
        guard snapshot.presence != .absent else { return nil }
        guard snapshot.activity != .finished, snapshot.deliveryStage != .retired else {
            return nil
        }

        let continuity = makeContinuity(snapshot.sessions)
        let gaps = contextGaps(context)
        if !gaps.isEmpty {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p1,
                ruleID: RuleID.refreshContext,
                title: "Read the project again",
                explanation: gaps
                    .map(\.ruleID)
                    .joined(separator: ", "),
                recommendedAction:
                    "Read the repository and its sources again before handing this over.",
                contextGaps: gaps,
                continuity: continuity
            )
        }

        if snapshot.ownerGateOpen
            || snapshot.blocker == .owner
            || snapshot.attentionItems.contains(where: { $0.kind == .ownerDecision }) {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p1,
                ruleID: RuleID.ownerDecision,
                title: "Your decision is needed",
                explanation:
                    "Only the owner can settle this, and nothing else comes before it.",
                recommendedAction:
                    "Look at the evidence and record a decision.",
                contextGaps: [],
                continuity: continuity
            )
        }

        if snapshot.sessions.contains(where: { $0.lifecycle == .needsInput }) {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p1,
                ruleID: RuleID.sessionNeedsInput,
                title: "A session waits for an answer",
                explanation:
                    "At least one recorded session says it needs input.",
                recommendedAction:
                    "Open that session and answer it.",
                contextGaps: [],
                continuity: continuity
            )
        }

        if snapshot.gateStatus == .noGo
            || snapshot.activity == .blocked
            || [.technical, .security, .external, .release].contains(snapshot.blocker) {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p1,
                ruleID: RuleID.resolveBlocker,
                title: "Something blocks this project",
                explanation:
                    "The release gate says no-go, or a blocker is recorded.",
                recommendedAction:
                    "Look at what blocks it and decide the next step.",
                contextGaps: [],
                continuity: continuity
            )
        }

        if let nextAction = normalizedNextAction(snapshot.nextAction) {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p2,
                ruleID: RuleID.explicitNextAction,
                title: "Continue with the recorded next step",
                explanation:
                    "The records match the files and name a next step.",
                recommendedAction: nextAction,
                contextGaps: [],
                continuity: continuity
            )
        }

        if snapshot.activity == .active
            || snapshot.activity == .waiting
            || snapshot.activity == .paused
            || snapshot.sessions.contains(where: {
                [.queued, .running, .stale].contains($0.lifecycle)
            }) {
            return ContinuitySuggestion(
                projectID: snapshot.id,
                priority: .p2,
                ruleID: RuleID.resumeActiveWork,
                title: "Continue the work in progress",
                explanation:
                    "The project or a recorded session is still active, waiting, paused, or out of date.",
                recommendedAction:
                    "Look at the latest results and choose the next step.",
                contextGaps: [],
                continuity: continuity
            )
        }

        return ContinuitySuggestion(
            projectID: snapshot.id,
            priority: .p3,
            ruleID: RuleID.reviewDormantWork,
            title: "No next step is recorded",
            explanation:
                "The records are current, and nothing in them asks for a decision.",
            recommendedAction:
                "Decide whether to resume, pause, finish, or retire this project.",
            contextGaps: [],
            continuity: continuity
        )
    }

    func contextGaps(
        _ context: ContinuityProjectContext
    ) -> [ContinuityContextGap] {
        var gaps: [ContinuityContextGap] = []
        guard let repository = context.repositoryState else {
            gaps.append(.repositoryBindingMissing)
            if context.snapshot.isStale {
                gaps.append(.staleProjection)
            }
            if context.snapshot.coverage != .complete {
                gaps.append(.incompleteCoverage)
            }
            return gaps
        }

        let hasExactEvidence = context.snapshot.evidence.contains { projected in
            projected.freshness == .current
                && projected.item.revision == repository.revision
                && projected.item.dirtyFingerprint == repository.dirtyFingerprint
        }
        if !hasExactEvidence {
            gaps.append(.currentRevisionEvidenceMissing)
        }
        if context.snapshot.isStale {
            gaps.append(.staleProjection)
        }
        if context.snapshot.coverage != .complete {
            gaps.append(.incompleteCoverage)
        }
        return gaps
    }

    func makeContinuity(
        _ sessions: [SessionSnapshot]
    ) -> CrossProviderSessionContinuity {
        let events = sessions.map {
            ContinuitySessionEvent(
                sessionID: $0.id,
                sourceID: $0.sourceID,
                lifecycle: $0.lifecycle,
                observedAt: $0.observedAt
            )
        }.sorted { lhs, rhs in
            if lhs.observedAt != rhs.observedAt {
                return lhs.observedAt < rhs.observedAt
            }
            if lhs.sourceID != rhs.sourceID {
                return lhs.sourceID < rhs.sourceID
            }
            return lhs.sessionID < rhs.sessionID
        }
        return CrossProviderSessionContinuity(
            events: events,
            sourceCount: Set(events.map(\.sourceID)).count
        )
    }

    func normalizedNextAction(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func suggestionComesFirst(
        _ lhs: ContinuitySuggestion,
        _ rhs: ContinuitySuggestion
    ) -> Bool {
        if lhs.priority != rhs.priority {
            return lhs.priority < rhs.priority
        }
        if lhs.projectID != rhs.projectID {
            return lhs.projectID < rhs.projectID
        }
        return lhs.ruleID < rhs.ruleID
    }
}
