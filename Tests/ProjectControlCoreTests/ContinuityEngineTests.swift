import Foundation
@testable import ProjectControlCore
import Testing

@Suite("Deterministic project continuity")
struct ContinuityEngineTests {
    private let now = Date(timeIntervalSince1970: 1_780_100_000)

    @Test("Suggestion rules and ordering do not depend on input order")
    func deterministicSuggestions() throws {
        let owner = context(
            id: "project-z",
            activity: .waiting,
            ownerGateOpen: true,
            nextAction: "Wait for approval"
        )
        let next = context(
            id: "project-a",
            activity: .active,
            nextAction: "Run the bounded verification"
        )
        let engine = ContinuitySuggestionEngine()

        let first = engine.suggest(
            from: [next, owner],
            generatedAt: now
        )
        let second = engine.suggest(
            from: [owner, next],
            generatedAt: now
        )

        #expect(first == second)
        #expect(first.suggestions.map(\.projectID.rawValue) == ["project-z", "project-a"])
        #expect(
            first.suggestions.map(\.ruleID) == [
                ContinuitySuggestionEngine.RuleID.ownerDecision,
                ContinuitySuggestionEngine.RuleID.explicitNextAction,
            ]
        )
        #expect(first.suggestions.allSatisfy { $0.requiresExplicitConfirmation })
        #expect(first.suggestions.allSatisfy { !$0.allowsAutomaticDispatch })
    }

    @Test("Incomplete revision context yields a refresh suggestion")
    func incompleteContextFailsClosed() throws {
        let snapshot = project(
            id: "missing-context",
            activity: .active,
            nextAction: "Continue"
        )
        let report = ContinuitySuggestionEngine().suggest(
            from: [
                ContinuityProjectContext(
                    snapshot: snapshot,
                    repositoryState: nil
                )
            ],
            generatedAt: now
        )
        let suggestion = try #require(report.suggestions.first)

        #expect(
            suggestion.ruleID
                == ContinuitySuggestionEngine.RuleID.refreshContext
        )
        #expect(suggestion.contextGaps == [.repositoryBindingMissing])
        #expect(!suggestion.isContextComplete)
        #expect(suggestion.explanation.contains(
            ContinuityContextGap.repositoryBindingMissing.ruleID
        ))
        #expect(throws: HandoffPackageBuildError.contextIncomplete) {
            try HandoffPackageBuilder().build(
                context: ContinuityProjectContext(
                    snapshot: snapshot,
                    repositoryState: nil
                ),
                suggestion: suggestion,
                generatedAt: now
            )
        }
    }

    @Test("Cross-provider continuity is oldest-first and provider neutral")
    func crossProviderContinuity() throws {
        let sessions = [
            SessionSnapshot(
                id: SessionID("native-claude-session"),
                lifecycle: .running,
                observedAt: now.addingTimeInterval(20),
                sourceID: SourceID("claude")
            ),
            SessionSnapshot(
                id: SessionID("native-codex-session"),
                lifecycle: .succeeded,
                observedAt: now.addingTimeInterval(10),
                sourceID: SourceID("codex")
            ),
        ]
        let candidate = context(
            id: "cross-provider",
            activity: .active,
            nextAction: nil,
            sessions: sessions
        )
        let suggestion = try #require(
            ContinuitySuggestionEngine().suggest(
                from: [candidate],
                generatedAt: now
            ).suggestions.first
        )

        #expect(suggestion.continuity.sourceCount == 2)
        #expect(
            suggestion.continuity.events.map(\.sourceID.rawValue)
                == ["codex", "claude"]
        )
        #expect(
            suggestion.ruleID
                == ContinuitySuggestionEngine.RuleID.resumeActiveWork
        )
    }

    @Test("Handoff redaction covers environment-style and keyword-less credentials")
    func handoffRedactsEnvironmentCredentials() throws {
        let sensitiveAction = """
        Set OPENAI_API_KEY=sk-proj-abcdefghijklmnop1234 and GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123, \
        then client_secret=clientsecret987 db_password=hunter22 and {"api_key": "quotedkey4567"}.
        """
        let candidate = context(
            id: "project-env-secrets",
            displayName: "Env secrets",
            activity: .active,
            nextAction: sensitiveAction,
            sessions: [],
            evidenceCount: 1,
            evidenceSummary: "Build used sk-ant-api03-abcdefghijklmnopqrstuv and AKIAABCDEFGHIJKLMNOP",
            evidenceReference: nil
        )
        let suggestion = try #require(
            ContinuitySuggestionEngine().suggest(from: [candidate], generatedAt: now).suggestions.first
        )
        let handoff = try HandoffPackageBuilder().build(
            context: candidate,
            suggestion: suggestion,
            generatedAt: now
        )
        for secret in [
            "sk-proj-abcdefghijklmnop1234", "ghp_abcdefghijklmnopqrstuvwxyz0123",
            "clientsecret987", "hunter22", "quotedkey4567",
            "sk-ant-api03-abcdefghijklmnopqrstuv", "AKIAABCDEFGHIJKLMNOP",
        ] {
            #expect(!handoff.text.contains(secret))
        }
        #expect(handoff.package.appliedRuleIDs.contains(HandoffRuleID.redactSecret))
    }

    @Test("Handoff previews are redacted, bounded, opaque, and deterministic")
    func boundedRedactedHandoff() throws {
        let sensitiveAction = """
        Continue in /Users/alice/SecretProject and use token=secret-value.
        See https://internal.example/path and email alice@example.com.
        """
        let sessions = (0..<8).map { index in
            SessionSnapshot(
                id: SessionID("native-session-\(index)"),
                lifecycle: .succeeded,
                observedAt: now.addingTimeInterval(Double(index)),
                sourceID: SourceID(index.isMultiple(of: 2) ? "codex" : "claude")
            )
        }
        let candidate = context(
            id: "/Users/alice/SecretProject",
            displayName: "/Users/alice/SecretProject",
            activity: .active,
            nextAction: sensitiveAction,
            sessions: sessions,
            evidenceCount: 8,
            evidenceSummary:
                "Passed at /private/build/output token=another-secret alice@example.com",
            evidenceReference: "/Users/alice/SecretProject/.agent/result.json"
        )
        let suggestion = try #require(
            ContinuitySuggestionEngine().suggest(
                from: [candidate],
                generatedAt: now
            ).suggestions.first
        )
        let builder = HandoffPackageBuilder(
            policy: HandoffPackagePolicy(
                maximumPackageBytes: 3_500,
                maximumTextBytes: 400,
                maximumEvidenceItems: 3,
                maximumSessionItems: 3
            )
        )

        let first = try builder.build(
            context: candidate,
            suggestion: suggestion,
            generatedAt: now
        )
        let second = try builder.build(
            context: candidate,
            suggestion: suggestion,
            generatedAt: now
        )

        #expect(first == second)
        #expect(first.encodedJSON.count <= 3_500)
        #expect(!first.text.contains("/Users/alice"))
        #expect(!first.text.contains("/private/build"))
        #expect(!first.text.contains("secret-value"))
        #expect(!first.text.contains("another-secret"))
        #expect(!first.text.contains("https://internal.example"))
        #expect(!first.text.contains("alice@example.com"))
        #expect(first.package.sessions.count == 3)
        #expect(first.package.evidence.count == 3)
        #expect(first.package.requiresExplicitConfirmation)
        #expect(!first.package.allowsAutomaticDispatch)
        #expect(first.package.appliedRuleIDs.contains(HandoffRuleID.redactPath))
        #expect(first.package.appliedRuleIDs.contains(HandoffRuleID.redactSecret))
        #expect(first.package.appliedRuleIDs.contains(HandoffRuleID.redactURL))
        #expect(first.package.appliedRuleIDs.contains(HandoffRuleID.redactEmail))
        #expect(
            first.package.appliedRuleIDs.contains(
                HandoffRuleID.excludeNativeReference
            )
        )
        #expect(
            first.package.appliedRuleIDs.contains(HandoffRuleID.evidenceItemLimit)
        )
        #expect(
            first.package.appliedRuleIDs.contains(HandoffRuleID.sessionItemLimit)
        )
        #expect(
            first.package.suggestion.selectionRuleID
                == ContinuitySuggestionEngine.RuleID.explicitNextAction
        )
    }

    @Test("An impossibly small package limit returns an explicit error")
    func packageMinimumBound() throws {
        let candidate = context(
            id: "small-bound",
            activity: .active,
            nextAction: "Continue"
        )
        let suggestion = try #require(
            ContinuitySuggestionEngine().suggest(
                from: [candidate],
                generatedAt: now
            ).suggestions.first
        )
        let builder = HandoffPackageBuilder(
            policy: HandoffPackagePolicy(
                maximumPackageBytes: 64,
                maximumTextBytes: 64,
                maximumEvidenceItems: 0,
                maximumSessionItems: 0
            )
        )

        #expect(throws: HandoffPackageBuildError.packageTooLarge) {
            try builder.build(
                context: candidate,
                suggestion: suggestion,
                generatedAt: now
            )
        }
    }

    @Test("Absent and terminal projects are not proposed")
    func terminalProjectsExcluded() {
        let absent = context(
            id: "absent",
            activity: .active,
            presence: .absent,
            nextAction: "Should not appear"
        )
        let finished = context(
            id: "finished",
            activity: .finished,
            nextAction: "Should not appear"
        )
        let suggestions = ContinuitySuggestionEngine().suggest(
            from: [absent, finished],
            generatedAt: now
        ).suggestions

        #expect(suggestions.isEmpty)
    }
}

private extension ContinuityEngineTests {
    func context(
        id: String,
        displayName: String? = nil,
        activity: ActivityState,
        presence: PresenceState = .present,
        ownerGateOpen: Bool = false,
        nextAction: String?,
        sessions: [SessionSnapshot] = [],
        evidenceCount: Int = 1,
        evidenceSummary: String = "Current Git evidence",
        evidenceReference: String? = nil
    ) -> ContinuityProjectContext {
        let snapshot = project(
            id: id,
            displayName: displayName,
            activity: activity,
            presence: presence,
            ownerGateOpen: ownerGateOpen,
            nextAction: nextAction,
            sessions: sessions,
            evidenceCount: evidenceCount,
            evidenceSummary: evidenceSummary,
            evidenceReference: evidenceReference
        )
        return ContinuityProjectContext(
            snapshot: snapshot,
            repositoryState: RepositoryState(
                revision: "abc123",
                dirtyFingerprint: "clean-fingerprint",
                observedAt: now
            )
        )
    }

    func project(
        id: String,
        displayName: String? = nil,
        activity: ActivityState,
        presence: PresenceState = .present,
        ownerGateOpen: Bool = false,
        nextAction: String?,
        sessions: [SessionSnapshot] = [],
        evidenceCount: Int = 1,
        evidenceSummary: String = "Current Git evidence",
        evidenceReference: String? = nil
    ) -> ProjectSnapshot {
        let projectID = ProjectID(id)
        let sourceID = SourceID("local-git")
        let evidence = (0..<evidenceCount).map { index in
            ProjectedEvidence(
                item: EvidenceItem(
                    id: EvidenceID("evidence-\(id)-\(index)"),
                    projectID: projectID,
                    sourceID: sourceID,
                    kind: .gitState,
                    trust: .localObservation,
                    summary: "\(evidenceSummary) \(index)",
                    reference: evidenceReference,
                    revision: "abc123",
                    dirtyFingerprint: "clean-fingerprint",
                    observedAt: now.addingTimeInterval(Double(index))
                ),
                freshness: .current
            )
        }
        return ProjectSnapshot(
            id: projectID,
            displayName: displayName ?? id,
            asOf: now,
            activity: activity,
            reportedDeliveryStage: .workingMVP,
            deliveryStage: .workingMVP,
            gateStatus: ownerGateOpen ? .conditional : .go,
            ownerGateOpen: ownerGateOpen,
            blocker: ownerGateOpen ? .owner : .none,
            sessions: sessions,
            evidence: evidence,
            sourceStatuses: [],
            coverage: .complete,
            isStale: false,
            absenceConfirmed: presence == .absent,
            nextAction: nextAction,
            attentionItems: [],
            presence: presence
        )
    }
    @Test("Invisible characters in a handoff become visible before another tool reads them")
    func handoffShowsHiddenText() {
        let result = HandoffTextRedactor(maximumBytes: 4_096).redact("Run the tests\u{E0041}\u{202E}\u{200B}\u{7}now")
        #expect(result.value == "Run the tests\\u{E0041}\\u{202E}\\u{200B} now")
        #expect(result.ruleIDs == [HandoffRuleID.redactControlCharacter])
        #expect(HandoffTextRedactor(maximumBytes: 4_096).redact("Naïve café, 日本語, 👍").ruleIDs.isEmpty)
    }

    @Test("handoff redaction covers SSH remotes, home-relative and relative paths")
    func redactionCoversRemotesAndPaths() {
        let redactor = HandoffTextRedactor(maximumBytes: 4_096)
        let text = "Open /Users/Ada Lovelace/Clients/Acme/contract.md and push to git@github.com:acme-corp/payments.git; "
            + "keys in src/keys/prod.pem and $HOME/work/acme, see ssh://git.example.com/repo; and/or later."
        let value = redactor.redact(text).value
        for leaked in ["Acme", "acme-corp", "payments", "prod.pem", "work/acme", "git.example.com", "github.com"] {
            #expect(!value.contains(leaked), "leaked \(leaked): \(value)")
        }
        #expect(value.contains("and/or later"))
    }
}
