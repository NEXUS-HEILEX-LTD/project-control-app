import CryptoKit
import Darwin
import Foundation

/// Fingerprints a repository's dirty working tree, content included.
///
/// `git status --porcelain=v2 -z` names every changed and untracked path and,
/// for tracked entries, the HEAD and index object names, so the status stream
/// already identifies staged content. It does not identify worktree content: a
/// further edit to an already-modified or untracked file leaves the stream
/// byte-for-byte unchanged. This digest therefore adds the bytes of every
/// worktree-changed or untracked path the status lists, so evidence and Agent
/// Loop receipts bound to a dirty tree stop being current when that content
/// changes, not only when the set of changed paths does.
///
/// Reads never leave the repository's top level. Every path is opened relative
/// to a descriptor of that directory; a symbolic link in any component is
/// refused by the kernel (`O_NOFOLLOW_ANY`), only regular files are opened
/// (non-blocking, with the inode re-checked after opening), and a symbolic link
/// entry contributes its own target text, never the content it points to.
/// Content is hashed, never stored or sent. Work is bounded: files over the
/// per-file limit, or beyond the per-repository budget, contribute their size,
/// modification and change times, and inode instead of their bytes.
enum DirtyStateFingerprint {
    static let schema = "project-control.dirty-fingerprint.v2"
    static let maximumContentBytesPerFile = 1 << 20
    static let maximumContentBytesPerRepository = 8 << 20
    static let maximumEntries = 20_000
    static let maximumPathComponents = 256
    /// Finder rewrites these whenever a window changes. Their presence still
    /// counts through the status stream; their content does not.
    static let presenceOnlyNames: Set<String> = [".DS_Store"]

    /// The dirty-state fingerprint for one `git status --porcelain=v2 -z`
    /// result. A clean, complete status keeps the plain SHA-256 of the empty
    /// stream, unchanged since version one, so clean-tree evidence stays bound.
    static func fingerprint(
        statusSHA256: String,
        statusOutput: Data,
        statusWasTruncated: Bool,
        topLevel: URL
    ) throws -> String {
        if statusOutput.isEmpty && !statusWasTruncated {
            return statusSHA256
        }

        let topDescriptor = open(topLevel.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard topDescriptor >= 0 else {
            throw GitClientError.invalidRepositoryMetadata(topLevel.path)
        }
        defer { close(topDescriptor) }

        var hasher = SHA256()
        hasher.update(data: Data("\(schema)\n\(statusSHA256)\n".utf8))
        let parsed = worktreePaths(in: statusOutput)
        var remainingBudget = maximumContentBytesPerRepository
        for path in parsed.paths.prefix(maximumEntries) {
            let description = describe(
                path,
                topDescriptor: topDescriptor,
                remainingBudget: &remainingBudget
            )
            hasher.update(data: Data(path))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(description.utf8))
            hasher.update(data: Data([10]))
        }
        if parsed.paths.count > maximumEntries {
            hasher.update(data: Data("entries-truncated\n".utf8))
        }
        if !parsed.isComplete {
            hasher.update(data: Data("records-incomplete\n".utf8))
        }
        if statusWasTruncated {
            hasher.update(data: Data("status-truncated\n".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The paths whose worktree content can differ from what the status
    /// stream identifies: tracked entries whose worktree side changed,
    /// unmerged entries, and untracked files, in stream order.
    static func worktreePaths(in output: Data) -> (paths: [[UInt8]], isComplete: Bool) {
        var fields = output.split(separator: 0, omittingEmptySubsequences: false)
            .map { Array($0) }
        var isComplete = true
        // A complete stream ends with a NUL, leaving one empty trailing field.
        // A stream cut by the output limit ends mid-record: drop that record.
        if let last = fields.last {
            if last.isEmpty {
                fields.removeLast()
            } else {
                fields.removeLast()
                isComplete = false
            }
        }

        var paths: [[UInt8]] = []
        var index = 0
        while index < fields.count {
            let record = fields[index]
            index += 1
            guard let type = record.first else {
                isComplete = false
                continue
            }
            switch type {
            case UInt8(ascii: "1"):
                // 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
                guard let parts = split(record, fieldsBeforePath: 8) else {
                    isComplete = false
                    continue
                }
                if worktreeChanged(parts.fields[1]) { paths.append(parts.path) }
            case UInt8(ascii: "2"):
                // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>, then
                // the original path as its own NUL-terminated field.
                guard let parts = split(record, fieldsBeforePath: 9) else {
                    isComplete = false
                    continue
                }
                if index < fields.count {
                    index += 1
                } else {
                    isComplete = false
                }
                if worktreeChanged(parts.fields[1]) { paths.append(parts.path) }
            case UInt8(ascii: "u"):
                // u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
                guard let parts = split(record, fieldsBeforePath: 10) else {
                    isComplete = false
                    continue
                }
                paths.append(parts.path)
            case UInt8(ascii: "?"):
                guard record.count > 2, record[1] == UInt8(ascii: " ") else {
                    isComplete = false
                    continue
                }
                paths.append(Array(record[2...]))
            case UInt8(ascii: "!"), UInt8(ascii: "#"):
                continue
            default:
                isComplete = false
            }
        }
        return (paths, isComplete)
    }

    /// How many tracked files differ from the last commit, and how many files
    /// Git does not track. A rename counts once.
    static func fileCounts(in output: Data) -> GitActivity {
        var counts = GitActivity()
        var skipNext = false
        for record in output.split(separator: 0, omittingEmptySubsequences: true) {
            if skipNext { skipNext = false; continue }
            switch record.first {
            case UInt8(ascii: "1"), UInt8(ascii: "u"): counts.changedFiles += 1
            case UInt8(ascii: "2"):
                // The original path follows as its own field.
                counts.changedFiles += 1; skipNext = true
            case UInt8(ascii: "?"): counts.untrackedFiles += 1
            default: break
            }
        }
        return counts
    }

    private static func split(
        _ record: [UInt8],
        fieldsBeforePath count: Int
    ) -> (fields: [[UInt8]], path: [UInt8])? {
        var fields: [[UInt8]] = []
        var start = 0
        var cursor = 0
        while fields.count < count, cursor < record.count {
            if record[cursor] == UInt8(ascii: " ") {
                fields.append(Array(record[start..<cursor]))
                start = cursor + 1
            }
            cursor += 1
        }
        guard fields.count == count, start < record.count,
              fields.count > 1, fields[1].count == 2 else {
            return nil
        }
        return (fields, Array(record[start...]))
    }

    /// The worktree side (`Y`) of an `XY` status pair differs from the index.
    private static func worktreeChanged(_ pair: [UInt8]) -> Bool {
        pair.count == 2 && pair[1] != UInt8(ascii: ".")
    }

    /// A deterministic description of one worktree path's current state.
    static func describe(
        _ path: [UInt8],
        topDescriptor: Int32,
        remainingBudget: inout Int
    ) -> String {
        var components = path.split(
            separator: UInt8(ascii: "/"),
            omittingEmptySubsequences: false
        ).map { Array($0) }
        if path.last == UInt8(ascii: "/") {
            // Git lists a nested repository as "dir/"; its content is its own.
            return "directory"
        }
        guard !path.isEmpty, path.first != UInt8(ascii: "/"),
              components.count <= maximumPathComponents,
              components.allSatisfy({ component in
                  !component.isEmpty
                      && component != [UInt8(ascii: ".")]
                      && component != [UInt8(ascii: "."), UInt8(ascii: ".")]
              }) else {
            return "invalid-path"
        }

        let name = components.removeLast()
        if let text = String(bytes: name, encoding: .utf8), presenceOnlyNames.contains(text) {
            return "presence"
        }

        var parentDescriptor = topDescriptor
        var openedParent = false
        if !components.isEmpty {
            let parent = Array(components.joined(separator: [UInt8(ascii: "/")]))
            parentDescriptor = withCString(parent) {
                openat(topDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            }
            guard parentDescriptor >= 0 else {
                return errno == ENOENT ? "missing" : "unreachable:\(errno)"
            }
            openedParent = true
        }
        defer { if openedParent { close(parentDescriptor) } }

        var status = stat()
        let statResult = withCString(name) {
            fstatat(parentDescriptor, $0, &status, AT_SYMLINK_NOFOLLOW)
        }
        guard statResult == 0 else {
            return errno == ENOENT ? "missing" : "unreadable:\(errno)"
        }

        switch status.st_mode & S_IFMT {
        case S_IFLNK:
            var target = [UInt8](repeating: 0, count: 4_096)
            let length = withCString(name) { namePointer in
                target.withUnsafeMutableBytes {
                    readlinkat(parentDescriptor, namePointer, $0.baseAddress, $0.count)
                }
            }
            guard length >= 0 else { return "unreadable:\(errno)" }
            return "symlink:" + hex(SHA256.hash(data: Data(target.prefix(length))))
        case S_IFREG:
            return regularFile(
                name,
                in: parentDescriptor,
                expected: status,
                remainingBudget: &remainingBudget
            )
        case S_IFDIR:
            return "directory"
        default:
            return "type:\(String(status.st_mode & S_IFMT, radix: 8))"
        }
    }

    private static func regularFile(
        _ name: [UInt8],
        in parentDescriptor: Int32,
        expected: stat,
        remainingBudget: inout Int
    ) -> String {
        let executable = expected.st_mode & 0o111 != 0 ? "x" : "-"
        let size = Int(expected.st_size)
        guard size <= maximumContentBytesPerFile, size <= remainingBudget else {
            return metadata(expected)
        }

        let descriptor = withCString(name) {
            openat(parentDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return metadata(expected) }
        defer { close(descriptor) }

        var opened = stat()
        guard fstat(descriptor, &opened) == 0,
              opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == expected.st_dev,
              opened.st_ino == expected.st_ino else {
            return "changed-while-reading"
        }

        var hasher = SHA256()
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes {
                read(descriptor, $0.baseAddress, $0.count)
            }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return metadata(opened) }
            if count == 0 { break }
            total += count
            // The file grew past what the budget allows while being read.
            guard total <= maximumContentBytesPerFile, total <= remainingBudget else {
                return metadata(opened)
            }
            hasher.update(data: Data(buffer.prefix(count)))
        }
        remainingBudget -= total
        return "file:\(executable):\(total):" + hex(hasher.finalize())
    }

    /// Size, modification and change times, and identity: changes on every
    /// write, including a write that restores the old size and times, because
    /// the change time cannot be set back by an ordinary process.
    private static func metadata(_ status: stat) -> String {
        let executable = status.st_mode & 0o111 != 0 ? "x" : "-"
        return "meta:\(executable):\(status.st_size)"
            + ":\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)"
            + ":\(status.st_ctimespec.tv_sec).\(status.st_ctimespec.tv_nsec)"
            + ":\(status.st_dev):\(status.st_ino)"
    }

    private static func withCString<T>(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
        var terminated = bytes
        terminated.append(0)
        return terminated.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                body($0)
            }
        }
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
