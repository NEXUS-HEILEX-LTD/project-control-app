import Foundation

/// The provider named by a user-selected Project Control explicit export.
public enum ExplicitExportProvider: String, Codable, CaseIterable, Sendable {
    case codex
    case claude
}

/// Authorization state reported by the exporter. It is diagnostic input only;
/// it never grants Project Control authority to act on the provider.
public enum ExplicitExportAuthorizationState: String, Codable, Sendable {
    case active
    case loggedOut = "logged_out"
    case revoked
    case partialPermissions = "partial_permissions"
    case providerUnavailable = "provider_unavailable"
    case unknown
}

public enum ExplicitExportCapabilityName: String, Codable, CaseIterable, Sendable {
    case tasks
    case sessions
    case workspaces
    case evidence
    case transcripts
}

public enum ExplicitExportCapabilityAccess: String, Codable, Sendable {
    case granted
    case partial
    case denied
    case unavailable
}

public struct ExplicitExportCapability: Codable, Equatable, Sendable {
    public let name: ExplicitExportCapabilityName
    public let version: Int
    public let access: ExplicitExportCapabilityAccess
    public let required: Bool

    public init(
        name: ExplicitExportCapabilityName,
        version: Int,
        access: ExplicitExportCapabilityAccess,
        required: Bool
    ) {
        self.name = name
        self.version = version
        self.access = access
        self.required = required
    }
}

public enum ExplicitExportSchemaSupport: String, Codable, Sendable {
    case supported
    case unsupportedVersion = "unsupported_version"
    case providerMismatch = "provider_mismatch"
    case malformed
}

/// Result of capability discovery. No record, transcript, or provider-native
/// identifier is included in this value.
public struct ExplicitExportCapabilityProbe: Equatable, Sendable {
    public let provider: ExplicitExportProvider
    public let schemaVersion: String?
    public let support: ExplicitExportSchemaSupport
    public let authorizationState: ExplicitExportAuthorizationState
    public let capabilities: [ExplicitExportCapability]
    public let warnings: [ExplicitExportWarning]

    public init(
        provider: ExplicitExportProvider,
        schemaVersion: String?,
        support: ExplicitExportSchemaSupport,
        authorizationState: ExplicitExportAuthorizationState,
        capabilities: [ExplicitExportCapability],
        warnings: [ExplicitExportWarning]
    ) {
        self.provider = provider
        self.schemaVersion = schemaVersion
        self.support = support
        self.authorizationState = authorizationState
        self.capabilities = capabilities
        self.warnings = warnings
    }
}

public enum ExplicitExportWarningSeverity: String, Codable, Sendable {
    case informational
    case degraded
    case failure
}

/// Fixed warning codes keep diagnostics useful without echoing untrusted
/// provider text, task IDs, transcript content, or filesystem paths.
public enum ExplicitExportWarningCode: String, Codable, Sendable {
    case inputTooLarge = "input_too_large"
    case nestingLimitExceeded = "nesting_limit_exceeded"
    case malformedEnvelope = "malformed_envelope"
    case providerMismatch = "provider_mismatch"
    case unsupportedSchemaVersion = "unsupported_schema_version"
    case unsupportedRequiredCapability = "unsupported_required_capability"
    case unknownOptionalCapability = "unknown_optional_capability"
    case partialCapabilityAccess = "partial_capability_access"
    case authorizationUnavailable = "authorization_unavailable"
    case exportReportedFailure = "export_reported_failure"
    case exportReportedPartialCoverage = "export_reported_partial_coverage"
    case exportTruncated = "export_truncated"
    case recordCountMismatch = "record_count_mismatch"
    case recordLimitReached = "record_limit_reached"
    case recordDecodeFailed = "record_decode_failed"
    case recordRejected = "record_rejected"
    case unknownRecordType = "unknown_record_type"
    case duplicateContentCollision = "duplicate_content_collision"
    case unknownClaimValue = "unknown_claim_value"
    case clockSkewAdjusted = "clock_skew_adjusted"
    case rawTranscriptContentExcluded = "raw_transcript_content_excluded"
    case forbiddenOwnerGatePromotion = "forbidden_owner_gate_promotion"
    case gateRelaxationNotApplied = "gate_relaxation_not_applied"
    case releaseReadyClaimDowngraded = "release_ready_claim_downgraded"
    case evidenceLimitReached = "evidence_limit_reached"
    case evidenceRejected = "evidence_rejected"
    case warningLimitReached = "warning_limit_reached"
}

public struct ExplicitExportWarning: Codable, Equatable, Sendable {
    public let code: ExplicitExportWarningCode
    public let severity: ExplicitExportWarningSeverity
    public let recordIndex: Int?

    public init(
        code: ExplicitExportWarningCode,
        severity: ExplicitExportWarningSeverity,
        recordIndex: Int? = nil
    ) {
        self.code = code
        self.severity = severity
        self.recordIndex = recordIndex
    }

    public var message: String {
        switch code {
        case .inputTooLarge:
            "The selected export exceeds the configured byte limit."
        case .nestingLimitExceeded:
            "The selected export exceeds the configured nesting limit."
        case .malformedEnvelope:
            "The selected export is not a valid supported envelope."
        case .providerMismatch:
            "The export names a different provider."
        case .unsupportedSchemaVersion:
            "The export schema version is not supported."
        case .unsupportedRequiredCapability:
            "A required export capability is not supported."
        case .unknownOptionalCapability:
            "An unknown optional capability was ignored."
        case .partialCapabilityAccess:
            "The export reports incomplete provider permissions."
        case .authorizationUnavailable:
            "The export reports that provider authorization is unavailable."
        case .exportReportedFailure:
            "The exporter reports a failed source read."
        case .exportReportedPartialCoverage:
            "The exporter reports partial source coverage."
        case .exportTruncated:
            "The exporter reports truncated content."
        case .recordCountMismatch:
            "The declared and actual export record counts differ."
        case .recordLimitReached:
            "The configured export record limit was reached."
        case .recordDecodeFailed:
            "An export record could not be decoded and was skipped."
        case .recordRejected:
            "An export record violated the bounded contract and was skipped."
        case .unknownRecordType:
            "An unknown export record type was skipped."
        case .duplicateContentCollision:
            "A duplicate identifier carried different normalized content."
        case .unknownClaimValue:
            "An unknown claim value was ignored."
        case .clockSkewAdjusted:
            "A future provider timestamp was bounded to the import time."
        case .rawTranscriptContentExcluded:
            "Raw prompt, response, or transcript content was excluded."
        case .forbiddenOwnerGatePromotion:
            "A provider claim was not allowed to clear an owner-controlled gate."
        case .gateRelaxationNotApplied:
            "A provider gate claim other than no-go was not applied; only an owner decision can clear or relax a gate."
        case .releaseReadyClaimDowngraded:
            "A provider release-ready claim was retained as release-candidate only."
        case .evidenceLimitReached:
            "The configured evidence limit was reached."
        case .evidenceRejected:
            "An evidence claim was incomplete or unsupported and was skipped."
        case .warningLimitReached:
            "Additional sanitized import warnings were suppressed."
        }
    }
}

/// Hard resource limits applied before or during normalization.
public struct ExplicitExportLimits: Equatable, Sendable {
    public static let `default` = ExplicitExportLimits()

    public let maximumBytes: Int
    public let maximumNestingDepth: Int
    public let maximumRecords: Int
    public let maximumEvidenceItems: Int
    public let maximumIdentifierBytes: Int
    public let maximumPathBytes: Int
    public let maximumSummaryBytes: Int
    public let maximumWarnings: Int

    public init(
        maximumBytes: Int = 25 * 1_024 * 1_024,
        maximumNestingDepth: Int = 64,
        maximumRecords: Int = 10_000,
        maximumEvidenceItems: Int = 50_000,
        maximumIdentifierBytes: Int = 1_024,
        maximumPathBytes: Int = 8 * 1_024,
        maximumSummaryBytes: Int = 4 * 1_024,
        maximumWarnings: Int = 250
    ) {
        self.maximumBytes = max(1, maximumBytes)
        self.maximumNestingDepth = max(1, maximumNestingDepth)
        self.maximumRecords = max(1, maximumRecords)
        self.maximumEvidenceItems = max(1, maximumEvidenceItems)
        self.maximumIdentifierBytes = max(1, maximumIdentifierBytes)
        self.maximumPathBytes = max(1, maximumPathBytes)
        self.maximumSummaryBytes = max(1, maximumSummaryBytes)
        self.maximumWarnings = max(1, maximumWarnings)
    }
}

/// Sensitive path claims remain in memory until the identity coordinator maps
/// them. Snapshots and warnings must never expose these values.
public struct ProviderWorkspaceClaim: Equatable, Sendable {
    public let workspacePath: String?
    public let gitCommonDirectory: String?
    public let repositoryFingerprint: String?

    public init(
        workspacePath: String?,
        gitCommonDirectory: String?,
        repositoryFingerprint: String?
    ) {
        self.workspacePath = workspacePath
        self.gitCommonDirectory = gitCommonDirectory
        self.repositoryFingerprint = repositoryFingerprint
    }
}

/// Provider-native task/session IDs are hashed before leaving the adapter.
public struct NormalizedProviderSubject: Equatable, Sendable {
    public let opaqueTaskID: String?
    public let opaqueSessionID: String?
    public let workspace: ProviderWorkspaceClaim?

    public init(
        opaqueTaskID: String?,
        opaqueSessionID: String?,
        workspace: ProviderWorkspaceClaim?
    ) {
        self.opaqueTaskID = opaqueTaskID
        self.opaqueSessionID = opaqueSessionID
        self.workspace = workspace
    }
}

public struct NormalizedProviderObservation: Equatable, Sendable {
    public let id: String
    public let subject: NormalizedProviderSubject
    public let payload: ObservationPayload
    public let trust: EvidenceTrust
    public let observedAt: Date
    public let effectiveAt: Date
    public let sourceRevision: String?
    public let expiresAt: Date?

    public init(
        id: String,
        subject: NormalizedProviderSubject,
        payload: ObservationPayload,
        observedAt: Date,
        effectiveAt: Date,
        sourceRevision: String?,
        expiresAt: Date?
    ) {
        self.id = id
        self.subject = subject
        self.payload = payload
        trust = .providerClaim
        self.observedAt = observedAt
        self.effectiveAt = effectiveAt
        self.sourceRevision = sourceRevision
        self.expiresAt = expiresAt
    }
}

public struct NormalizedProviderEvidence: Equatable, Sendable {
    public let id: String
    public let subject: NormalizedProviderSubject
    public let kind: EvidenceKind
    public let trust: EvidenceTrust
    public let summary: String
    public let revision: String
    public let dirtyFingerprint: String
    public let observedAt: Date
    public let expiresAt: Date?

    public init(
        id: String,
        subject: NormalizedProviderSubject,
        kind: EvidenceKind,
        summary: String,
        revision: String,
        dirtyFingerprint: String,
        observedAt: Date,
        expiresAt: Date?
    ) {
        self.id = id
        self.subject = subject
        self.kind = kind
        trust = .providerClaim
        self.summary = summary
        self.revision = revision
        self.dirtyFingerprint = dirtyFingerprint
        self.observedAt = observedAt
        self.expiresAt = expiresAt
    }
}

public struct ExplicitExportScanStatistics: Equatable, Sendable {
    public let declaredRecords: Int?
    public let encounteredRecords: Int
    public let acceptedRecords: Int
    public let duplicateRecords: Int
    public let rejectedRecords: Int
    public let acceptedEvidence: Int

    public init(
        declaredRecords: Int?,
        encounteredRecords: Int,
        acceptedRecords: Int,
        duplicateRecords: Int,
        rejectedRecords: Int,
        acceptedEvidence: Int
    ) {
        self.declaredRecords = declaredRecords
        self.encounteredRecords = encounteredRecords
        self.acceptedRecords = acceptedRecords
        self.duplicateRecords = duplicateRecords
        self.rejectedRecords = rejectedRecords
        self.acceptedEvidence = acceptedEvidence
    }
}

public struct ExplicitExportScanEnvelope: Equatable, Sendable {
    public static let adapterSchemaVersion = "project-control.passive-adapter.v1"

    public let sourceID: SourceID
    public let provider: ExplicitExportProvider
    public let providerSchemaVersion: String?
    public let scanID: ScanID
    public let startedAt: Date
    public let completedAt: Date
    public let health: SourceHealth
    public let coverage: CoverageStatus
    public let authorizationState: ExplicitExportAuthorizationState
    public let capabilities: [ExplicitExportCapability]
    public let continuationCursor: String?
    public let exportDigest: String?
    public let observations: [NormalizedProviderObservation]
    public let evidence: [NormalizedProviderEvidence]
    public let warnings: [ExplicitExportWarning]
    public let statistics: ExplicitExportScanStatistics

    public init(
        sourceID: SourceID,
        provider: ExplicitExportProvider,
        providerSchemaVersion: String?,
        scanID: ScanID,
        startedAt: Date,
        completedAt: Date,
        health: SourceHealth,
        coverage: CoverageStatus,
        authorizationState: ExplicitExportAuthorizationState,
        capabilities: [ExplicitExportCapability],
        continuationCursor: String?,
        exportDigest: String?,
        observations: [NormalizedProviderObservation],
        evidence: [NormalizedProviderEvidence],
        warnings: [ExplicitExportWarning],
        statistics: ExplicitExportScanStatistics
    ) {
        self.sourceID = sourceID
        self.provider = provider
        self.providerSchemaVersion = providerSchemaVersion
        self.scanID = scanID
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.health = health
        self.coverage = coverage
        self.authorizationState = authorizationState
        self.capabilities = capabilities
        self.continuationCursor = continuationCursor
        self.exportDigest = exportDigest
        self.observations = observations
        self.evidence = evidence
        self.warnings = warnings
        self.statistics = statistics
    }
}

public protocol ExplicitExportAdapting: Sendable {
    var provider: ExplicitExportProvider { get }

    func discoverCapabilities(
        in data: Data,
        limits: ExplicitExportLimits
    ) -> ExplicitExportCapabilityProbe

    func scan(
        _ data: Data,
        sourceID: SourceID,
        scanID: ScanID,
        importedAt: Date,
        limits: ExplicitExportLimits
    ) -> ExplicitExportScanEnvelope
}

public extension ExplicitExportAdapting {
    func discoverCapabilities(
        in data: Data
    ) -> ExplicitExportCapabilityProbe {
        discoverCapabilities(in: data, limits: .default)
    }

    func scan(
        _ data: Data,
        sourceID: SourceID,
        importedAt: Date = Date(),
        limits: ExplicitExportLimits = .default
    ) -> ExplicitExportScanEnvelope {
        scan(
            data,
            sourceID: sourceID,
            scanID: ScanID(UUID().uuidString),
            importedAt: importedAt,
            limits: limits
        )
    }
}
