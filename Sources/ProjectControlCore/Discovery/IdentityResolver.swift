import Foundation

public struct RepositoryIdentityInput: Hashable, Sendable {
    public let workspacePath: String
    public let gitCommonDirectory: String
    public let repositoryFingerprint: String

    public init(
        workspacePath: String,
        gitCommonDirectory: String,
        repositoryFingerprint: String
    ) {
        self.workspacePath = Self.normalizePath(workspacePath)
        self.gitCommonDirectory = Self.normalizePath(gitCommonDirectory)
        self.repositoryFingerprint = repositoryFingerprint
    }

    private static func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

public struct ProjectIdentityAlias: Hashable, Sendable {
    public let workspacePath: String
    public let repositoryFingerprint: String

    public init(workspacePath: String, repositoryFingerprint: String) {
        self.workspacePath = URL(fileURLWithPath: workspacePath).standardizedFileURL.path
        self.repositoryFingerprint = repositoryFingerprint
    }
}

public struct KnownProjectIdentity: Hashable, Sendable {
    public let projectID: String
    public let userConfirmedWorkspacePaths: Set<String>
    public let workspacePaths: Set<String>
    public let gitCommonDirectories: Set<String>
    public let aliases: Set<ProjectIdentityAlias>
    public let repositoryFingerprints: Set<String>

    public init(
        projectID: String,
        userConfirmedWorkspacePaths: Set<String> = [],
        workspacePaths: Set<String> = [],
        gitCommonDirectories: Set<String> = [],
        aliases: Set<ProjectIdentityAlias> = [],
        repositoryFingerprints: Set<String> = []
    ) {
        self.projectID = projectID
        self.userConfirmedWorkspacePaths = Self.normalizePaths(userConfirmedWorkspacePaths)
        self.workspacePaths = Self.normalizePaths(workspacePaths)
        self.gitCommonDirectories = Self.normalizePaths(gitCommonDirectories)
        self.aliases = aliases
        self.repositoryFingerprints = repositoryFingerprints
    }

    private static func normalizePaths(_ paths: Set<String>) -> Set<String> {
        Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    }
}

public enum IdentityMatchBasis: String, Hashable, Sendable {
    case userConfirmedMapping
    case exactWorkspacePath
    case exactGitCommonDirectory
    case priorAliasAndFingerprint
}

public enum IdentityCandidateBasis: String, Hashable, Sendable {
    case repositoryFingerprintOnly
}

public struct IdentityCandidate: Hashable, Sendable {
    public let projectID: String
    public let basis: IdentityCandidateBasis

    public init(projectID: String, basis: IdentityCandidateBasis) {
        self.projectID = projectID
        self.basis = basis
    }
}

public enum IdentityResolution: Hashable, Sendable {
    case matched(projectID: String, basis: IdentityMatchBasis)
    case candidate([IdentityCandidate])
    case conflict(projectIDs: [String], basis: IdentityMatchBasis)
}

/// Resolves discovery evidence without relying on display names or folder names.
public struct IdentityResolver: Sendable {
    public init() {}

    public func resolve(
        _ input: RepositoryIdentityInput,
        among knownProjects: [KnownProjectIdentity]
    ) -> IdentityResolution {
        let priorityChecks: [(IdentityMatchBasis, (KnownProjectIdentity) -> Bool)] = [
            (
                .userConfirmedMapping,
                { $0.userConfirmedWorkspacePaths.contains(input.workspacePath) }
            ),
            (
                .exactWorkspacePath,
                { $0.workspacePaths.contains(input.workspacePath) }
            ),
            (
                .exactGitCommonDirectory,
                { $0.gitCommonDirectories.contains(input.gitCommonDirectory) }
            ),
            (
                .priorAliasAndFingerprint,
                {
                    $0.aliases.contains(
                        ProjectIdentityAlias(
                            workspacePath: input.workspacePath,
                            repositoryFingerprint: input.repositoryFingerprint
                        )
                    )
                }
            ),
        ]

        for (basis, matches) in priorityChecks {
            let projectIDs = knownProjects
                .filter(matches)
                .map(\.projectID)
                .sorted()

            if projectIDs.count == 1, let projectID = projectIDs.first {
                return .matched(projectID: projectID, basis: basis)
            }
            if projectIDs.count > 1 {
                return .conflict(projectIDs: projectIDs, basis: basis)
            }
        }

        let candidates = knownProjects
            .filter { $0.repositoryFingerprints.contains(input.repositoryFingerprint) }
            .map {
                IdentityCandidate(
                    projectID: $0.projectID,
                    basis: .repositoryFingerprintOnly
                )
            }
            .sorted { $0.projectID < $1.projectID }

        return .candidate(candidates)
    }
}
