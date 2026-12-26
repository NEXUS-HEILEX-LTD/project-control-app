import Foundation

public struct SourceScanRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: ScanID
    public let sourceID: SourceID
    public let adapterSchemaVersion: String
    public let startedAt: Date
    public let completedAt: Date
    public let health: SourceHealth
    public let coverage: CoverageStatus
    public let discoveredCount: Int
    public let acceptedCount: Int
    public let failedCount: Int
    public let warnings: [SourceWarning]

    public init(
        id: ScanID,
        sourceID: SourceID,
        adapterSchemaVersion: String,
        startedAt: Date,
        completedAt: Date,
        health: SourceHealth,
        coverage: CoverageStatus,
        discoveredCount: Int,
        acceptedCount: Int,
        failedCount: Int,
        warnings: [SourceWarning] = []
    ) {
        self.id = id
        self.sourceID = sourceID
        self.adapterSchemaVersion = adapterSchemaVersion
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.health = health
        self.coverage = coverage
        self.discoveredCount = max(0, discoveredCount)
        self.acceptedCount = max(0, acceptedCount)
        self.failedCount = max(0, failedCount)
        self.warnings = warnings
    }
}
