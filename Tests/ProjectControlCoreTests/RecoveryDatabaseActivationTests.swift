import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Crash-consistent recovery database activation")
struct RecoveryDatabaseActivationTests {
    private let transactionID = RecoveryDatabaseActivationID(
        UUID(uuidString: "35F5660D-D81C-4A7D-A8B6-D878122C82E6")!
    )

    @Test("atomic activation installs all new bytes and preserves all old bytes")
    func activationCompletes() throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let plan = try activator.makePlan(
                stagedDatabaseURL: fixture.staged,
                replacing: fixture.active,
                transactionID: transactionID
            )

            let result = try activator.activate(plan)

            #expect(result.transactionID == transactionID)
            #expect(result.activeDatabaseURL == fixture.active)
            #expect(result.predecessorArchiveURL == plan.predecessorArchiveURL)
            #expect(!result.resumedAfterInterruption)
            #expect(try Data(contentsOf: fixture.active) == fixture.newBytes)
            #expect(
                try Data(contentsOf: plan.predecessorArchiveURL)
                    == fixture.oldBytes
            )
            #expect(try permissions(of: fixture.active) == 0o600)
            #expect(
                try permissions(of: plan.predecessorArchiveURL) == 0o600
            )
            #expect(!exists(fixture.staged))
            #expect(!exists(plan.journalURL))
        }
    }

    @Test(
        "every durable crash state has an active database and resumes deterministically",
        arguments: CrashCase.allCases
    )
    func resumesEveryCrashState(crashCase: CrashCase) throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let plan = try activator.makePlan(
                stagedDatabaseURL: fixture.staged,
                replacing: fixture.active,
                transactionID: transactionID
            )

            #expect(throws: SimulatedCrash.self) {
                _ = try activator.activate(plan) { checkpoint in
                    if checkpoint == crashCase.checkpoint {
                        throw SimulatedCrash()
                    }
                }
            }

            // This is the central invariant: even at the interruption boundary
            // the active name resolves to one complete version, never absence
            // or a copied prefix.
            #expect(exists(fixture.active))
            let interruptedActive = try Data(contentsOf: fixture.active)
            #expect(
                interruptedActive
                    == (crashCase.swapHasOccurred
                        ? fixture.newBytes
                        : fixture.oldBytes)
            )
            #expect(exists(plan.journalURL))
            if crashCase.archiveHasBeenCreated {
                #expect(
                    try Data(contentsOf: plan.predecessorArchiveURL)
                        == fixture.oldBytes
                )
            } else {
                #expect(!exists(plan.predecessorArchiveURL))
            }
            #expect(exists(fixture.staged) == !crashCase.cleanupHasOccurred)

            let recovered = try activator.recoverInterruptedActivation(
                replacing: fixture.active
            )
            let result = try #require(recovered)

            #expect(result.resumedAfterInterruption)
            #expect(result.transactionID == transactionID)
            #expect(try Data(contentsOf: fixture.active) == fixture.newBytes)
            #expect(
                try Data(contentsOf: plan.predecessorArchiveURL)
                    == fixture.oldBytes
            )
            #expect(!exists(fixture.staged))
            #expect(!exists(plan.journalURL))
            #expect(
                try activator.recoverInterruptedActivation(
                    replacing: fixture.active
                ) == nil
            )
        }
    }

    @Test("ordinary same-key backup restore uses the same atomic primitive")
    func activatesValidatedSameKeySQLiteStore() throws {
        try withTemporaryDirectory { directory in
            let activeURL = directory.appendingPathComponent("active.sqlite")
            let stagedURL = directory.appendingPathComponent("validated.sqlite")
            let key = Data(repeating: 0x5D, count: 32)
            let cipher = try AESGCMCipher(keyData: key)
            let oldState = DurableApplicationState(
                approvedRootPaths: ["/old/portfolio"]
            )
            let newState = DurableApplicationState(
                approvedRootPaths: ["/restored/portfolio"]
            )

            do {
                let store = try ProjectControlStore(
                    fileURL: activeURL,
                    cipher: cipher
                )
                try store.saveApplicationState(oldState)
            }
            do {
                let store = try ProjectControlStore(
                    fileURL: stagedURL,
                    cipher: cipher
                )
                try store.saveApplicationState(newState)
            }

            let activator = RecoveryDatabaseActivator()
            let result = try activator.activate(
                stagedDatabaseURL: stagedURL,
                replacing: activeURL,
                transactionID: transactionID
            )

            let installed = try ProjectControlStore(
                fileURL: activeURL,
                cipher: cipher
            )
            let predecessor = try ProjectControlStore(
                fileURL: result.predecessorArchiveURL,
                cipher: cipher
            )
            #expect(try installed.applicationState() == newState)
            #expect(try predecessor.applicationState() == oldState)
        }
    }

    @Test(
        "portable key candidates open every interrupted active state and its predecessor",
        arguments: CrashCase.allCases
    )
    func portableKeyRingSurvivesEveryCrashState(
        crashCase: CrashCase
    ) throws {
        try withTemporaryDirectory { directory in
            let activeURL = directory.appendingPathComponent("active.sqlite")
            let stagedURL = directory.appendingPathComponent("validated.sqlite")
            let oldKey = Data(repeating: 0x31, count: 32)
            let newKey = Data(repeating: 0xB7, count: 32)
            let oldState = DurableApplicationState(
                approvedRootPaths: ["/predecessor/portfolio"]
            )
            let newState = DurableApplicationState(
                approvedRootPaths: ["/recovered/portfolio"]
            )
            do {
                let store = try ProjectControlStore(
                    fileURL: activeURL,
                    cipher: AESGCMCipher(keyData: oldKey)
                )
                try store.saveApplicationState(oldState)
            }
            do {
                let store = try ProjectControlStore(
                    fileURL: stagedURL,
                    cipher: AESGCMCipher(keyData: newKey)
                )
                try store.saveApplicationState(newState)
            }

            // An activation names both items with its transaction ID.
            let pending = ApplicationRecoveryKey(
                account: "key.recovery.pendingActivation.\(transactionID.encoded)",
                key: newKey,
                role: .pendingActivation
            )
            let archived = ApplicationRecoveryKey(
                account: "key.recovery.archivedPredecessor.\(transactionID.encoded)",
                key: oldKey,
                role: .archivedPredecessor
            )
            let prePromotionCandidates = try
                ApplicationEncryptionKeyCandidateResolver.resolve(
                    primaryKey: oldKey,
                    recoveryKeys: [pending, archived]
                )
            let activator = RecoveryDatabaseActivator()
            let plan = try activator.makePlan(
                stagedDatabaseURL: stagedURL,
                replacing: activeURL,
                transactionID: transactionID
            )

            #expect(throws: SimulatedCrash.self) {
                _ = try activator.activate(plan) { checkpoint in
                    if checkpoint == crashCase.checkpoint {
                        throw SimulatedCrash()
                    }
                }
            }

            let interruptedState = try openState(
                at: activeURL,
                candidates: prePromotionCandidates
            )
            #expect(
                interruptedState
                    == (crashCase.swapHasOccurred ? newState : oldState)
            )

            _ = try #require(
                try activator.recoverInterruptedActivation(
                    replacing: activeURL
                )
            )
            #expect(
                try openState(
                    at: activeURL,
                    candidates: prePromotionCandidates
                ) == newState
            )

            // After promotion only the new primary opens the active store;
            // the archived key is never a launch candidate. Opening the
            // preserved predecessor uses that transaction's archived key.
            let postPromotionCandidates = try
                ApplicationEncryptionKeyCandidateResolver.resolve(
                    primaryKey: newKey,
                    recoveryKeys: [pending, archived]
                )
            #expect(postPromotionCandidates.map(\.key) == [newKey])
            #expect(
                try openState(
                    at: plan.predecessorArchiveURL,
                    candidates: [ApplicationEncryptionKeyCandidate(
                        key: archived.key, source: .recovery(archived)
                    )]
                ) == oldState
            )
        }
    }

    @Test("activation rejects SQLite sidecars before publishing a journal")
    func rejectsSidecars() throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let sidecar = URL(fileURLWithPath: fixture.active.path + "-wal")
            try Data("live-wal".utf8).write(to: sidecar)
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let plan = try activator.makePlan(
                stagedDatabaseURL: fixture.staged,
                replacing: fixture.active,
                transactionID: transactionID
            )

            #expect(
                throws: RecoveryDatabaseActivationError.sqliteSidecarPresent
            ) {
                _ = try activator.activate(plan)
            }
            #expect(try Data(contentsOf: fixture.active) == fixture.oldBytes)
            #expect(try Data(contentsOf: fixture.staged) == fixture.newBytes)
            #expect(!exists(plan.journalURL))
            #expect(!exists(plan.predecessorArchiveURL))
        }
    }

    @Test("staged symlinks and cross-directory paths are rejected")
    func rejectsUnsafeStagedPaths() throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let symlink = directory.appendingPathComponent("staged-link.sqlite")
            try FileManager.default.createSymbolicLink(
                at: symlink,
                withDestinationURL: fixture.staged
            )
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let symlinkPlan = try activator.makePlan(
                stagedDatabaseURL: symlink,
                replacing: fixture.active,
                transactionID: transactionID
            )
            #expect(
                throws: RecoveryDatabaseActivationError.symbolicLinkRejected
            ) {
                _ = try activator.activate(symlinkPlan)
            }

            let otherDirectory = directory.appendingPathComponent(
                "other",
                isDirectory: true
            )
            try FileManager.default.createDirectory(
                at: otherDirectory,
                withIntermediateDirectories: false
            )
            let elsewhere = otherDirectory.appendingPathComponent("new.sqlite")
            try fixture.newBytes.write(to: elsewhere)
            #expect(
                throws: RecoveryDatabaseActivationError.pathsMustShareDirectory
            ) {
                _ = try activator.makePlan(
                    stagedDatabaseURL: elsewhere,
                    replacing: fixture.active,
                    transactionID: transactionID
                )
            }
        }
    }

    @Test("archive and journal destinations are never overwritten")
    func neverOverwritesActivationMetadata() throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let plan = try activator.makePlan(
                stagedDatabaseURL: fixture.staged,
                replacing: fixture.active,
                transactionID: transactionID
            )
            let sentinel = Data("do-not-overwrite".utf8)
            try sentinel.write(to: plan.predecessorArchiveURL)

            #expect(
                throws: RecoveryDatabaseActivationError
                    .predecessorArchiveAlreadyExists
            ) {
                _ = try activator.activate(plan)
            }
            #expect(try Data(contentsOf: plan.predecessorArchiveURL) == sentinel)
            #expect(try Data(contentsOf: fixture.active) == fixture.oldBytes)
            #expect(try Data(contentsOf: fixture.staged) == fixture.newBytes)
            #expect(!exists(plan.journalURL))

            try FileManager.default.removeItem(at: plan.predecessorArchiveURL)
            try sentinel.write(to: plan.journalURL)
            #expect(
                throws: RecoveryDatabaseActivationError
                    .activationAlreadyInProgress
            ) {
                _ = try activator.activate(plan)
            }
            #expect(try Data(contentsOf: plan.journalURL) == sentinel)
            #expect(try Data(contentsOf: fixture.active) == fixture.oldBytes)
        }
    }

    @Test("tampered interruption state fails closed with the active file intact")
    func tamperedStateFailsClosed() throws {
        try withTemporaryDirectory { directory in
            let fixture = try makeFixture(in: directory)
            let activator = RecoveryDatabaseActivator(
                maximumDatabaseBytes: 4_096
            )
            let plan = try activator.makePlan(
                stagedDatabaseURL: fixture.staged,
                replacing: fixture.active,
                transactionID: transactionID
            )
            #expect(throws: SimulatedCrash.self) {
                _ = try activator.activate(plan) { checkpoint in
                    if checkpoint == .beforeAtomicSwap {
                        throw SimulatedCrash()
                    }
                }
            }
            let tampered = Data("not-the-validated-replacement".utf8)
            try tampered.write(to: fixture.staged, options: .atomic)

            #expect(
                throws: RecoveryDatabaseActivationError
                    .inconsistentActivationState
            ) {
                _ = try activator.recoverInterruptedActivation(
                    replacing: fixture.active
                )
            }
            #expect(try Data(contentsOf: fixture.active) == fixture.oldBytes)
            #expect(
                try Data(contentsOf: plan.predecessorArchiveURL)
                    == fixture.oldBytes
            )
        }
    }

    private func makeFixture(in directory: URL) throws -> Fixture {
        let active = directory.appendingPathComponent("active.sqlite")
        let staged = directory.appendingPathComponent("staged.sqlite")
        let oldBytes = patternedBytes(seed: 0x21, count: 1_537)
        let newBytes = patternedBytes(seed: 0xA4, count: 1_931)
        try oldBytes.write(to: active)
        try newBytes.write(to: staged)
        return Fixture(
            active: active,
            staged: staged,
            oldBytes: oldBytes,
            newBytes: newBytes
        )
    }

    private func patternedBytes(seed: UInt8, count: Int) -> Data {
        Data((0..<count).map { index in
            seed &+ UInt8(truncatingIfNeeded: index &* 31)
        })
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func openState(
        at databaseURL: URL,
        candidates: [ApplicationEncryptionKeyCandidate]
    ) throws -> DurableApplicationState {
        var finalError: Error?
        for candidate in candidates {
            do {
                let store = try ProjectControlStore(
                    fileURL: databaseURL,
                    cipher: AESGCMCipher(keyData: candidate.key)
                )
                try store.validateIntegrity()
                if let state = try store.applicationState() {
                    return state
                }
                finalError = CandidateOpenError.applicationStateMissing
            } catch {
                finalError = error
            }
        }
        throw finalError ?? CandidateOpenError.applicationStateMissing
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(
            atPath: url.path
        )
        return try #require(
            (attributes[.posixPermissions] as? NSNumber)?.intValue
        )
    }

    private func withTemporaryDirectory(
        _ body: (URL) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }
}

private struct Fixture {
    let active: URL
    let staged: URL
    let oldBytes: Data
    let newBytes: Data
}

private struct SimulatedCrash: Error {}

private enum CandidateOpenError: Error {
    case applicationStateMissing
}

enum CrashCase: CaseIterable, Sendable, CustomTestStringConvertible {
    case afterJournalPublication
    case afterPredecessorArchive
    case beforeAtomicSwap
    case afterAtomicSwap
    case afterStagedCleanup

    var checkpoint: RecoveryDatabaseActivationCheckpoint {
        switch self {
        case .afterJournalPublication: .journalPublished
        case .afterPredecessorArchive: .predecessorArchived
        case .beforeAtomicSwap: .beforeAtomicSwap
        case .afterAtomicSwap: .afterAtomicSwap
        case .afterStagedCleanup: .afterStagedCleanup
        }
    }

    var archiveHasBeenCreated: Bool {
        self != .afterJournalPublication
    }

    var swapHasOccurred: Bool {
        self == .afterAtomicSwap || self == .afterStagedCleanup
    }

    var cleanupHasOccurred: Bool {
        self == .afterStagedCleanup
    }

    var testDescription: String {
        switch self {
        case .afterJournalPublication: "after journal publication"
        case .afterPredecessorArchive: "after predecessor archive"
        case .beforeAtomicSwap: "immediately before atomic swap"
        case .afterAtomicSwap: "immediately after atomic swap"
        case .afterStagedCleanup: "after staged-name cleanup"
        }
    }
}
