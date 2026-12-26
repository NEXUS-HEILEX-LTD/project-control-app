import CryptoKit
import Foundation

/// Encrypts values that should not be stored as readable SQLite text.
///
/// The persistence layer deliberately receives this dependency from its
/// caller. Production code can use ``AESGCMCipher`` while tests can use a
/// deterministic implementation without weakening the storage API.
public protocol SensitiveValueCipher: Sendable {
    func seal(
        _ plaintext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data
    func open(
        _ ciphertext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data
}

public enum SensitiveValueCipherError: Error, Equatable, Sendable {
    case invalidKeyLength
    case malformedCiphertext
}

/// AES-256-GCM encryption backed by CryptoKit.
///
/// Each sealed value contains its random nonce and authentication tag, so the
/// same plaintext does not produce the same stored bytes twice.
public struct AESGCMCipher: SensitiveValueCipher {
    private let keyData: Data

    public init(keyData: Data) throws {
        guard keyData.count == 32 else {
            throw SensitiveValueCipherError.invalidKeyLength
        }
        self.keyData = keyData
    }

    public func seal(
        _ plaintext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data {
        let key = SymmetricKey(data: keyData)
        let sealedBox = try AES.GCM.seal(
            plaintext,
            using: key,
            authenticating: authenticatedData
        )
        guard let combined = sealedBox.combined else {
            throw SensitiveValueCipherError.malformedCiphertext
        }
        return combined
    }

    public func open(
        _ ciphertext: Data,
        authenticating authenticatedData: Data
    ) throws -> Data {
        let key = SymmetricKey(data: keyData)
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
        } catch {
            throw SensitiveValueCipherError.malformedCiphertext
        }
        return try AES.GCM.open(
            sealedBox,
            using: key,
            authenticating: authenticatedData
        )
    }
}
