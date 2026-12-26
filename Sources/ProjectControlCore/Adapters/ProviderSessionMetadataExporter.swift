import CryptoKit
import Darwin
import Foundation

/// Builds a `project-control.<provider>-export.v1` document
/// (Contracts/explicit-provider-export-v1.md) from local Codex rollout files or
/// Claude Code transcript files that the user selected.
///
/// Only metadata is read: the native session ID, the working directory, and
/// the newest event time. Each file is read in two bounded windows (its head
/// and its tail) without following symbolic links, and no prompt, response,
/// tool output, or instruction text is copied into the export. Sessions are
/// exported only when their working directory lies inside a workspace the
/// owner already approved for discovery; the record then carries that
/// workspace's identity so the existing ingestion planner can bind it without
/// running Git. Everything else is counted and skipped. The source files are
/// never modified.
public struct ProviderSessionMetadataExporter: Sendable {
    public struct Limits: Equatable, Sendable {
        public var maximumEnumeratedEntries: Int
        public var maximumSessionFiles: Int
        public var maximumDepth: Int
        public var headBytes: Int
        public var tailBytes: Int

        public init(
            maximumEnumeratedEntries: Int = 50_000,
            maximumSessionFiles: Int = 5_000,
            maximumDepth: Int = 6,
            headBytes: Int = 1_048_576,
            tailBytes: Int = 262_144
        ) {
            self.maximumEnumeratedEntries = maximumEnumeratedEntries
            self.maximumSessionFiles = maximumSessionFiles
            self.maximumDepth = maximumDepth
            self.headBytes = headBytes
            self.tailBytes = tailBytes
        }

        public static let `default` = Limits()
    }

    public struct Summary: Equatable, Sendable {
        public var sessionFilesFound = 0
        public var exportedSessions = 0
        public var outsideApprovedWorkspaces = 0
        public var subagentSessionsSkipped = 0
        public var unreadableFiles = 0
        public var truncated = false

        public init() {}

        /// Whether every discovered file was either exported or deliberately
        /// excluded. Unreadable files or a truncated listing make it partial.
        public var isComplete: Bool { unreadableFiles == 0 && !truncated }
    }

    public struct Export: Sendable {
        public let data: Data
        public let summary: Summary
    }

    public enum ExportError: Error, Equatable, Sendable {
        case rootUnavailable
        case rootIsSymbolicLink
    }

    public let provider: ExplicitExportProvider
    public let limits: Limits

    public init(provider: ExplicitExportProvider, limits: Limits = .default) {
        self.provider = provider
        self.limits = limits
    }

    public func export(
        root: URL,
        workspaces: [PersistedWorkspaceIdentity],
        exportedAt: Date
    ) throws -> Export {
        let directory = try sessionDirectory(for: root)
        var summary = Summary()
        var files = try candidateFiles(in: directory, summary: &summary)
        summary.sessionFilesFound = files.count
        if files.count > limits.maximumSessionFiles {
            files.sort { $0.modifiedAt > $1.modifiedAt }
            files = Array(files.prefix(limits.maximumSessionFiles))
            summary.truncated = true
        }

        var sessions: [String: SessionMetadata] = [:]
        for file in files {
            switch readMetadata(file) {
            case .unreadable:
                summary.unreadableFiles += 1
            case .subagent:
                summary.subagentSessionsSkipped += 1
            case let .session(metadata):
                if let existing = sessions[metadata.sessionID],
                   existing.lastActivity >= metadata.lastActivity {
                    continue
                }
                sessions[metadata.sessionID] = metadata
            }
        }

        var records: [RecordDTO] = []
        for metadata in sessions.values {
            guard let workspace = Self.workspace(containing: metadata.workingDirectory, in: workspaces),
                  let fingerprint = workspace.repositoryFingerprints.sorted().first else {
                summary.outsideApprovedWorkspaces += 1
                continue
            }
            let timestamp = Self.timestamp(metadata.lastActivity)
            records.append(
                RecordDTO(
                    id: "\(metadata.sessionID)@\(timestamp)",
                    type: "session",
                    sessionID: metadata.sessionID,
                    workspace: WorkspaceDTO(
                        path: workspace.currentPath,
                        gitCommonDirectory: workspace.gitCommonDirectory,
                        repositoryFingerprint: fingerprint
                    ),
                    observedAt: timestamp,
                    effectiveAt: timestamp,
                    // Metadata shows that a session exists and when it last
                    // changed, not whether it is still live.
                    sessionLifecycle: SessionLifecycle.unknown.rawValue
                )
            )
        }
        records.sort { $0.id < $1.id }
        summary.exportedSessions = records.count

        let digest = SHA256.hash(data: Data(records.map(\.id).joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
        let document = DocumentDTO(
            schemaVersion: provider == .codex
                ? "project-control.codex-export.v1"
                : "project-control.claude-export.v1",
            provider: provider.rawValue,
            export: ExportDTO(
                id: "\(provider.rawValue)-session-metadata-\(digest.prefix(32))",
                createdAt: Self.timestamp(exportedAt),
                coverage: summary.isComplete ? "complete" : "partial",
                truncated: summary.truncated,
                recordCount: records.count,
                authorization: "active"
            ),
            capabilities: [
                CapabilityDTO(name: "sessions", version: 1, access: "granted", required: true),
                CapabilityDTO(name: "workspaces", version: 1, access: "granted", required: false),
            ],
            records: records
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Export(data: try encoder.encode(document), summary: summary)
    }

    // MARK: - Discovery

    struct CandidateFile {
        let url: URL
        let modifiedAt: Date
        let size: Int
    }

    /// Accepts the provider home (`~/.codex`, `~/.claude`) or the session
    /// folder itself (`sessions`, `projects`).
    func sessionDirectory(for root: URL) throws -> URL {
        let root = root.standardizedFileURL
        guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            throw ExportError.rootUnavailable
        }
        guard values.isSymbolicLink != true else { throw ExportError.rootIsSymbolicLink }
        guard values.isDirectory == true else { throw ExportError.rootUnavailable }
        let childName = provider == .codex ? "sessions" : "projects"
        let child = root.appendingPathComponent(childName, isDirectory: true)
        if let childValues = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           childValues.isDirectory == true, childValues.isSymbolicLink != true {
            return child
        }
        return root
    }

    func candidateFiles(in directory: URL, summary: inout Summary) throws -> [CandidateFile] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            .contentModificationDateKey, .fileSizeKey,
        ]
        // A folder the walk cannot read is counted, so the export reports
        // partial coverage instead of silently passing over it.
        final class EnumerationErrors: @unchecked Sendable { var count = 0 }
        let enumerationErrors = EnumerationErrors()
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in
                enumerationErrors.count += 1
                return true
            }
        ) else {
            throw ExportError.rootUnavailable
        }
        defer { summary.unreadableFiles += enumerationErrors.count }
        // Claude root transcripts live exactly one level below `projects`;
        // deeper files belong to subagents of a root session.
        let maximumDepth = provider == .claude ? 2 : limits.maximumDepth
        var files: [CandidateFile] = []
        var visited = 0
        for case let url as URL in enumerator {
            visited += 1
            if visited > limits.maximumEnumeratedEntries {
                summary.truncated = true
                break
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                summary.unreadableFiles += 1
                continue
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true {
                if enumerator.level >= maximumDepth { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true,
                  url.pathExtension == "jsonl",
                  enumerator.level <= maximumDepth else {
                continue
            }
            if provider == .claude, enumerator.level != 2 { continue }
            files.append(
                CandidateFile(
                    url: url,
                    modifiedAt: values.contentModificationDate ?? .distantPast,
                    size: values.fileSize ?? 0
                )
            )
        }
        return files
    }

    // MARK: - Metadata

    struct SessionMetadata {
        let sessionID: String
        let workingDirectory: String
        let lastActivity: Date
    }

    enum FileResult {
        case session(SessionMetadata)
        case subagent
        case unreadable
    }

    func readMetadata(_ file: CandidateFile) -> FileResult {
        guard let windows = Self.readWindows(
            file.url,
            headBytes: limits.headBytes,
            tailBytes: limits.tailBytes
        ) else {
            return .unreadable
        }

        var sessionID: String?
        var workingDirectory: String?
        for line in Self.completeLines(windows.head, droppingLeadingPartial: false, droppingTrailingPartial: !windows.headReachedEnd) {
            guard let row = Self.jsonObject(line) else { continue }
            switch provider {
            case .codex:
                guard row["type"] as? String == "session_meta",
                      let payload = row["payload"] as? [String: Any] else { continue }
                if payload["thread_source"] as? String == "subagent"
                    || (payload["source"] as? [String: Any])?["subagent"] is [String: Any] {
                    return .subagent
                }
                sessionID = payload["id"] as? String
                workingDirectory = payload["cwd"] as? String
            case .claude:
                if sessionID == nil { sessionID = row["sessionId"] as? String }
                if workingDirectory == nil { workingDirectory = row["cwd"] as? String }
            }
            if sessionID != nil, workingDirectory != nil { break }
        }
        if provider == .claude, sessionID == nil {
            let stem = file.url.deletingPathExtension().lastPathComponent
            if UUID(uuidString: stem) != nil { sessionID = stem }
        }
        guard let sessionID, Self.validIdentifier(sessionID),
              let workingDirectory, workingDirectory.hasPrefix("/"),
              workingDirectory.utf8.count <= 8 * 1_024 else {
            return .unreadable
        }

        var lastActivity: Date?
        let tailLines = Self.completeLines(
            windows.tail,
            droppingLeadingPartial: !windows.tailStartsAtBeginning,
            droppingTrailingPartial: false
        )
        for line in tailLines.reversed() {
            if let raw = Self.jsonObject(line)?["timestamp"] as? String,
               let date = Self.parseDate(raw) {
                lastActivity = date
                break
            }
        }
        return .session(
            SessionMetadata(
                sessionID: sessionID,
                workingDirectory: URL(fileURLWithPath: workingDirectory).standardizedFileURL.path,
                lastActivity: lastActivity ?? file.modifiedAt
            )
        )
    }

    /// The approved workspace whose path equals or contains `directory`,
    /// preferring the most specific path. A workspace without the identity
    /// the ingestion planner requires is never chosen.
    static func workspace(
        containing directory: String,
        in workspaces: [PersistedWorkspaceIdentity]
    ) -> PersistedWorkspaceIdentity? {
        var best: (workspace: PersistedWorkspaceIdentity, length: Int)?
        for workspace in workspaces
        where !workspace.gitCommonDirectory.isEmpty && !workspace.repositoryFingerprints.isEmpty {
            for path in [workspace.currentPath] + workspace.confirmedPaths.sorted() {
                guard directory == path || directory.hasPrefix(path.hasSuffix("/") ? path : path + "/") else {
                    continue
                }
                if path.count > (best?.length ?? -1) {
                    best = (workspace, path.count)
                }
            }
        }
        return best?.workspace
    }

    struct Windows {
        let head: Data
        let headReachedEnd: Bool
        let tail: Data
        let tailStartsAtBeginning: Bool
    }

    /// Reads a bounded head and tail of a regular file opened without
    /// following symbolic links.
    static func readWindows(_ url: URL, headBytes: Int, tailBytes: Int) -> Windows? {
        // Non-blocking, so a FIFO among session files cannot hang the import.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = Int(info.st_size)
        do {
            let head = try handle.read(upToCount: headBytes) ?? Data()
            let tailStart = max(0, size - tailBytes)
            try handle.seek(toOffset: UInt64(tailStart))
            let tail = try handle.read(upToCount: tailBytes) ?? Data()
            return Windows(
                head: head,
                headReachedEnd: head.count >= size,
                tail: tail,
                tailStartsAtBeginning: tailStart == 0
            )
        } catch {
            return nil
        }
    }

    static func completeLines(
        _ data: Data,
        droppingLeadingPartial: Bool,
        droppingTrailingPartial: Bool
    ) -> [Data] {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        if droppingLeadingPartial, !lines.isEmpty { lines.removeFirst() }
        if droppingTrailingPartial, data.last != 0x0A, !lines.isEmpty { lines.removeLast() }
        return lines.filter { !$0.isEmpty }
    }

    static func jsonObject(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    static func parseDate(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    // MARK: - Export document

    struct DocumentDTO: Encodable {
        let schemaVersion: String
        let provider: String
        let export: ExportDTO
        let capabilities: [CapabilityDTO]
        let records: [RecordDTO]
    }

    struct ExportDTO: Encodable {
        let id: String
        let createdAt: String
        let coverage: String
        let truncated: Bool
        let recordCount: Int
        let authorization: String
    }

    struct CapabilityDTO: Encodable {
        let name: String
        let version: Int
        let access: String
        let required: Bool
    }

    struct RecordDTO: Encodable {
        let id: String
        let type: String
        let sessionID: String
        let workspace: WorkspaceDTO
        let observedAt: String
        let effectiveAt: String
        let sessionLifecycle: String
    }

    struct WorkspaceDTO: Encodable {
        let path: String
        let gitCommonDirectory: String
        let repositoryFingerprint: String
    }
}
