import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Portable recovery kits")
struct RecoveryKitTests {
    private let applicationKey = Data(repeating: 0xA7, count: 32)
    private let createdAt = Date(timeIntervalSince1970: 1_777_309_200.125)

    @Test("round trip authenticates the database and recovers the key")
    func roundTrip() throws {
        try withTemporaryDirectory { directory in
            let database = databaseBytes(count: 1_024)
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            try database.write(to: databaseURL)

            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )
            let reparsedCode = try RecoveryCode(encoded: code.encoded)
            let recovered = try RecoveryKitReader().recover(
                from: kitURL,
                using: reparsedCode
            )

            #expect(code.encoded.count == 43)
            #expect(reparsedCode == code)
            #expect(recovered.stagedDatabaseBytes == database)
            #expect(recovered.applicationKey == applicationKey)
            #expect(recovered.createdAt == createdAt)
            #expect(recovered.databaseSHA256.count == 32)
        }
    }

    @Test("staging is private and never overwrites an existing file")
    func stagesPrivatelyWithoutOverwrite() throws {
        try withTemporaryDirectory { directory in
            let destination = directory.appendingPathComponent("staged.sqlite")
            let recovered = RecoveredRecoveryKit(
                stagedDatabaseBytes: Data("sqlite-bytes".utf8),
                applicationKey: applicationKey,
                createdAt: createdAt,
                databaseSHA256: Data(repeating: 0x52, count: 32)
            )

            try recovered.stageDatabase(at: destination)

            #expect(
                try Data(contentsOf: destination)
                    == recovered.stagedDatabaseBytes
            )
            let attributes = try FileManager.default.attributesOfItem(
                atPath: destination.path
            )
            #expect(
                (attributes[.posixPermissions] as? NSNumber)?.intValue
                    == 0o600
            )
            #expect(throws: RecoveryKitError.destinationAlreadyExists) {
                try recovered.stageDatabase(at: destination)
            }
        }
    }

    @Test("a consistent store backup survives portable key recovery")
    func recoversProjectControlStoreEndToEnd() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("active.sqlite")
            let backupURL = directory.appendingPathComponent("consistent.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let recoveredRawURL = directory.appendingPathComponent("recovered.sqlite")
            let validatedURL = directory.appendingPathComponent("validated.sqlite")
            let cipher = try AESGCMCipher(keyData: applicationKey)
            let store = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: cipher
            )
            let expectedState = DurableApplicationState(
                approvedRootPaths: ["/approved/portfolio"],
                retentionSettings: RetentionSettings(
                    evidenceDays: 180,
                    providerEventDays: 45
                )
            )
            try store.saveApplicationState(expectedState)
            try store.createBackup(at: backupURL)

            let code = try deterministicWriter().write(
                databaseURL: backupURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )
            let recovered = try RecoveryKitReader().recover(
                from: kitURL,
                using: code
            )
            try recovered.stageDatabase(at: recoveredRawURL)
            let restored = try ProjectControlStore.restoreBackup(
                from: recoveredRawURL,
                to: validatedURL,
                cipher: AESGCMCipher(keyData: recovered.applicationKey)
            )

            try restored.validateIntegrity()
            #expect(try restored.applicationState() == expectedState)
        }
    }

    @Test("an incorrect recovery code fails closed")
    func wrongCode() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            try databaseBytes(count: 512).write(to: databaseURL)
            _ = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )
            let wrongCode = try RecoveryCode(
                rawBytes: Data(repeating: 0x99, count: 32)
            )

            #expect(throws: RecoveryKitError.authenticationFailed) {
                _ = try RecoveryKitReader().recover(
                    from: kitURL,
                    using: wrongCode
                )
            }
        }
    }

    @Test("database tampering is detected after key-wrap authentication")
    func databaseTamper() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let tamperedURL = directory.appendingPathComponent("tampered.pcrk")
            try databaseBytes(count: 512).write(to: databaseURL)
            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )

            var artifact = try Data(contentsOf: kitURL)
            let finalIndex = artifact.index(before: artifact.endIndex)
            artifact[finalIndex] ^= 0x80
            try artifact.write(to: tamperedURL)

            #expect(throws: RecoveryKitError.databaseDigestMismatch) {
                _ = try RecoveryKitReader().recover(
                    from: tamperedURL,
                    using: code
                )
            }
        }
    }

    @Test("canonical metadata is authenticated, not merely parsed")
    func metadataTamper() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let tamperedURL = directory.appendingPathComponent(
                "metadata-tampered.pcrk"
            )
            try databaseBytes(count: 512).write(to: databaseURL)
            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )

            var artifact = try Data(contentsOf: kitURL)
            let originalTimestamp = Data("1777309200125".utf8)
            let timestampRange = try #require(
                artifact.range(of: originalTimestamp)
            )
            artifact[artifact.index(before: timestampRange.upperBound)] = 0x36
            try artifact.write(to: tamperedURL)

            #expect(throws: RecoveryKitError.authenticationFailed) {
                _ = try RecoveryKitReader().recover(
                    from: tamperedURL,
                    using: code
                )
            }
        }
    }

    @Test("truncated and over-limit input is rejected before recovery")
    func truncationAndLimits() throws {
        try withTemporaryDirectory { directory in
            let database = databaseBytes(count: 512)
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let truncatedURL = directory.appendingPathComponent("truncated.pcrk")
            try database.write(to: databaseURL)
            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )

            var truncated = try Data(contentsOf: kitURL)
            truncated.removeLast()
            try truncated.write(to: truncatedURL)
            #expect(throws: RecoveryKitError.truncatedArtifact) {
                _ = try RecoveryKitReader().recover(
                    from: truncatedURL,
                    using: code
                )
            }

            let readerLimit = RecoveryKitLimits(
                maximumDatabaseBytes: database.count - 1
            )
            #expect(
                throws: RecoveryKitError.databaseTooLarge(
                    maximumBytes: database.count - 1
                )
            ) {
                _ = try RecoveryKitReader(limits: readerLimit).recover(
                    from: kitURL,
                    using: code
                )
            }

            let smallDestination = directory.appendingPathComponent("small.pcrk")
            let writerLimit = RecoveryKitLimits(
                maximumDatabaseBytes: database.count - 1
            )
            #expect(
                throws: RecoveryKitError.databaseTooLarge(
                    maximumBytes: database.count - 1
                )
            ) {
                _ = try deterministicWriter(limits: writerLimit).write(
                    databaseURL: databaseURL,
                    applicationKey: applicationKey,
                    to: smallDestination,
                    createdAt: createdAt
                )
            }
            #expect(!FileManager.default.fileExists(atPath: smallDestination.path))
        }
    }

    @Test("symbolic-link database and artifact paths are rejected")
    func symbolicLinks() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let databaseLink = directory.appendingPathComponent("database-link")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let kitLink = directory.appendingPathComponent("kit-link")
            try databaseBytes(count: 512).write(to: databaseURL)
            try FileManager.default.createSymbolicLink(
                at: databaseLink,
                withDestinationURL: databaseURL
            )

            #expect(throws: RecoveryKitError.symbolicLinkRejected) {
                _ = try deterministicWriter().write(
                    databaseURL: databaseLink,
                    applicationKey: applicationKey,
                    to: kitURL,
                    createdAt: createdAt
                )
            }

            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )
            try FileManager.default.createSymbolicLink(
                at: kitLink,
                withDestinationURL: kitURL
            )
            #expect(throws: RecoveryKitError.symbolicLinkRejected) {
                _ = try RecoveryKitReader().recover(
                    from: kitLink,
                    using: code
                )
            }
        }
    }

    @Test("atomic publication never overwrites an existing destination")
    func existingDestination() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let sentinel = Data("keep-this-file".utf8)
            try databaseBytes(count: 512).write(to: databaseURL)
            try sentinel.write(to: kitURL)

            #expect(throws: RecoveryKitError.destinationAlreadyExists) {
                _ = try deterministicWriter().write(
                    databaseURL: databaseURL,
                    applicationKey: applicationKey,
                    to: kitURL,
                    createdAt: createdAt
                )
            }
            let preserved = try Data(contentsOf: kitURL)
            #expect(preserved == sentinel)
        }
    }

    @Test("strict manifest decoding rejects unknown metadata")
    func malformedMetadata() throws {
        try withTemporaryDirectory { directory in
            let databaseURL = directory.appendingPathComponent("portfolio.sqlite")
            let kitURL = directory.appendingPathComponent("portfolio.pcrk")
            let malformedURL = directory.appendingPathComponent("malformed.pcrk")
            try databaseBytes(count: 512).write(to: databaseURL)
            let code = try deterministicWriter().write(
                databaseURL: databaseURL,
                applicationKey: applicationKey,
                to: kitURL,
                createdAt: createdAt
            )

            let artifact = try Data(contentsOf: kitURL)
            let manifestLength = Int(readUInt32(artifact, at: 10))
            let manifestRange = 24..<(24 + manifestLength)
            var object = try #require(
                JSONSerialization.jsonObject(
                    with: artifact.subdata(in: manifestRange)
                ) as? [String: Any]
            )
            object["unexpectedField"] = true
            let malformedManifest = try JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )

            var malformed = Data(artifact.prefix(10))
            appendUInt32(UInt32(malformedManifest.count), to: &malformed)
            malformed.append(artifact.subdata(in: 14..<24))
            malformed.append(malformedManifest)
            malformed.append(artifact.suffix(from: manifestRange.upperBound))
            try malformed.write(to: malformedURL)

            #expect(throws: RecoveryKitError.malformedMetadata) {
                _ = try RecoveryKitReader().recover(
                    from: malformedURL,
                    using: code
                )
            }
        }
    }

    @Test("recovery-code parsing is canonical and length-bound")
    func recoveryCodeParsing() {
        #expect(throws: RecoveryKitError.invalidRecoveryCode) {
            _ = try RecoveryCode(encoded: "not-a-recovery-code")
        }
        #expect(throws: RecoveryKitError.invalidRecoveryCode) {
            _ = try RecoveryCode(rawBytes: Data(repeating: 0, count: 31))
        }
        #expect(throws: RecoveryKitError.invalidRecoveryCode) {
            _ = try RecoveryCode(encoded: String(repeating: "é", count: 43))
        }
    }

    private func deterministicWriter(
        limits: RecoveryKitLimits = .default
    ) -> RecoveryKitWriter {
        RecoveryKitWriter(
            limits: limits,
            randomGenerator: SequenceKeyGenerator(values: [
                Data(repeating: 0x11, count: 32),
                Data(repeating: 0x22, count: 32),
            ])
        )
    }

    private func databaseBytes(count: Int) -> Data {
        var data = Data("SQLite format 3\u{0}".utf8)
        if data.count < count {
            data.append(Data(repeating: 0x5A, count: count - data.count))
        }
        return data
    }

    private func withTemporaryDirectory<Result>(
        _ body: (URL) throws -> Result
    ) throws -> Result {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "ProjectControl-RecoveryKit-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(UInt32(0)) {
            ($0 << 8) | UInt32($1)
        }
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
}

private final class SequenceKeyGenerator:
    EncryptionKeyGenerating,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var values: [Data]

    init(values: [Data]) {
        self.values = values
    }

    func generateKey(byteCount: Int) throws -> Data {
        try lock.withLock {
            guard !values.isEmpty else {
                throw RecoveryKitError.cryptographicFailure
            }
            let value = values.removeFirst()
            guard value.count == byteCount else {
                throw RecoveryKitError.cryptographicFailure
            }
            return value
        }
    }
}
