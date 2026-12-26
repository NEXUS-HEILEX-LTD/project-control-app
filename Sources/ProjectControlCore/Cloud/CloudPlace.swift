import Foundation

/// What a project's folder has for a cloud, read from its Git repository on
/// this Mac. It uses no network and changes nothing.
public struct CloudPlace: Equatable, Sendable {
    public var repository: CloudRepository?
    /// The branch that is open here. Nil: none is.
    public var branch: String?
    public var commit: String?
    /// Commits of that branch which are only on this Mac. Nil: the whole branch
    /// is, as far as this Mac knows.
    public var unpushed: Int?
    /// Files with changes that are not committed.
    public var uncommitted = 0
    /// Why nothing from here can run in a cloud, in plain words.
    public var obstacle: String?

    public init(repository: CloudRepository? = nil, branch: String? = nil, commit: String? = nil, unpushed: Int? = nil, uncommitted: Int = 0, obstacle: String? = nil) {
        self.repository = repository; self.branch = branch; self.commit = commit; self.unpushed = unpushed; self.uncommitted = uncommitted; self.obstacle = obstacle
    }

    /// What a cloud does not get, because it is only on this Mac.
    public var missing: String? {
        guard obstacle == nil else { return nil }
        let files = uncommitted == 0 ? nil : "\(uncommitted) changed file\(uncommitted == 1 ? "" : "s")"
        guard let branch else { return "No branch is open here, so it begins with the main branch on GitHub." }
        guard let unpushed else {
            return "GitHub does not have the branch “\(FleetBrief.line(branch, 60))” yet, so it begins from an earlier point. Push the branch first if it should have your last commits."
        }
        let parts = [unpushed == 0 ? nil : "\(unpushed) commit\(unpushed == 1 ? "" : "s")", files].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return "Only on this Mac: \(parts.joined(separator: " and ")). It begins from what is on GitHub."
    }

    static let noRepository = "This project has no Git repository. A cloud takes a project's files from GitHub, and brings its work back there."
    static let noCommit = "This project's Git repository has no commit yet, so GitHub has nothing of it."
    static let noGitHub = "This project's Git repository has no “origin” on github.com. A cloud takes the files from there, and only from there its work comes back to this Mac."

    public static func read(_ folder: String, git: GitClient = GitClient()) async -> CloudPlace {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder) else { return CloudPlace(obstacle: "The folder of this project is not there: \(FleetBrief.line(folder, 200))") }
        func text(_ command: [String], _ filters: [String] = []) async -> String? {
            (try? await git.optionalText(command: command, in: url, acceptedFailureStatuses: [1, 2, 128], configurationOverrides: filters)) ?? nil
        }
        guard await text(["rev-parse", "--is-inside-work-tree"]) == "true" else { return CloudPlace(obstacle: noRepository) }
        guard let commit = await text(["rev-parse", "--verify", "HEAD"]) else { return CloudPlace(obstacle: noCommit) }
        // As it is written, and as Git reads it with the owner's shortcuts.
        let written = await text(["config", "--get", "remote.origin.url"])
        var repository = written.flatMap(CloudRepository.init(remote:))
        if repository == nil { repository = await text(["remote", "get-url", "origin"]).flatMap(CloudRepository.init(remote:)) }
        guard let repository else { return CloudPlace(commit: commit, obstacle: noGitHub) }
        var place = CloudPlace(repository: repository, branch: await text(["symbolic-ref", "--quiet", "--short", "HEAD"]), commit: commit)
        if let branch = place.branch, await text(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(branch)"]) != nil {
            place.unpushed = await text(["rev-list", "--count", "refs/remotes/origin/\(branch)..HEAD"]).flatMap(Int.init)
        }
        if let filters = try? await git.neutralizingFilterConfiguration(in: url),
           let status = try? await git.run(["status", "--porcelain=v2", "-z", "--untracked-files=normal"], in: url, configurationOverrides: filters) {
            place.uncommitted = DirtyStateFingerprint.fileCounts(in: status.stdout).uncommittedFiles
        }
        return place
    }
}
