import CryptoKit
import Foundation

public struct CodexExplicitExportAdapter: ExplicitExportAdapting {
    private let implementation = ProjectControlExplicitExportAdapter(provider: .codex)

    public init() {}

    public var provider: ExplicitExportProvider { .codex }

    public func discoverCapabilities(
        in data: Data,
        limits: ExplicitExportLimits
    ) -> ExplicitExportCapabilityProbe {
        implementation.discoverCapabilities(in: data, limits: limits)
    }

    public func scan(
        _ data: Data,
        sourceID: SourceID,
        scanID: ScanID,
        importedAt: Date,
        limits: ExplicitExportLimits
    ) -> ExplicitExportScanEnvelope {
        implementation.scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: limits
        )
    }
}

public struct ClaudeExplicitExportAdapter: ExplicitExportAdapting {
    private let implementation = ProjectControlExplicitExportAdapter(provider: .claude)

    public init() {}

    public var provider: ExplicitExportProvider { .claude }

    public func discoverCapabilities(
        in data: Data,
        limits: ExplicitExportLimits
    ) -> ExplicitExportCapabilityProbe {
        implementation.discoverCapabilities(in: data, limits: limits)
    }

    public func scan(
        _ data: Data,
        sourceID: SourceID,
        scanID: ScanID,
        importedAt: Date,
        limits: ExplicitExportLimits
    ) -> ExplicitExportScanEnvelope {
        implementation.scan(
            data,
            sourceID: sourceID,
            scanID: scanID,
            importedAt: importedAt,
            limits: limits
        )
    }
}

/// Parser for the documented Project Control provider-export envelope. It is
/// deliberately provider-neutral except for schema/provider matching.
public struct ProjectControlExplicitExportAdapter: ExplicitExportAdapting {
    public let provider: ExplicitExportProvider

    public init(provider: ExplicitExportProvider) {
        self.provider = provider
    }

    public func discoverCapabilities(
        in data: Data,
        limits: ExplicitExportLimits
    ) -> ExplicitExportCapabilityProbe {
        let validationWarning = Self.validationWarning(for: data, limits: limits)
        if let validationWarning {
            return ExplicitExportCapabilityProbe(
                provider: provider,
                schemaVersion: nil,
                support: .malformed,
                authorizationState: .unknown,
                capabilities: [],
                warnings: [validationWarning]
            )
        }

        do {
            let header = try JSONDecoder().decode(ExportHeaderDTO.self, from: data)
            return evaluateHeader(header, limits: limits)
                .probe
        } catch {
            return ExplicitExportCapabilityProbe(
                provider: provider,
                schemaVersion: nil,
                support: .malformed,
                authorizationState: .unknown,
                capabilities: [],
                warnings: [
                    ExplicitExportWarning(
                        code: .malformedEnvelope,
                        severity: .failure
                    )
                ]
            )
        }
    }

    public func scan(
        _ data: Data,
        sourceID: SourceID,
        scanID: ScanID,
        importedAt: Date,
        limits: ExplicitExportLimits
    ) -> ExplicitExportScanEnvelope {
        if let warning = Self.validationWarning(for: data, limits: limits) {
            return failedEnvelope(
                sourceID: sourceID,
                scanID: scanID,
                importedAt: importedAt,
                warning: warning
            )
        }

        let decoded: ProviderExportEnvelopeDTO
        do {
            decoded = try JSONDecoder().decode(
                ProviderExportEnvelopeDTO.self,
                from: data
            )
        } catch {
            return failedEnvelope(
                sourceID: sourceID,
                scanID: scanID,
                importedAt: importedAt,
                warning: ExplicitExportWarning(
                    code: .malformedEnvelope,
                    severity: .failure
                )
            )
        }

        let header = ExportHeaderDTO(
            schemaVersion: decoded.schemaVersion,
            provider: decoded.provider,
            metadata: decoded.metadata,
            capabilities: decoded.capabilities
        )
        let evaluation = evaluateHeader(
            header,
            limits: limits
        )
        var warningAccumulator = WarningAccumulator(
            maximumWarnings: limits.maximumWarnings,
            initial: evaluation.probe.warnings
        )

        guard Self.validBoundedString(
            decoded.metadata.id,
            maximumBytes: limits.maximumIdentifierBytes,
            allowEmpty: false
        ), Self.parseDate(decoded.metadata.createdAt) != nil,
        decoded.metadata.recordCount.map({ $0 >= 0 }) ?? true else {
            return failedEnvelope(
                sourceID: sourceID,
                scanID: scanID,
                importedAt: importedAt,
                warning: ExplicitExportWarning(
                    code: .malformedEnvelope,
                    severity: .failure
                )
            )
        }

        switch decoded.metadata.coverage {
        case CoverageStatus.complete.rawValue:
            break
        case CoverageStatus.failed.rawValue:
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .exportReportedFailure,
                    severity: .failure
                )
            )
        default:
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .exportReportedPartialCoverage,
                    severity: .degraded
                )
            )
        }
        if decoded.metadata.truncated {
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .exportTruncated,
                    severity: .degraded
                )
            )
        }

        guard evaluation.probe.support == .supported else {
            return ExplicitExportScanEnvelope(
                sourceID: sourceID,
                provider: provider,
                providerSchemaVersion: decoded.schemaVersion,
                scanID: scanID,
                startedAt: importedAt,
                completedAt: importedAt,
                health: .unsupported,
                coverage: .unsupported,
                authorizationState: evaluation.probe.authorizationState,
                capabilities: evaluation.probe.capabilities,
                continuationCursor: nil,
                exportDigest: Self.digest(data),
                observations: [],
                evidence: [],
                warnings: warningAccumulator.finalized(),
                statistics: ExplicitExportScanStatistics(
                    declaredRecords: decoded.metadata.recordCount,
                    encounteredRecords: decoded.records.totalCount,
                    acceptedRecords: 0,
                    duplicateRecords: 0,
                    rejectedRecords: decoded.records.totalCount,
                    acceptedEvidence: 0
                )
            )
        }

        let authorization = evaluation.probe.authorizationState
        guard authorization == .active || authorization == .partialPermissions else {
            return ExplicitExportScanEnvelope(
                sourceID: sourceID,
                provider: provider,
                providerSchemaVersion: decoded.schemaVersion,
                scanID: scanID,
                startedAt: importedAt,
                completedAt: importedAt,
                health: .failed,
                coverage: .failed,
                authorizationState: authorization,
                capabilities: evaluation.probe.capabilities,
                continuationCursor: nil,
                exportDigest: Self.digest(data),
                observations: [],
                evidence: [],
                warnings: warningAccumulator.finalized(),
                statistics: ExplicitExportScanStatistics(
                    declaredRecords: decoded.metadata.recordCount,
                    encounteredRecords: decoded.records.totalCount,
                    acceptedRecords: 0,
                    duplicateRecords: 0,
                    rejectedRecords: decoded.records.totalCount,
                    acceptedEvidence: 0
                )
            )
        }

        guard decoded.metadata.coverage != CoverageStatus.failed.rawValue else {
            return ExplicitExportScanEnvelope(
                sourceID: sourceID,
                provider: provider,
                providerSchemaVersion: decoded.schemaVersion,
                scanID: scanID,
                startedAt: importedAt,
                completedAt: importedAt,
                health: .failed,
                coverage: .failed,
                authorizationState: authorization,
                capabilities: evaluation.probe.capabilities,
                continuationCursor: nil,
                exportDigest: Self.digest(data),
                observations: [],
                evidence: [],
                warnings: warningAccumulator.finalized(),
                statistics: ExplicitExportScanStatistics(
                    declaredRecords: decoded.metadata.recordCount,
                    encounteredRecords: decoded.records.totalCount,
                    acceptedRecords: 0,
                    duplicateRecords: 0,
                    rejectedRecords: decoded.records.totalCount,
                    acceptedEvidence: 0
                )
            )
        }

        var normalization = NormalizationState()
        normalization.rejectedRecords = decoded.records.failedCount
        if decoded.records.failedCount > 0 {
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .recordDecodeFailed,
                    severity: .degraded
                )
            )
        }

        if let declared = decoded.metadata.recordCount,
           declared != decoded.records.totalCount {
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .recordCountMismatch,
                    severity: .degraded
                )
            )
        }

        let records = decoded.records.values
        if records.count > limits.maximumRecords {
            normalization.rejectedRecords += records.count - limits.maximumRecords
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .recordLimitReached,
                    severity: .degraded
                )
            )
        }

        for (index, record) in records.prefix(limits.maximumRecords).enumerated() {
            normalize(
                record,
                recordIndex: index,
                importedAt: importedAt,
                limits: limits,
                state: &normalization,
                warnings: &warningAccumulator
            )
        }

        var continuationCursor: String?
        if let cursor = decoded.metadata.cursor,
           Self.validBoundedString(
               cursor,
               maximumBytes: limits.maximumIdentifierBytes,
               allowEmpty: false
           ) {
            continuationCursor = cursor
        } else if decoded.metadata.cursor != nil {
            warningAccumulator.append(
                ExplicitExportWarning(
                    code: .recordRejected,
                    severity: .degraded
                )
            )
        }

        let finalizedWarnings = warningAccumulator.finalized()
        let status = finalStatus(
            metadata: decoded.metadata,
            authorization: authorization,
            warnings: finalizedWarnings
        )

        return ExplicitExportScanEnvelope(
            sourceID: sourceID,
            provider: provider,
            providerSchemaVersion: decoded.schemaVersion,
            scanID: scanID,
            startedAt: importedAt,
            completedAt: importedAt,
            health: status.health,
            coverage: status.coverage,
            authorizationState: authorization,
            capabilities: evaluation.probe.capabilities,
            continuationCursor: status.coverage == .failed ? nil : continuationCursor,
            exportDigest: Self.digest(data),
            observations: normalization.observations,
            evidence: normalization.evidence,
            warnings: finalizedWarnings,
            statistics: ExplicitExportScanStatistics(
                declaredRecords: decoded.metadata.recordCount,
                encounteredRecords: decoded.records.totalCount,
                acceptedRecords: normalization.acceptedRecords,
                duplicateRecords: normalization.duplicateRecords,
                rejectedRecords: normalization.rejectedRecords,
                acceptedEvidence: normalization.evidence.count
            )
        )
    }
}

private extension ProjectControlExplicitExportAdapter {
    struct HeaderEvaluation {
        let probe: ExplicitExportCapabilityProbe
    }

    struct FinalStatus {
        let health: SourceHealth
        let coverage: CoverageStatus
    }

    struct NormalizationState {
        var observations: [NormalizedProviderObservation] = []
        var evidence: [NormalizedProviderEvidence] = []
        var recordDigests: [String: String] = [:]
        var evidenceDigests: [String: String] = [:]
        var acceptedRecords = 0
        var duplicateRecords = 0
        var rejectedRecords = 0
        /// Every evidence item examined, accepted or not, so rejected items
        /// cannot make the work unbounded.
        var examinedEvidence = 0
    }

    static let supportedCapabilityVersions: [ExplicitExportCapabilityName: Int] = [
        .tasks: 1,
        .sessions: 1,
        .workspaces: 1,
        .evidence: 1,
        .transcripts: 1,
    ]

    func evaluateHeader(
        _ header: ExportHeaderDTO,
        limits: ExplicitExportLimits
    ) -> HeaderEvaluation {
        var warnings = WarningAccumulator(
            maximumWarnings: limits.maximumWarnings
        )
        let authorization = ExplicitExportAuthorizationState(
            rawValue: header.metadata.authorization
        ) ?? .unknown

        guard header.provider == provider.rawValue else {
            warnings.append(
                ExplicitExportWarning(code: .providerMismatch, severity: .failure)
            )
            return HeaderEvaluation(
                probe: ExplicitExportCapabilityProbe(
                    provider: provider,
                    schemaVersion: header.schemaVersion,
                    support: .providerMismatch,
                    authorizationState: authorization,
                    capabilities: [],
                    warnings: warnings.finalized()
                )
            )
        }

        guard Self.schemaMajor(header.schemaVersion, provider: provider) == 1 else {
            warnings.append(
                ExplicitExportWarning(
                    code: .unsupportedSchemaVersion,
                    severity: .failure
                )
            )
            return HeaderEvaluation(
                probe: ExplicitExportCapabilityProbe(
                    provider: provider,
                    schemaVersion: header.schemaVersion,
                    support: .unsupportedVersion,
                    authorizationState: authorization,
                    capabilities: [],
                    warnings: warnings.finalized()
                )
            )
        }

        guard Self.validBoundedString(
            header.metadata.id,
            maximumBytes: limits.maximumIdentifierBytes,
            allowEmpty: false
        ), Self.parseDate(header.metadata.createdAt) != nil,
        header.metadata.recordCount.map({ $0 >= 0 }) ?? true else {
            warnings.append(
                ExplicitExportWarning(
                    code: .malformedEnvelope,
                    severity: .failure
                )
            )
            return HeaderEvaluation(
                probe: ExplicitExportCapabilityProbe(
                    provider: provider,
                    schemaVersion: header.schemaVersion,
                    support: .malformed,
                    authorizationState: authorization,
                    capabilities: [],
                    warnings: warnings.finalized()
                )
            )
        }

        var support: ExplicitExportSchemaSupport = .supported
        var capabilities: [ExplicitExportCapability] = []
        if header.capabilities.failedCount > 0 {
            warnings.append(
                ExplicitExportWarning(
                    code: .unsupportedRequiredCapability,
                    severity: .failure
                )
            )
            support = .unsupportedVersion
        }

        for capability in header.capabilities.values {
            guard let name = ExplicitExportCapabilityName(rawValue: capability.name),
                  let access = ExplicitExportCapabilityAccess(
                      rawValue: capability.access
                  ),
                  let supportedVersion = Self.supportedCapabilityVersions[name],
                  capability.version > 0,
                  capability.version <= supportedVersion else {
                if capability.required {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .unsupportedRequiredCapability,
                            severity: .failure
                        )
                    )
                    support = .unsupportedVersion
                } else {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .unknownOptionalCapability,
                            severity: .informational
                        )
                    )
                }
                continue
            }

            let normalized = ExplicitExportCapability(
                name: name,
                version: capability.version,
                access: access,
                required: capability.required
            )
            capabilities.append(normalized)
            if access != .granted {
                warnings.append(
                    ExplicitExportWarning(
                        code: .partialCapabilityAccess,
                        severity: .degraded
                    )
                )
            }
            if name == .transcripts, access == .granted {
                warnings.append(
                    ExplicitExportWarning(
                        code: .rawTranscriptContentExcluded,
                        severity: .informational
                    )
                )
            }
        }

        if authorization != .active {
            warnings.append(
                ExplicitExportWarning(
                    code: authorization == .partialPermissions
                        ? .partialCapabilityAccess
                        : .authorizationUnavailable,
                    severity: authorization == .partialPermissions
                        ? .degraded
                        : .failure
                )
            )
        }

        capabilities.sort {
            if $0.name.rawValue != $1.name.rawValue {
                return $0.name.rawValue < $1.name.rawValue
            }
            return $0.version < $1.version
        }
        return HeaderEvaluation(
            probe: ExplicitExportCapabilityProbe(
                provider: provider,
                schemaVersion: header.schemaVersion,
                support: support,
                authorizationState: authorization,
                capabilities: capabilities,
                warnings: warnings.finalized()
            )
        )
    }

    func normalize(
        _ record: ExportRecordDTO,
        recordIndex: Int,
        importedAt: Date,
        limits: ExplicitExportLimits,
        state: inout NormalizationState,
        warnings: inout WarningAccumulator
    ) {
        guard record.type == "task" || record.type == "session" else {
            state.rejectedRecords += 1
            warnings.append(
                ExplicitExportWarning(
                    code: .unknownRecordType,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
            return
        }
        guard Self.validBoundedString(
            record.id,
            maximumBytes: limits.maximumIdentifierBytes,
            allowEmpty: false
        ) else {
            state.rejectedRecords += 1
            warnings.append(
                ExplicitExportWarning(
                    code: .recordRejected,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
            return
        }

        let recordKey = Self.opaqueID(
            provider: provider,
            category: "record",
            nativeValue: record.id
        )
        let contentDigest = Self.recordContentDigest(record)
        if let existing = state.recordDigests[recordKey] {
            state.duplicateRecords += 1
            if existing != contentDigest {
                state.rejectedRecords += 1
                warnings.append(
                    ExplicitExportWarning(
                        code: .duplicateContentCollision,
                        severity: .degraded,
                        recordIndex: recordIndex
                    )
                )
            }
            return
        }
        state.recordDigests[recordKey] = contentDigest

        guard let subject = normalizeSubject(record, limits: limits) else {
            state.rejectedRecords += 1
            warnings.append(
                ExplicitExportWarning(
                    code: .recordRejected,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
            return
        }
        guard var observedAt = Self.parseDate(record.observedAt) else {
            state.rejectedRecords += 1
            warnings.append(
                ExplicitExportWarning(
                    code: .recordRejected,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
            return
        }

        var effectiveAt = observedAt
        if let rawEffectiveAt = record.effectiveAt {
            if let parsed = Self.parseDate(rawEffectiveAt) {
                effectiveAt = parsed
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        var adjustedClock = false
        if observedAt > importedAt {
            observedAt = importedAt
            adjustedClock = true
        }
        if effectiveAt > importedAt {
            effectiveAt = importedAt
            adjustedClock = true
        }
        if adjustedClock {
            warnings.append(
                ExplicitExportWarning(
                    code: .clockSkewAdjusted,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
        }

        let expiresAt: Date?
        if let rawExpiresAt = record.expiresAt {
            expiresAt = Self.parseDate(rawExpiresAt)
            if expiresAt == nil {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        } else {
            expiresAt = nil
        }
        let sourceRevision = Self.boundedOptional(
            record.revision,
            maximumBytes: limits.maximumIdentifierBytes
        )
        var emittedObservationCount = 0

        func emit(_ payload: ObservationPayload, claim: String) {
            state.observations.append(
                NormalizedProviderObservation(
                    id: Self.opaqueID(
                        provider: provider,
                        category: "observation:\(claim)",
                        nativeValue: record.id
                    ),
                    subject: subject,
                    payload: payload,
                    observedAt: observedAt,
                    effectiveAt: effectiveAt,
                    sourceRevision: sourceRevision,
                    expiresAt: expiresAt
                )
            )
            emittedObservationCount += 1
        }

        if let raw = record.activity {
            if let value = ActivityState(rawValue: raw) {
                emit(.activity(value), claim: "activity")
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        if let raw = record.deliveryStage {
            if let value = DeliveryStage(rawValue: raw) {
                if value == .releaseReady {
                    emit(.deliveryStage(.releaseCandidate), claim: "delivery-stage")
                    warnings.append(
                        ExplicitExportWarning(
                            code: .releaseReadyClaimDowngraded,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                } else {
                    emit(.deliveryStage(value), claim: "delivery-stage")
                }
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        if let gate = record.gate {
            if let status = GateStatus(rawValue: gate.status) {
                if gate.ownerControlled, status == .go {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .forbiddenOwnerGatePromotion,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                } else if !gate.ownerControlled && status != .noGo {
                    // The projection keeps one unscoped gate, so a provider
                    // "go", "conditional", or "unknown" could erase a security,
                    // external, or release no-go recorded by another source.
                    // A provider may add a no-go or open an owner decision;
                    // only the owner relaxes a gate.
                    warnings.append(
                        ExplicitExportWarning(
                            code: .gateRelaxationNotApplied,
                            severity: .informational,
                            recordIndex: recordIndex
                        )
                    )
                } else {
                    emit(
                        .gate(
                            status: status,
                            ownerControlled: gate.ownerControlled
                        ),
                        claim: "gate"
                    )
                }
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        if let raw = record.blocker {
            if let value = BlockerKind(rawValue: raw) {
                emit(.blocker(value), claim: "blocker")
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        if let raw = record.sessionLifecycle {
            if let value = SessionLifecycle(rawValue: raw) {
                emit(.sessionLifecycle(value), claim: "session-lifecycle")
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }
        if record.clearNextAction {
            emit(.clearNextAction, claim: "next-action")
        } else if let nextAction = record.nextAction {
            if Self.validBoundedString(
                nextAction,
                maximumBytes: limits.maximumSummaryBytes,
                allowEmpty: false
            ) {
                emit(.nextAction(nextAction), claim: "next-action")
            } else {
                warnings.append(Self.unknownClaimWarning(recordIndex))
            }
        }

        if record.rawContentPresent {
            warnings.append(
                ExplicitExportWarning(
                    code: .rawTranscriptContentExcluded,
                    severity: .informational,
                    recordIndex: recordIndex
                )
            )
        }

        normalizeEvidence(
            record,
            recordKey: recordKey,
            subject: subject,
            defaultObservedAt: observedAt,
            importedAt: importedAt,
            defaultRevision: sourceRevision,
            recordIndex: recordIndex,
            limits: limits,
            state: &state,
            warnings: &warnings
        )

        // A valid session/task record is useful for identity and continuity even
        // when it carries no state claim or evidence.
        _ = emittedObservationCount
        state.acceptedRecords += 1
    }

    func normalizeSubject(
        _ record: ExportRecordDTO,
        limits: ExplicitExportLimits
    ) -> NormalizedProviderSubject? {
        let taskID = Self.boundedOptional(
            record.taskID,
            maximumBytes: limits.maximumIdentifierBytes
        ).map {
            Self.opaqueID(provider: provider, category: "task", nativeValue: $0)
        }
        let sessionID = Self.boundedOptional(
            record.sessionID,
            maximumBytes: limits.maximumIdentifierBytes
        ).map {
            Self.opaqueID(provider: provider, category: "session", nativeValue: $0)
        }

        let workspace: ProviderWorkspaceClaim?
        if let claim = record.workspace {
            let path = Self.absoluteBoundedPath(
                claim.path,
                maximumBytes: limits.maximumPathBytes
            )
            let commonDirectory = Self.absoluteBoundedPath(
                claim.gitCommonDirectory,
                maximumBytes: limits.maximumPathBytes
            )
            let fingerprint = Self.boundedOptional(
                claim.repositoryFingerprint,
                maximumBytes: limits.maximumIdentifierBytes
            )
            if claim.path != nil, path == nil { return nil }
            if claim.gitCommonDirectory != nil, commonDirectory == nil { return nil }
            if claim.repositoryFingerprint != nil, fingerprint == nil { return nil }
            workspace = ProviderWorkspaceClaim(
                workspacePath: path,
                gitCommonDirectory: commonDirectory,
                repositoryFingerprint: fingerprint
            )
        } else {
            workspace = nil
        }

        guard taskID != nil || sessionID != nil || workspace != nil else {
            return nil
        }
        return NormalizedProviderSubject(
            opaqueTaskID: taskID,
            opaqueSessionID: sessionID,
            workspace: workspace
        )
    }

    func normalizeEvidence(
        _ record: ExportRecordDTO,
        recordKey: String,
        subject: NormalizedProviderSubject,
        defaultObservedAt: Date,
        importedAt: Date,
        defaultRevision: String?,
        recordIndex: Int,
        limits: ExplicitExportLimits,
        state: inout NormalizationState,
        warnings: inout WarningAccumulator
    ) {
        if record.evidence.failedCount > 0 {
            warnings.append(
                ExplicitExportWarning(
                    code: .evidenceRejected,
                    severity: .degraded,
                    recordIndex: recordIndex
                )
            )
        }

        for evidence in record.evidence.values {
            state.examinedEvidence += 1
            guard state.evidence.count < limits.maximumEvidenceItems,
                  state.examinedEvidence <= limits.maximumEvidenceItems else {
                warnings.append(
                    ExplicitExportWarning(
                        code: .evidenceLimitReached,
                        severity: .degraded,
                        recordIndex: recordIndex
                    )
                )
                return
            }
            guard Self.validBoundedString(
                evidence.id,
                maximumBytes: limits.maximumIdentifierBytes,
                allowEmpty: false
            ),
            Self.validBoundedString(
                evidence.summary,
                maximumBytes: limits.maximumSummaryBytes,
                allowEmpty: false
            ),
            let kind = EvidenceKind(rawValue: evidence.kind),
            // Git state is Local Git's to observe and release gates are owner
            // authority; a provider may claim neither, nor agent loop or
            // manual evidence.
            kind != .agentLoop,
            kind != .manual,
            kind != .gitState,
            kind != .releaseGate,
            let revision = Self.boundedOptional(
                evidence.revision ?? defaultRevision,
                maximumBytes: limits.maximumIdentifierBytes
            ),
            let dirtyFingerprint = Self.boundedOptional(
                evidence.dirtyFingerprint ?? record.dirtyFingerprint,
                maximumBytes: limits.maximumIdentifierBytes
            ) else {
                warnings.append(
                    ExplicitExportWarning(
                        code: .evidenceRejected,
                        severity: .degraded,
                        recordIndex: recordIndex
                    )
                )
                continue
            }

            let key = Self.opaqueID(
                provider: provider,
                category: "evidence:\(recordKey)",
                nativeValue: evidence.id
            )
            let contentDigest = Self.canonicalDigest([
                evidence.kind,
                evidence.summary,
                revision,
                dirtyFingerprint,
                evidence.observedAt,
                evidence.expiresAt,
            ])
            if let existing = state.evidenceDigests[key] {
                if existing != contentDigest {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .duplicateContentCollision,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                }
                continue
            }
            state.evidenceDigests[key] = contentDigest

            let observedAt: Date
            if let rawObservedAt = evidence.observedAt {
                guard let parsed = Self.parseDate(rawObservedAt) else {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .evidenceRejected,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                    continue
                }
                observedAt = min(parsed, importedAt)
                if parsed > importedAt {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .clockSkewAdjusted,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                }
            } else {
                observedAt = defaultObservedAt
            }
            let evidenceExpiresAt: Date?
            if let rawExpiresAt = evidence.expiresAt {
                guard let parsed = Self.parseDate(rawExpiresAt) else {
                    warnings.append(
                        ExplicitExportWarning(
                            code: .evidenceRejected,
                            severity: .degraded,
                            recordIndex: recordIndex
                        )
                    )
                    continue
                }
                evidenceExpiresAt = parsed
            } else {
                evidenceExpiresAt = nil
            }
            state.evidence.append(
                NormalizedProviderEvidence(
                    id: key,
                    subject: subject,
                    kind: kind,
                    summary: evidence.summary,
                    revision: revision,
                    dirtyFingerprint: dirtyFingerprint,
                    observedAt: observedAt,
                    expiresAt: evidenceExpiresAt
                )
            )
        }
    }

    func finalStatus(
        metadata: ExportMetadataDTO,
        authorization: ExplicitExportAuthorizationState,
        warnings: [ExplicitExportWarning]
    ) -> FinalStatus {
        if metadata.coverage == CoverageStatus.failed.rawValue {
            return FinalStatus(health: .failed, coverage: .failed)
        }
        if authorization != .active && authorization != .partialPermissions {
            return FinalStatus(health: .failed, coverage: .failed)
        }
        let degraded = authorization == .partialPermissions
            || metadata.coverage != CoverageStatus.complete.rawValue
            || metadata.truncated
            || warnings.contains { $0.severity != .informational }
        return degraded
            ? FinalStatus(health: .critical, coverage: .partial)
            : FinalStatus(health: .healthy, coverage: .complete)
    }

    func failedEnvelope(
        sourceID: SourceID,
        scanID: ScanID,
        importedAt: Date,
        warning: ExplicitExportWarning
    ) -> ExplicitExportScanEnvelope {
        ExplicitExportScanEnvelope(
            sourceID: sourceID,
            provider: provider,
            providerSchemaVersion: nil,
            scanID: scanID,
            startedAt: importedAt,
            completedAt: importedAt,
            health: .failed,
            coverage: .failed,
            authorizationState: .unknown,
            capabilities: [],
            continuationCursor: nil,
            exportDigest: nil,
            observations: [],
            evidence: [],
            warnings: [warning],
            statistics: ExplicitExportScanStatistics(
                declaredRecords: nil,
                encounteredRecords: 0,
                acceptedRecords: 0,
                duplicateRecords: 0,
                rejectedRecords: 0,
                acceptedEvidence: 0
            )
        )
    }

    static func validationWarning(
        for data: Data,
        limits: ExplicitExportLimits
    ) -> ExplicitExportWarning? {
        do {
            try ExplicitExportInputValidator.validate(data, limits: limits)
            return nil
        } catch BoundedExportArtifactError.inputTooLarge {
            return ExplicitExportWarning(code: .inputTooLarge, severity: .failure)
        } catch BoundedExportArtifactError.nestingTooDeep {
            return ExplicitExportWarning(
                code: .nestingLimitExceeded,
                severity: .failure
            )
        } catch {
            return ExplicitExportWarning(code: .malformedEnvelope, severity: .failure)
        }
    }

    static func schemaMajor(
        _ schemaVersion: String,
        provider: ExplicitExportProvider
    ) -> Int? {
        let prefix = "project-control.\(provider.rawValue)-export.v"
        guard schemaVersion.hasPrefix(prefix) else { return nil }
        let suffix = schemaVersion.dropFirst(prefix.count)
        let components = suffix.split(separator: ".", omittingEmptySubsequences: false)
        guard let first = components.first,
              let major = Int(first),
              major > 0,
              components.dropFirst().allSatisfy({ Int($0) != nil }) else {
            return nil
        }
        return major
    }

    static func unknownClaimWarning(_ recordIndex: Int) -> ExplicitExportWarning {
        ExplicitExportWarning(
            code: .unknownClaimValue,
            severity: .degraded,
            recordIndex: recordIndex
        )
    }

    /// Parsing with an `ISO8601DateFormatter` is thread-safe; creating one
    /// per call cost hundreds of microseconds, so they are made once.
    nonisolated(unsafe) private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let standardDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parseDate(_ raw: String) -> Date? {
        // An internet date-time starts with a four-digit year and is short;
        // anything else is rejected before reaching a formatter.
        guard (20...40).contains(raw.utf8.count),
              raw.utf8.prefix(4).allSatisfy({ (0x30...0x39).contains($0) }) else {
            return nil
        }
        return fractionalDateFormatter.date(from: raw) ?? standardDateFormatter.date(from: raw)
    }

    static func boundedOptional(
        _ value: String?,
        maximumBytes: Int
    ) -> String? {
        guard let value,
              validBoundedString(
                  value,
                  maximumBytes: maximumBytes,
                  allowEmpty: false
              ) else {
            return nil
        }
        return value
    }

    static func absoluteBoundedPath(
        _ value: String?,
        maximumBytes: Int
    ) -> String? {
        guard let value,
              value.hasPrefix("/"),
              validBoundedString(
                  value,
                  maximumBytes: maximumBytes,
                  allowEmpty: false
              ) else {
            return nil
        }
        return URL(fileURLWithPath: value).standardizedFileURL.path
    }

    static func validBoundedString(
        _ value: String,
        maximumBytes: Int,
        allowEmpty: Bool
    ) -> Bool {
        (allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && value.lengthOfBytes(using: .utf8) <= maximumBytes
            && !value.unicodeScalars.contains { $0.value == 0 }
    }

    static func opaqueID(
        provider: ExplicitExportProvider,
        category: String,
        nativeValue: String
    ) -> String {
        digest(Data("project-control:\(provider.rawValue):\(category):\(nativeValue)".utf8))
    }

    static func recordContentDigest(_ record: ExportRecordDTO) -> String {
        var fields: [String?] = [
            record.type,
            record.taskID,
            record.sessionID,
            record.workspace?.path,
            record.workspace?.gitCommonDirectory,
            record.workspace?.repositoryFingerprint,
            record.observedAt,
            record.effectiveAt,
            record.expiresAt,
            record.revision,
            record.dirtyFingerprint,
            record.activity,
            record.deliveryStage,
            record.gate?.status,
            record.gate.map { String($0.ownerControlled) },
            record.blocker,
            record.sessionLifecycle,
            record.nextAction,
            String(record.clearNextAction),
        ]
        for evidence in record.evidence.values {
            fields.append(contentsOf: [
                evidence.id,
                evidence.kind,
                evidence.summary,
                evidence.revision,
                evidence.dirtyFingerprint,
                evidence.observedAt,
                evidence.expiresAt,
            ])
        }
        // raw prompt/response/transcript fields are intentionally absent.
        return canonicalDigest(fields)
    }

    static func canonicalDigest(_ fields: [String?]) -> String {
        var data = Data("project-control-explicit-export-digest-v1".utf8)
        for field in fields {
            guard let field else {
                var marker = UInt64.max.bigEndian
                withUnsafeBytes(of: &marker) { data.append(contentsOf: $0) }
                continue
            }
            let bytes = Data(field.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        return digest(data)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct WarningAccumulator {
    private let maximumWarnings: Int
    private var warnings: [ExplicitExportWarning]
    private var suppressed = false

    init(
        maximumWarnings: Int,
        initial: [ExplicitExportWarning] = []
    ) {
        self.maximumWarnings = max(1, maximumWarnings)
        warnings = []
        for warning in initial {
            append(warning)
        }
    }

    mutating func append(_ warning: ExplicitExportWarning) {
        guard warnings.count < maximumWarnings else {
            suppressed = true
            return
        }
        warnings.append(warning)
    }

    mutating func finalized() -> [ExplicitExportWarning] {
        guard suppressed else { return warnings }
        let limitWarning = ExplicitExportWarning(
            code: .warningLimitReached,
            severity: .degraded
        )
        if warnings.count == maximumWarnings {
            warnings[maximumWarnings - 1] = limitWarning
        } else {
            warnings.append(limitWarning)
        }
        return warnings
    }
}

private struct ExportHeaderDTO: Decodable {
    let schemaVersion: String
    let provider: String
    let metadata: ExportMetadataDTO
    let capabilities: LossyArray<CapabilityDTO>

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case provider
        case metadata = "export"
        case capabilities
    }

    init(
        schemaVersion: String,
        provider: String,
        metadata: ExportMetadataDTO,
        capabilities: LossyArray<CapabilityDTO>
    ) {
        self.schemaVersion = schemaVersion
        self.provider = provider
        self.metadata = metadata
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        provider = try container.decode(String.self, forKey: .provider)
        metadata = try container.decode(ExportMetadataDTO.self, forKey: .metadata)
        capabilities = try container.decodeIfPresent(
            LossyArray<CapabilityDTO>.self,
            forKey: .capabilities
        ) ?? .empty
    }
}

private struct ProviderExportEnvelopeDTO: Decodable {
    let schemaVersion: String
    let provider: String
    let metadata: ExportMetadataDTO
    let capabilities: LossyArray<CapabilityDTO>
    let records: LossyArray<ExportRecordDTO>

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case provider
        case metadata = "export"
        case capabilities
        case records
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        provider = try container.decode(String.self, forKey: .provider)
        metadata = try container.decode(ExportMetadataDTO.self, forKey: .metadata)
        capabilities = try container.decodeIfPresent(
            LossyArray<CapabilityDTO>.self,
            forKey: .capabilities
        ) ?? .empty
        records = try container.decodeIfPresent(
            LossyArray<ExportRecordDTO>.self,
            forKey: .records
        ) ?? .empty
    }
}

private struct ExportMetadataDTO: Decodable {
    let id: String
    let createdAt: String
    let coverage: String
    let truncated: Bool
    let recordCount: Int?
    let cursor: String?
    let authorization: String

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt
        case coverage
        case truncated
        case recordCount
        case cursor
        case authorization
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        coverage = try container.decode(String.self, forKey: .coverage)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated)
            ?? false
        recordCount = try container.decodeIfPresent(Int.self, forKey: .recordCount)
        cursor = try container.decodeIfPresent(String.self, forKey: .cursor)
        authorization = try container.decodeIfPresent(
            String.self,
            forKey: .authorization
        ) ?? ExplicitExportAuthorizationState.unknown.rawValue
    }
}

private struct CapabilityDTO: Decodable {
    let name: String
    let version: Int
    let access: String
    let required: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case version
        case access
        case required
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(Int.self, forKey: .version)
        access = try container.decode(String.self, forKey: .access)
        required = try container.decodeIfPresent(Bool.self, forKey: .required)
            ?? false
    }
}

private struct ExportRecordDTO: Decodable {
    let id: String
    let type: String
    let taskID: String?
    let sessionID: String?
    let workspace: WorkspaceClaimDTO?
    let observedAt: String
    let effectiveAt: String?
    let expiresAt: String?
    let revision: String?
    let dirtyFingerprint: String?
    let activity: String?
    let deliveryStage: String?
    let gate: GateClaimDTO?
    let blocker: String?
    let sessionLifecycle: String?
    let nextAction: String?
    let clearNextAction: Bool
    let evidence: LossyArray<EvidenceClaimDTO>
    let rawContentPresent: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case taskID
        case sessionID
        case workspace
        case observedAt
        case effectiveAt
        case expiresAt
        case revision
        case dirtyFingerprint
        case activity
        case deliveryStage
        case gate
        case blocker
        case sessionLifecycle
        case nextAction
        case clearNextAction
        case evidence
        case prompt
        case response
        case transcript
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        taskID = try container.decodeIfPresent(String.self, forKey: .taskID)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        workspace = try container.decodeIfPresent(
            WorkspaceClaimDTO.self,
            forKey: .workspace
        )
        observedAt = try container.decode(String.self, forKey: .observedAt)
        effectiveAt = try container.decodeIfPresent(String.self, forKey: .effectiveAt)
        expiresAt = try container.decodeIfPresent(String.self, forKey: .expiresAt)
        revision = try container.decodeIfPresent(String.self, forKey: .revision)
        dirtyFingerprint = try container.decodeIfPresent(
            String.self,
            forKey: .dirtyFingerprint
        )
        activity = try container.decodeIfPresent(String.self, forKey: .activity)
        deliveryStage = try container.decodeIfPresent(
            String.self,
            forKey: .deliveryStage
        )
        gate = try container.decodeIfPresent(GateClaimDTO.self, forKey: .gate)
        blocker = try container.decodeIfPresent(String.self, forKey: .blocker)
        sessionLifecycle = try container.decodeIfPresent(
            String.self,
            forKey: .sessionLifecycle
        )
        nextAction = try container.decodeIfPresent(String.self, forKey: .nextAction)
        clearNextAction = try container.decodeIfPresent(
            Bool.self,
            forKey: .clearNextAction
        ) ?? false
        evidence = try container.decodeIfPresent(
            LossyArray<EvidenceClaimDTO>.self,
            forKey: .evidence
        ) ?? .empty
        rawContentPresent = container.contains(.prompt)
            || container.contains(.response)
            || container.contains(.transcript)
    }
}

private struct WorkspaceClaimDTO: Decodable {
    let path: String?
    let gitCommonDirectory: String?
    let repositoryFingerprint: String?
}

private struct GateClaimDTO: Decodable {
    let status: String
    let ownerControlled: Bool

    enum CodingKeys: String, CodingKey {
        case status
        case ownerControlled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decode(String.self, forKey: .status)
        ownerControlled = try container.decodeIfPresent(
            Bool.self,
            forKey: .ownerControlled
        ) ?? false
    }
}

private struct EvidenceClaimDTO: Decodable {
    let id: String
    let kind: String
    let summary: String
    let revision: String?
    let dirtyFingerprint: String?
    let observedAt: String?
    let expiresAt: String?
}

private struct LossyArray<Element: Decodable>: Decodable {
    let values: [Element]
    let totalCount: Int
    let failedCount: Int

    static var empty: LossyArray<Element> {
        LossyArray(values: [], totalCount: 0, failedCount: 0)
    }

    private init(values: [Element], totalCount: Int, failedCount: Int) {
        self.values = values
        self.totalCount = totalCount
        self.failedCount = failedCount
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Element] = []
        var totalCount = 0
        var failedCount = 0
        while !container.isAtEnd {
            totalCount += 1
            do {
                let nested = try container.superDecoder()
                values.append(try Element(from: nested))
            } catch {
                failedCount += 1
            }
        }
        self.values = values
        self.totalCount = totalCount
        self.failedCount = failedCount
    }
}
