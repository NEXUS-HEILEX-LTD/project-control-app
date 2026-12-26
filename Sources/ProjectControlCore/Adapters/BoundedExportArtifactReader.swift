import Foundation

public enum BoundedExportArtifactError: Error, Equatable, Sendable {
    case invalidFileURL
    case fileNotFound
    case symbolicLinkRejected
    case nonRegularFileRejected
    case inputTooLarge(maximumBytes: Int)
    case fileChangedDuringRead
    case ioFailure
    case nestingTooDeep(maximumDepth: Int)
    case ambiguousJSON
    case malformedJSONStructure
}

extension BoundedExportArtifactError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidFileURL:
            "The selected export location is invalid."
        case .fileNotFound:
            "The selected export file no longer exists."
        case .symbolicLinkRejected:
            "Symbolic-link exports are not imported. Select the real file."
        case .nonRegularFileRejected:
            "The selected export is not a regular file."
        case let .inputTooLarge(maximumBytes):
            "The selected export exceeds the \(maximumBytes)-byte import limit."
        case .fileChangedDuringRead:
            "The selected export changed while it was being read. Select it again."
        case .ioFailure:
            "The selected export could not be read safely."
        case let .nestingTooDeep(maximumDepth):
            "The selected export exceeds the JSON nesting limit of \(maximumDepth)."
        case .ambiguousJSON:
            "The selected export contains duplicate JSON object keys."
        case .malformedJSONStructure:
            "The selected export has malformed JSON structure."
        }
    }
}

/// Reads only user-selected, regular, non-symbolic-link files and verifies the
/// size again after reading to narrow file-substitution races.
public struct BoundedExportArtifactReader: Sendable {
    public init() {}

    public func read(
        from fileURL: URL,
        limits: ExplicitExportLimits = .default
    ) throws -> Data {
        guard fileURL.isFileURL, !fileURL.path.isEmpty else {
            throw BoundedExportArtifactError.invalidFileURL
        }

        let data = try Self.readRegularFile(
            at: fileURL.standardizedFileURL,
            maximumBytes: limits.maximumBytes
        )
        try ExplicitExportInputValidator.validate(data, limits: limits)
        return data
    }

    private static func readRegularFile(
        at fileURL: URL,
        maximumBytes: Int
    ) throws -> Data {
        let path = fileURL.path
        var pathInformation = stat()
        guard Darwin.lstat(path, &pathInformation) == 0 else {
            if errno == ENOENT {
                throw BoundedExportArtifactError.fileNotFound
            }
            throw BoundedExportArtifactError.ioFailure
        }
        guard (pathInformation.st_mode & S_IFMT) != S_IFLNK else {
            throw BoundedExportArtifactError.symbolicLinkRejected
        }
        guard (pathInformation.st_mode & S_IFMT) == S_IFREG else {
            throw BoundedExportArtifactError.nonRegularFileRejected
        }

        // Non-blocking, so a FIFO or device swapped in after the lstat above
        // cannot hang the import while it holds the storage lease; fstat
        // below then refuses anything but the regular file that was checked.
        let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ELOOP {
                throw BoundedExportArtifactError.symbolicLinkRejected
            }
            if errno == ENOENT {
                throw BoundedExportArtifactError.fileNotFound
            }
            throw BoundedExportArtifactError.ioFailure
        }
        let handle = FileHandle(
            fileDescriptor: descriptor,
            closeOnDealloc: true
        )
        defer { try? handle.close() }

        var openedInformation = stat()
        guard Darwin.fstat(descriptor, &openedInformation) == 0 else {
            throw BoundedExportArtifactError.ioFailure
        }
        guard (openedInformation.st_mode & S_IFMT) == S_IFREG else {
            throw BoundedExportArtifactError.nonRegularFileRejected
        }
        guard openedInformation.st_dev == pathInformation.st_dev,
              openedInformation.st_ino == pathInformation.st_ino else {
            throw BoundedExportArtifactError.fileChangedDuringRead
        }
        guard openedInformation.st_size >= 0,
              UInt64(openedInformation.st_size) <= UInt64(maximumBytes) else {
            throw BoundedExportArtifactError.inputTooLarge(
                maximumBytes: maximumBytes
            )
        }

        var data = Data()
        data.reserveCapacity(Int(openedInformation.st_size))
        do {
            while true {
                let remaining = maximumBytes - data.count
                let requestCount = remaining == 0
                    ? 1
                    : min(64 * 1_024, remaining)
                guard let chunk = try handle.read(upToCount: requestCount),
                      !chunk.isEmpty else {
                    break
                }
                guard chunk.count <= remaining else {
                    throw BoundedExportArtifactError.inputTooLarge(
                        maximumBytes: maximumBytes
                    )
                }
                data.append(chunk)
            }
        } catch let error as BoundedExportArtifactError {
            throw error
        } catch {
            throw BoundedExportArtifactError.ioFailure
        }

        var finalInformation = stat()
        guard Darwin.fstat(descriptor, &finalInformation) == 0 else {
            throw BoundedExportArtifactError.ioFailure
        }
        guard finalInformation.st_size == openedInformation.st_size,
              finalInformation.st_mtimespec.tv_sec
                == openedInformation.st_mtimespec.tv_sec,
              finalInformation.st_mtimespec.tv_nsec
                == openedInformation.st_mtimespec.tv_nsec,
              data.count == Int(finalInformation.st_size) else {
            throw BoundedExportArtifactError.fileChangedDuringRead
        }
        return data
    }
}

enum ExplicitExportInputValidator {
    static func validate(
        _ data: Data,
        limits: ExplicitExportLimits
    ) throws {
        guard data.count <= limits.maximumBytes else {
            throw BoundedExportArtifactError.inputTooLarge(
                maximumBytes: limits.maximumBytes
            )
        }
        try validateNesting(in: data, maximumDepth: limits.maximumNestingDepth)
        guard JSONKeyUniquenessValidator.validate(
            data,
            maximumDepth: limits.maximumNestingDepth
        ) else {
            throw BoundedExportArtifactError.ambiguousJSON
        }
    }

    /// A small preflight scanner bounds object/array nesting before Foundation's
    /// decoder is asked to materialize an untrusted document. JSONDecoder still
    /// owns complete syntax and type validation.
    private static func validateNesting(
        in data: Data,
        maximumDepth: Int
    ) throws {
        var stack: [UInt8] = []
        stack.reserveCapacity(min(maximumDepth, 64))
        var insideString = false
        var escaped = false

        for byte in data {
            if insideString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    insideString = false
                }
                continue
            }

            switch byte {
            case 0x22:
                insideString = true
            case 0x7B, 0x5B:
                stack.append(byte)
                guard stack.count <= maximumDepth else {
                    throw BoundedExportArtifactError.nestingTooDeep(
                        maximumDepth: maximumDepth
                    )
                }
            case 0x7D:
                guard stack.popLast() == 0x7B else {
                    throw BoundedExportArtifactError.malformedJSONStructure
                }
            case 0x5D:
                guard stack.popLast() == 0x5B else {
                    throw BoundedExportArtifactError.malformedJSONStructure
                }
            default:
                continue
            }
        }

        guard !insideString, stack.isEmpty else {
            throw BoundedExportArtifactError.malformedJSONStructure
        }
    }
}
