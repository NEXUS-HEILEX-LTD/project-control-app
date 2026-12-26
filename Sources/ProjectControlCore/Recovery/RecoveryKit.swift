import CryptoKit
import Darwin
import Foundation

/// A machine-generated, 256-bit recovery secret.
///
/// This is deliberately not a password API: no claim is made that HKDF can
/// make a human-chosen, low-entropy passphrase safe. Callers should present the
/// canonical encoded form once and ask the user to store it separately from
/// the recovery-kit file.
public struct RecoveryCode: Equatable, Sendable {
    public static let byteCount = 32

    fileprivate let bytes: Data

    public init(rawBytes: Data) throws {
        guard rawBytes.count == Self.byteCount else {
            throw RecoveryKitError.invalidRecoveryCode
        }
        bytes = rawBytes
    }

    /// Unpadded, URL-safe Base64. The canonical 256-bit representation is 43
    /// characters and round-trips without accepting ambiguous encodings.
    public init(encoded: String) throws {
        guard encoded.utf8.count == 43,
              encoded.utf8.allSatisfy({ byte in
                  (0x41...0x5A).contains(byte)
                      || (0x61...0x7A).contains(byte)
                      || (0x30...0x39).contains(byte)
                      || byte == 0x2D
                      || byte == 0x5F
              })
        else {
            throw RecoveryKitError.invalidRecoveryCode
        }

        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64.append("=")
        guard let decoded = Data(base64Encoded: base64),
              decoded.count == Self.byteCount
        else {
            throw RecoveryKitError.invalidRecoveryCode
        }

        self.bytes = decoded
        guard self.encoded == encoded else {
            throw RecoveryKitError.invalidRecoveryCode
        }
    }

    public var encoded: String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func generate(
        using generator: any EncryptionKeyGenerating =
            SecureEncryptionKeyGenerator()
    ) throws -> Self {
        try Self(rawBytes: generator.generateKey(byteCount: byteCount))
    }
}

public struct RecoveryKitLimits: Equatable, Sendable {
    /// Large enough for a substantial local portfolio while keeping an
    /// attacker-controlled artifact from causing unbounded allocation.
    public static let `default` = Self(
        maximumDatabaseBytes: 512 * 1_024 * 1_024,
        maximumManifestBytes: 16 * 1_024
    )

    public let maximumDatabaseBytes: Int
    public let maximumManifestBytes: Int

    public init(
        maximumDatabaseBytes: Int,
        maximumManifestBytes: Int = 16 * 1_024
    ) {
        self.maximumDatabaseBytes = maximumDatabaseBytes
        self.maximumManifestBytes = maximumManifestBytes
    }
}

public enum RecoveryKitError: Error, Equatable, Sendable {
    case invalidLimits
    case invalidFileURL
    case fileNotFound
    case symbolicLinkRejected
    case nonRegularFileRejected
    case databaseTooLarge(maximumBytes: Int)
    case artifactTooLarge(maximumBytes: Int)
    case invalidApplicationKeyLength
    case invalidRecoveryCode
    case invalidCreationDate
    case destinationDirectoryInvalid
    case destinationAlreadyExists
    case malformedHeader
    case unsupportedVersion(UInt16)
    case malformedMetadata
    case unsupportedMetadata
    case invalidWrappedKeyLength
    case truncatedArtifact
    case trailingArtifactData
    case databaseDigestMismatch
    case authenticationFailed
    case fileChangedDuringRead
    case cryptographicFailure
    case ioFailure
}

extension RecoveryKitError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidLimits:
            "The recovery-kit size limits are invalid."
        case .invalidFileURL:
            "The recovery-kit file location is invalid."
        case .fileNotFound:
            "The selected file no longer exists."
        case .symbolicLinkRejected:
            "Symbolic links are not accepted for recovery-kit files."
        case .nonRegularFileRejected:
            "The selected path is not a regular file."
        case let .databaseTooLarge(maximumBytes):
            "The database exceeds the \(maximumBytes)-byte recovery-kit limit."
        case let .artifactTooLarge(maximumBytes):
            "The recovery kit exceeds the \(maximumBytes)-byte import limit."
        case .invalidApplicationKeyLength:
            "The application encryption key must be exactly 32 bytes."
        case .invalidRecoveryCode:
            "The recovery code is not a canonical 256-bit code."
        case .invalidCreationDate:
            "The recovery-kit creation date is invalid."
        case .destinationDirectoryInvalid:
            "The recovery-kit destination directory is invalid."
        case .destinationAlreadyExists:
            "A file already exists at the recovery-kit destination."
        case .malformedHeader:
            "The recovery-kit header is malformed."
        case let .unsupportedVersion(version):
            "Recovery-kit version \(version) is not supported."
        case .malformedMetadata:
            "The recovery-kit metadata is malformed or non-canonical."
        case .unsupportedMetadata:
            "The recovery kit uses unsupported cryptographic metadata."
        case .invalidWrappedKeyLength:
            "The wrapped application key has an invalid length."
        case .truncatedArtifact:
            "The recovery kit is truncated."
        case .trailingArtifactData:
            "The recovery kit contains unexpected trailing data."
        case .databaseDigestMismatch:
            "The database backup failed its authenticated integrity check."
        case .authenticationFailed:
            "The recovery code is incorrect or the recovery kit was altered."
        case .fileChangedDuringRead:
            "The selected file changed while it was being read."
        case .cryptographicFailure:
            "The recovery kit could not be encrypted."
        case .ioFailure:
            "The recovery-kit file operation failed."
        }
    }
}

public struct RecoveredRecoveryKit: Equatable, Sendable {
    /// The exact, bounded SQLite backup bytes. Sensitive application values in
    /// this payload remain encrypted by the recovered application key.
    public let stagedDatabaseBytes: Data
    public let applicationKey: Data
    public let createdAt: Date
    public let databaseSHA256: Data

    public init(
        stagedDatabaseBytes: Data,
        applicationKey: Data,
        createdAt: Date,
        databaseSHA256: Data
    ) {
        self.stagedDatabaseBytes = stagedDatabaseBytes
        self.applicationKey = applicationKey
        self.createdAt = createdAt
        self.databaseSHA256 = databaseSHA256
    }

    /// Publishes the authenticated database bytes to a new, mode-0600 file.
    ///
    /// The destination must not already exist. Recovery callers can therefore
    /// validate a staged SQLite store before changing the active database or
    /// its Keychain item.
    public func stageDatabase(at destinationURL: URL) throws {
        try RecoveryKitFileIO.atomicWriteWithoutOverwrite(
            stagedDatabaseBytes,
            to: destinationURL
        )
    }
}

/// Writes a portable recovery kit without ever overwriting an existing path.
///
/// Format v1 carries the already-at-rest-encrypted SQLite backup verbatim. A
/// random 256-bit recovery code is expanded with HKDF-SHA256 and a random salt
/// solely to wrap the 32-byte application key with AES-256-GCM. The fixed
/// header and canonical metadata (including the database SHA-256 digest) are
/// authenticated as associated data. The database is therefore not returned
/// by the reader until both the key wrap and its complete digest authenticate.
public struct RecoveryKitWriter: Sendable {
    private let limits: RecoveryKitLimits
    private let randomGenerator: any EncryptionKeyGenerating

    public init(
        limits: RecoveryKitLimits = .default,
        randomGenerator: any EncryptionKeyGenerating =
            SecureEncryptionKeyGenerator()
    ) {
        self.limits = limits
        self.randomGenerator = randomGenerator
    }

    @discardableResult
    public func write(
        databaseURL: URL,
        applicationKey: Data,
        to destinationURL: URL,
        createdAt: Date = Date()
    ) throws -> RecoveryCode {
        try RecoveryKitFormat.validate(limits)
        guard applicationKey.count == RecoveryKitFormat.applicationKeyByteCount else {
            throw RecoveryKitError.invalidApplicationKeyLength
        }

        let database = try RecoveryKitFileIO.readRegularFile(
            at: databaseURL,
            maximumBytes: limits.maximumDatabaseBytes,
            tooLarge: .databaseTooLarge(maximumBytes: limits.maximumDatabaseBytes)
        )
        let recoveryCode = try RecoveryCode.generate(using: randomGenerator)
        let salt = try randomGenerator.generateKey(
            byteCount: RecoveryKitFormat.saltByteCount
        )
        guard salt.count == RecoveryKitFormat.saltByteCount else {
            throw RecoveryKitError.cryptographicFailure
        }

        let milliseconds = createdAt.timeIntervalSince1970 * 1_000
        // Double(UInt64.max) rounds up to 2^64, which UInt64 cannot hold, so
        // the upper bound must be exclusive.
        guard milliseconds.isFinite,
              milliseconds >= 0,
              milliseconds < Double(UInt64.max)
        else {
            throw RecoveryKitError.invalidCreationDate
        }

        let digest = Data(SHA256.hash(data: database))
        let manifest = RecoveryKitManifest(
            formatIdentifier: RecoveryKitFormat.formatIdentifier,
            createdAtMilliseconds: UInt64(milliseconds.rounded(.down)),
            keyDerivation: .init(
                algorithm: RecoveryKitFormat.keyDerivationAlgorithm,
                salt: salt,
                domain: RecoveryKitFormat.keyDerivationDomain
            ),
            keyWrap: .init(
                algorithm: RecoveryKitFormat.keyWrapAlgorithm,
                applicationKeyByteCount: RecoveryKitFormat.applicationKeyByteCount
            ),
            database: .init(
                digestAlgorithm: RecoveryKitFormat.digestAlgorithm,
                digest: digest,
                byteCount: UInt64(database.count)
            )
        )
        let manifestData = try RecoveryKitFormat.encode(manifest)
        guard manifestData.count <= limits.maximumManifestBytes else {
            throw RecoveryKitError.malformedMetadata
        }

        let header = RecoveryKitFormat.header(
            manifestByteCount: manifestData.count,
            wrappedKeyByteCount: RecoveryKitFormat.wrappedKeyByteCount,
            databaseByteCount: database.count
        )
        let authenticatedData = header + manifestData
        let wrappingKey = RecoveryKitFormat.deriveWrappingKey(
            recoveryCode: recoveryCode,
            salt: salt
        )

        let wrappedKey: Data
        do {
            let sealed = try AES.GCM.seal(
                applicationKey,
                using: wrappingKey,
                authenticating: authenticatedData
            )
            guard let combined = sealed.combined,
                  combined.count == RecoveryKitFormat.wrappedKeyByteCount
            else {
                throw RecoveryKitError.cryptographicFailure
            }
            wrappedKey = combined
        } catch let error as RecoveryKitError {
            throw error
        } catch {
            throw RecoveryKitError.cryptographicFailure
        }

        var artifact = Data()
        artifact.reserveCapacity(
            header.count + manifestData.count + wrappedKey.count + database.count
        )
        artifact.append(header)
        artifact.append(manifestData)
        artifact.append(wrappedKey)
        artifact.append(database)
        try RecoveryKitFileIO.atomicWriteWithoutOverwrite(
            artifact,
            to: destinationURL
        )
        return recoveryCode
    }
}

public struct RecoveryKitReader: Sendable {
    private let limits: RecoveryKitLimits

    public init(limits: RecoveryKitLimits = .default) {
        self.limits = limits
    }

    public func recover(
        from artifactURL: URL,
        using recoveryCode: RecoveryCode
    ) throws -> RecoveredRecoveryKit {
        try RecoveryKitFormat.validate(limits)
        let maximumArtifactBytes = try RecoveryKitFormat.maximumArtifactBytes(
            limits: limits
        )
        let artifact = try RecoveryKitFileIO.readRegularFile(
            at: artifactURL,
            maximumBytes: maximumArtifactBytes,
            tooLarge: .artifactTooLarge(maximumBytes: maximumArtifactBytes)
        )

        var cursor = RecoveryKitDataCursor(data: artifact)
        let magic = try cursor.read(count: RecoveryKitFormat.magic.count)
        guard magic == RecoveryKitFormat.magic else {
            throw RecoveryKitError.malformedHeader
        }

        let version = try cursor.readUInt16()
        guard version == RecoveryKitFormat.version else {
            throw RecoveryKitError.unsupportedVersion(version)
        }
        let manifestByteCount = Int(try cursor.readUInt32())
        let wrappedKeyByteCount = Int(try cursor.readUInt16())
        let databaseByteCount64 = try cursor.readUInt64()

        guard manifestByteCount > 0,
              manifestByteCount <= limits.maximumManifestBytes
        else {
            throw RecoveryKitError.malformedMetadata
        }
        guard wrappedKeyByteCount == RecoveryKitFormat.wrappedKeyByteCount else {
            throw RecoveryKitError.invalidWrappedKeyLength
        }
        guard databaseByteCount64 <= UInt64(limits.maximumDatabaseBytes) else {
            throw RecoveryKitError.databaseTooLarge(
                maximumBytes: limits.maximumDatabaseBytes
            )
        }
        guard databaseByteCount64 <= UInt64(Int.max) else {
            throw RecoveryKitError.malformedHeader
        }
        let databaseByteCount = Int(databaseByteCount64)

        let expectedCount = try RecoveryKitFormat.checkedSum([
            RecoveryKitFormat.headerByteCount,
            manifestByteCount,
            wrappedKeyByteCount,
            databaseByteCount,
        ])
        if expectedCount > artifact.count {
            throw RecoveryKitError.truncatedArtifact
        }
        if expectedCount < artifact.count {
            throw RecoveryKitError.trailingArtifactData
        }

        let manifestData = try cursor.read(count: manifestByteCount)
        let wrappedKey = try cursor.read(count: wrappedKeyByteCount)
        let database = try cursor.read(count: databaseByteCount)
        guard cursor.isAtEnd else {
            throw RecoveryKitError.trailingArtifactData
        }

        let manifest = try RecoveryKitFormat.decodeCanonicalManifest(
            manifestData
        )
        try RecoveryKitFormat.validate(
            manifest,
            databaseByteCount: databaseByteCount
        )

        let header = artifact.prefix(RecoveryKitFormat.headerByteCount)
        let authenticatedData = Data(header) + manifestData
        let wrappingKey = RecoveryKitFormat.deriveWrappingKey(
            recoveryCode: recoveryCode,
            salt: manifest.keyDerivation.salt
        )

        let applicationKey: Data
        do {
            let sealed = try AES.GCM.SealedBox(combined: wrappedKey)
            applicationKey = try AES.GCM.open(
                sealed,
                using: wrappingKey,
                authenticating: authenticatedData
            )
        } catch {
            throw RecoveryKitError.authenticationFailed
        }
        guard applicationKey.count == RecoveryKitFormat.applicationKeyByteCount else {
            throw RecoveryKitError.authenticationFailed
        }

        let actualDigest = Data(SHA256.hash(data: database))
        guard RecoveryKitFormat.constantTimeEqual(
            actualDigest,
            manifest.database.digest
        ) else {
            throw RecoveryKitError.databaseDigestMismatch
        }

        return RecoveredRecoveryKit(
            stagedDatabaseBytes: database,
            applicationKey: applicationKey,
            createdAt: Date(
                timeIntervalSince1970:
                    Double(manifest.createdAtMilliseconds) / 1_000
            ),
            databaseSHA256: actualDigest
        )
    }
}

private enum RecoveryKitFormat {
    static let magic = Data("PCTRLKIT".utf8)
    static let version: UInt16 = 1
    static let headerByteCount = 8 + 2 + 4 + 2 + 8
    static let applicationKeyByteCount = 32
    static let saltByteCount = 32
    static let wrappedKeyByteCount = applicationKeyByteCount + 12 + 16
    static let formatIdentifier = "app.projectcontrol.recovery-kit"
    static let keyDerivationAlgorithm = "HKDF-SHA256"
    static let keyDerivationDomain =
        "app.projectcontrol.recovery-kit/v1/application-key-wrap"
    static let keyWrapAlgorithm = "AES-256-GCM"
    static let digestAlgorithm = "SHA-256"

    static func validate(_ limits: RecoveryKitLimits) throws {
        guard limits.maximumDatabaseBytes > 0,
              limits.maximumManifestBytes > 0,
              limits.maximumManifestBytes <= Int(UInt32.max)
        else {
            throw RecoveryKitError.invalidLimits
        }
        do {
            _ = try maximumArtifactBytes(limits: limits)
        } catch {
            throw RecoveryKitError.invalidLimits
        }
    }

    static func maximumArtifactBytes(
        limits: RecoveryKitLimits
    ) throws -> Int {
        try checkedSum([
            headerByteCount,
            limits.maximumManifestBytes,
            wrappedKeyByteCount,
            limits.maximumDatabaseBytes,
        ])
    }

    static func checkedSum(_ values: [Int]) throws -> Int {
        var result = 0
        for value in values {
            guard value >= 0 else {
                throw RecoveryKitError.malformedHeader
            }
            let (next, overflow) = result.addingReportingOverflow(value)
            guard !overflow else {
                throw RecoveryKitError.malformedHeader
            }
            result = next
        }
        return result
    }

    static func header(
        manifestByteCount: Int,
        wrappedKeyByteCount: Int,
        databaseByteCount: Int
    ) -> Data {
        var data = Data()
        data.reserveCapacity(headerByteCount)
        data.append(magic)
        data.appendBigEndian(version)
        data.appendBigEndian(UInt32(manifestByteCount))
        data.appendBigEndian(UInt16(wrappedKeyByteCount))
        data.appendBigEndian(UInt64(databaseByteCount))
        return data
    }

    static func deriveWrappingKey(
        recoveryCode: RecoveryCode,
        salt: Data
    ) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: recoveryCode.bytes),
            salt: salt,
            info: Data(keyDerivationDomain.utf8),
            outputByteCount: 32
        )
    }

    static func encode(_ manifest: RecoveryKitManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(manifest)
        } catch {
            throw RecoveryKitError.malformedMetadata
        }
    }

    static func decodeCanonicalManifest(
        _ data: Data
    ) throws -> RecoveryKitManifest {
        let manifest: RecoveryKitManifest
        do {
            manifest = try JSONDecoder().decode(
                RecoveryKitManifest.self,
                from: data
            )
        } catch {
            throw RecoveryKitError.malformedMetadata
        }
        guard try encode(manifest) == data else {
            throw RecoveryKitError.malformedMetadata
        }
        return manifest
    }

    static func validate(
        _ manifest: RecoveryKitManifest,
        databaseByteCount: Int
    ) throws {
        guard manifest.formatIdentifier == formatIdentifier,
              manifest.keyDerivation.algorithm == keyDerivationAlgorithm,
              manifest.keyDerivation.domain == keyDerivationDomain,
              manifest.keyWrap.algorithm == keyWrapAlgorithm,
              manifest.keyWrap.applicationKeyByteCount
                == applicationKeyByteCount,
              manifest.database.digestAlgorithm == digestAlgorithm
        else {
            throw RecoveryKitError.unsupportedMetadata
        }
        guard manifest.keyDerivation.salt.count == saltByteCount,
              manifest.database.digest.count == SHA256.byteCount,
              manifest.database.byteCount == UInt64(databaseByteCount)
        else {
            throw RecoveryKitError.malformedMetadata
        }
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) {
            difference |= left ^ right
        }
        return difference == 0
    }
}

private struct RecoveryKitManifest: Codable, Equatable, Sendable {
    let formatIdentifier: String
    let createdAtMilliseconds: UInt64
    let keyDerivation: KeyDerivation
    let keyWrap: KeyWrap
    let database: Database

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case formatIdentifier
        case createdAtMilliseconds
        case keyDerivation
        case keyWrap
        case database
    }

    init(
        formatIdentifier: String,
        createdAtMilliseconds: UInt64,
        keyDerivation: KeyDerivation,
        keyWrap: KeyWrap,
        database: Database
    ) {
        self.formatIdentifier = formatIdentifier
        self.createdAtMilliseconds = createdAtMilliseconds
        self.keyDerivation = keyDerivation
        self.keyWrap = keyWrap
        self.database = database
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(allowed: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatIdentifier = try container.decode(
            String.self,
            forKey: .formatIdentifier
        )
        createdAtMilliseconds = try container.decode(
            UInt64.self,
            forKey: .createdAtMilliseconds
        )
        keyDerivation = try container.decode(
            KeyDerivation.self,
            forKey: .keyDerivation
        )
        keyWrap = try container.decode(KeyWrap.self, forKey: .keyWrap)
        database = try container.decode(Database.self, forKey: .database)
    }

    struct KeyDerivation: Codable, Equatable, Sendable {
        let algorithm: String
        let salt: Data
        let domain: String

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case algorithm
            case salt
            case domain
        }

        init(algorithm: String, salt: Data, domain: String) {
            self.algorithm = algorithm
            self.salt = salt
            self.domain = domain
        }

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: CodingKeys.self)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            algorithm = try container.decode(String.self, forKey: .algorithm)
            salt = try container.decode(Data.self, forKey: .salt)
            domain = try container.decode(String.self, forKey: .domain)
        }
    }

    struct KeyWrap: Codable, Equatable, Sendable {
        let algorithm: String
        let applicationKeyByteCount: Int

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case algorithm
            case applicationKeyByteCount
        }

        init(algorithm: String, applicationKeyByteCount: Int) {
            self.algorithm = algorithm
            self.applicationKeyByteCount = applicationKeyByteCount
        }

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: CodingKeys.self)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            algorithm = try container.decode(String.self, forKey: .algorithm)
            applicationKeyByteCount = try container.decode(
                Int.self,
                forKey: .applicationKeyByteCount
            )
        }
    }

    struct Database: Codable, Equatable, Sendable {
        let digestAlgorithm: String
        let digest: Data
        let byteCount: UInt64

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case digestAlgorithm
            case digest
            case byteCount
        }

        init(digestAlgorithm: String, digest: Data, byteCount: UInt64) {
            self.digestAlgorithm = digestAlgorithm
            self.digest = digest
            self.byteCount = byteCount
        }

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: CodingKeys.self)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            digestAlgorithm = try container.decode(
                String.self,
                forKey: .digestAlgorithm
            )
            digest = try container.decode(Data.self, forKey: .digest)
            byteCount = try container.decode(UInt64.self, forKey: .byteCount)
        }
    }
}

private struct RecoveryKitDynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

private extension Decoder {
    func rejectUnknownKeys<Key>(allowed: Key.Type) throws
    where Key: CodingKey & CaseIterable {
        let container = try self.container(
            keyedBy: RecoveryKitDynamicCodingKey.self
        )
        let allowedNames = Set(Key.allCases.map(\.stringValue))
        guard container.allKeys.allSatisfy({
            allowedNames.contains($0.stringValue)
        }) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: codingPath,
                    debugDescription: "Unknown recovery-kit metadata key."
                )
            )
        }
    }
}

private struct RecoveryKitDataCursor {
    let data: Data
    private(set) var offset = 0

    var isAtEnd: Bool { offset == data.count }

    mutating func read(count: Int) throws -> Data {
        guard count >= 0,
              offset <= data.count,
              count <= data.count - offset
        else {
            throw RecoveryKitError.truncatedArtifact
        }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func readUInt16() throws -> UInt16 {
        let bytes = try read(count: 2)
        return bytes.reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try read(count: 4)
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    mutating func readUInt64() throws -> UInt64 {
        let bytes = try read(count: 8)
        return bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt64) {
        append(UInt8((value >> 56) & 0xFF))
        append(UInt8((value >> 48) & 0xFF))
        append(UInt8((value >> 40) & 0xFF))
        append(UInt8((value >> 32) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }
}

private enum RecoveryKitFileIO {
    static func readRegularFile(
        at fileURL: URL,
        maximumBytes: Int,
        tooLarge: RecoveryKitError
    ) throws -> Data {
        guard fileURL.isFileURL, !fileURL.path.isEmpty else {
            throw RecoveryKitError.invalidFileURL
        }

        let path = fileURL.standardizedFileURL.path
        var pathInformation = stat()
        guard Darwin.lstat(path, &pathInformation) == 0 else {
            if errno == ENOENT {
                throw RecoveryKitError.fileNotFound
            }
            throw RecoveryKitError.ioFailure
        }
        guard (pathInformation.st_mode & S_IFMT) != S_IFLNK else {
            throw RecoveryKitError.symbolicLinkRejected
        }
        guard (pathInformation.st_mode & S_IFMT) == S_IFREG else {
            throw RecoveryKitError.nonRegularFileRejected
        }

        let descriptor = Darwin.open(
            path,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard descriptor >= 0 else {
            if errno == ELOOP {
                throw RecoveryKitError.symbolicLinkRejected
            }
            if errno == ENOENT {
                throw RecoveryKitError.fileNotFound
            }
            throw RecoveryKitError.ioFailure
        }

        let handle = FileHandle(
            fileDescriptor: descriptor,
            closeOnDealloc: true
        )
        defer { try? handle.close() }

        var openedInformation = stat()
        guard Darwin.fstat(descriptor, &openedInformation) == 0 else {
            throw RecoveryKitError.ioFailure
        }
        guard (openedInformation.st_mode & S_IFMT) == S_IFREG else {
            throw RecoveryKitError.nonRegularFileRejected
        }
        guard openedInformation.st_dev == pathInformation.st_dev,
              openedInformation.st_ino == pathInformation.st_ino
        else {
            throw RecoveryKitError.fileChangedDuringRead
        }
        guard openedInformation.st_size >= 0,
              UInt64(openedInformation.st_size) <= UInt64(maximumBytes)
        else {
            throw tooLarge
        }

        var result = Data()
        result.reserveCapacity(Int(openedInformation.st_size))
        do {
            while true {
                let remaining = maximumBytes - result.count
                let requestCount = remaining == 0
                    ? 1
                    : min(64 * 1_024, remaining)
                guard let chunk = try handle.read(upToCount: requestCount),
                      !chunk.isEmpty
                else {
                    break
                }
                guard chunk.count <= remaining else {
                    throw tooLarge
                }
                result.append(chunk)
            }
        } catch let error as RecoveryKitError {
            throw error
        } catch {
            throw RecoveryKitError.ioFailure
        }

        var finalInformation = stat()
        guard Darwin.fstat(descriptor, &finalInformation) == 0 else {
            throw RecoveryKitError.ioFailure
        }
        guard finalInformation.st_size == openedInformation.st_size,
              finalInformation.st_mtimespec.tv_sec
                == openedInformation.st_mtimespec.tv_sec,
              finalInformation.st_mtimespec.tv_nsec
                == openedInformation.st_mtimespec.tv_nsec,
              result.count == Int(finalInformation.st_size)
        else {
            throw RecoveryKitError.fileChangedDuringRead
        }
        return result
    }

    static func atomicWriteWithoutOverwrite(
        _ data: Data,
        to destinationURL: URL
    ) throws {
        guard destinationURL.isFileURL, !destinationURL.path.isEmpty else {
            throw RecoveryKitError.invalidFileURL
        }
        let destination = destinationURL.standardizedFileURL
        let parent = destination.deletingLastPathComponent()
        let values: URLResourceValues
        do {
            values = try parent.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
        } catch {
            throw RecoveryKitError.destinationDirectoryInvalid
        }
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw RecoveryKitError.destinationDirectoryInvalid
        }

        var destinationInformation = stat()
        if Darwin.lstat(destination.path, &destinationInformation) == 0 {
            throw RecoveryKitError.destinationAlreadyExists
        }
        guard errno == ENOENT else {
            throw RecoveryKitError.ioFailure
        }

        let temporary = parent.appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        let descriptor = Darwin.open(
            temporary.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else {
            throw RecoveryKitError.ioFailure
        }
        var temporaryNeedsRemoval = true
        defer {
            if temporaryNeedsRemoval {
                _ = Darwin.unlink(temporary.path)
            }
        }

        try writeAndSynchronize(data, to: descriptor)

        guard Darwin.link(temporary.path, destination.path) == 0 else {
            let linkError = errno
            if linkError == EEXIST {
                throw RecoveryKitError.destinationAlreadyExists
            }
            // FAT32/exFAT (common on removable media) and some network
            // volumes do not support hard links. Fall back to an exclusive
            // create at the destination itself, which keeps the
            // never-overwrite guarantee but not atomic visibility; a partial
            // file left by a crash fails closed when read.
            guard linkError == ENOTSUP || linkError == EPERM || linkError == EXDEV else {
                throw RecoveryKitError.ioFailure
            }
            try exclusiveCreate(data, at: destination)
            synchronizeDirectory(parent)
            return
        }

        if Darwin.unlink(temporary.path) == 0 {
            temporaryNeedsRemoval = false
        }
        synchronizeDirectory(parent)
    }

    private static func exclusiveCreate(_ data: Data, at destination: URL) throws {
        let descriptor = Darwin.open(
            destination.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else {
            if errno == EEXIST {
                throw RecoveryKitError.destinationAlreadyExists
            }
            throw RecoveryKitError.ioFailure
        }
        do {
            try writeAndSynchronize(data, to: descriptor)
        } catch {
            // O_EXCL guarantees this path was created by this call.
            _ = Darwin.unlink(destination.path)
            throw error
        }
    }

    /// Writes all bytes, flushes them through the device cache, and closes the
    /// descriptor on every path.
    private static func writeAndSynchronize(_ data: Data, to descriptor: Int32) throws {
        let handle = FileHandle(
            fileDescriptor: descriptor,
            closeOnDealloc: true
        )
        do {
            try handle.write(contentsOf: data)
            try synchronizeFile(descriptor)
            try handle.close()
        } catch {
            try? handle.close()
            throw RecoveryKitError.ioFailure
        }
    }

    /// `F_FULLFSYNC` flushes through volatile device caches so a reported kit
    /// survives power loss; filesystems without it fall back to `fsync`.
    private static func synchronizeFile(_ descriptor: Int32) throws {
        if Darwin.fcntl(descriptor, F_FULLFSYNC) == 0 {
            return
        }
        guard errno == ENOTSUP || errno == EINVAL else {
            throw RecoveryKitError.ioFailure
        }
        guard Darwin.fsync(descriptor) == 0 else {
            throw RecoveryKitError.ioFailure
        }
    }

    private static func synchronizeDirectory(_ directory: URL) {
        let descriptor = Darwin.open(
            directory.path,
            O_RDONLY | O_CLOEXEC
        )
        guard descriptor >= 0 else { return }
        if Darwin.fcntl(descriptor, F_FULLFSYNC) != 0 {
            _ = Darwin.fsync(descriptor)
        }
        _ = Darwin.close(descriptor)
    }
}
