import Foundation

public struct PassiveSourceConnection: Identifiable, Codable, Equatable, Sendable {
    public let id: SourceID
    public let provider: ExplicitExportProvider
    public var providerSchemaVersion: String?
    public var adapterSchemaVersion: String
    public var authorizationState: ExplicitExportAuthorizationState
    public var capabilities: [ExplicitExportCapability]
    public var lastAttemptAt: Date
    public var lastSuccessfulImportAt: Date?
    public var coverage: CoverageStatus
    public var warningCodes: [ExplicitExportWarningCode]
    public var cursorPresent: Bool
    public var lastExportDigest: String?

    public init(
        id: SourceID,
        provider: ExplicitExportProvider,
        providerSchemaVersion: String?,
        adapterSchemaVersion: String = ExplicitExportScanEnvelope.adapterSchemaVersion,
        authorizationState: ExplicitExportAuthorizationState,
        capabilities: [ExplicitExportCapability],
        lastAttemptAt: Date,
        lastSuccessfulImportAt: Date?,
        coverage: CoverageStatus,
        warningCodes: [ExplicitExportWarningCode],
        cursorPresent: Bool,
        lastExportDigest: String?
    ) {
        self.id = id
        self.provider = provider
        self.providerSchemaVersion = providerSchemaVersion
        self.adapterSchemaVersion = adapterSchemaVersion
        self.authorizationState = authorizationState
        self.capabilities = capabilities
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessfulImportAt = lastSuccessfulImportAt
        self.coverage = coverage
        self.warningCodes = Dictionary(
            warningCodes.map { ($0.rawValue, $0) },
            uniquingKeysWith: { first, _ in first }
        ).values.sorted { $0.rawValue < $1.rawValue }
        self.cursorPresent = cursorPresent
        self.lastExportDigest = lastExportDigest
    }
}
