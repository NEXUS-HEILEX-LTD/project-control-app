import Foundation

public enum SnapshotStoreError: Error, Equatable, LocalizedError {
    case missing
    case unsafePath
    case oversized
    case unsupportedSchema(String)
    case invalidSnapshot

    public var errorDescription: String? {
        switch self {
        case .missing:
            "The Project Control agent snapshot does not exist."
        case .unsafePath:
            "The snapshot path failed the local safety policy."
        case .oversized:
            "The snapshot exceeds the five-megabyte read limit."
        case .unsupportedSchema:
            "The Project Control agent snapshot schema is unsupported."
        case .invalidSnapshot:
            "The snapshot is not valid Project Control JSON."
        }
    }
}

public protocol SnapshotProviding: Sendable {
    func load() throws -> AgentSnapshot
}

public protocol SnapshotWriting: Sendable {
    func write(_ snapshot: AgentSnapshot) throws
}

public struct FileSnapshotProvider: SnapshotProviding, SnapshotWriting, Sendable {
    public static let maximumBytes = 5 * 1024 * 1024

    public let directoryURL: URL
    public let snapshotURL: URL
    private let currentTime: @Sendable () -> Date
    private let privacyPolicy: AgentSnapshotPrivacyPolicy

    public init(directoryURL: URL, filename: String = "agent-snapshot.v1.json", currentTime: @escaping @Sendable () -> Date = { Date() }) {
        self.currentTime = currentTime
        self.directoryURL = directoryURL.standardizedFileURL
        self.snapshotURL = directoryURL
            .appendingPathComponent(filename, isDirectory: false)
            .standardizedFileURL
        self.privacyPolicy = AgentSnapshotPrivacyPolicy()
    }

    public static var defaultProvider: FileSnapshotProvider {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return FileSnapshotProvider(
            directoryURL: applicationSupport
                .appendingPathComponent("Project Control", isDirectory: true)
                .appendingPathComponent("Agent Access", isDirectory: true)
        )
    }

    public func load() throws -> AgentSnapshot {
        try validateReadPath()

        let resourceValues = try snapshotURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey
        ])
        guard resourceValues.isRegularFile == true, resourceValues.isSymbolicLink != true else {
            throw SnapshotStoreError.unsafePath
        }
        guard let size = resourceValues.fileSize, size <= Self.maximumBytes else {
            throw SnapshotStoreError.oversized
        }

        let data = try Data(contentsOf: snapshotURL, options: [.mappedIfSafe])
        guard data.count <= Self.maximumBytes else {
            throw SnapshotStoreError.oversized
        }

        do {
            let snapshot = try Self.decoder.decode(AgentSnapshot.self, from: data)
            guard snapshot.schemaVersion == AgentSnapshot.currentSchemaVersion else {
                throw SnapshotStoreError.unsupportedSchema(snapshot.schemaVersion)
            }
            // Reproject even snapshots that already look protected. A v1 file
            // carries no cryptographic attestation that its UUIDs were keyed,
            // and older v1 writers legitimately persisted generic text.
            return try privacyPolicy.project(snapshot.revalidated(at: currentTime()))
        } catch let error as SnapshotStoreError {
            throw error
        } catch {
            throw SnapshotStoreError.invalidSnapshot
        }
    }

    public func write(_ snapshot: AgentSnapshot) throws {
        guard snapshot.schemaVersion == AgentSnapshot.currentSchemaVersion else {
            throw SnapshotStoreError.unsupportedSchema(snapshot.schemaVersion)
        }
        let safeSnapshot: AgentSnapshot
        do {
            // Never trust a caller-supplied DTO to have keyed identifiers.
            // Projection also provides a safe migration for legacy v1 values.
            safeSnapshot = try privacyPolicy.project(snapshot)
        } catch {
            throw SnapshotStoreError.invalidSnapshot
        }

        try prepareDirectory()
        let data = try Self.encoder.encode(safeSnapshot)
        guard data.count <= Self.maximumBytes else {
            throw SnapshotStoreError.oversized
        }

        let temporaryURL = directoryURL.appendingPathComponent(
            ".agent-snapshot-\(UUID().uuidString).tmp",
            isDirectory: false
        )

        do {
            try data.write(to: temporaryURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: temporaryURL.path
            )

            if FileManager.default.fileExists(atPath: snapshotURL.path) {
                _ = try FileManager.default.replaceItemAt(
                    snapshotURL,
                    withItemAt: temporaryURL,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try FileManager.default.moveItem(at: temporaryURL, to: snapshotURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    private func prepareDirectory() throws {
        try validateTargetLocation()
        let parent = directoryURL.deletingLastPathComponent()
        try ensureNonSymlinkDirectory(parent, createIfMissing: true)
        try ensureNonSymlinkDirectory(directoryURL, createIfMissing: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )

        if FileManager.default.fileExists(atPath: snapshotURL.path) {
            let values = try snapshotURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw SnapshotStoreError.unsafePath
            }
        }
    }

    private func validateReadPath() throws {
        try validateTargetLocation()
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
            throw SnapshotStoreError.missing
        }
        try ensureNonSymlinkDirectory(directoryURL, createIfMissing: false)

        let canonicalDirectory = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let canonicalSnapshot = snapshotURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalSnapshot.deletingLastPathComponent() == canonicalDirectory else {
            throw SnapshotStoreError.unsafePath
        }
    }

    private func validateTargetLocation() throws {
        guard snapshotURL.deletingLastPathComponent() == directoryURL else {
            throw SnapshotStoreError.unsafePath
        }
    }

    private func ensureNonSymlinkDirectory(_ url: URL, createIfMissing: Bool) throws {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: url.path,
            isDirectory: &isDirectory
        )

        if !exists, createIfMissing {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else if !exists {
            throw SnapshotStoreError.missing
        } else if !isDirectory.boolValue {
            throw SnapshotStoreError.unsafePath
        }

        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw SnapshotStoreError.unsafePath
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
