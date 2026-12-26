import Foundation

public enum RepositoryScannerError: Error, Equatable, Sendable {
    case rootDoesNotExist(String)
    case rootIsNotDirectory(String)
    case rootIsSymbolicLink(String)
    case directoryLimitExceeded(Int)
    case entryLimitExceeded(Int)
    case repositoryLimitExceeded(Int)
}

/// Finds Git repositories below roots that the caller has already approved.
///
/// Discovery is deliberately filesystem-only. It never opens repository content,
/// follows a symbolic link, or descends below a directory once a `.git` marker is
/// found.
/// What a scan of the approved folders found, and what it could not read.
public struct RepositoryDiscovery: Equatable, Sendable {
    public var repositories: [DiscoveredRepository]
    /// Approved folders that are not there now, for example on a disk that is
    /// not connected.
    public var missingRoots: [URL]
    /// Folders at or below an approved one that could not be listed.
    public var unreadableFolders: [String]

    public init(repositories: [DiscoveredRepository] = [], missingRoots: [URL] = [], unreadableFolders: [String] = []) {
        self.repositories = repositories
        self.missingRoots = missingRoots
        self.unreadableFolders = unreadableFolders
    }

    /// The folders that are there. Reading a repository checks every approved
    /// folder first, and refuses when one of them does not exist.
    public func available(_ approvedRoots: [URL]) -> [URL] {
        let missing = Set(missingRoots.map(\.path))
        return approvedRoots.filter { !missing.contains($0.standardizedFileURL.path) }
    }

    /// Why the scan proves nothing about projects it did not see. Empty when
    /// everything was read. Names no path: these are stored and published.
    public var gaps: [SourceWarning] {
        var gaps: [SourceWarning] = []
        if !missingRoots.isEmpty {
            gaps.append(SourceWarning(code: "root_missing", detail: "\(missingRoots.count) approved folder(s) could not be found."))
        }
        if !unreadableFolders.isEmpty {
            gaps.append(SourceWarning(code: "folder_unreadable", detail: "\(unreadableFolders.count) folder(s) could not be opened."))
        }
        return gaps
    }
}

public struct RepositoryScanner: Sendable {
    public static let defaultMaximumVisitedDirectories = 50_000
    public static let defaultMaximumVisitedEntries = 250_000
    public static let defaultMaximumRepositories = 10_000

    public static let defaultSkippedDirectoryNames: Set<String> = [
        ".git",
        ".build",
        ".cache",
        ".gradle",
        "Carthage",
        "DerivedData",
        "Pods",
        "node_modules",
        "vendor",
    ]

    public let skippedDirectoryNames: Set<String>
    public let maximumVisitedDirectories: Int
    public let maximumVisitedEntries: Int
    public let maximumRepositories: Int

    public init(
        skippedDirectoryNames: Set<String> = RepositoryScanner.defaultSkippedDirectoryNames,
        maximumVisitedDirectories: Int =
            RepositoryScanner.defaultMaximumVisitedDirectories,
        maximumVisitedEntries: Int = RepositoryScanner.defaultMaximumVisitedEntries,
        maximumRepositories: Int = RepositoryScanner.defaultMaximumRepositories
    ) {
        self.skippedDirectoryNames = skippedDirectoryNames
        self.maximumVisitedDirectories = max(1, maximumVisitedDirectories)
        self.maximumVisitedEntries = max(1, maximumVisitedEntries)
        self.maximumRepositories = max(1, maximumRepositories)
    }

    /// Finds the repositories, or throws when any folder could not be read.
    public func discover(in approvedRoots: [URL]) async throws -> [DiscoveredRepository] {
        let discovery = try await discoverAvailable(in: approvedRoots)
        if let missing = discovery.missingRoots.first {
            throw RepositoryScannerError.rootDoesNotExist(missing.path)
        }
        guard discovery.unreadableFolders.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        return discovery.repositories
    }

    /// Finds the repositories in every folder that can be read now, and names
    /// the folders that cannot: one disk that is not connected must not stop
    /// the others from being read.
    public func discoverAvailable(in approvedRoots: [URL]) async throws -> RepositoryDiscovery {
        let skippedDirectoryNames = skippedDirectoryNames
        // macOS may ask the owner about a folder, and holds the reading until they answer.
        return try await BlockingWork.shared.run {
            try Self.discoverSynchronously(
                in: approvedRoots,
                skippedDirectoryNames: skippedDirectoryNames,
                maximumVisitedDirectories: maximumVisitedDirectories,
                maximumVisitedEntries: maximumVisitedEntries,
                maximumRepositories: maximumRepositories
            )
        }
    }

    private static func discoverSynchronously(
        in approvedRoots: [URL],
        skippedDirectoryNames: Set<String>,
        maximumVisitedDirectories: Int,
        maximumVisitedEntries: Int,
        maximumRepositories: Int
    ) throws -> RepositoryDiscovery {
        let fileManager = FileManager.default
        var roots: [URL] = []
        var missingRoots: [URL] = []
        var unreadableFolders: [String] = []

        for suppliedRoot in approvedRoots {
            let root = suppliedRoot.standardizedFileURL
            guard fileManager.fileExists(atPath: root.path) else {
                missingRoots.append(root)
                continue
            }

            let values = try root.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            guard values.isSymbolicLink != true else {
                throw RepositoryScannerError.rootIsSymbolicLink(root.path)
            }
            guard values.isDirectory == true else {
                throw RepositoryScannerError.rootIsNotDirectory(root.path)
            }
            roots.append(root)
        }

        var repositories: [DiscoveredRepository] = []
        var repositoryPaths = Set<String>()
        var visitedRootPaths = Set<String>()
        var visitedDirectoryCount = 0
        var visitedEntryCount = 0

        for root in roots {
            try Task.checkCancellation()

            let rootPath = root.standardizedFileURL.path
            guard visitedRootPaths.insert(rootPath).inserted else {
                continue
            }

            try increment(
                &visitedDirectoryCount,
                maximum: maximumVisitedDirectories,
                error: .directoryLimitExceeded(maximumVisitedDirectories)
            )

            if let markerKind = gitMarkerKind(
                at: root.appendingPathComponent(".git"),
                fileManager: fileManager
            ) {
                try appendRepository(
                    DiscoveredRepository(workspaceURL: root, markerKind: markerKind),
                    to: &repositories,
                    repositoryPaths: &repositoryPaths,
                    maximumRepositories: maximumRepositories
                )
                continue
            }

            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .nameKey,
                ],
                options: [.skipsPackageDescendants],
                errorHandler: { url, _ in
                    unreadableFolders.append(url.standardizedFileURL.path)
                    return true
                }
            ) else {
                unreadableFolders.append(rootPath)
                continue
            }

            while let child = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                try increment(
                    &visitedEntryCount,
                    maximum: maximumVisitedEntries,
                    error: .entryLimitExceeded(maximumVisitedEntries)
                )

                let values = try child.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .nameKey,
                ])
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isDirectory == true else {
                    continue
                }

                try increment(
                    &visitedDirectoryCount,
                    maximum: maximumVisitedDirectories,
                    error: .directoryLimitExceeded(maximumVisitedDirectories)
                )

                let name = values.name ?? child.lastPathComponent
                if skippedDirectoryNames.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }

                if let markerKind = gitMarkerKind(
                    at: child.appendingPathComponent(".git"),
                    fileManager: fileManager
                ) {
                    try appendRepository(
                        DiscoveredRepository(
                            workspaceURL: child,
                            markerKind: markerKind
                        ),
                        to: &repositories,
                        repositoryPaths: &repositoryPaths,
                        maximumRepositories: maximumRepositories
                    )
                    enumerator.skipDescendants()
                }
            }
        }

        return RepositoryDiscovery(
            repositories: repositories.sorted {
                $0.workspaceURL.path.localizedStandardCompare($1.workspaceURL.path) == .orderedAscending
            },
            missingRoots: missingRoots,
            unreadableFolders: unreadableFolders
        )
    }

    private static func increment(
        _ count: inout Int,
        maximum: Int,
        error: RepositoryScannerError
    ) throws {
        guard count < maximum else {
            throw error
        }
        count += 1
    }

    private static func appendRepository(
        _ repository: DiscoveredRepository,
        to repositories: inout [DiscoveredRepository],
        repositoryPaths: inout Set<String>,
        maximumRepositories: Int
    ) throws {
        let path = repository.workspaceURL.standardizedFileURL.path
        guard repositoryPaths.insert(path).inserted else {
            return
        }
        guard repositories.count < maximumRepositories else {
            throw RepositoryScannerError.repositoryLimitExceeded(maximumRepositories)
        }
        repositories.append(repository)
    }

    private static func gitMarkerKind(
        at marker: URL,
        fileManager: FileManager
    ) -> GitMarkerKind? {
        guard fileManager.fileExists(atPath: marker.path) else {
            return nil
        }

        guard let values = try? marker.resourceValues(forKeys: [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]), values.isSymbolicLink != true else {
            return nil
        }

        if values.isDirectory == true {
            return .directory
        }
        if values.isRegularFile == true {
            return .file
        }
        return nil
    }
}
