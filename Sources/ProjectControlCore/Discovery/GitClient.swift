import CryptoKit
import Darwin
import Foundation

public enum GitClientError: Error, Equatable, Sendable {
    case executableUnavailable
    case launchFailed(String)
    case timedOut(arguments: [String])
    case commandFailed(arguments: [String], status: Int32, stderr: String)
    case invalidOutput(arguments: [String])
    case invalidRepositoryMetadata(String)
    case pathOutsideApprovedRoots(String)
    case configurationLimitExceeded(Int)
}

/// A narrowly scoped, read-only Git metadata client.
///
/// The executable and command vocabulary are fixed. Repository paths are passed
/// as `Process` arguments/working directories and never interpolated into a shell.
public struct GitClient: Sendable {
    private static let maximumConfigurationFiles = 64
    private static let maximumConfigurationIncludes = 256
    private static let maximumRegisteredWorktrees = 256
    private static let maximumGitMetadataFileBytes = 16 * 1_024
    /// How long to wait for a command's output to reach end-of-file after the
    /// command itself has exited or been killed.
    private static let outputDrainGrace: DispatchTimeInterval = .seconds(10)

    public let timeout: Duration
    public let outputLimitBytes: Int

    public init(
        timeout: Duration = .seconds(5),
        outputLimitBytes: Int = 512 * 1_024
    ) {
        self.timeout = timeout
        self.outputLimitBytes = max(1_024, outputLimitBytes)
    }

    public func inspect(
        repositoryAt repositoryURL: URL,
        approvedRoots: [URL]
    ) async throws -> GitRepositoryMetadata {
        let boundary = try ApprovedRootBoundary(approvedRoots: approvedRoots)
        let repositoryURL = try boundary.requireContained(repositoryURL)
        let repositoryContext = try Self.repositoryContext(
            repositoryURL: repositoryURL,
            boundary: boundary
        )
        try await validateConfigurationIncludes(
            repositoryContext.configurationFiles,
            repositoryURL: repositoryURL,
            boundary: boundary
        )

        let filterOverrides = try await neutralizingFilterConfiguration(
            in: repositoryURL
        )
        try await validateConfiguredWorktree(
            repositoryURL: repositoryURL,
            gitDirectory: repositoryContext.gitDirectory,
            boundary: boundary
        )

        async let topLevelResult = run(
            ["rev-parse", "--show-toplevel"],
            in: repositoryURL,
            configurationOverrides: filterOverrides
        )
        async let commonDirectoryResult = run(
            ["rev-parse", "--git-common-dir"],
            in: repositoryURL,
            configurationOverrides: filterOverrides
        )
        async let gitDirectoryResult = run(
            ["rev-parse", "--git-dir"],
            in: repositoryURL,
            configurationOverrides: filterOverrides
        )

        let topLevel = try boundary.requireContained(URL(
            fileURLWithPath: try parsePath(
            from: try await topLevelResult,
            relativeTo: repositoryURL,
            arguments: ["rev-parse", "--show-toplevel"]
            )
        )).path
        let commonDirectory = try boundary.requireContained(URL(
            fileURLWithPath: try parsePath(
            from: try await commonDirectoryResult,
            relativeTo: repositoryURL,
            arguments: ["rev-parse", "--git-common-dir"]
            )
        )).path
        let gitDirectory = try boundary.requireContained(URL(
            fileURLWithPath: try parsePath(
            from: try await gitDirectoryResult,
            relativeTo: repositoryURL,
            arguments: ["rev-parse", "--git-dir"]
            )
        )).path

        guard
            gitDirectory == repositoryContext.gitDirectory.path,
            commonDirectory == repositoryContext.commonDirectory.path
        else {
            throw GitClientError.invalidRepositoryMetadata(repositoryURL.path)
        }

        let worktrees = try parseWorktrees(
            try await run(
                ["worktree", "list", "--porcelain"],
                in: repositoryURL,
                configurationOverrides: filterOverrides
            ),
            boundary: boundary
        )

        // Porcelain v2 carries the index object name of every changed tracked
        // entry, and listing every untracked file (not only its directory)
        // lets the dirty fingerprint cover the content of each one.
        async let statusResult = run(
            ["status", "--porcelain=v2", "-z", "--untracked-files=all"],
            in: repositoryURL,
            configurationOverrides: filterOverrides
        )

        let head = try await optionalText(
            command: ["rev-parse", "--verify", "HEAD"],
            in: repositoryURL,
            acceptedFailureStatuses: [128],
            configurationOverrides: filterOverrides
        )
        let branch = try await optionalText(
            command: ["symbolic-ref", "--quiet", "--short", "HEAD"],
            in: repositoryURL,
            acceptedFailureStatuses: [1],
            configurationOverrides: filterOverrides
        )
        let origin = try await optionalText(
            command: ["remote", "get-url", "origin"],
            in: repositoryURL,
            acceptedFailureStatuses: [2],
            configurationOverrides: filterOverrides
        )
        let status = try await statusResult
        let activity = await activity(
            status: status.stdout,
            branch: branch,
            in: repositoryURL,
            configurationOverrides: filterOverrides
        )

        let topLevelURL = URL(fileURLWithPath: topLevel, isDirectory: true)
        let dirtyFingerprint = try await BlockingWork.shared.run {
            try DirtyStateFingerprint.fingerprint(
                statusSHA256: status.stdoutSHA256,
                statusOutput: status.stdout,
                statusWasTruncated: status.stdoutWasTruncated,
                topLevel: topLevelURL
            )
        }
        let identityFingerprint = origin.map(Self.originFingerprint)
            ?? Self.sha256Hex(Data("common-dir:\(commonDirectory)".utf8))

        return GitRepositoryMetadata(
            topLevel: topLevel,
            gitDirectory: gitDirectory,
            gitCommonDirectory: commonDirectory,
            head: head,
            branch: branch,
            isDirty: !status.stdout.isEmpty || status.stdoutWasTruncated,
            dirtyFingerprint: dirtyFingerprint,
            statusWasTruncated: status.stdoutWasTruncated,
            originURL: origin,
            identityFingerprint: identityFingerprint,
            isLinkedWorktree: gitDirectory != commonDirectory,
            worktrees: worktrees.inside,
            outsideWorktreeCount: worktrees.outsideCount,
            activity: activity
        )
    }

    private static let maximumRecentCommits = 50
    private static let historyDays = 30
    private static let maximumHistoryCommits = 2_000
    private static let maximumSubjectCharacters = 200
    private static let maximumTags = 20

    /// Reads what the project page shows about a checkout. The upstream
    /// distance is as of the owner's last fetch; nothing here uses the network.
    private func activity(
        status: Data,
        branch: String?,
        in repositoryURL: URL,
        configurationOverrides: [String]
    ) async -> GitActivity {
        var activity = DirtyStateFingerprint.fileCounts(in: status)
        // A repository without commits answers 128; it simply has none to show.
        if let log = try? await optionalText(
            command: [
                "log", "--max-count=\(Self.maximumRecentCommits)", "--no-show-signature",
                "--no-color", "--format=%ct%x00%s",
            ],
            in: repositoryURL,
            acceptedFailureStatuses: [128],
            configurationOverrides: configurationOverrides
        ) {
            activity.recentCommits = Self.commits(fromLog: log)
            activity.commitTimes = activity.recentCommits.map(\.committedAt)
        }
        // Only a busy branch has more commits in the period than are named above.
        if activity.recentCommits.count == Self.maximumRecentCommits,
           let oldest = activity.recentCommits.last?.committedAt,
           oldest > Date().addingTimeInterval(-Double(Self.historyDays) * 86_400),
           let times = try? await optionalText(
               command: [
                   "log", "--max-count=\(Self.maximumHistoryCommits)", "--since=\(Self.historyDays).days",
                   "--no-show-signature", "--no-color", "--format=%ct",
               ],
               in: repositoryURL,
               acceptedFailureStatuses: [128],
               configurationOverrides: configurationOverrides
           ) {
            activity.commitTimes = times.split(separator: "\n").compactMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        }
        if let tags = try? await optionalText(
            command: [
                "for-each-ref", "--sort=-creatordate", "--count=\(Self.maximumTags)",
                "--format=%(creatordate:unix)%00%(refname:short)", "refs/tags",
            ],
            in: repositoryURL,
            acceptedFailureStatuses: [],
            configurationOverrides: configurationOverrides
        ) {
            activity.tags = Self.tags(fromRefs: tags)
        }
        if let branch, let tracking = try? await optionalText(
            command: [
                "for-each-ref", "--format=%(upstream:short)%00%(upstream:track,nobracket)",
                "refs/heads/\(branch)",
            ],
            in: repositoryURL,
            acceptedFailureStatuses: [],
            configurationOverrides: configurationOverrides
        ) {
            let distance = Self.upstreamDistance(tracking)
            activity.upstream = distance.upstream
            activity.ahead = distance.ahead
            activity.behind = distance.behind
        }
        return activity
    }

    static func commits(fromLog log: String) -> [GitCommitSummary] {
        log.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let seconds = TimeInterval(parts[0]), seconds > 0 else { return nil }
            return GitCommitSummary(
                committedAt: Date(timeIntervalSince1970: seconds),
                subject: ApprovalDisplay.visible(String(parts[1].prefix(maximumSubjectCharacters))).text
            )
        }
    }

    static func tags(fromRefs refs: String) -> [GitTag] {
        refs.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let seconds = TimeInterval(parts[0]), seconds > 0, !parts[1].isEmpty else { return nil }
            return GitTag(name: ApprovalDisplay.visible(String(parts[1].prefix(maximumSubjectCharacters))).text, createdAt: Date(timeIntervalSince1970: seconds))
        }
    }

    /// Parses `origin/main\0ahead 2, behind 1`. An empty second part means the
    /// branch equals its upstream; `gone` means the upstream was deleted.
    static func upstreamDistance(_ text: String) -> (upstream: String?, ahead: Int?, behind: Int?) {
        let parts = text.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let upstream = parts.first, !upstream.isEmpty else { return (nil, nil, nil) }
        let track = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard track != "gone" else { return (nil, nil, nil) }
        var ahead = 0, behind = 0
        for piece in track.split(separator: ",") {
            let words = piece.split(separator: " ")
            guard words.count == 2, let count = Int(words[1]) else { continue }
            if words[0] == "ahead" { ahead = count } else if words[0] == "behind" { behind = count }
        }
        return (ApprovalDisplay.visible(upstream).text, ahead, behind)
    }

    private static func repositoryContext(
        repositoryURL: URL,
        boundary: ApprovedRootBoundary
    ) throws -> GitRepositoryContext {
        let fileManager = FileManager.default
        let marker = repositoryURL.appendingPathComponent(".git")
        let markerValues = try metadataValues(for: marker)
        guard markerValues.isSymbolicLink != true else {
            throw GitClientError.invalidRepositoryMetadata(marker.path)
        }

        let gitDirectory: URL
        if markerValues.isDirectory == true {
            gitDirectory = try boundary.requireContained(marker)
        } else if markerValues.isRegularFile == true {
            let pointer = try boundedMetadataText(
                at: marker,
                boundary: boundary
            )
            let gitDirectoryPath = try pathValue(
                in: pointer,
                prefix: "gitdir:",
                metadataURL: marker
            )
            gitDirectory = try resolveMetadataPath(
                gitDirectoryPath,
                relativeTo: repositoryURL,
                boundary: boundary
            )
        } else {
            throw GitClientError.invalidRepositoryMetadata(marker.path)
        }
        try requireDirectory(gitDirectory)

        let commonDirectoryMarker = gitDirectory.appendingPathComponent("commondir")
        let commonDirectory: URL
        if fileManager.fileExists(atPath: commonDirectoryMarker.path) {
            let value = try boundedMetadataText(
                at: commonDirectoryMarker,
                boundary: boundary
            )
            let commonDirectoryPath = try singleLinePath(
                value,
                metadataURL: commonDirectoryMarker
            )
            commonDirectory = try resolveMetadataPath(
                commonDirectoryPath,
                relativeTo: gitDirectory,
                boundary: boundary
            )
        } else {
            commonDirectory = gitDirectory
        }
        try requireDirectory(commonDirectory)
        try validateWorktreeRegistry(
            commonDirectory: commonDirectory,
            boundary: boundary
        )

        var configurationPaths = Set<String>()
        var configurationFiles: [URL] = []
        for candidate in [
            commonDirectory.appendingPathComponent("config"),
            gitDirectory.appendingPathComponent("config"),
            gitDirectory.appendingPathComponent("config.worktree"),
        ] where fileManager.fileExists(atPath: candidate.path) {
            let canonical = try boundary.requireContained(candidate)
            let values = try metadataValues(for: canonical)
            guard values.isRegularFile == true else {
                throw GitClientError.invalidRepositoryMetadata(canonical.path)
            }
            if configurationPaths.insert(canonical.path).inserted {
                configurationFiles.append(canonical)
            }
        }

        return GitRepositoryContext(
            gitDirectory: gitDirectory,
            commonDirectory: commonDirectory,
            configurationFiles: configurationFiles.sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
        )
    }

    private static func validateWorktreeRegistry(
        commonDirectory: URL,
        boundary: ApprovedRootBoundary
    ) throws {
        let fileManager = FileManager.default
        let registry = commonDirectory.appendingPathComponent("worktrees")
        guard fileManager.fileExists(atPath: registry.path) else {
            return
        }

        let canonicalRegistry = try boundary.requireContained(registry)
        try requireDirectory(canonicalRegistry)
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: canonicalRegistry,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ],
                options: []
            )
        } catch {
            throw GitClientError.invalidRepositoryMetadata(canonicalRegistry.path)
        }
        guard entries.count <= maximumRegisteredWorktrees else {
            throw GitClientError.invalidRepositoryMetadata(canonicalRegistry.path)
        }

        for entry in entries {
            let canonicalEntry = try boundary.requireContained(entry)
            try requireDirectory(canonicalEntry)
            let pointer = canonicalEntry.appendingPathComponent("gitdir")
            guard fileManager.fileExists(atPath: pointer.path) else {
                continue
            }
            let value = try boundedMetadataText(
                at: pointer,
                boundary: boundary
            )
            let path = try singleLinePath(value, metadataURL: pointer)
            do {
                _ = try resolveMetadataPath(
                    path,
                    relativeTo: canonicalEntry,
                    boundary: boundary
                )
            } catch GitClientError.pathOutsideApprovedRoots {
                // Another checkout of this repository lies elsewhere: Codex,
                // for one, puts its worktrees under its own folder. This
                // checkout stays readable; that one is never opened.
                continue
            }
        }
    }

    private func validateConfigurationIncludes(
        _ rootConfigurationFiles: [URL],
        repositoryURL: URL,
        boundary: ApprovedRootBoundary
    ) async throws {
        var queue = rootConfigurationFiles
        var queuedPaths = Set(rootConfigurationFiles.map(\.path))
        var index = 0
        var includeCount = 0

        guard queue.count <= Self.maximumConfigurationFiles else {
            throw GitClientError.configurationLimitExceeded(
                Self.maximumConfigurationFiles
            )
        }

        while index < queue.count {
            let configurationFile = queue[index]
            index += 1
            let includes = try await configurationIncludes(
                in: configurationFile,
                repositoryURL: repositoryURL
            )
            includeCount += includes.count
            guard includeCount <= Self.maximumConfigurationIncludes else {
                throw GitClientError.configurationLimitExceeded(
                    Self.maximumConfigurationIncludes
                )
            }

            for include in includes {
                let resolved = try Self.resolveConfigurationInclude(
                    include,
                    relativeTo: configurationFile.deletingLastPathComponent(),
                    boundary: boundary
                )
                guard FileManager.default.fileExists(atPath: resolved.path) else {
                    continue
                }

                let values = try Self.metadataValues(for: resolved)
                guard values.isRegularFile == true else {
                    throw GitClientError.invalidRepositoryMetadata(resolved.path)
                }
                guard queuedPaths.insert(resolved.path).inserted else {
                    continue
                }
                guard queue.count < Self.maximumConfigurationFiles else {
                    throw GitClientError.configurationLimitExceeded(
                        Self.maximumConfigurationFiles
                    )
                }
                queue.append(resolved)
            }
        }
    }

    private func configurationIncludes(
        in configurationFile: URL,
        repositoryURL: URL
    ) async throws -> [String] {
        let command = [
            "config",
            "--file", configurationFile.path,
            "--no-includes",
            "--null",
            "--list",
        ]
        let result = try await run(
            command,
            in: repositoryURL,
            configurationOverrides: []
        )
        guard !result.stdoutWasTruncated else {
            throw GitClientError.invalidOutput(arguments: command)
        }

        return try Self.configurationRecords(
            result.stdout,
            arguments: command
        ).compactMap { key, value in
            let normalizedKey = key.lowercased()
            guard normalizedKey == "include.path"
                || (
                    normalizedKey.hasPrefix("includeif.")
                        && normalizedKey.hasSuffix(".path")
                )
            else {
                return nil
            }
            return value
        }
    }

    private static func configurationRecords(
        _ data: Data,
        arguments: [String]
    ) throws -> [(String, String)] {
        guard data.isEmpty || data.last == 0 else {
            throw GitClientError.invalidOutput(arguments: arguments)
        }

        var records: [(String, String)] = []
        for recordData in data.split(separator: 0) {
            guard
                let record = String(data: Data(recordData), encoding: .utf8),
                let separator = record.firstIndex(of: "\n")
            else {
                throw GitClientError.invalidOutput(arguments: arguments)
            }
            let key = String(record[..<separator])
            let value = String(record[record.index(after: separator)...])
            guard isSafeConfigurationKey(key) else {
                throw GitClientError.invalidOutput(arguments: arguments)
            }
            records.append((key, value))
        }
        return records
    }

    private static func resolveConfigurationInclude(
        _ path: String,
        relativeTo baseDirectory: URL,
        boundary: ApprovedRootBoundary
    ) throws -> URL {
        guard
            !path.isEmpty,
            !path.contains("%("),
            !path.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw GitClientError.invalidRepositoryMetadata(baseDirectory.path)
        }

        let candidate: URL
        if path.hasPrefix("~/") {
            candidate = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(String(path.dropFirst(2)))
        } else if path.hasPrefix("~") {
            throw GitClientError.invalidRepositoryMetadata(path)
        } else if path.hasPrefix("/") {
            candidate = URL(fileURLWithPath: path)
        } else {
            candidate = baseDirectory.appendingPathComponent(path)
        }
        return try boundary.requireContained(candidate)
    }

    private func validateConfiguredWorktree(
        repositoryURL: URL,
        gitDirectory: URL,
        boundary: ApprovedRootBoundary
    ) async throws {
        let command = [
            "config",
            "--includes",
            "--get",
            "core.worktree",
        ]
        let result: GitCommandOutput
        do {
            result = try await run(
                command,
                in: repositoryURL,
                configurationOverrides: []
            )
        } catch let GitClientError.commandFailed(_, status, _) where status == 1 {
            return
        }
        guard
            !result.stdoutWasTruncated,
            let value = Self.trimmedText(result.stdout),
            !value.isEmpty
        else {
            throw GitClientError.invalidOutput(arguments: command)
        }
        _ = try Self.resolveConfigurationInclude(
            value,
            relativeTo: gitDirectory,
            boundary: boundary
        )
    }

    private static func metadataValues(for url: URL) throws -> URLResourceValues {
        do {
            return try url.resourceValues(forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
        } catch {
            throw GitClientError.invalidRepositoryMetadata(url.path)
        }
    }

    private static func requireDirectory(_ url: URL) throws {
        let values = try metadataValues(for: url)
        guard values.isDirectory == true else {
            throw GitClientError.invalidRepositoryMetadata(url.path)
        }
    }

    private static func boundedMetadataText(
        at url: URL,
        boundary: ApprovedRootBoundary
    ) throws -> String {
        let canonical = try boundary.requireContained(url)
        let values = try metadataValues(for: canonical)
        guard values.isRegularFile == true else {
            throw GitClientError.invalidRepositoryMetadata(canonical.path)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: canonical)
        } catch {
            throw GitClientError.invalidRepositoryMetadata(canonical.path)
        }
        defer { try? handle.close() }

        var data = Data()
        do {
            while data.count <= maximumGitMetadataFileBytes {
                let remaining = maximumGitMetadataFileBytes + 1 - data.count
                guard
                    let chunk = try handle.read(upToCount: remaining),
                    !chunk.isEmpty
                else {
                    break
                }
                data.append(chunk)
            }
        } catch {
            throw GitClientError.invalidRepositoryMetadata(canonical.path)
        }

        guard
            data.count <= maximumGitMetadataFileBytes,
            let value = String(data: data, encoding: .utf8),
            !value.contains("\0")
        else {
            throw GitClientError.invalidRepositoryMetadata(canonical.path)
        }
        return value
    }

    private static func pathValue(
        in text: String,
        prefix: String,
        metadataURL: URL
    ) throws -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !line.unicodeScalars.contains(where: {
                CharacterSet.newlines.contains($0)
            }),
            line.lowercased().hasPrefix(prefix),
            line.count > prefix.count
        else {
            throw GitClientError.invalidRepositoryMetadata(metadataURL.path)
        }
        let value = String(line.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespaces)
        return try singleLinePath(value, metadataURL: metadataURL)
    }

    private static func singleLinePath(
        _ text: String,
        metadataURL: URL
    ) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !value.isEmpty,
            !value.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw GitClientError.invalidRepositoryMetadata(metadataURL.path)
        }
        return value
    }

    private static func resolveMetadataPath(
        _ path: String,
        relativeTo baseDirectory: URL,
        boundary: ApprovedRootBoundary
    ) throws -> URL {
        let candidate = path.hasPrefix("/")
            ? URL(fileURLWithPath: path)
            : baseDirectory.appendingPathComponent(path)
        return try boundary.requireContained(candidate)
    }

    func optionalText(
        command: [String],
        in repositoryURL: URL,
        acceptedFailureStatuses: Set<Int32>,
        configurationOverrides: [String]
    ) async throws -> String? {
        do {
            return Self.trimmedText(
                try await run(
                    command,
                    in: repositoryURL,
                    configurationOverrides: configurationOverrides
                ).stdout
            )
        } catch let GitClientError.commandFailed(_, status, _) where
            acceptedFailureStatuses.contains(status) {
            return nil
        }
    }

    /// Enumerates every effective repository-defined filter and disables it for
    /// subsequent commands. Git's normal status machinery may otherwise launch
    /// arbitrary clean/process filters from local config.
    func neutralizingFilterConfiguration(
        in repositoryURL: URL
    ) async throws -> [String] {
        let command = [
            "config",
            "--null",
            "--includes",
            "--name-only",
            "--get-regexp",
            #"^filter\..*\.(clean|smudge|process|required)$"#,
        ]
        let result: GitCommandOutput
        do {
            result = try await run(
                command,
                in: repositoryURL,
                configurationOverrides: []
            )
        } catch let GitClientError.commandFailed(_, status, _) where status == 1 {
            return []
        }

        guard !result.stdoutWasTruncated else {
            throw GitClientError.invalidOutput(arguments: command)
        }

        let keys = result.stdout.split(separator: 0).compactMap {
            String(data: Data($0), encoding: .utf8)
        }
        guard keys.count <= 256, keys.allSatisfy(Self.isSafeConfigurationKey) else {
            throw GitClientError.invalidOutput(arguments: command)
        }

        return Array(Set(keys))
            .sorted()
            .map { key in
                key.lowercased().hasSuffix(".required")
                    ? "\(key)=false"
                    : "\(key)="
            }
    }

    func run(
        _ arguments: [String],
        in repositoryURL: URL,
        configurationOverrides: [String]
    ) async throws -> GitCommandOutput {
        let timeout = timeout
        let outputLimitBytes = outputLimitBytes
        return try await BlockingWork.shared.run {
            try Self.runSynchronously(
                arguments: arguments,
                repositoryURL: repositoryURL,
                configurationOverrides: configurationOverrides,
                timeout: timeout,
                outputLimitBytes: outputLimitBytes
            )
        }
    }

    private static func runSynchronously(
        arguments: [String],
        repositoryURL: URL,
        configurationOverrides: [String],
        timeout: Duration,
        outputLimitBytes: Int
    ) throws -> GitCommandOutput {
        guard
            let gitExecutablePath = trustedGitExecutablePath,
            FileManager.default.isExecutableFile(atPath: gitExecutablePath),
            FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec")
        else {
            throw GitClientError.executableUnavailable
        }

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdoutCollector = CappedOutputCollector(limit: outputLimitBytes)
        let stderrCollector = CappedOutputCollector(limit: outputLimitBytes)

        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.currentDirectoryURL = repositoryURL
        process.arguments = [
            "-p",
            sandboxProfile(gitExecutablePath: gitExecutablePath),
            gitExecutablePath,
            "-c", "core.fsmonitor=false",
            "-c", "core.untrackedCache=false",
            "-c", "core.hooksPath=/dev/null",
        ] + configurationOverrides.flatMap { ["-c", $0] } + arguments
        process.environment = [
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_NO_LAZY_FETCH": "1",
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_PAGER": "",
            "GIT_TERMINAL_PROMPT": "0",
            "LANG": "C",
            "LC_ALL": "C",
            "PATH": "/usr/bin:/bin",
        ]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // `waitUntilExit()` returns up to 70 ms after the exit, several times
        // what the command itself takes. The termination event does not.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            throw GitClientError.launchFailed(error.localizedDescription)
        }

        // Each pipe is drained on its own thread. These reads block until Git
        // exits; on GCD's global queues, which add threads slowly when work
        // blocks, a drain could start seconds late under load while Git sat
        // blocked on a full pipe.
        let drainGroup = DispatchGroup()
        for (collector, pipe) in [(stdoutCollector, stdoutPipe), (stderrCollector, stderrPipe)] {
            drainGroup.enter()
            let thread = Thread {
                collector.drain(pipe.fileHandleForReading)
                drainGroup.leave()
            }
            thread.qualityOfService = .utility
            thread.start()
        }

        let timeoutSeconds = max(0.001, timeout.timeInterval)
        if exited.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 0.25) == .timedOut {
                Darwin.kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
            _ = drainGroup.wait(timeout: .now() + outputDrainGrace)
            throw GitClientError.timedOut(arguments: arguments)
        }

        // Git has exited, but a descendant that inherited its pipes could keep
        // them open indefinitely. The deadline bounds the whole command, so
        // never wait for end-of-file without one.
        guard drainGroup.wait(timeout: .now() + outputDrainGrace) == .success else {
            throw GitClientError.timedOut(arguments: arguments)
        }

        let stdout = stdoutCollector.finish()
        let stderr = stderrCollector.finish()
        let result = GitCommandOutput(
            stdout: stdout.data,
            stderr: stderr.data,
            stdoutSHA256: stdout.sha256,
            stdoutWasTruncated: stdout.wasTruncated,
            stderrWasTruncated: stderr.wasTruncated
        )

        guard process.terminationStatus == 0 else {
            throw GitClientError.commandFailed(
                arguments: arguments,
                status: process.terminationStatus,
                stderr: trimmedText(result.stderr) ?? ""
            )
        }
        return result
    }

    static let trustedGitExecutablePath: String? = {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else {
            return nil
        }

        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "git"]
        process.environment = [
            "LANG": "C",
            "LC_ALL": "C",
            "PATH": "/usr/bin:/bin",
        ]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        // This one-time probe sits in front of every Git command, so it gets
        // its own deadline: a blocked xcrun (for example a first-launch or
        // license prompt on a fresh host) fails Git closed instead of wedging
        // every inspection behind this initializer.
        let deadline = Date().addingTimeInterval(15)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.25)
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard
            process.terminationStatus == 0,
            data.count <= 4_096,
            let rawPath = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            rawPath.hasPrefix("/"),
            !rawPath.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            return nil
        }

        let resolvedPath = URL(fileURLWithPath: rawPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        return FileManager.default.isExecutableFile(atPath: resolvedPath)
            ? resolvedPath
            : nil
    }()

    private static func sandboxProfile(gitExecutablePath: String) -> String {
        let escapedPath = gitExecutablePath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (literal "/dev/null"))
        (deny network*)
        (deny process-exec)
        (allow process-exec (literal "\(escapedPath)"))
        """
    }

    private static func isSafeConfigurationKey(_ key: String) -> Bool {
        !key.isEmpty
            && !key.contains("=")
            && !key.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
    }

    private func parsePath(
        from result: GitCommandOutput,
        relativeTo repositoryURL: URL,
        arguments: [String]
    ) throws -> String {
        guard
            !result.stdoutWasTruncated,
            let text = Self.trimmedText(result.stdout),
            !text.isEmpty,
            !text.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw GitClientError.invalidOutput(arguments: arguments)
        }

        let url: URL
        if text.hasPrefix("/") {
            url = URL(fileURLWithPath: text)
        } else {
            url = repositoryURL.appendingPathComponent(text)
        }
        return url.standardizedFileURL.path
    }

    private func parseWorktrees(
        _ result: GitCommandOutput,
        boundary: ApprovedRootBoundary
    ) throws -> (inside: [GitWorktreeMetadata], outsideCount: Int) {
        let arguments = ["worktree", "list", "--porcelain"]
        guard
            !result.stdoutWasTruncated,
            let text = String(data: result.stdout, encoding: .utf8)
        else {
            throw GitClientError.invalidOutput(arguments: arguments)
        }

        var outsideCount = 0
        let inside = try text
            .components(separatedBy: "\n\n")
            .compactMap { block throws -> GitWorktreeMetadata? in
                var path: String?
                var head: String?
                var branch: String?
                var isBare = false
                var isDetached = false
                var lockReason: String?
                var pruneReason: String?

                for line in block.split(separator: "\n", omittingEmptySubsequences: true) {
                    let line = String(line)
                    if line.hasPrefix("worktree ") {
                        path = String(line.dropFirst("worktree ".count))
                    } else if line.hasPrefix("HEAD ") {
                        head = String(line.dropFirst("HEAD ".count))
                    } else if line.hasPrefix("branch ") {
                        branch = String(line.dropFirst("branch ".count))
                            .replacingOccurrences(of: "refs/heads/", with: "")
                    } else if line == "bare" {
                        isBare = true
                    } else if line == "detached" {
                        isDetached = true
                    } else if line.hasPrefix("locked") {
                        lockReason = Self.value(after: "locked", in: line)
                    } else if line.hasPrefix("prunable") {
                        pruneReason = Self.value(after: "prunable", in: line)
                    }
                }

                guard let path else {
                    return nil
                }
                guard
                    !path.isEmpty,
                    !path.unicodeScalars.contains(where: {
                        CharacterSet.controlCharacters.contains($0)
                    })
                else {
                    throw GitClientError.invalidOutput(arguments: arguments)
                }
                let canonicalPath: String
                do {
                    canonicalPath = try boundary.requireContained(
                        URL(fileURLWithPath: path)
                    ).path
                } catch GitClientError.pathOutsideApprovedRoots {
                    outsideCount += 1
                    return nil
                }
                return GitWorktreeMetadata(
                    path: canonicalPath,
                    head: head,
                    branch: branch,
                    isBare: isBare,
                    isDetached: isDetached,
                    lockReason: lockReason,
                    pruneReason: pruneReason
                )
            }
        return (inside, outsideCount)
    }

    private static func value(after key: String, in line: String) -> String? {
        guard line.count > key.count else {
            return nil
        }
        return String(line.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
    }

    private static func trimmedText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func originFingerprint(_ origin: String) -> String {
        sha256Hex(Data("origin:\(normalizedOrigin(origin))".utf8))
    }

    /// The fingerprints of every common way to write the same remote, so a
    /// session recorded with an SSH address matches a checkout that uses HTTPS.
    static func originFingerprints(_ origin: String) -> [String] {
        var forms = [origin]
        if let remote = remoteParts(origin) {
            forms += [
                "https://\(remote.host)/\(remote.path)", "http://\(remote.host)/\(remote.path)",
                "git@\(remote.host):\(remote.path)", "ssh://git@\(remote.host)/\(remote.path)",
            ]
        }
        var seen = Set<String>()
        return forms.map(originFingerprint).filter { seen.insert($0).inserted }
    }

    private static func remoteParts(_ origin: String) -> (host: String, path: String)? {
        let origin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        func cleaned(_ path: some StringProtocol) -> String { String(path.drop { $0 == "/" }) }
        if origin.contains("://") {
            guard let parts = URLComponents(string: origin), let host = parts.host, !host.isEmpty,
                  !cleaned(parts.path).isEmpty else { return nil }
            return (host, cleaned(parts.path))
        }
        // git@host:owner/repository; a plain file path has no host.
        guard !origin.hasPrefix("/"), let colon = origin.firstIndex(of: ":") else { return nil }
        let host = origin[..<colon].split(separator: "@").last.map(String.init) ?? ""
        let path = cleaned(origin[origin.index(after: colon)...])
        return host.isEmpty || path.isEmpty ? nil : (host, path)
    }

    private static func normalizedOrigin(_ origin: String) -> String {
        var value = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix(".git") {
            value.removeLast(4)
        }
        return value.lowercased()
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct ApprovedRootBoundary: Sendable {
    private let roots: [URL]

    init(approvedRoots: [URL]) throws {
        guard !approvedRoots.isEmpty else {
            throw GitClientError.invalidRepositoryMetadata("No approved roots")
        }

        var paths = Set<String>()
        var roots: [URL] = []
        for suppliedRoot in approvedRoots {
            let standardizedRoot = suppliedRoot.standardizedFileURL
            let values: URLResourceValues
            do {
                values = try standardizedRoot.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ])
            } catch {
                throw GitClientError.invalidRepositoryMetadata(
                    standardizedRoot.path
                )
            }
            guard
                values.isDirectory == true,
                values.isSymbolicLink != true
            else {
                throw GitClientError.invalidRepositoryMetadata(
                    standardizedRoot.path
                )
            }

            let canonicalRoot = standardizedRoot
                .resolvingSymlinksInPath()
                .standardizedFileURL
            if paths.insert(canonicalRoot.path).inserted {
                roots.append(canonicalRoot)
            }
        }
        self.roots = roots
    }

    func requireContained(_ candidate: URL) throws -> URL {
        let canonical = candidate
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard roots.contains(where: { Self.contains(canonical, in: $0) }) else {
            throw GitClientError.pathOutsideApprovedRoots(canonical.path)
        }
        return canonical
    }

    private static func contains(_ candidate: URL, in root: URL) -> Bool {
        let rootPath = root.path
        let candidatePath = candidate.path
        return rootPath == "/"
            || candidatePath == rootPath
            || candidatePath.hasPrefix(rootPath + "/")
    }
}

private struct GitRepositoryContext: Sendable {
    let gitDirectory: URL
    let commonDirectory: URL
    let configurationFiles: [URL]
}

struct GitCommandOutput: Sendable {
    let stdout: Data
    let stderr: Data
    let stdoutSHA256: String
    let stdoutWasTruncated: Bool
    let stderrWasTruncated: Bool
}

private struct CollectedOutput: Sendable {
    let data: Data
    let sha256: String
    let wasTruncated: Bool
}

private final class CappedOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()
    private var hasher = SHA256()
    private var wasTruncated = false
    private var isFinished = false

    init(limit: Int) {
        self.limit = limit
    }

    func drain(_ handle: FileHandle) {
        while true {
            let chunk: Data
            do {
                guard let next = try handle.read(upToCount: 16_384), !next.isEmpty else {
                    return
                }
                chunk = next
            } catch {
                return
            }

            lock.withLock {
                hasher.update(data: chunk)
                let remaining = max(0, limit - data.count)
                if remaining > 0 {
                    data.append(chunk.prefix(remaining))
                }
                if chunk.count > remaining {
                    wasTruncated = true
                }
            }
        }
    }

    func finish() -> CollectedOutput {
        lock.withLock {
            precondition(!isFinished)
            isFinished = true
            let digest = hasher.finalize()
            return CollectedOutput(
                data: data,
                sha256: digest.map { String(format: "%02x", $0) }.joined(),
                wasTruncated: wasTruncated
            )
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = self.components
        return TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
