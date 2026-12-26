import Foundation

/// A branch of its own for one session on this Mac, with a folder of its own: a
/// second checkout of the project's repository. What the session does there
/// changes nothing in the project's folder until the owner takes it in, so any
/// number of them can work on one project at the same time.
public struct WorkCopy: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// The folder of the project on this Mac that it was made from.
    public let origin: String
    /// The top of the copy.
    public let root: String
    /// The folder in it that stands for `origin`. It lies below the top where
    /// the project is a part of a larger repository.
    public let folder: String
    /// The branch that is open in it now.
    public var branch: String
    /// The one that was made for it. No other branch is ever deleted with it.
    public let ownBranch: String
    /// The branch that was open in the project's folder when it was made. Nil:
    /// none was.
    public let startBranch: String?
    public let startCommit: String
    public var title: String
    public let provider: AgentProvider
    public let madeAt: Date
    /// The tool's own name for the session that works in it, once it said so.
    public var session: String?
    /// The last commit that was taken into the project's branch, which branch
    /// that was, and the commit there that has it since. Whether it is still
    /// there only Git can say: the owner can have undone it.
    public var homeTip: String?
    public var homeBranch: String?
    public var homeCommit: String?
    public var homeAt: Date?
    public var request: PullRequest?
    /// The folder is gone. What is known stays, so that its sessions still
    /// belong to the project.
    public var removedAt: Date?

    public init(id: String = "copy-" + UUID().uuidString.lowercased(), origin: String, root: String, folder: String, branch: String, startBranch: String?,
                startCommit: String, title: String, provider: AgentProvider, madeAt: Date = Date()) {
        self.id = id; self.origin = origin; self.root = root; self.folder = folder; self.branch = branch; ownBranch = branch; self.startBranch = startBranch
        self.startCommit = startCommit; self.title = title; self.provider = provider; self.madeAt = madeAt
    }

    public var isThere: Bool { removedAt == nil }
    /// The ID the lists of this app use for its session.
    public var recordID: String? { session.map { AgentSessionRecord.identifier(provider: provider, nativeID: $0) } }
    /// The top of the repository that it was made from.
    var top: String { String(origin.dropLast(folder.count - root.count)) }
}

/// Leads from a folder in a copy to the one in the project that it stands for.
public struct CopyOrigins: Equatable, Sendable {
    private let tops: [String: String]

    public init(_ copies: some Sequence<WorkCopy> = []) {
        tops = Dictionary(copies.map { ($0.root, $0.top) }, uniquingKeysWith: { first, _ in first })
    }

    /// The top of the copy that a folder lies in.
    public func root(of folder: String) -> String? {
        guard !tops.isEmpty else { return nil }
        var root = folder
        while !root.isEmpty, root != "/" {
            if tops[root] != nil { return root }
            root = (root as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The folder itself where it lies in no copy.
    public func origin(of folder: String) -> String { root(of: folder).flatMap { root in tops[root].map { $0 + folder.dropFirst(root.count) } } ?? folder }
}

/// Who a commit is by, where the owner's Git does not know it. It is said once,
/// and stays in this app: Git's own settings are left as they are.
public struct GitAuthor: Codable, Equatable, Sendable {
    public var name: String
    public var email: String
    public init(name: String, email: String) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines); self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Git leaves some letters out, and would take the rest.
    public var isUsable: Bool {
        !name.isEmpty && !email.isEmpty && name.count <= 200 && email.count <= 200 && email.contains("@") && !email.contains(" ")
            && !(name + email).unicodeScalars.contains { $0.value < 32 || $0.value == 127 || "<>".unicodeScalars.contains($0) }
    }
    var arguments: [String] { ["-c", "user.name=\(name)", "-c", "user.email=\(email)"] }
}

/// What is stored about the copies.
public struct CopyState: Codable, Equatable, Sendable {
    /// Newest first.
    public private(set) var copies: [WorkCopy]
    public var author: GitAuthor?
    /// Whether the owner told the last pull request to repair itself.
    public var repairs = false

    static let maximumCopies = 1_000

    public init(copies: [WorkCopy] = [], author: GitAuthor? = nil, repairs: Bool = false) { self.copies = copies; self.author = author; self.repairs = repairs }

    private enum CodingKeys: String, CodingKey { case copies, author, repairs }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(copies: try container.decodeIfPresent([WorkCopy].self, forKey: .copies) ?? [], author: try container.decodeIfPresent(GitAuthor.self, forKey: .author),
            repairs: try container.decodeIfPresent(Bool.self, forKey: .repairs) ?? false)
    }

    public subscript(id: String?) -> WorkCopy? { id.flatMap { id in copies.first { $0.id == id } } }

    public mutating func add(_ copy: WorkCopy) {
        copies.insert(copy, at: 0)
        // One whose folder is there is never forgotten for room.
        var places = Self.maximumCopies
        copies = copies.filter { copy in places -= 1; return places >= 0 || copy.isThere }
    }
    public mutating func change(_ id: String, _ change: (inout WorkCopy) -> Void) {
        if let index = copies.firstIndex(where: { $0.id == id }) { change(&copies[index]) }
    }
    public mutating func forget(_ id: String) { copies.removeAll { $0.id == id } }

    /// After a restore: no pull request repairs itself, and the folders on this
    /// Mac are those of now.
    mutating func forgetConsent(replacing current: CopyState?) {
        let now = current?.copies ?? [], known = Set(now.flatMap { [$0.id, $0.root] })
        copies = now + copies.filter { !known.contains($0.id) && !known.contains($0.root) }
        for index in copies.indices { copies[index].request?.forgetConsent() }
        repairs = false
        author = current?.author ?? author
    }
}

/// What a project's folder has for a branch of its own. Reading it uses no
/// network and changes nothing.
public struct CopyPlace: Equatable, Sendable {
    /// The branch that is open here. Nil: none is.
    public var branch: String?
    /// Files with changes that are not committed: a copy does not have them.
    public var uncommitted = 0
    /// Why there can be no copy, in plain words.
    public var obstacle: String?

    public init(branch: String? = nil, uncommitted: Int = 0, obstacle: String? = nil) { self.branch = branch; self.uncommitted = uncommitted; self.obstacle = obstacle }

    /// Where the session begins, and what it does not have.
    public var start: String {
        "It begins with the last commit of " + (branch.map { "“\(FleetBrief.line($0, 60))”" } ?? "this folder") + ", in a folder of its own."
            + (uncommitted == 0 ? "" : " \(uncommitted) changed file\(uncommitted == 1 ? " is" : "s are") not committed here, and will be missing there.")
    }

    static let noRepository = "This project has no Git repository, so a session cannot have a branch of its own. Ask a session here to set one up."
    static let noCommit = "This project's Git repository has no commit yet, so there is nothing that a branch could begin with."

    /// `list`: the owner's own names that Git leaves out everywhere.
    public static func read(_ folder: String, git: GitClient = GitClient(), ignoring list: String? = nil) async -> CopyPlace {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder) else { return CopyPlace(obstacle: "The folder of this project is not there: \(FleetBrief.line(folder, 200))") }
        func text(_ command: [String]) async -> String? {
            (try? await git.optionalText(command: command, in: url, acceptedFailureStatuses: [1, 2, 128], configurationOverrides: [])) ?? nil
        }
        guard await text(["rev-parse", "--is-inside-work-tree"]) == "true" else { return CopyPlace(obstacle: noRepository) }
        guard await text(["rev-parse", "--verify", "HEAD"]) != nil else { return CopyPlace(obstacle: noCommit) }
        var place = CopyPlace(branch: await text(["symbolic-ref", "--quiet", "--short", "HEAD"]))
        if let filters = try? await git.neutralizingFilterConfiguration(in: url),
           let status = try? await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=normal"], in: url, configurationOverrides: filters + GitClient.leavingOut(list)) {
            place.uncommitted = DirtyStateFingerprint.fileCounts(in: status.stdout).uncommittedFiles
        }
        return place
    }
}
