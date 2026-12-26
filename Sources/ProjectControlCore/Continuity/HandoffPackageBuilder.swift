import CryptoKit
import Foundation

public struct HandoffPackagePolicy: Equatable, Sendable {
    public static let `default` = HandoffPackagePolicy()

    public let maximumPackageBytes: Int
    public let maximumTextBytes: Int
    public let maximumEvidenceItems: Int
    public let maximumSessionItems: Int

    public init(
        maximumPackageBytes: Int = 32 * 1_024,
        maximumTextBytes: Int = 2 * 1_024,
        maximumEvidenceItems: Int = 24,
        maximumSessionItems: Int = 24
    ) {
        self.maximumPackageBytes = max(1, maximumPackageBytes)
        self.maximumTextBytes = max(1, maximumTextBytes)
        self.maximumEvidenceItems = max(0, maximumEvidenceItems)
        self.maximumSessionItems = max(0, maximumSessionItems)
    }
}

public enum HandoffRuleID {
    public static let opaqueIdentifiers = "handoff.privacy.opaque-identifiers.v1"
    public static let excludeNativeReference =
        "handoff.privacy.exclude-native-reference.v1"
    public static let redactSecret = "handoff.redaction.secret.v1"
    public static let redactURL = "handoff.redaction.url.v1"
    public static let redactPath = "handoff.redaction.local-path.v1"
    public static let redactEmail = "handoff.redaction.email.v1"
    public static let redactControlCharacter =
        "handoff.redaction.control-character.v1"
    public static let truncateText = "handoff.bound.truncate-text.v1"
    public static let currentEvidenceOnly =
        "handoff.bound.current-revision-evidence-only.v1"
    public static let evidenceItemLimit = "handoff.bound.evidence-item-limit.v1"
    public static let sessionItemLimit = "handoff.bound.session-item-limit.v1"
    public static let packageByteLimit = "handoff.bound.package-byte-limit.v1"
}

public struct HandoffProjectSummary: Codable, Equatable, Sendable {
    public let opaqueProjectID: String
    public let displayName: String
    public let activity: ActivityState
    public let deliveryStage: DeliveryStage
    public let gateStatus: GateStatus
    public let blocker: BlockerKind
}

public struct HandoffRevisionBinding: Codable, Equatable, Sendable {
    public let revision: String
    public let dirtyFingerprint: String
    public let observedAt: Date
}

public struct HandoffSuggestionSummary: Codable, Equatable, Sendable {
    public let selectionRuleID: String
    public let explanation: String
    public let recommendedAction: String
}

public struct HandoffSessionSummary: Codable, Equatable, Sendable {
    public let opaqueSessionID: String
    public let opaqueSourceID: String
    public let lifecycle: SessionLifecycle
    public let observedAt: Date
}

public struct HandoffEvidenceSummary: Codable, Equatable, Sendable {
    public let opaqueEvidenceID: String
    public let opaqueSourceID: String
    public let kind: EvidenceKind
    public let trust: EvidenceTrust
    public let summary: String
    public let observedAt: Date
}

/// A preview-only, command-free package. UI callers must show `encodedJSON`
/// and obtain confirmation before copying it or opening an external workflow.
public struct HandoffPackage: Codable, Equatable, Sendable {
    public static let schemaVersion = "project-control.handoff.v1"

    public let schemaVersion: String
    public let generatedAt: Date
    public let project: HandoffProjectSummary
    public let repository: HandoffRevisionBinding
    public let suggestion: HandoffSuggestionSummary
    public let sessions: [HandoffSessionSummary]
    public let evidence: [HandoffEvidenceSummary]
    public let appliedRuleIDs: [String]
    public let requiresExplicitConfirmation: Bool
    public let allowsAutomaticDispatch: Bool

    public init(
        generatedAt: Date,
        project: HandoffProjectSummary,
        repository: HandoffRevisionBinding,
        suggestion: HandoffSuggestionSummary,
        sessions: [HandoffSessionSummary],
        evidence: [HandoffEvidenceSummary],
        appliedRuleIDs: [String]
    ) {
        schemaVersion = Self.schemaVersion
        self.generatedAt = generatedAt
        self.project = project
        self.repository = repository
        self.suggestion = suggestion
        self.sessions = sessions
        self.evidence = evidence
        self.appliedRuleIDs = appliedRuleIDs
        requiresExplicitConfirmation = true
        allowsAutomaticDispatch = false
    }
}

public struct HandoffPackagePreview: Equatable, Sendable {
    public let package: HandoffPackage
    public let encodedJSON: Data

    public init(package: HandoffPackage, encodedJSON: Data) {
        self.package = package
        self.encodedJSON = encodedJSON
    }

    public var text: String {
        String(decoding: encodedJSON, as: UTF8.self)
    }
}

public enum HandoffPackageBuildError: Error, Equatable, Sendable {
    case suggestionProjectMismatch
    case contextIncomplete
    case missingRepositoryBinding
    case invalidRepositoryBinding
    case packageTooLarge
}

/// Builds a deterministic, bounded and redacted handoff preview. It performs
/// no clipboard, file, URL, or provider action.
public struct HandoffPackageBuilder: Sendable {
    public let policy: HandoffPackagePolicy

    public init(policy: HandoffPackagePolicy = .default) {
        self.policy = policy
    }

    public func build(
        context: ContinuityProjectContext,
        suggestion: ContinuitySuggestion,
        generatedAt: Date = Date()
    ) throws -> HandoffPackagePreview {
        guard context.snapshot.id == suggestion.projectID else {
            throw HandoffPackageBuildError.suggestionProjectMismatch
        }
        guard suggestion.isContextComplete else {
            throw HandoffPackageBuildError.contextIncomplete
        }
        guard let repository = context.repositoryState else {
            throw HandoffPackageBuildError.missingRepositoryBinding
        }
        guard !context.snapshot.isStale,
              context.snapshot.coverage == .complete,
              context.snapshot.evidence.contains(where: {
                  $0.freshness == .current
                      && $0.item.revision == repository.revision
                      && $0.item.dirtyFingerprint == repository.dirtyFingerprint
              }) else {
            throw HandoffPackageBuildError.contextIncomplete
        }

        var ruleIDs: Set<String> = [HandoffRuleID.opaqueIdentifiers]
        let redactor = HandoffTextRedactor(maximumBytes: policy.maximumTextBytes)

        let displayName = redactor.redact(context.snapshot.displayName)
        ruleIDs.formUnion(displayName.ruleIDs)
        var explanation = redactor.redact(suggestion.explanation)
        ruleIDs.formUnion(explanation.ruleIDs)
        var recommendedAction = redactor.redact(suggestion.recommendedAction)
        ruleIDs.formUnion(recommendedAction.ruleIDs)
        let revision = redactor.redact(repository.revision)
        let dirtyFingerprint = redactor.redact(repository.dirtyFingerprint)
        // A handoff may redact descriptive text, but it must never truncate or
        // rewrite the exact repository binding it claims to carry.
        guard !repository.revision.isEmpty,
              !repository.dirtyFingerprint.isEmpty,
              revision.value == repository.revision,
              revision.ruleIDs.isEmpty,
              dirtyFingerprint.value == repository.dirtyFingerprint,
              dirtyFingerprint.ruleIDs.isEmpty else {
            throw HandoffPackageBuildError.invalidRepositoryBinding
        }

        let exactEvidence = context.snapshot.evidence
            .filter {
                $0.freshness == .current
                    && $0.item.revision == repository.revision
                    && $0.item.dirtyFingerprint == repository.dirtyFingerprint
            }
            .sorted { lhs, rhs in
                if lhs.item.observedAt != rhs.item.observedAt {
                    return lhs.item.observedAt > rhs.item.observedAt
                }
                return lhs.item.id < rhs.item.id
            }
        if exactEvidence.count != context.snapshot.evidence.count {
            ruleIDs.insert(HandoffRuleID.currentEvidenceOnly)
        }
        if context.snapshot.evidence.contains(where: { $0.item.reference != nil }) {
            ruleIDs.insert(HandoffRuleID.excludeNativeReference)
        }

        var evidence: [HandoffEvidenceSummary] = []
        for projected in exactEvidence.prefix(policy.maximumEvidenceItems) {
            let summary = redactor.redact(projected.item.summary)
            ruleIDs.formUnion(summary.ruleIDs)
            evidence.append(
                HandoffEvidenceSummary(
                    opaqueEvidenceID: Self.opaqueID(
                        namespace: "evidence",
                        value: projected.item.id.rawValue
                    ),
                    opaqueSourceID: Self.opaqueID(
                        namespace: "source",
                        value: projected.item.sourceID.rawValue
                    ),
                    kind: projected.item.kind,
                    trust: projected.item.trust,
                    summary: summary.value,
                    observedAt: projected.item.observedAt
                )
            )
        }
        if exactEvidence.count > evidence.count {
            ruleIDs.insert(HandoffRuleID.evidenceItemLimit)
        }

        let sortedSessions = suggestion.continuity.events.sorted { lhs, rhs in
            if lhs.observedAt != rhs.observedAt {
                return lhs.observedAt > rhs.observedAt
            }
            if lhs.sourceID != rhs.sourceID {
                return lhs.sourceID < rhs.sourceID
            }
            return lhs.sessionID < rhs.sessionID
        }
        var sessions = sortedSessions.prefix(policy.maximumSessionItems).map {
            HandoffSessionSummary(
                opaqueSessionID: Self.opaqueID(
                    namespace: "session",
                    value: $0.sessionID.rawValue
                ),
                opaqueSourceID: Self.opaqueID(
                    namespace: "source",
                    value: $0.sourceID.rawValue
                ),
                lifecycle: $0.lifecycle,
                observedAt: $0.observedAt
            )
        }
        if sortedSessions.count > sessions.count {
            ruleIDs.insert(HandoffRuleID.sessionItemLimit)
        }

        let project = HandoffProjectSummary(
            opaqueProjectID: Self.opaqueID(
                namespace: "project",
                value: context.snapshot.id.rawValue
            ),
            displayName: displayName.value,
            activity: context.snapshot.activity,
            deliveryStage: context.snapshot.deliveryStage,
            gateStatus: context.snapshot.gateStatus,
            blocker: context.snapshot.blocker
        )
        let binding = HandoffRevisionBinding(
            revision: revision.value,
            dirtyFingerprint: dirtyFingerprint.value,
            observedAt: repository.observedAt
        )

        func makePackage() -> HandoffPackage {
            HandoffPackage(
                generatedAt: generatedAt,
                project: project,
                repository: binding,
                suggestion: HandoffSuggestionSummary(
                    selectionRuleID: suggestion.ruleID,
                    explanation: explanation.value,
                    recommendedAction: recommendedAction.value
                ),
                sessions: sessions,
                evidence: evidence,
                appliedRuleIDs: ruleIDs.sorted()
            )
        }

        var package = makePackage()
        var encoded = try Self.encode(package)
        while encoded.count > policy.maximumPackageBytes, !evidence.isEmpty {
            evidence.removeLast()
            ruleIDs.insert(HandoffRuleID.packageByteLimit)
            package = makePackage()
            encoded = try Self.encode(package)
        }
        while encoded.count > policy.maximumPackageBytes, !sessions.isEmpty {
            sessions.removeLast()
            ruleIDs.insert(HandoffRuleID.packageByteLimit)
            package = makePackage()
            encoded = try Self.encode(package)
        }

        var reducedTextLimit = policy.maximumTextBytes
        while encoded.count > policy.maximumPackageBytes, reducedTextLimit > 16 {
            reducedTextLimit = max(16, reducedTextLimit / 2)
            explanation = HandoffTextRedactor(maximumBytes: reducedTextLimit)
                .redact(explanation.value)
            recommendedAction = HandoffTextRedactor(maximumBytes: reducedTextLimit)
                .redact(recommendedAction.value)
            ruleIDs.insert(HandoffRuleID.packageByteLimit)
            ruleIDs.insert(HandoffRuleID.truncateText)
            package = makePackage()
            encoded = try Self.encode(package)
        }

        guard encoded.count <= policy.maximumPackageBytes else {
            throw HandoffPackageBuildError.packageTooLarge
        }
        return HandoffPackagePreview(package: package, encodedJSON: encoded)
    }
}

private extension HandoffPackageBuilder {
    static func opaqueID(namespace: String, value: String) -> String {
        SHA256.hash(data: Data("project-control:handoff:\(namespace):\(value)".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func encode(_ package: HandoffPackage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(package)
    }
}

struct HandoffRedactionResult {
    let value: String
    let ruleIDs: Set<String>
}

struct HandoffTextRedactor {
    let maximumBytes: Int

    func redact(_ input: String) -> HandoffRedactionResult {
        var rules: Set<String> = []
        var value = replacingControlCharacters(in: input, rules: &rules)
        // `\b` cannot separate "_" from a keyword ("_" is a word character),
        // so environment-style names such as OPENAI_API_KEY=, GITHUB_TOKEN=,
        // or client_secret= would slip through; use an alphanumeric lookbehind
        // and allow quoted separators and values.
        value = replacing(
            pattern: #"(?i)(?<![A-Za-z0-9])(?:authorization\s*:\s*bearer|bearer|api[_-]?key|access[_-]?token|token|password|passwd|secret)["']?\s*(?:[:=]\s*)?["']?[A-Za-z0-9._~+/=-]{4,}"#,
            in: value,
            with: "[redacted-secret]",
            ruleID: HandoffRuleID.redactSecret,
            rules: &rules
        )
        // Well-known credential shapes that carry no keyword at all.
        value = replacing(
            pattern: #"(?<![A-Za-z0-9])(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35})"#,
            in: value,
            with: "[redacted-secret]",
            ruleID: HandoffRuleID.redactSecret,
            rules: &rules
        )
        value = replacing(
            pattern: #"(?i)\b(?:https?|file|ssh|git|ftp|s3)://[^\s<>\"']+"#,
            in: value,
            with: "[redacted-url]",
            ruleID: HandoffRuleID.redactURL,
            rules: &rules
        )
        // SSH-style remotes (git@host:org/repo) before the email rule, which
        // would otherwise consume "git@host" and leave the repository path.
        value = replacing(
            pattern: #"(?i)(?<![A-Za-z0-9._%+-])[A-Z0-9._-]+@[A-Z0-9.-]+:[^\s,;]+"#,
            in: value,
            with: "[redacted-url]",
            ruleID: HandoffRuleID.redactURL,
            rules: &rules
        )
        value = replacing(
            pattern: #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
            in: value,
            with: "[redacted-email]",
            ruleID: HandoffRuleID.redactEmail,
            rules: &rules
        )
        value = replacing(
            pattern: #"(?<![A-Za-z0-9])(?:~|/)(?:[^\s/]+/)+[^\s,;:]*"#,
            in: value,
            with: "[redacted-path]",
            ruleID: HandoffRuleID.redactPath,
            rules: &rules
        )
        // Home-relative paths spelled through the environment.
        value = replacing(
            pattern: #"\$\{?HOME\}?(?:/[^\s,;:]*)?"#,
            in: value,
            with: "[redacted-path]",
            ruleID: HandoffRuleID.redactPath,
            rules: &rules
        )
        // Relative paths with three or more components (including the rest
        // of an absolute path that contained a space); "and/or" stays.
        value = replacing(
            pattern: #"(?<![A-Za-z0-9/\]])(?:[^\s/\[\]]+/){2,}[^\s,;:\[\]]*"#,
            in: value,
            with: "[redacted-path]",
            ruleID: HandoffRuleID.redactPath,
            rules: &rules
        )
        value = replacing(
            pattern: #"(?i)(?<![A-Za-z0-9])(?:[A-Z]:\\|\\\\)(?:[^\\\s]+\\)+[^\s,;:]*"#,
            in: value,
            with: "[redacted-path]",
            ruleID: HandoffRuleID.redactPath,
            rules: &rules
        )

        let bounded = Self.prefix(value, maximumUTF8Bytes: maximumBytes)
        if bounded != value {
            value = bounded
            rules.insert(HandoffRuleID.truncateText)
        }
        return HandoffRedactionResult(value: value, ruleIDs: rules)
    }

    func replacingControlCharacters(
        in input: String,
        rules: inout Set<String>
    ) -> String {
        var output = ""
        output.reserveCapacity(input.count)
        var changed = false
        for scalar in input.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7f {
                output.append(" ")
                changed = true
            } else if ApprovalDisplay.isHidden(scalar) {
                // Text the owner cannot see must not reach another tool unseen.
                output.append(ApprovalDisplay.visible(String(scalar)).text)
                changed = true
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        if changed {
            rules.insert(HandoffRuleID.redactControlCharacter)
        }
        return output
    }

    func replacing(
        pattern: String,
        in input: String,
        with replacement: String,
        ruleID: String,
        rules: inout Set<String>
    ) -> String {
        guard let expression = try? NSRegularExpression(
            pattern: pattern,
            options: []
        ) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard expression.firstMatch(in: input, options: [], range: range) != nil else {
            return input
        }
        rules.insert(ruleID)
        return expression.stringByReplacingMatches(
            in: input,
            options: [],
            range: range,
            withTemplate: replacement
        )
    }

    static func prefix(_ input: String, maximumUTF8Bytes: Int) -> String {
        guard input.lengthOfBytes(using: .utf8) > maximumUTF8Bytes else {
            return input
        }
        var output = ""
        var count = 0
        for character in input {
            let text = String(character)
            let bytes = text.lengthOfBytes(using: .utf8)
            guard count + bytes <= maximumUTF8Bytes else { break }
            output.append(character)
            count += bytes
        }
        return output
    }
}
