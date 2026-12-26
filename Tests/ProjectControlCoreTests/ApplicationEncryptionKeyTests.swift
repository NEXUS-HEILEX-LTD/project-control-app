import Foundation
import LocalAuthentication
import Security
import Testing
@testable import ProjectControlCore

@Suite("Application encryption key lifecycle")
struct ApplicationEncryptionKeyTests {
    private let validKey = Data(repeating: 0x41, count: 32)

    @Test("loads an existing key without generating or replacing it")
    func loadsExistingKey() throws {
        let storage = InMemoryKeyStorage(key: validKey)
        let generator = StubKeyGenerator(result: .success(Data()))
        let manager = ApplicationEncryptionKeyManager(
            storage: storage,
            generator: generator
        )

        #expect(try manager.loadOrCreateKey(databaseExists: true) == validKey)
        #expect(storage.insertCount == 0)
        #expect(generator.generateCount == 0)
    }

    @Test("creates and stores a key only for a new database")
    func createsKeyForNewDatabase() throws {
        let storage = InMemoryKeyStorage()
        let generator = StubKeyGenerator(result: .success(validKey))
        let manager = ApplicationEncryptionKeyManager(
            storage: storage,
            generator: generator
        )

        #expect(try manager.loadOrCreateKey(databaseExists: false) == validKey)
        #expect(storage.storedKey == validKey)
        #expect(storage.insertCount == 1)
        #expect(generator.generateCount == 1)
    }

    @Test("fails closed when an established database has no key")
    func missingKeyFailsClosed() throws {
        let storage = InMemoryKeyStorage()
        let generator = StubKeyGenerator(result: .success(validKey))
        let manager = ApplicationEncryptionKeyManager(
            storage: storage,
            generator: generator
        )

        #expect(
            throws: ApplicationEncryptionKeyError
                .missingKeyForExistingDatabase
        ) {
            _ = try manager.loadOrCreateKey(databaseExists: true)
        }
        #expect(storage.insertCount == 0)
        #expect(generator.generateCount == 0)
    }

    @Test("rejects an invalid stored key without replacing it")
    func rejectsInvalidStoredKey() throws {
        let storage = InMemoryKeyStorage(key: Data(repeating: 0x41, count: 31))
        let manager = ApplicationEncryptionKeyManager(
            storage: storage,
            generator: StubKeyGenerator(result: .success(validKey))
        )

        #expect(
            throws: ApplicationEncryptionKeyError.invalidStoredKeyLength
        ) {
            _ = try manager.loadOrCreateKey(databaseExists: false)
        }
        #expect(storage.insertCount == 0)
    }

    @Test("a duplicate-key race adopts the key that won")
    func duplicateInsertRace() throws {
        let winningKey = Data(repeating: 0x72, count: 32)
        let storage = InMemoryKeyStorage(
            duplicateInsertWinner: winningKey
        )
        let manager = ApplicationEncryptionKeyManager(
            storage: storage,
            generator: StubKeyGenerator(result: .success(validKey))
        )

        #expect(
            try manager.loadOrCreateKey(databaseExists: false) == winningKey
        )
        #expect(storage.insertCount == 1)
    }

    @Test("recovery replacement rejects every non-256-bit key before Keychain")
    func recoveryReplacementValidatesKeyLength() throws {
        let operations = StubRecoveryKeychainOperations()
        let storage = recoveryStorage(operations: operations)

        for byteCount in [0, 1, 31, 33, 64] {
            #expect(
                throws: ApplicationEncryptionKeyError.invalidStoredKeyLength
            ) {
                try storage.replaceKeyForRecovery(
                    Data(repeating: 0x41, count: byteCount)
                )
            }
        }

        #expect(operations.updateKeys.isEmpty)
        #expect(operations.addKeys.isEmpty)
    }

    @Test("recovery replacement updates an existing Keychain item")
    func recoveryReplacementUpdatesExistingItem() throws {
        let operations = StubRecoveryKeychainOperations(
            updateStatuses: [errSecSuccess]
        )
        let storage = recoveryStorage(operations: operations)

        try storage.replaceKeyForRecovery(validKey)

        #expect(operations.updateKeys == [validKey])
        #expect(operations.addKeys.isEmpty)
    }

    @Test("recovery replacement inserts only when the item is absent")
    func recoveryReplacementInsertsAbsentItem() throws {
        let operations = StubRecoveryKeychainOperations(
            updateStatuses: [errSecItemNotFound],
            addStatuses: [errSecSuccess]
        )
        let storage = recoveryStorage(operations: operations)

        try storage.replaceKeyForRecovery(validKey)

        #expect(operations.updateKeys == [validKey])
        #expect(operations.addKeys == [validKey])
    }

    @Test("recovery replacement resolves an insert race with one retry")
    func recoveryReplacementResolvesInsertRace() throws {
        let operations = StubRecoveryKeychainOperations(
            updateStatuses: [errSecItemNotFound, errSecSuccess],
            addStatuses: [errSecDuplicateItem]
        )
        let storage = recoveryStorage(operations: operations)

        try storage.replaceKeyForRecovery(validKey)

        #expect(operations.updateKeys == [validKey, validKey])
        #expect(operations.addKeys == [validKey])
    }

    @Test("recovery replacement reports Keychain failures")
    func recoveryReplacementReportsFailures() throws {
        let failure = OSStatus(-9_999)
        let operations = StubRecoveryKeychainOperations(
            updateStatuses: [failure]
        )
        let storage = recoveryStorage(operations: operations)

        #expect(
            throws: ApplicationEncryptionKeyError.keychainFailure(failure)
        ) {
            try storage.replaceKeyForRecovery(validKey)
        }
        #expect(operations.addKeys.isEmpty)
    }

    @Test("recovery deletion is idempotent and reports real failures")
    func recoveryDeletionBehavior() throws {
        let failure = OSStatus(-9_998)
        let operations = StubRecoveryKeychainOperations(
            deleteStatuses: [errSecSuccess, errSecItemNotFound, failure]
        )
        let storage = recoveryStorage(operations: operations)

        try storage.deleteKeyForRecovery()
        try storage.deleteKeyForRecovery()
        #expect(
            throws: ApplicationEncryptionKeyError.keychainFailure(failure)
        ) {
            try storage.deleteKeyForRecovery()
        }
        #expect(operations.deleteCount == 3)
    }

    @Test("role-scoped recovery keys are preserved, filtered, and removable")
    func roleScopedRecoveryKeyRing() throws {
        let archivedKey = Data(repeating: 0x17, count: 32)
        let pendingKey = Data(repeating: 0x28, count: 32)
        let operations = StubRecoveryKeychainOperations(
            queryItems: [
                ("unrelated-account", Data(repeating: 0x39, count: 32)),
            ]
        )
        let storage = recoveryStorage(operations: operations)

        let archived = try storage.preserveKeyForRecovery(
            archivedKey,
            role: .archivedPredecessor,
            identifier: "archive-123"
        )
        let pending = try storage.preserveKeyForRecovery(
            pendingKey,
            role: .pendingActivation,
            identifier: "transaction-456"
        )
        operations.queryItems.append(
            (archived.account, archivedKey)
        )
        operations.queryItems.append(
            (pending.account, pendingKey)
        )

        #expect(try storage.recoveryKeys() == [pending, archived])
        try storage.deleteRecoveryKey(pending)
        #expect(operations.deletedAccounts.last == pending.account)
    }

    @Test("recovery key-ring names and contents fail closed")
    func recoveryKeyRingValidation() throws {
        let operations = StubRecoveryKeychainOperations()
        let storage = recoveryStorage(operations: operations)

        for identifier in ["", "../escape", String(repeating: "a", count: 65)] {
            #expect(
                throws: ApplicationEncryptionKeyError.invalidRecoveryIdentifier
            ) {
                _ = try storage.preserveKeyForRecovery(
                    validKey,
                    role: .pendingActivation,
                    identifier: identifier
                )
            }
        }

        operations.queryItems = [
            (
                "test-key.recovery.pendingActivation.bad",
                Data(repeating: 0x41, count: 31)
            ),
        ]
        #expect(
            throws: ApplicationEncryptionKeyError.invalidRecoveryKeychainItem
        ) {
            _ = try storage.recoveryKeys()
        }
    }

    @Test("an interrupted promotion resumes only when its transaction archived the current primary key")
    func recoveryCandidateResolution() throws {
        let pending = ApplicationRecoveryKey(
            account: "key.recovery.pendingActivation.tx",
            key: Data(repeating: 0x52, count: 32),
            role: .pendingActivation
        )
        let archivedPrimary = ApplicationRecoveryKey(
            account: "key.recovery.archivedPredecessor.tx",
            key: validKey,
            role: .archivedPredecessor
        )
        let olderArchive = ApplicationRecoveryKey(
            account: "key.recovery.archivedPredecessor.archive",
            key: Data(repeating: 0x63, count: 32),
            role: .archivedPredecessor
        )

        // The real interrupted activation: the same transaction archived the
        // primary key that is still installed.
        let candidates = try ApplicationEncryptionKeyCandidateResolver.resolve(
            primaryKey: validKey,
            recoveryKeys: [olderArchive, archivedPrimary, pending]
        )
        #expect(candidates.map(\.key) == [validKey, pending.key])
        #expect(candidates[0].source == .primary)
        #expect(candidates[1].source == .recovery(pending))

        // A pending item another process planted, with no archived copy of the
        // primary under its transaction, or with an archive of a different
        // key, is never a candidate; neither is any archived key.
        let planted = ApplicationRecoveryKey(
            account: "key.recovery.pendingActivation.x",
            key: Data(repeating: 0x77, count: 32),
            role: .pendingActivation
        )
        let forgedArchive = ApplicationRecoveryKey(
            account: "key.recovery.archivedPredecessor.x",
            key: Data(repeating: 0x78, count: 32),
            role: .archivedPredecessor
        )
        #expect(try ApplicationEncryptionKeyCandidateResolver.resolve(
            primaryKey: validKey,
            recoveryKeys: [planted, forgedArchive, olderArchive]
        ).map(\.key) == [validKey])
    }

    @Test("with no usable primary key, no recovery key is adopted")
    func recoveryCandidateFallback() throws {
        let pending = ApplicationRecoveryKey(
            account: "key.recovery.pendingActivation.tx",
            key: Data(repeating: 0x52, count: 32),
            role: .pendingActivation
        )
        let archived = ApplicationRecoveryKey(
            account: "key.recovery.archivedPredecessor.tx",
            key: Data(repeating: 0x53, count: 32),
            role: .archivedPredecessor
        )

        #expect(throws: ApplicationEncryptionKeyError.missingKeyForExistingDatabase) {
            _ = try ApplicationEncryptionKeyCandidateResolver.resolve(
                primaryKey: nil,
                recoveryKeys: [pending, archived]
            )
        }
        #expect(throws: ApplicationEncryptionKeyError.invalidStoredKeyLength) {
            _ = try ApplicationEncryptionKeyCandidateResolver.resolve(
                primaryKey: Data(repeating: 0x41, count: 31),
                recoveryKeys: [pending, archived]
            )
        }
        #expect(throws: ApplicationEncryptionKeyError.missingKeyForExistingDatabase) {
            _ = try ApplicationEncryptionKeyCandidateResolver.resolve(
                primaryKey: nil,
                recoveryKeys: []
            )
        }
        #expect(throws: ApplicationEncryptionKeyError.invalidStoredKeyLength) {
            _ = try ApplicationEncryptionKeyCandidateResolver.resolve(
                primaryKey: Data(repeating: 0x41, count: 31),
                recoveryKeys: []
            )
        }
    }

    @Test("Keychain reads disallow authentication UI and skip UI-gated items")
    func keychainReadIsNonInteractive() throws {
        let client = RecordingKeychainItemClient(
            dataResult: KeychainItemCopyResult(status: errSecSuccess, data: validKey)
        )
        let storage = KeychainEncryptionKeyStore(
            service: "app.projectcontrol.tests.persistence",
            account: "test-encryption-key",
            client: client
        )

        #expect(try storage.loadKey() == validKey)

        let queries = client.copyQueries
        #expect(queries.count == 1)
        let query = try #require(queries.first)
        let context = try #require(query[kSecUseAuthenticationContext] as? LAContext)
        #expect(context.interactionNotAllowed)
        #expect(
            query[kSecUseAuthenticationUI] as? String
                == kSecUseAuthenticationUISkip as String
        )
        #expect(query[kSecUseDataProtectionKeychain] == nil)
        #expect(query[kSecReturnData] as? Bool == true)
        #expect(query[kSecAttrService] as? String == "app.projectcontrol.tests.persistence")
        #expect(query[kSecAttrAccount] as? String == "test-encryption-key")
    }

    @Test("Only a store made for the owner's click lets macOS ask, and a no leaves the storage locked")
    func ownerIsAsked() throws {
        let client = RecordingKeychainItemClient(
            dataResult: KeychainItemCopyResult(status: errSecSuccess, data: validKey)
        )
        var storage = KeychainEncryptionKeyStore(client: client)
        #expect(!storage.mayAskOwner)
        storage.mayAskOwner = true
        #expect(try storage.loadKey() == validKey)
        let query = try #require(client.copyQueries.first)
        #expect(query[kSecUseAuthenticationContext] == nil)
        #expect(query[kSecUseAuthenticationUI] == nil)
        #expect(query[kSecAttrService] as? String == KeychainEncryptionKeyStore.defaultService)

        for status in [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed] {
            let refusing = RecordingKeychainItemClient(dataResult: KeychainItemCopyResult(status: status, data: nil))
            var storage = KeychainEncryptionKeyStore(client: refusing)
            storage.mayAskOwner = true
            #expect(throws: ApplicationEncryptionKeyError.keychainInteractionNotAllowed) { _ = try storage.loadKey() }
            #expect(refusing.addCount == 0)
        }
    }

    @Test("Keychain inserts disallow authentication UI and keep device-only attributes")
    func keychainInsertIsNonInteractive() throws {
        let client = RecordingKeychainItemClient()
        let storage = KeychainEncryptionKeyStore(
            service: "app.projectcontrol.tests.persistence",
            account: "test-encryption-key",
            client: client
        )

        try storage.insertKey(validKey)

        let attributes = try #require(client.lastAddAttributes)
        let context = try #require(attributes[kSecUseAuthenticationContext] as? LAContext)
        #expect(context.interactionNotAllowed)
        // Skip is valid only for SecItemCopyMatching.
        #expect(attributes[kSecUseAuthenticationUI] == nil)
        #expect(attributes[kSecUseDataProtectionKeychain] == nil)
        #expect(
            attributes[kSecAttrAccessible] as? String
                == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        #expect(attributes[kSecAttrSynchronizable] as? Bool == false)
        #expect(attributes[kSecValueData] as? Data == validKey)
    }

    @Test(
        "interaction-required Keychain access fails closed without generating",
        arguments: [true, false]
    )
    func keychainInteractionRequiredFailsClosed(databaseExists: Bool) throws {
        let client = RecordingKeychainItemClient(
            dataResult: KeychainItemCopyResult(status: errSecInteractionNotAllowed, data: nil)
        )
        let generator = StubKeyGenerator(result: .success(validKey))
        let manager = ApplicationEncryptionKeyManager(
            storage: KeychainEncryptionKeyStore(client: client),
            generator: generator
        )

        #expect(throws: ApplicationEncryptionKeyError.keychainInteractionNotAllowed) {
            _ = try manager.loadOrCreateKey(databaseExists: databaseExists)
        }
        #expect(generator.generateCount == 0)
        #expect(client.addCount == 0)
    }

    @Test(
        "an item skipped because it needs UI is not mistaken for a missing key",
        arguments: [true, false]
    )
    func skippedKeychainItemFailsClosed(databaseExists: Bool) throws {
        let client = RecordingKeychainItemClient(
            dataResult: KeychainItemCopyResult(status: errSecItemNotFound, data: nil),
            attributesResult: KeychainItemCopyResult(status: errSecSuccess, data: nil)
        )
        let generator = StubKeyGenerator(result: .success(validKey))
        let manager = ApplicationEncryptionKeyManager(
            storage: KeychainEncryptionKeyStore(client: client),
            generator: generator
        )

        #expect(throws: ApplicationEncryptionKeyError.keychainInteractionNotAllowed) {
            _ = try manager.loadOrCreateKey(databaseExists: databaseExists)
        }
        #expect(generator.generateCount == 0)
        #expect(client.addCount == 0)

        let probe = try #require(client.copyQueries.last)
        #expect(probe[kSecReturnAttributes] as? Bool == true)
        #expect(probe[kSecReturnData] == nil)
        #expect(
            probe[kSecUseAuthenticationUI] as? String
                == kSecUseAuthenticationUISkip as String
        )
    }

    @Test("a genuinely absent key is created only for a new database")
    func absentKeychainItemIsCreatedForNewDatabase() throws {
        let client = RecordingKeychainItemClient()
        let generator = StubKeyGenerator(result: .success(validKey))
        let storage = KeychainEncryptionKeyStore(client: client)

        #expect(try storage.loadKey() == nil)
        #expect(client.copyQueries.count == 2)

        #expect(throws: ApplicationEncryptionKeyError.missingKeyForExistingDatabase) {
            _ = try ApplicationEncryptionKeyManager(storage: storage, generator: generator)
                .loadOrCreateKey(databaseExists: true)
        }
        #expect(client.addCount == 0)

        let created = try ApplicationEncryptionKeyManager(storage: storage, generator: generator)
            .loadOrCreateKey(databaseExists: false)
        #expect(created == validKey)
        #expect(client.addCount == 1)
    }

    @Test("an insert that would need UI fails closed")
    func keychainInsertInteractionFailsClosed() throws {
        let client = RecordingKeychainItemClient(addStatus: errSecInteractionNotAllowed)
        let storage = KeychainEncryptionKeyStore(client: client)

        #expect(throws: ApplicationEncryptionKeyError.keychainInteractionNotAllowed) {
            try storage.insertKey(validKey)
        }
    }

    private func recoveryStorage(
        operations: StubRecoveryKeychainOperations
    ) -> KeychainEncryptionKeyStore {
        KeychainEncryptionKeyStore(
            service: "test.project-control.recovery",
            account: "test-key",
            recoveryOperations: operations
        )
    }
}

private final class RecordingKeychainItemClient:
    KeychainItemClient,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let dataResult: KeychainItemCopyResult
    private let attributesResult: KeychainItemCopyResult
    private let addStatus: OSStatus
    private var _copyQueries: [[CFString: Any]] = []
    private var _lastAddAttributes: [CFString: Any]?
    private var _addCount = 0

    init(
        dataResult: KeychainItemCopyResult = KeychainItemCopyResult(
            status: errSecItemNotFound,
            data: nil
        ),
        attributesResult: KeychainItemCopyResult = KeychainItemCopyResult(
            status: errSecItemNotFound,
            data: nil
        ),
        addStatus: OSStatus = errSecSuccess
    ) {
        self.dataResult = dataResult
        self.attributesResult = attributesResult
        self.addStatus = addStatus
    }

    var copyQueries: [[CFString: Any]] {
        lock.withLock { _copyQueries }
    }

    var lastAddAttributes: [CFString: Any]? {
        lock.withLock { _lastAddAttributes }
    }

    var addCount: Int {
        lock.withLock { _addCount }
    }

    func copyMatching(_ query: [CFString: Any]) -> KeychainItemCopyResult {
        lock.withLock {
            _copyQueries.append(query)
            return query[kSecReturnData] as? Bool == true ? dataResult : attributesResult
        }
    }

    func add(_ attributes: [CFString: Any]) -> OSStatus {
        lock.withLock {
            _lastAddAttributes = attributes
            _addCount += 1
            return addStatus
        }
    }
}

private final class InMemoryKeyStorage:
    EncryptionKeyStoring,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var key: Data?
    private let duplicateInsertWinner: Data?
    private var _insertCount = 0

    init(key: Data? = nil, duplicateInsertWinner: Data? = nil) {
        self.key = key
        self.duplicateInsertWinner = duplicateInsertWinner
    }

    var storedKey: Data? {
        lock.withLock { key }
    }

    var insertCount: Int {
        lock.withLock { _insertCount }
    }

    func loadKey() throws -> Data? {
        lock.withLock { key }
    }

    func insertKey(_ key: Data) throws {
        try lock.withLock {
            _insertCount += 1
            if let duplicateInsertWinner {
                self.key = duplicateInsertWinner
                throw ApplicationEncryptionKeyError.duplicateKey
            }
            self.key = key
        }
    }
}

private final class StubKeyGenerator:
    EncryptionKeyGenerating,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let result: Result<Data, Error>
    private var _generateCount = 0

    init(result: Result<Data, Error>) {
        self.result = result
    }

    var generateCount: Int {
        lock.withLock { _generateCount }
    }

    func generateKey(byteCount: Int) throws -> Data {
        try lock.withLock {
            _generateCount += 1
            return try result.get()
        }
    }
}

private final class StubRecoveryKeychainOperations:
    RecoveryKeychainOperating,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var updateStatuses: [OSStatus]
    private var addStatuses: [OSStatus]
    private var deleteStatuses: [OSStatus]
    private var _updateKeys: [Data] = []
    private var _addKeys: [Data] = []
    private var _deleteCount = 0
    private var _deletedAccounts: [String] = []
    var queryItems: [(String, Data)]

    init(
        updateStatuses: [OSStatus] = [],
        addStatuses: [OSStatus] = [],
        deleteStatuses: [OSStatus] = [],
        queryItems: [(String, Data)] = []
    ) {
        self.updateStatuses = updateStatuses
        self.addStatuses = addStatuses
        self.deleteStatuses = deleteStatuses
        self.queryItems = queryItems
    }

    var updateKeys: [Data] {
        lock.withLock { _updateKeys }
    }

    var addKeys: [Data] {
        lock.withLock { _addKeys }
    }

    var deleteCount: Int {
        lock.withLock { _deleteCount }
    }

    var deletedAccounts: [String] {
        lock.withLock { _deletedAccounts }
    }

    func updateKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus {
        lock.withLock {
            _updateKeys.append(key)
            return updateStatuses.isEmpty
                ? errSecSuccess
                : updateStatuses.removeFirst()
        }
    }

    func addKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus {
        lock.withLock {
            _addKeys.append(key)
            return addStatuses.isEmpty
                ? errSecSuccess
                : addStatuses.removeFirst()
        }
    }

    func deleteKey(service: String, account: String) -> OSStatus {
        lock.withLock {
            _deleteCount += 1
            _deletedAccounts.append(account)
            return deleteStatuses.isEmpty
                ? errSecSuccess
                : deleteStatuses.removeFirst()
        }
    }


    func keys(service: String) -> RecoveryKeychainQueryResult {
        lock.withLock {
            RecoveryKeychainQueryResult(
                status: queryItems.isEmpty ? errSecItemNotFound : errSecSuccess,
                items: queryItems.map { (account: $0.0, key: $0.1) }
            )
        }
    }
}
