import Darwin
import Foundation

public enum AgentLoopKeyArtifactError: Error, Equatable, Sendable {
    case invalidFileURL
    case fileNotFound
    case symbolicLinkRejected
    case nonRegularFileRejected
    case inputTooLarge
    case malformedPublicKey
}

extension AgentLoopKeyArtifactError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidFileURL:
            "The selected public-key location is invalid."
        case .fileNotFound:
            "The selected public-key file no longer exists."
        case .symbolicLinkRejected:
            "Symbolic-link key files are not imported. Select the real file."
        case .nonRegularFileRejected:
            "The selected public key is not a regular file."
        case .inputTooLarge:
            "The selected public-key file exceeds the 4 KiB limit."
        case .malformedPublicKey:
            "Expected exactly 32 raw Ed25519 public-key bytes or canonical Base64."
        }
    }
}

/// Reads a user-selected agent loop Ed25519 public key without following a
/// symbolic link or accepting an unbounded file. Canonical Base64 prevents
/// multiple textual spellings of the same trust decision.
public struct AgentLoopKeyArtifactReader: Sendable {
    public static let maximumBytes = 4 * 1_024

    public init() {}

    public func read(from fileURL: URL) throws -> Data {
        guard fileURL.isFileURL, !fileURL.path.isEmpty else {
            throw AgentLoopKeyArtifactError.invalidFileURL
        }
        let bytes = try Self.readBoundedRegularFile(fileURL.standardizedFileURL.path)
        if bytes.count == 32 {
            return bytes
        }
        guard
            let text = String(data: bytes, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty,
            let decoded = Data(base64Encoded: text),
            decoded.count == 32,
            decoded.base64EncodedString() == text
        else {
            throw AgentLoopKeyArtifactError.malformedPublicKey
        }
        return decoded
    }
    /// Reads at most `maximumBytes` from one regular file, bound to the file
    /// descriptor it opened: a symbolic link is never followed, a FIFO or
    /// device cannot block the read, and a file swapped or grown after the
    /// check is refused instead of read.
    static func readBoundedRegularFile(_ path: String) throws -> Data {
        var pathInformation = stat()
        guard lstat(path, &pathInformation) == 0 else {
            throw errno == ENOENT ? AgentLoopKeyArtifactError.fileNotFound : AgentLoopKeyArtifactError.nonRegularFileRejected
        }
        guard pathInformation.st_mode & S_IFMT != S_IFLNK else {
            throw AgentLoopKeyArtifactError.symbolicLinkRejected
        }
        guard pathInformation.st_mode & S_IFMT == S_IFREG else {
            throw AgentLoopKeyArtifactError.nonRegularFileRejected
        }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ELOOP ? AgentLoopKeyArtifactError.symbolicLinkRejected : AgentLoopKeyArtifactError.nonRegularFileRejected
        }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == pathInformation.st_dev, opened.st_ino == pathInformation.st_ino else {
            throw AgentLoopKeyArtifactError.nonRegularFileRejected
        }
        guard opened.st_size >= 0, opened.st_size <= maximumBytes else {
            throw AgentLoopKeyArtifactError.inputTooLarge
        }
        var buffer = [UInt8](repeating: 0, count: maximumBytes + 1)
        var total = 0
        while total < buffer.count {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress! + total, $0.count - total)
            }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw AgentLoopKeyArtifactError.nonRegularFileRejected }
            if count == 0 { break }
            total += count
        }
        guard total <= maximumBytes else {
            throw AgentLoopKeyArtifactError.inputTooLarge
        }
        return Data(buffer.prefix(total))
    }
}
