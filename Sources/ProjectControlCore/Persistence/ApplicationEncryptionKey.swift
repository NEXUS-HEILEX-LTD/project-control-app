import Foundation
import LocalAuthentication
import Security

public protocol EncryptionKeyStoring: Sendable {
    func loadKey() throws -> Data?
    func insertKey(_ key: Data) throws
}

public protocol EncryptionKeyGenerating: Sendable {
    func generateKey(byteCount: Int) throws -> Data
}

public enum ApplicationEncryptionKeyError: Error, Equatable, Sendable {
    case missingKeyForExistingDatabase
    case invalidStoredKeyLength
    /// The item exists but macOS would have to show authentication UI (for
    /// example a Keychain access prompt after an ad-hoc rebuild changed the
    /// executable's code identity). Storage stays locked instead of prompting.
    case keychainInteractionNotAllowed
    case keychainFailure(OSStatus)
    case duplicateKey
    case invalidRecoveryIdentifier
    case invalidRecoveryKeychainItem
    case randomGenerationFailure(OSStatus)
}

public enum ApplicationRecoveryKeyRole: String, Sendable {
    case pendingActivation
    case archivedPredecessor
}

public struct ApplicationRecoveryKey: Equatable, Sendable {
    public let account: String
    public let key: Data
    public let role: ApplicationRecoveryKeyRole

    /// The transaction identifier that ends the account name.
    public var identifier: String? {
        let marker = ".recovery.\(role.rawValue)."
        guard let range = account.range(of: marker, options: .backwards) else { return nil }
        let value = String(account[range.upperBound...])
        return value.isEmpty ? nil : value
    }

    public init(
        account: String,
        key: Data,
        role: ApplicationRecoveryKeyRole
    ) {
        self.account = account
        self.key = key
        self.role = role
    }
}

public enum ApplicationEncryptionKeyCandidateSource: Equatable, Sendable {
    case primary
    case recovery(ApplicationRecoveryKey)
}

public struct ApplicationEncryptionKeyCandidate: Equatable, Sendable {
    public let key: Data
    public let source: ApplicationEncryptionKeyCandidateSource

    public init(
        key: Data,
        source: ApplicationEncryptionKeyCandidateSource
    ) {
        self.key = key
        self.source = source
    }
}

/// Produces the keys that may open an existing database at launch: the
/// primary key, then a key left by an interrupted recovery activation.
///
/// Any local process can add Keychain items under this service, so a recovery
/// item's name proves nothing. An activation archives the primary key it
/// replaces (`archivedPredecessor.<transaction>`) beside the key it installs
/// (`pendingActivation.<transaction>`). A pending key is a candidate only when
/// the archived item of the same transaction holds exactly the current primary
/// key, which a process that cannot read that key cannot arrange. Archived keys
/// are never launch candidates: no automatic flow reopens a predecessor. When
/// there is no usable primary key, no recovery key is adopted and storage stays
/// locked; restoring the recovery kit again completes the activation.
public enum ApplicationEncryptionKeyCandidateResolver {
    public static func resolve(
        primaryKey: Data?,
        recoveryKeys: [ApplicationRecoveryKey]
    ) throws -> [ApplicationEncryptionKeyCandidate] {
        var candidates: [ApplicationEncryptionKeyCandidate] = []
        var sawInvalidPrimary = false
        var validPrimary: Data?
        if let primaryKey {
            if primaryKey.count == ApplicationEncryptionKeyManager.keyByteCount {
                validPrimary = primaryKey
                candidates.append(
                    ApplicationEncryptionKeyCandidate(
                        key: primaryKey,
                        source: .primary
                    )
                )
            } else {
                sawInvalidPrimary = true
            }
        }

        for recoveryKey in recoveryKeys {
            guard recoveryKey.key.count
                    == ApplicationEncryptionKeyManager.keyByteCount else {
                throw ApplicationEncryptionKeyError.invalidRecoveryKeychainItem
            }
        }
        let pending = recoveryKeys
            .filter { $0.role == .pendingActivation }
            .sorted { $0.account < $1.account }
        var seen = Set(candidates.map(\.key))
        for recoveryKey in pending {
            guard let primary = validPrimary,
                  let identifier = recoveryKey.identifier,
                  recoveryKeys.contains(where: {
                      $0.role == .archivedPredecessor
                          && $0.identifier == identifier
                          && $0.key == primary
                  }) else {
                continue
            }
            if seen.insert(recoveryKey.key).inserted {
                candidates.append(
                    ApplicationEncryptionKeyCandidate(
                        key: recoveryKey.key,
                        source: .recovery(recoveryKey)
                    )
                )
            }
        }

        if candidates.isEmpty {
            throw sawInvalidPrimary
                ? ApplicationEncryptionKeyError.invalidStoredKeyLength
                : ApplicationEncryptionKeyError.missingKeyForExistingDatabase
        }
        return candidates
    }
}

struct KeychainItemCopyResult: Sendable {
    let status: OSStatus
    let data: Data?
}

/// The two Keychain calls the primary application key needs. Injected so the
/// non-interactive query policy can be verified without touching a Keychain.
protocol KeychainItemClient: Sendable {
    func copyMatching(_ query: [CFString: Any]) -> KeychainItemCopyResult
    func add(_ attributes: [CFString: Any]) -> OSStatus
}

private struct SystemKeychainItemClient: KeychainItemClient {
    func copyMatching(_ query: [CFString: Any]) -> KeychainItemCopyResult {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return KeychainItemCopyResult(status: status, data: result as? Data)
    }

    func add(_ attributes: [CFString: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }
}

struct RecoveryKeychainQueryResult: Sendable {
    let status: OSStatus
    let items: [(account: String, key: Data)]
}

public struct SecureEncryptionKeyGenerator: EncryptionKeyGenerating {
    public init() {}

    public func generateKey(byteCount: Int) throws -> Data {
        var key = Data(count: byteCount)
        let status = key.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, byteCount, bytes.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw ApplicationEncryptionKeyError.randomGenerationFailure(status)
        }
        return key
    }
}

protocol RecoveryKeychainOperating: Sendable {
    func updateKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus
    func addKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus
    func deleteKey(service: String, account: String) -> OSStatus
    func keys(service: String) -> RecoveryKeychainQueryResult
}

private struct LiveRecoveryKeychainOperations: RecoveryKeychainOperating {
    func updateKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData: key,
        ]
        return SecItemUpdate(
            query as CFDictionary,
            attributes as CFDictionary
        )
    }

    func addKey(
        service: String,
        account: String,
        key: Data
    ) -> OSStatus {
        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable: false,
            kSecValueData: key,
        ]
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    func deleteKey(service: String, account: String) -> OSStatus {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        return SecItemDelete(query as CFDictionary)
    }

    func keys(service: String) -> RecoveryKeychainQueryResult {
        // macOS rejects kSecMatchLimitAll combined with kSecReturnData for
        // generic-password queries (errSecParam). Enumerate bounded account
        // attributes first, then fetch each value with a match-one query.
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return RecoveryKeychainQueryResult(status: status, items: [])
        }
        guard status == errSecSuccess else {
            return RecoveryKeychainQueryResult(
                status: status,
                items: []
            )
        }

        let dictionaries: [[String: Any]]
        if let matches = result as? [[String: Any]] {
            dictionaries = matches
        } else if let match = result as? [String: Any] {
            dictionaries = [match]
        } else {
            return RecoveryKeychainQueryResult(status: errSecDecode, items: [])
        }

        var items: [(account: String, key: Data)] = []
        for dictionary in dictionaries {
            guard let account = dictionary[kSecAttrAccount as String] as? String
            else {
                return RecoveryKeychainQueryResult(
                    status: errSecDecode,
                    items: []
                )
            }
            // Read only recovery items, never the primary key's secret, and
            // never with authentication UI: a launch must not prompt, and an
            // item this build may not read (or one another process planted
            // with a restrictive access list) is skipped, not fatal.
            guard account.contains(".recovery.") else { continue }
            let context = LAContext()
            context.interactionNotAllowed = true
            let valueQuery: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecMatchLimit: kSecMatchLimitOne,
                kSecReturnData: true,
                kSecUseAuthenticationContext: context,
                kSecUseAuthenticationUI: kSecUseAuthenticationUISkip,
            ]
            var valueResult: CFTypeRef?
            let valueStatus = SecItemCopyMatching(
                valueQuery as CFDictionary,
                &valueResult
            )
            if valueStatus == errSecItemNotFound
                || valueStatus == errSecInteractionNotAllowed
                || valueStatus == errSecAuthFailed {
                continue
            }
            guard valueStatus == errSecSuccess,
                  let key = valueResult as? Data else {
                return RecoveryKeychainQueryResult(
                    status: valueStatus == errSecSuccess
                        ? errSecDecode
                        : valueStatus,
                    items: []
                )
            }
            items.append((account: account, key: key))
        }
        return RecoveryKeychainQueryResult(status: status, items: items)
    }
}

/// Stores the application encryption key as a non-synchronizing generic
/// password item. The key never lives beside the SQLite database.
public struct KeychainEncryptionKeyStore: EncryptionKeyStoring {
    public static let defaultService = "app.projectcontrol.local.persistence"
    public static let defaultAccount = "default-encryption-key"

    /// Whether macOS may show its own question when it keeps the primary key
    /// from this copy of the app. Set only for a click of the owner on exactly
    /// that: a launch never prompts.
    public var mayAskOwner = false

    private let service: String
    private let account: String
    private let recoveryOperations: any RecoveryKeychainOperating
    private let client: any KeychainItemClient

    public init(
        service: String = Self.defaultService,
        account: String = Self.defaultAccount
    ) {
        self.init(
            service: service,
            account: account,
            recoveryOperations: LiveRecoveryKeychainOperations(),
            client: SystemKeychainItemClient()
        )
    }

    init(
        service: String,
        account: String,
        recoveryOperations: any RecoveryKeychainOperating
    ) {
        self.init(
            service: service,
            account: account,
            recoveryOperations: recoveryOperations,
            client: SystemKeychainItemClient()
        )
    }

    init(
        service: String = Self.defaultService,
        account: String = Self.defaultAccount,
        client: any KeychainItemClient
    ) {
        self.init(
            service: service,
            account: account,
            recoveryOperations: LiveRecoveryKeychainOperations(),
            client: client
        )
    }

    private init(
        service: String,
        account: String,
        recoveryOperations: any RecoveryKeychainOperating,
        client: any KeychainItemClient
    ) {
        self.service = service
        self.account = account
        self.recoveryOperations = recoveryOperations
        self.client = client
    }

    /// Reads the primary key without allowing macOS authentication UI, unless
    /// the owner asked for it (`mayAskOwner`).
    ///
    /// `LAContext.interactionNotAllowed` is Apple's replacement for the
    /// deprecated `kSecUseAuthenticationUIFail`, but the SDK documents it as
    /// applying only to Data Protection keychain items. The key is a legacy
    /// (file-based) item, so the query also asks Keychain to skip items that
    /// would need UI (`kSecUseAuthenticationUISkip`, not deprecated). A skipped
    /// item is indistinguishable from a missing one, so a not-found result is
    /// confirmed with an attributes-only query, which needs no authorization:
    /// an item that exists but was skipped fails closed as
    /// `keychainInteractionNotAllowed` instead of looking absent.
    public func loadKey() throws -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: true,
        ]
        let result = client.copyMatching(mayAskOwner ? query : nonInteractive(query))
        switch result.status {
        case errSecSuccess:
            guard let key = result.data else {
                throw ApplicationEncryptionKeyError.invalidStoredKeyLength
            }
            return key
        // The last two are the owner's no to the question of macOS.
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            throw ApplicationEncryptionKeyError.keychainInteractionNotAllowed
        case errSecItemNotFound:
            let presence = client.copyMatching(nonInteractive([
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecMatchLimit: kSecMatchLimitOne,
                kSecReturnAttributes: true,
            ]))
            switch presence.status {
            case errSecItemNotFound:
                return nil
            case errSecSuccess, errSecInteractionNotAllowed:
                throw ApplicationEncryptionKeyError.keychainInteractionNotAllowed
            default:
                throw ApplicationEncryptionKeyError.keychainFailure(presence.status)
            }
        default:
            throw ApplicationEncryptionKeyError.keychainFailure(result.status)
        }
    }

    public func insertKey(_ key: Data) throws {
        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable: false,
            kSecValueData: key,
            // `kSecUseAuthenticationUISkip` is valid only for reads.
            kSecUseAuthenticationContext: Self.nonInteractiveContext(),
        ]
        let status = client.add(attributes)
        if status == errSecDuplicateItem {
            throw ApplicationEncryptionKeyError.duplicateKey
        }
        if status == errSecInteractionNotAllowed {
            throw ApplicationEncryptionKeyError.keychainInteractionNotAllowed
        }
        guard status == errSecSuccess else {
            throw ApplicationEncryptionKeyError.keychainFailure(status)
        }
    }

    private func nonInteractive(_ query: [CFString: Any]) -> [CFString: Any] {
        var query = query
        query[kSecUseAuthenticationContext] = Self.nonInteractiveContext()
        query[kSecUseAuthenticationUI] = kSecUseAuthenticationUISkip
        return query
    }

    private static func nonInteractiveContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    /// Replaces the application key only as part of an explicitly validated
    /// recovery flow. Unlike normal key creation, this operation may overwrite
    /// an existing key. A concurrent insert is resolved by retrying the update.
    public func replaceKeyForRecovery(_ key: Data) throws {
        guard key.count == ApplicationEncryptionKeyManager.keyByteCount else {
            throw ApplicationEncryptionKeyError.invalidStoredKeyLength
        }

        let updateStatus = recoveryOperations.updateKey(
            service: service,
            account: account,
            key: key
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw ApplicationEncryptionKeyError.keychainFailure(updateStatus)
        }

        let addStatus = recoveryOperations.addKey(
            service: service,
            account: account,
            key: key
        )
        if addStatus == errSecSuccess {
            return
        }
        guard addStatus == errSecDuplicateItem else {
            throw ApplicationEncryptionKeyError.keychainFailure(addStatus)
        }

        let retryStatus = recoveryOperations.updateKey(
            service: service,
            account: account,
            key: key
        )
        guard retryStatus == errSecSuccess else {
            throw ApplicationEncryptionKeyError.keychainFailure(retryStatus)
        }
    }

    /// Removes the application key only for recovery rollback. A missing item
    /// is already the desired state, so deletion is intentionally idempotent.
    public func deleteKeyForRecovery() throws {
        let status = recoveryOperations.deleteKey(
            service: service,
            account: account
        )
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ApplicationEncryptionKeyError.keychainFailure(status)
        }
    }

    /// Preserves a device-only key under a role-scoped recovery account.
    /// Recovery accounts are never used by normal key creation and cannot
    /// overwrite one another. The returned account can be recorded beside an
    /// archived predecessor database without exposing key material.
    @discardableResult
    public func preserveKeyForRecovery(
        _ key: Data,
        role: ApplicationRecoveryKeyRole,
        identifier: String
    ) throws -> ApplicationRecoveryKey {
        guard key.count == ApplicationEncryptionKeyManager.keyByteCount else {
            throw ApplicationEncryptionKeyError.invalidStoredKeyLength
        }
        guard Self.validRecoveryIdentifier(identifier) else {
            throw ApplicationEncryptionKeyError.invalidRecoveryIdentifier
        }
        let recoveryAccount = Self.recoveryAccount(
            primaryAccount: account,
            role: role,
            identifier: identifier
        )
        let status = recoveryOperations.addKey(
            service: service,
            account: recoveryAccount,
            key: key
        )
        if status == errSecDuplicateItem {
            throw ApplicationEncryptionKeyError.duplicateKey
        }
        guard status == errSecSuccess else {
            throw ApplicationEncryptionKeyError.keychainFailure(status)
        }
        return ApplicationRecoveryKey(
            account: recoveryAccount,
            key: key,
            role: role
        )
    }

    /// Returns only this app key's role-scoped recovery items. Malformed or
    /// wrong-length entries fail closed instead of becoming decryption
    /// candidates.
    public func recoveryKeys() throws -> [ApplicationRecoveryKey] {
        let query = recoveryOperations.keys(service: service)
        guard query.status == errSecSuccess
                || query.status == errSecItemNotFound else {
            throw ApplicationEncryptionKeyError.keychainFailure(query.status)
        }

        var result: [ApplicationRecoveryKey] = []
        for item in query.items {
            guard let role = Self.recoveryRole(
                account: item.account,
                primaryAccount: account
            ) else {
                continue
            }
            guard item.key.count == ApplicationEncryptionKeyManager.keyByteCount
            else {
                throw ApplicationEncryptionKeyError.invalidRecoveryKeychainItem
            }
            result.append(
                ApplicationRecoveryKey(
                    account: item.account,
                    key: item.key,
                    role: role
                )
            )
        }
        return result.sorted { lhs, rhs in
            let lhsPriority = lhs.role == .pendingActivation ? 0 : 1
            let rhsPriority = rhs.role == .pendingActivation ? 0 : 1
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            return lhs.account < rhs.account
        }
    }

    public func deleteRecoveryKey(_ recoveryKey: ApplicationRecoveryKey) throws {
        guard Self.recoveryRole(
            account: recoveryKey.account,
            primaryAccount: account
        ) == recoveryKey.role else {
            throw ApplicationEncryptionKeyError.invalidRecoveryKeychainItem
        }
        let status = recoveryOperations.deleteKey(
            service: service,
            account: recoveryKey.account
        )
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ApplicationEncryptionKeyError.keychainFailure(status)
        }
    }

    private static func recoveryAccount(
        primaryAccount: String,
        role: ApplicationRecoveryKeyRole,
        identifier: String
    ) -> String {
        "\(primaryAccount).recovery.\(role.rawValue).\(identifier)"
    }

    private static func recoveryRole(
        account: String,
        primaryAccount: String
    ) -> ApplicationRecoveryKeyRole? {
        for role in [
            ApplicationRecoveryKeyRole.pendingActivation,
            .archivedPredecessor,
        ] {
            let prefix = "\(primaryAccount).recovery.\(role.rawValue)."
            if account.hasPrefix(prefix),
               validRecoveryIdentifier(String(account.dropFirst(prefix.count))) {
                return role
            }
        }
        return nil
    }

    private static func validRecoveryIdentifier(_ identifier: String) -> Bool {
        guard (1...64).contains(identifier.utf8.count) else {
            return false
        }
        return identifier.utf8.allSatisfy { byte in
            (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || (0x30...0x39).contains(byte)
                || byte == 0x2D
        }
    }
}

/// Loads the existing key or creates one only when there is no established
/// database. Losing a key therefore fails closed instead of replacing it and
/// making encrypted records permanently unreadable.
public struct ApplicationEncryptionKeyManager: Sendable {
    public static let keyByteCount = 32

    private let storage: any EncryptionKeyStoring
    private let generator: any EncryptionKeyGenerating

    public init(
        storage: any EncryptionKeyStoring = KeychainEncryptionKeyStore(),
        generator: any EncryptionKeyGenerating = SecureEncryptionKeyGenerator()
    ) {
        self.storage = storage
        self.generator = generator
    }

    public func loadOrCreateKey(databaseExists: Bool) throws -> Data {
        if let key = try storage.loadKey() {
            return try validated(key)
        }
        guard !databaseExists else {
            throw ApplicationEncryptionKeyError.missingKeyForExistingDatabase
        }

        let candidate = try generator.generateKey(
            byteCount: Self.keyByteCount
        )
        let key = try validated(candidate)
        do {
            try storage.insertKey(key)
            return key
        } catch ApplicationEncryptionKeyError.duplicateKey {
            guard let racedKey = try storage.loadKey() else {
                throw ApplicationEncryptionKeyError.duplicateKey
            }
            return try validated(racedKey)
        }
    }

    private func validated(_ key: Data) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw ApplicationEncryptionKeyError.invalidStoredKeyLength
        }
        return key
    }
}
