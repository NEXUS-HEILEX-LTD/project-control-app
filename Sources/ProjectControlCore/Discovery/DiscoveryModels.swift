import Foundation

public enum GitMarkerKind: String, Codable, Sendable {
    case directory
    case file
}

public struct DiscoveredRepository: Hashable, Codable, Sendable {
    public let workspaceURL: URL
    public let markerKind: GitMarkerKind

    public init(workspaceURL: URL, markerKind: GitMarkerKind) {
        self.workspaceURL = workspaceURL.standardizedFileURL
        self.markerKind = markerKind
    }
}

public struct GitWorktreeMetadata: Hashable, Codable, Sendable {
    public let path: String
    public let head: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let lockReason: String?
    public let pruneReason: String?

    public init(
        path: String,
        head: String?,
        branch: String?,
        isBare: Bool,
        isDetached: Bool,
        lockReason: String?,
        pruneReason: String?
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.lockReason = lockReason
        self.pruneReason = pruneReason
    }
}

/// One commit, for display: when it was made and its subject line.
public struct GitCommitSummary: Hashable, Codable, Sendable {
    public let committedAt: Date
    public let subject: String
    public init(committedAt: Date, subject: String) {
        self.committedAt = committedAt; self.subject = subject
    }
}

/// A tag, which is how a repository names a version, and when it was made.
public struct GitTag: Hashable, Codable, Sendable {
    public let name: String
    public let createdAt: Date
    public init(name: String, createdAt: Date) { self.name = name; self.createdAt = createdAt }
}

/// What is going on in a checkout, for display. Evidence and fingerprints do
/// not depend on it, so a part that cannot be read is left out, not an error.
public struct GitActivity: Hashable, Codable, Sendable {
    /// Tracked files that differ from the last commit, staged or not.
    public var changedFiles: Int
    public var untrackedFiles: Int
    /// The newest commits on the current branch, newest first.
    public var recentCommits: [GitCommitSummary]
    /// When every commit of the last 30 days on this branch was made, also
    /// those beyond `recentCommits`.
    public var commitTimes: [Date]
    /// The newest tags of the repository, newest first.
    public var tags: [GitTag]
    /// The branch this one tracks, and how far apart they were at the last fetch.
    public var upstream: String?
    public var ahead: Int?
    public var behind: Int?

    public init(changedFiles: Int = 0, untrackedFiles: Int = 0, recentCommits: [GitCommitSummary] = [],
                commitTimes: [Date]? = nil, tags: [GitTag] = [], upstream: String? = nil, ahead: Int? = nil, behind: Int? = nil) {
        self.changedFiles = changedFiles; self.untrackedFiles = untrackedFiles
        self.recentCommits = recentCommits
        self.commitTimes = commitTimes ?? recentCommits.map(\.committedAt); self.tags = tags
        self.upstream = upstream; self.ahead = ahead; self.behind = behind
    }

    public var lastCommit: GitCommitSummary? { recentCommits.first }
    public var uncommittedFiles: Int { changedFiles + untrackedFiles }
    public func commits(since date: Date) -> [GitCommitSummary] { recentCommits.filter { $0.committedAt > date } }
}

public struct GitRepositoryMetadata: Hashable, Codable, Sendable {
    public let topLevel: String
    public let gitDirectory: String
    public let gitCommonDirectory: String
    public let head: String?
    public let branch: String?
    public let isDirty: Bool
    public let dirtyFingerprint: String
    public let statusWasTruncated: Bool
    public let originURL: String?
    public let identityFingerprint: String
    public let isLinkedWorktree: Bool
    public let worktrees: [GitWorktreeMetadata]
    /// Other checkouts of this repository that lie outside the approved
    /// folders. They are counted and never read.
    public let outsideWorktreeCount: Int
    public let activity: GitActivity?

    public init(
        topLevel: String,
        gitDirectory: String,
        gitCommonDirectory: String,
        head: String?,
        branch: String?,
        isDirty: Bool,
        dirtyFingerprint: String,
        statusWasTruncated: Bool,
        originURL: String?,
        identityFingerprint: String,
        isLinkedWorktree: Bool,
        worktrees: [GitWorktreeMetadata],
        outsideWorktreeCount: Int = 0,
        activity: GitActivity? = nil
    ) {
        self.topLevel = topLevel
        self.gitDirectory = gitDirectory
        self.gitCommonDirectory = gitCommonDirectory
        self.head = head
        self.branch = branch
        self.isDirty = isDirty
        self.dirtyFingerprint = dirtyFingerprint
        self.statusWasTruncated = statusWasTruncated
        self.originURL = originURL
        self.identityFingerprint = identityFingerprint
        self.isLinkedWorktree = isLinkedWorktree
        self.worktrees = worktrees
        self.outsideWorktreeCount = outsideWorktreeCount
        self.activity = activity
    }
}
