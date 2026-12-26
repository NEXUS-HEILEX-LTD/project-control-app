import CryptoKit
import Darwin
import Foundation

/// A stable identifier shared by the database activation and the recovery-key
/// entries that protect its new and predecessor encryption keys.
public struct RecoveryDatabaseActivationID: Equatable, Hashable, Sendable {
    public let uuid: UUID

    public init(_ uuid: UUID = UUID()) {
        self.uuid = uuid
    }

    /// Canonical form accepted by `KeychainEncryptionKeyStore` recovery items.
    public var encoded: String {
        uuid.uuidString.lowercased()
    }
}

/// All paths involved in one recovery activation. The staged and active files
/// must be regular, non-symbolic-link files in the same directory. Archive and
/// journal destinations are derived by the core and are never overwritten.
public struct RecoveryDatabaseActivationPlan: Equatable, Sendable {
    public let transactionID: RecoveryDatabaseActivationID
    public let activeDatabaseURL: URL
    public let stagedDatabaseURL: URL
    public let predecessorArchiveURL: URL
    public let journalURL: URL

    fileprivate init(
        transactionID: RecoveryDatabaseActivationID,
        activeDatabaseURL: URL,
        stagedDatabaseURL: URL,
        predecessorArchiveURL: URL,
        journalURL: URL
    ) {
        self.transactionID = transactionID
        self.activeDatabaseURL = activeDatabaseURL
        self.stagedDatabaseURL = stagedDatabaseURL
        self.predecessorArchiveURL = predecessorArchiveURL
        self.journalURL = journalURL
    }
}

public struct RecoveryDatabaseActivationResult: Equatable, Sendable {
    public let transactionID: RecoveryDatabaseActivationID
    public let activeDatabaseURL: URL
    public let predecessorArchiveURL: URL
    public let resumedAfterInterruption: Bool

    public init(
        transactionID: RecoveryDatabaseActivationID,
        activeDatabaseURL: URL,
        predecessorArchiveURL: URL,
        resumedAfterInterruption: Bool
    ) {
        self.transactionID = transactionID
        self.activeDatabaseURL = activeDatabaseURL
        self.predecessorArchiveURL = predecessorArchiveURL
        self.resumedAfterInterruption = resumedAfterInterruption
    }
}

public enum RecoveryDatabaseActivationError: Error, Equatable, Sendable {
    case invalidLimits
    case invalidFileURL
    case invalidFileName
    case pathsMustShareDirectory
    case activeDatabaseNotFound
    case stagedDatabaseNotFound
    case symbolicLinkRejected
    case nonRegularFileRejected
    case databaseTooLarge(maximumBytes: Int)
    case databaseChangedDuringInspection
    case activeAndStagedAreSameFile
    case replacementIsNotDistinct
    case sqliteSidecarPresent
    case activationAlreadyInProgress
    case malformedActivationJournal
    case unsupportedActivationJournalVersion(UInt16)
    case predecessorArchiveAlreadyExists
    case predecessorUnavailable
    case inconsistentActivationState
    case atomicSwapUnsupported
    case ioFailure
}

extension RecoveryDatabaseActivationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidLimits:
            "The recovery activation size limit is invalid."
        case .invalidFileURL:
            "A recovery activation path is not a valid file URL."
        case .invalidFileName:
            "A recovery activation file name is invalid or too long."
        case .pathsMustShareDirectory:
            "The active and staged databases must be on the same directory and filesystem."
        case .activeDatabaseNotFound:
            "The active database no longer exists."
        case .stagedDatabaseNotFound:
            "The staged recovery database no longer exists."
        case .symbolicLinkRejected:
            "Symbolic links are not accepted during recovery activation."
        case .nonRegularFileRejected:
            "Recovery activation accepts regular database files only."
        case let .databaseTooLarge(maximumBytes):
            "A recovery database exceeds the \(maximumBytes)-byte activation limit."
        case .databaseChangedDuringInspection:
            "A recovery database changed while it was being authenticated."
        case .activeAndStagedAreSameFile:
            "The active and staged database paths refer to the same file."
        case .replacementIsNotDistinct:
            "The staged database is byte-for-byte identical to the active database."
        case .sqliteSidecarPresent:
            "Close the database and checkpoint SQLite WAL state before recovery activation."
        case .activationAlreadyInProgress:
            "An interrupted recovery activation must be resumed before starting another one."
        case .malformedActivationJournal:
            "The recovery activation journal is malformed or non-canonical."
        case let .unsupportedActivationJournalVersion(version):
            "Recovery activation journal version \(version) is not supported."
        case .predecessorArchiveAlreadyExists:
            "The predecessor archive destination already exists."
        case .predecessorUnavailable:
            "The predecessor database is unavailable; activation stopped without rewriting the active database."
        case .inconsistentActivationState:
            "Recovery activation files do not match any safe pre-swap or post-swap state."
        case .atomicSwapUnsupported:
            "This filesystem does not support atomic database exchange."
        case .ioFailure:
            "A recovery database file operation failed."
        }
    }
}

/// Durable checkpoints used by focused crash-simulation tests. Throwing from
/// the internal checkpoint hook deliberately leaves the on-disk transaction
/// untouched, exactly as a process termination would.
public enum RecoveryDatabaseActivationCheckpoint: Equatable, Sendable {
    case journalPublished
    case predecessorArchived
    case beforeAtomicSwap
    case afterAtomicSwap
    case afterStagedCleanup
    case afterJournalCleanup
}

/// Crash-consistent activation for an already validated SQLite database.
///
/// The predecessor is hard-linked to a unique, non-overwriting archive and
/// made durable before the active and staged names are exchanged with the
/// macOS `RENAME_SWAP` primitive. Consequently, every observable state has an
/// active database containing either all old bytes or all new bytes; no state
/// has an absent or partially copied active file. A deterministic journal lets
/// the next launch complete either the swap or its cleanup.
///
/// Callers must close all SQLite handles first. WAL/SHM sidecars are rejected
/// because replacing only the main file while a WAL is live is not a valid
/// SQLite state transition.
public struct RecoveryDatabaseActivator: Sendable {
    public static let defaultMaximumDatabaseBytes = 512 * 1_024 * 1_024

    private let maximumDatabaseBytes: Int

    public init(
        maximumDatabaseBytes: Int = Self.defaultMaximumDatabaseBytes
    ) {
        self.maximumDatabaseBytes = maximumDatabaseBytes
    }

    /// Derives bounded, unique archive and deterministic journal paths without
    /// touching the filesystem. This lets the caller persist role-scoped keys
    /// under `transactionID.encoded` before activation begins.
    public func makePlan(
        stagedDatabaseURL: URL,
        replacing activeDatabaseURL: URL,
        transactionID: RecoveryDatabaseActivationID = .init()
    ) throws -> RecoveryDatabaseActivationPlan {
        guard maximumDatabaseBytes > 0 else {
            throw RecoveryDatabaseActivationError.invalidLimits
        }
        let active = try RecoveryActivationPath.canonicalize(
            activeDatabaseURL
        )
        let staged = try RecoveryActivationPath.canonicalize(
            stagedDatabaseURL
        )
        guard active.directoryURL == staged.directoryURL else {
            throw RecoveryDatabaseActivationError.pathsMustShareDirectory
        }
        guard active.name != staged.name else {
            throw RecoveryDatabaseActivationError.activeAndStagedAreSameFile
        }

        let archiveName = RecoveryActivationFormat.archiveName(
            transactionID: transactionID
        )
        let journalName = RecoveryActivationFormat.journalName(
            activeDatabaseName: active.name
        )
        try RecoveryActivationPath.validateFileName(archiveName)
        try RecoveryActivationPath.validateFileName(journalName)
        guard staged.name != archiveName,
              staged.name != journalName,
              active.name != archiveName,
              active.name != journalName
        else {
            throw RecoveryDatabaseActivationError.invalidFileName
        }

        return RecoveryDatabaseActivationPlan(
            transactionID: transactionID,
            activeDatabaseURL: active.fileURL,
            stagedDatabaseURL: staged.fileURL,
            predecessorArchiveURL: active.directoryURL
                .appendingPathComponent(archiveName, isDirectory: false),
            journalURL: active.directoryURL
                .appendingPathComponent(journalName, isDirectory: false)
        )
    }

    @discardableResult
    public func activate(
        _ plan: RecoveryDatabaseActivationPlan
    ) throws -> RecoveryDatabaseActivationResult {
        try activate(plan, checkpoint: { _ in })
    }

    @discardableResult
    public func activate(
        stagedDatabaseURL: URL,
        replacing activeDatabaseURL: URL,
        transactionID: RecoveryDatabaseActivationID = .init()
    ) throws -> RecoveryDatabaseActivationResult {
        let plan = try makePlan(
            stagedDatabaseURL: stagedDatabaseURL,
            replacing: activeDatabaseURL,
            transactionID: transactionID
        )
        return try activate(plan)
    }

    /// Completes the one interrupted activation associated with `databaseURL`.
    /// Returns `nil` when no durable activation journal exists.
    @discardableResult
    public func recoverInterruptedActivation(
        replacing databaseURL: URL
    ) throws -> RecoveryDatabaseActivationResult? {
        try recoverInterruptedActivation(
            replacing: databaseURL,
            checkpoint: { _ in }
        )
    }

    // Internal solely so crash tests can terminate at durable boundaries.
    @discardableResult
    func activate(
        _ plan: RecoveryDatabaseActivationPlan,
        checkpoint: (RecoveryDatabaseActivationCheckpoint) throws -> Void
    ) throws -> RecoveryDatabaseActivationResult {
        let verifiedPlan = try makePlan(
            stagedDatabaseURL: plan.stagedDatabaseURL,
            replacing: plan.activeDatabaseURL,
            transactionID: plan.transactionID
        )
        guard verifiedPlan == plan else {
            throw RecoveryDatabaseActivationError.invalidFileURL
        }

        let context = RecoveryActivationContext(
            plan: plan,
            maximumDatabaseBytes: maximumDatabaseBytes
        )
        defer { context.close() }

        guard try !context.entryExists(name: context.journalName) else {
            throw RecoveryDatabaseActivationError.activationAlreadyInProgress
        }
        guard try !context.entryExists(name: context.archiveName) else {
            throw RecoveryDatabaseActivationError
                .predecessorArchiveAlreadyExists
        }
        try context.rejectSQLiteSidecars()
        let active = try context.inspectRequired(
            name: context.activeName,
            missingError: .activeDatabaseNotFound
        )
        let staged = try context.inspectRequired(
            name: context.stagedName,
            missingError: .stagedDatabaseNotFound
        )
        guard active.identity != staged.identity else {
            throw RecoveryDatabaseActivationError.activeAndStagedAreSameFile
        }
        guard active.digest != staged.digest else {
            throw RecoveryDatabaseActivationError.replacementIsNotDistinct
        }

        try context.makePrivateAndDurable(name: context.stagedName)
        let journal = RecoveryActivationJournal(
            transactionID: plan.transactionID,
            activeName: context.activeName,
            stagedName: context.stagedName,
            archiveName: context.archiveName,
            predecessorDigest: active.digest,
            replacementDigest: staged.digest
        )
        try context.publishJournal(journal)
        try checkpoint(.journalPublished)

        return try resume(
            journal: journal,
            context: context,
            resumedAfterInterruption: false,
            checkpoint: checkpoint
        )
    }

    @discardableResult
    func recoverInterruptedActivation(
        replacing databaseURL: URL,
        checkpoint: (RecoveryDatabaseActivationCheckpoint) throws -> Void
    ) throws -> RecoveryDatabaseActivationResult? {
        guard maximumDatabaseBytes > 0 else {
            throw RecoveryDatabaseActivationError.invalidLimits
        }
        let active = try RecoveryActivationPath.canonicalize(databaseURL)
        let journalName = RecoveryActivationFormat.journalName(
            activeDatabaseName: active.name
        )
        let provisional = RecoveryActivationContext(
            directoryURL: active.directoryURL,
            activeName: active.name,
            stagedName: nil,
            archiveName: nil,
            journalName: journalName,
            maximumDatabaseBytes: maximumDatabaseBytes
        )
        defer { provisional.close() }
        guard try provisional.entryExists(name: journalName) else {
            return nil
        }

        let journal = try provisional.readJournal()
        guard journal.activeName == active.name,
              journal.archiveName == RecoveryActivationFormat.archiveName(
                transactionID: journal.transactionID
              )
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        let plan = try makePlan(
            stagedDatabaseURL: active.directoryURL.appendingPathComponent(
                journal.stagedName,
                isDirectory: false
            ),
            replacing: active.fileURL,
            transactionID: journal.transactionID
        )
        guard plan.predecessorArchiveURL.lastPathComponent
                == journal.archiveName,
              plan.journalURL.lastPathComponent == journalName
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }

        let context = RecoveryActivationContext(
            plan: plan,
            maximumDatabaseBytes: maximumDatabaseBytes
        )
        defer { context.close() }
        // Re-read through the final directory descriptor so the journal cannot
        // be switched between discovery and recovery.
        guard try context.readJournal() == journal else {
            throw RecoveryDatabaseActivationError.databaseChangedDuringInspection
        }
        return try resume(
            journal: journal,
            context: context,
            resumedAfterInterruption: true,
            checkpoint: checkpoint
        )
    }

    private func resume(
        journal: RecoveryActivationJournal,
        context: RecoveryActivationContext,
        resumedAfterInterruption: Bool,
        checkpoint: (RecoveryDatabaseActivationCheckpoint) throws -> Void
    ) throws -> RecoveryDatabaseActivationResult {
        try context.rejectSQLiteSidecars()
        var active = try context.inspectRequired(
            name: context.activeName,
            missingError: .activeDatabaseNotFound
        )
        var staged = try context.inspectOptional(name: context.stagedName)
        var archive = try context.inspectOptional(name: context.archiveName)

        let isBeforeSwap = active.digest == journal.predecessorDigest
            && staged?.digest == journal.replacementDigest
        let isAfterSwap = active.digest == journal.replacementDigest
            && staged?.digest == journal.predecessorDigest
        let isAfterCleanup = active.digest == journal.replacementDigest
            && staged == nil

        guard isBeforeSwap || isAfterSwap || isAfterCleanup else {
            if archive == nil,
               active.digest == journal.replacementDigest,
               staged == nil {
                throw RecoveryDatabaseActivationError.predecessorUnavailable
            }
            throw RecoveryDatabaseActivationError.inconsistentActivationState
        }

        if archive == nil {
            if isBeforeSwap {
                try context.createArchive(from: context.activeName)
            } else if isAfterSwap, staged != nil {
                try context.createArchive(from: context.stagedName)
            } else {
                throw RecoveryDatabaseActivationError.predecessorUnavailable
            }
            archive = try context.inspectRequired(
                name: context.archiveName,
                missingError: .predecessorUnavailable
            )
            try checkpoint(.predecessorArchived)
        }
        guard archive?.digest == journal.predecessorDigest else {
            throw RecoveryDatabaseActivationError.inconsistentActivationState
        }

        if isBeforeSwap {
            // The archive must be a hard link to the still-active predecessor
            // before the only operation that changes the active name.
            guard archive?.identity == active.identity else {
                throw RecoveryDatabaseActivationError.inconsistentActivationState
            }
            try checkpoint(.beforeAtomicSwap)
            try context.atomicSwapActiveAndStaged()
            try context.synchronizeAfterSwap()
            try checkpoint(.afterAtomicSwap)
            active = try context.inspectRequired(
                name: context.activeName,
                missingError: .activeDatabaseNotFound
            )
            staged = try context.inspectRequired(
                name: context.stagedName,
                missingError: .predecessorUnavailable
            )
            guard active.digest == journal.replacementDigest,
                  staged?.digest == journal.predecessorDigest
            else {
                throw RecoveryDatabaseActivationError.inconsistentActivationState
            }
        }

        if staged != nil {
            guard active.digest == journal.replacementDigest,
                  staged?.digest == journal.predecessorDigest
            else {
                throw RecoveryDatabaseActivationError.inconsistentActivationState
            }
            try context.removeEntry(name: context.stagedName)
            try context.synchronizeDirectory()
            try checkpoint(.afterStagedCleanup)
        }

        let installed = try context.inspectRequired(
            name: context.activeName,
            missingError: .activeDatabaseNotFound
        )
        let preserved = try context.inspectRequired(
            name: context.archiveName,
            missingError: .predecessorUnavailable
        )
        guard installed.digest == journal.replacementDigest,
              preserved.digest == journal.predecessorDigest
        else {
            throw RecoveryDatabaseActivationError.inconsistentActivationState
        }
        try context.removeEntry(name: context.journalName)
        try context.synchronizeDirectory()
        try checkpoint(.afterJournalCleanup)

        return RecoveryDatabaseActivationResult(
            transactionID: journal.transactionID,
            activeDatabaseURL: context.directoryURL.appendingPathComponent(
                context.activeName,
                isDirectory: false
            ),
            predecessorArchiveURL: context.directoryURL.appendingPathComponent(
                context.archiveName,
                isDirectory: false
            ),
            resumedAfterInterruption: resumedAfterInterruption
        )
    }
}

private enum RecoveryActivationFormat {
    static let magic = Data("PCTRLAC1".utf8)
    static let version: UInt16 = 1
    static let digestByteCount = 32
    static let uuidByteCount = 36
    static let maximumJournalBytes = 1_024
    static let maximumDatabaseNameBytes = 240

    static func archiveName(
        transactionID: RecoveryDatabaseActivationID
    ) -> String {
        "project-control-pre-recovery-\(transactionID.encoded).sqlite"
    }

    static func journalName(activeDatabaseName: String) -> String {
        let digest = SHA256.hash(data: Data(activeDatabaseName.utf8))
        let hexadecimal = digest.map { String(format: "%02x", $0) }.joined()
        return ".project-control-recovery-activation-\(hexadecimal).txn"
    }
}

private struct RecoveryActivationPath {
    let directoryURL: URL
    let name: String

    var fileURL: URL {
        directoryURL.appendingPathComponent(name, isDirectory: false)
    }

    static func canonicalize(_ fileURL: URL) throws -> Self {
        guard fileURL.isFileURL, !fileURL.path.isEmpty else {
            throw RecoveryDatabaseActivationError.invalidFileURL
        }
        let standardized = fileURL.standardizedFileURL
        let name = standardized.lastPathComponent
        try validateFileName(name)
        let directory = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard !directory.path.isEmpty else {
            throw RecoveryDatabaseActivationError.invalidFileURL
        }
        return Self(directoryURL: directory, name: name)
    }

    static func validateFileName(_ name: String) throws {
        let bytes = name.utf8
        guard !name.isEmpty,
              name != ".",
              name != "..",
              bytes.count <= RecoveryActivationFormat.maximumDatabaseNameBytes,
              !bytes.contains(0),
              !name.contains("/")
        else {
            throw RecoveryDatabaseActivationError.invalidFileName
        }
    }
}

private struct RecoveryActivationFileSnapshot: Equatable {
    struct Identity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    let identity: Identity
    let digest: Data
}

private struct RecoveryActivationJournal: Equatable {
    let transactionID: RecoveryDatabaseActivationID
    let activeName: String
    let stagedName: String
    let archiveName: String
    let predecessorDigest: Data
    let replacementDigest: Data

    func encoded() throws -> Data {
        let id = Data(transactionID.encoded.utf8)
        let active = Data(activeName.utf8)
        let staged = Data(stagedName.utf8)
        let archive = Data(archiveName.utf8)
        guard id.count == RecoveryActivationFormat.uuidByteCount,
              predecessorDigest.count == RecoveryActivationFormat.digestByteCount,
              replacementDigest.count == RecoveryActivationFormat.digestByteCount,
              active.count <= Int(UInt16.max),
              staged.count <= Int(UInt16.max),
              archive.count <= Int(UInt16.max)
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }

        var result = Data()
        result.append(RecoveryActivationFormat.magic)
        RecoveryActivationBinary.append(
            RecoveryActivationFormat.version,
            to: &result
        )
        result.append(id)
        RecoveryActivationBinary.append(UInt16(active.count), to: &result)
        RecoveryActivationBinary.append(UInt16(staged.count), to: &result)
        RecoveryActivationBinary.append(UInt16(archive.count), to: &result)
        result.append(predecessorDigest)
        result.append(replacementDigest)
        result.append(active)
        result.append(staged)
        result.append(archive)
        guard result.count <= RecoveryActivationFormat.maximumJournalBytes else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        return result
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= RecoveryActivationFormat.maximumJournalBytes else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        var cursor = RecoveryActivationBinary.Cursor(data: data)
        guard try cursor.read(count: RecoveryActivationFormat.magic.count)
                == RecoveryActivationFormat.magic
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        let version = try cursor.readUInt16()
        guard version == RecoveryActivationFormat.version else {
            throw RecoveryDatabaseActivationError
                .unsupportedActivationJournalVersion(version)
        }
        let idData = try cursor.read(
            count: RecoveryActivationFormat.uuidByteCount
        )
        let activeCount = Int(try cursor.readUInt16())
        let stagedCount = Int(try cursor.readUInt16())
        let archiveCount = Int(try cursor.readUInt16())
        let predecessorDigest = try cursor.read(
            count: RecoveryActivationFormat.digestByteCount
        )
        let replacementDigest = try cursor.read(
            count: RecoveryActivationFormat.digestByteCount
        )
        let activeData = try cursor.read(count: activeCount)
        let stagedData = try cursor.read(count: stagedCount)
        let archiveData = try cursor.read(count: archiveCount)
        guard cursor.isAtEnd,
              let idString = String(data: idData, encoding: .utf8),
              let uuid = UUID(uuidString: idString),
              uuid.uuidString.lowercased() == idString,
              let activeName = String(data: activeData, encoding: .utf8),
              let stagedName = String(data: stagedData, encoding: .utf8),
              let archiveName = String(data: archiveData, encoding: .utf8)
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        try RecoveryActivationPath.validateFileName(activeName)
        try RecoveryActivationPath.validateFileName(stagedName)
        try RecoveryActivationPath.validateFileName(archiveName)

        let journal = Self(
            transactionID: RecoveryDatabaseActivationID(uuid),
            activeName: activeName,
            stagedName: stagedName,
            archiveName: archiveName,
            predecessorDigest: predecessorDigest,
            replacementDigest: replacementDigest
        )
        guard try journal.encoded() == data else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }
        return journal
    }
}

private enum RecoveryActivationBinary {
    static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    struct Cursor {
        let data: Data
        var offset = 0

        var isAtEnd: Bool { offset == data.count }

        mutating func read(count: Int) throws -> Data {
            guard count >= 0,
                  offset <= data.count,
                  count <= data.count - offset
            else {
                throw RecoveryDatabaseActivationError
                    .malformedActivationJournal
            }
            let start = data.index(data.startIndex, offsetBy: offset)
            let end = data.index(start, offsetBy: count)
            offset += count
            return Data(data[start..<end])
        }

        mutating func readUInt16() throws -> UInt16 {
            let bytes = try read(count: 2)
            return bytes.reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
        }
    }
}

private final class RecoveryActivationContext {
    let directoryURL: URL
    let activeName: String
    let stagedName: String
    let archiveName: String
    let journalName: String
    private let maximumDatabaseBytes: Int
    private let directoryDescriptor: Int32
    private var isClosed = false

    convenience init(
        plan: RecoveryDatabaseActivationPlan,
        maximumDatabaseBytes: Int
    ) {
        self.init(
            directoryURL: plan.activeDatabaseURL.deletingLastPathComponent(),
            activeName: plan.activeDatabaseURL.lastPathComponent,
            stagedName: plan.stagedDatabaseURL.lastPathComponent,
            archiveName: plan.predecessorArchiveURL.lastPathComponent,
            journalName: plan.journalURL.lastPathComponent,
            maximumDatabaseBytes: maximumDatabaseBytes
        )
    }

    init(
        directoryURL: URL,
        activeName: String,
        stagedName: String?,
        archiveName: String?,
        journalName: String,
        maximumDatabaseBytes: Int
    ) {
        self.directoryURL = directoryURL
        self.activeName = activeName
        self.stagedName = stagedName ?? ""
        self.archiveName = archiveName ?? ""
        self.journalName = journalName
        self.maximumDatabaseBytes = maximumDatabaseBytes
        directoryDescriptor = Darwin.open(
            directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        )
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if directoryDescriptor >= 0 {
            _ = Darwin.close(directoryDescriptor)
        }
    }

    private func requireDirectoryDescriptor() throws -> Int32 {
        guard directoryDescriptor >= 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        return directoryDescriptor
    }

    func entryExists(name: String) throws -> Bool {
        let descriptor = try requireDirectoryDescriptor()
        var information = stat()
        if Darwin.fstatat(
            descriptor,
            name,
            &information,
            AT_SYMLINK_NOFOLLOW
        ) == 0 {
            if (information.st_mode & S_IFMT) == S_IFLNK {
                throw RecoveryDatabaseActivationError.symbolicLinkRejected
            }
            return true
        }
        if errno == ENOENT { return false }
        throw RecoveryDatabaseActivationError.ioFailure
    }

    func rejectSQLiteSidecars() throws {
        for databaseName in [activeName, stagedName] where !databaseName.isEmpty {
            // A rollback journal belongs to its main file: swapping or
            // archiving the main file without it would pair a hot journal
            // with a different database, which SQLite would replay into it.
            for suffix in ["-wal", "-shm", "-journal"] {
                let sidecarName = databaseName + suffix
                guard sidecarName.utf8.count <= Int(NAME_MAX) else {
                    throw RecoveryDatabaseActivationError.invalidFileName
                }
                if try entryExists(name: sidecarName) {
                    throw RecoveryDatabaseActivationError.sqliteSidecarPresent
                }
            }
        }
    }

    func inspectRequired(
        name: String,
        missingError: RecoveryDatabaseActivationError
    ) throws -> RecoveryActivationFileSnapshot {
        guard let result = try inspectOptional(name: name) else {
            throw missingError
        }
        return result
    }

    func inspectOptional(
        name: String
    ) throws -> RecoveryActivationFileSnapshot? {
        let directory = try requireDirectoryDescriptor()
        let descriptor = Darwin.openat(
            directory,
            name,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP {
                throw RecoveryDatabaseActivationError.symbolicLinkRejected
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
        defer { _ = Darwin.close(descriptor) }

        var initial = stat()
        guard Darwin.fstat(descriptor, &initial) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        guard (initial.st_mode & S_IFMT) == S_IFREG else {
            throw RecoveryDatabaseActivationError.nonRegularFileRejected
        }
        guard initial.st_size >= 0,
              UInt64(initial.st_size) <= UInt64(maximumDatabaseBytes)
        else {
            throw RecoveryDatabaseActivationError.databaseTooLarge(
                maximumBytes: maximumDatabaseBytes
            )
        }

        var hasher = SHA256()
        var totalBytes = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw RecoveryDatabaseActivationError.ioFailure
            }
            if count == 0 { break }
            totalBytes += count
            guard totalBytes <= maximumDatabaseBytes else {
                throw RecoveryDatabaseActivationError.databaseTooLarge(
                    maximumBytes: maximumDatabaseBytes
                )
            }
            hasher.update(data: Data(buffer.prefix(count)))
        }

        var final = stat()
        guard Darwin.fstat(descriptor, &final) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        guard initial.st_dev == final.st_dev,
              initial.st_ino == final.st_ino,
              initial.st_size == final.st_size,
              initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
              initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec,
              totalBytes == Int(final.st_size)
        else {
            throw RecoveryDatabaseActivationError
                .databaseChangedDuringInspection
        }

        return RecoveryActivationFileSnapshot(
            identity: .init(
                device: UInt64(initial.st_dev),
                inode: UInt64(initial.st_ino)
            ),
            digest: Data(hasher.finalize())
        )
    }

    func makePrivateAndDurable(name: String) throws {
        let directory = try requireDirectoryDescriptor()
        let descriptor = Darwin.openat(
            directory,
            name,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard descriptor >= 0 else {
            if errno == ELOOP {
                throw RecoveryDatabaseActivationError.symbolicLinkRejected
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
        defer { _ = Darwin.close(descriptor) }
        guard Darwin.fchmod(descriptor, mode_t(S_IRUSR | S_IWUSR)) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        try Self.synchronizeFile(descriptor)
    }

    func publishJournal(_ journal: RecoveryActivationJournal) throws {
        let directory = try requireDirectoryDescriptor()
        let data = try journal.encoded()
        let temporaryName = ".\(journalName).\(UUID().uuidString).tmp"
        try RecoveryActivationPath.validateFileName(temporaryName)
        let descriptor = Darwin.openat(
            directory,
            temporaryName,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        var needsRemoval = true
        defer {
            _ = Darwin.close(descriptor)
            if needsRemoval {
                _ = Darwin.unlinkat(directory, temporaryName, 0)
            }
        }

        try Self.writeAll(data, descriptor: descriptor)
        try Self.synchronizeFile(descriptor)
        guard Darwin.linkat(
            directory,
            temporaryName,
            directory,
            journalName,
            0
        ) == 0 else {
            if errno == EEXIST {
                throw RecoveryDatabaseActivationError
                    .activationAlreadyInProgress
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
        guard Darwin.unlinkat(directory, temporaryName, 0) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        needsRemoval = false
        try synchronizeDirectory()
    }

    func readJournal() throws -> RecoveryActivationJournal {
        let data = try readSmallRegularFile(
            name: journalName,
            maximumBytes: RecoveryActivationFormat.maximumJournalBytes
        )
        return try RecoveryActivationJournal.decode(data)
    }

    func createArchive(from sourceName: String) throws {
        let directory = try requireDirectoryDescriptor()
        guard Darwin.linkat(
            directory,
            sourceName,
            directory,
            archiveName,
            0
        ) == 0 else {
            if errno == EEXIST {
                throw RecoveryDatabaseActivationError
                    .predecessorArchiveAlreadyExists
            }
            if errno == ELOOP {
                throw RecoveryDatabaseActivationError.symbolicLinkRejected
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
        let archiveDescriptor = Darwin.openat(
            directory,
            archiveName,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard archiveDescriptor >= 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        defer { _ = Darwin.close(archiveDescriptor) }
        guard Darwin.fchmod(
            archiveDescriptor,
            mode_t(S_IRUSR | S_IWUSR)
        ) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        try Self.synchronizeFile(archiveDescriptor)
        try synchronizeDirectory()
    }

    func atomicSwapActiveAndStaged() throws {
        let directory = try requireDirectoryDescriptor()
        guard Darwin.renameatx_np(
            directory,
            activeName,
            directory,
            stagedName,
            UInt32(RENAME_SWAP)
        ) == 0 else {
            if errno == ENOTSUP || errno == EINVAL || errno == EXDEV {
                throw RecoveryDatabaseActivationError.atomicSwapUnsupported
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
    }

    func synchronizeAfterSwap() throws {
        let directory = try requireDirectoryDescriptor()
        let activeDescriptor = Darwin.openat(
            directory,
            activeName,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard activeDescriptor >= 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        defer { _ = Darwin.close(activeDescriptor) }
        try Self.synchronizeFile(activeDescriptor)
        try synchronizeDirectory()
    }

    func removeEntry(name: String) throws {
        let directory = try requireDirectoryDescriptor()
        guard Darwin.unlinkat(directory, name, 0) == 0 else {
            if errno == ENOENT { return }
            throw RecoveryDatabaseActivationError.ioFailure
        }
    }

    func synchronizeDirectory() throws {
        let descriptor = try requireDirectoryDescriptor()
        guard Darwin.fsync(descriptor) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
    }

    private func readSmallRegularFile(
        name: String,
        maximumBytes: Int
    ) throws -> Data {
        let directory = try requireDirectoryDescriptor()
        let descriptor = Darwin.openat(
            directory,
            name,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW
        )
        guard descriptor >= 0 else {
            if errno == ELOOP {
                throw RecoveryDatabaseActivationError.symbolicLinkRejected
            }
            throw RecoveryDatabaseActivationError.ioFailure
        }
        defer { _ = Darwin.close(descriptor) }

        var information = stat()
        guard Darwin.fstat(descriptor, &information) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        guard (information.st_mode & S_IFMT) == S_IFREG else {
            throw RecoveryDatabaseActivationError.nonRegularFileRejected
        }
        guard information.st_size >= 0,
              UInt64(information.st_size) <= UInt64(maximumBytes)
        else {
            throw RecoveryDatabaseActivationError.malformedActivationJournal
        }

        var result = Data()
        result.reserveCapacity(Int(information.st_size))
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw RecoveryDatabaseActivationError.ioFailure
            }
            if count == 0 { break }
            guard result.count + count <= maximumBytes else {
                throw RecoveryDatabaseActivationError
                    .malformedActivationJournal
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        guard result.count == Int(information.st_size) else {
            throw RecoveryDatabaseActivationError
                .databaseChangedDuringInspection
        }
        return result
    }

    private static func writeAll(
        _ data: Data,
        descriptor: Int32
    ) throws {
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    bytes.count - offset
                )
                if count < 0 {
                    if errno == EINTR { continue }
                    throw RecoveryDatabaseActivationError.ioFailure
                }
                guard count > 0 else {
                    throw RecoveryDatabaseActivationError.ioFailure
                }
                offset += count
            }
        }
    }

    /// `F_FULLFSYNC` asks macOS to flush through volatile device caches. Some
    /// filesystems do not implement it, in which case regular `fsync` retains
    /// the process-crash ordering guarantee used by the state machine.
    private static func synchronizeFile(_ descriptor: Int32) throws {
        if Darwin.fcntl(descriptor, F_FULLFSYNC) == 0 {
            return
        }
        guard errno == ENOTSUP || errno == EINVAL else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
        guard Darwin.fsync(descriptor) == 0 else {
            throw RecoveryDatabaseActivationError.ioFailure
        }
    }
}
