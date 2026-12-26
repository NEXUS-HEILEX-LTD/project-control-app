import Foundation

/// One commit that a session in the cloud made: the way it talks to this Mac.
public struct CloudCommit: Equatable, Identifiable, Sendable {
    public let id: String
    public let date: Date
    public let subject: String
    /// What it says below the subject, without the lines for programs.
    public let words: String
    public let report: WorkReport?
    /// The session that made it, where the commit names its page.
    let session: String?

    init(id: String, date: Date, subject: String, message: String) {
        self.id = id; self.date = date
        self.subject = AgentSessionRecord.displayTitle(subject, fallback: "A commit without a message")
        report = WorkReport.read(message.isEmpty ? subject : message)
        let own = message.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let line = line.trimmingCharacters(in: .whitespaces), lower = line.lowercased()
            return !lower.hasPrefix("status:") && !lower.hasPrefix("co-authored-by:") && !lower.hasPrefix("signed-off-by:")
                && !(line.split(separator: " ").count < 3 && line.contains("://"))
        }
        words = CloudSession.shortened(own.joined(separator: "\n"))
        session = CloudAddress.sessions(in: message).first
    }
}

public struct CloudFile: Equatable, Identifiable, Sendable {
    public let path: String
    /// Nil for a file that is not text.
    public let added: Int?
    public let removed: Int?
    public var id: String { path }
}

/// What the branch of a session shows.
public struct CloudNews: Equatable, Sendable {
    public var branch: String
    public var tip: String
    /// The commit its own work begins after.
    public var base: String
    public var count: Int
    /// Newest first, and not all of a long row.
    public var commits: [CloudCommit]
    public var files: [CloudFile]
}

/// What came of bringing the work home.
public enum CloudHome: Equatable, Sendable {
    /// The project's files are the work now.
    case open(branch: String)
    /// The branch is there, and the files stayed as they were, for this reason.
    case beside(branch: String, reason: String)
}

/// The one way both clouds share: a session pushes its branch to GitHub, and
/// this Mac fetches it. It uses the owner's own Git with their sign-in to
/// GitHub, and only in folders they trust. Nothing here commits, pushes, or
/// deletes, no hook of the repository runs, and nothing asks for a password.
public struct CloudGit: Sendable {
    public let folder: String
    private let environment: [String: String]
    private let reader = GitClient(timeout: .seconds(20), outputLimitBytes: 4 << 20)
    private var url: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    static let shownCommits = 100
    static let shownFiles = 400

    public init(folder: String, environment: [String: String]) {
        self.folder = folder; self.environment = Self.environment(environment)
    }

    /// The owner's own way to GitHub stays. What a surrounding Git would leave
    /// behind goes: it leads to another repository.
    static func environment(_ base: [String: String]) -> [String: String] {
        let own: Set = ["GIT_SSH", "GIT_SSH_COMMAND", "GIT_SSH_VARIANT", "GIT_SSL_CAINFO", "GIT_SSL_CAPATH", "GIT_CONFIG_GLOBAL"]
        return base.filter { !$0.key.hasPrefix("GIT_") || own.contains($0.key) }
            .merging(["GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never", "SSH_ASKPASS_REQUIRE": "never", "GIT_PAGER": "cat", "LC_ALL": "C"]) { $1 }
    }

    /// A program of the owner's repository could run through these.
    private static let quiet = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "maintenance.auto=false", "-c", "gc.auto=0",
        "-c", "protocol.ext.allow=never", "-c", "advice.detachedHead=false"]

    /// The owner's own Git, for what the network or their files need.
    @discardableResult
    private func own(_ arguments: [String], timeout: Double = 120) async throws -> String {
        guard let git = GitClient.trustedGitExecutablePath else { throw AgentRuntimeError.unavailable("Git was not found on this Mac.") }
        let answer = try await CloudProcess.run(git, Self.quiet + arguments, in: folder, environment: environment, timeout: timeout)
        guard answer.code == 0 else { throw AgentRuntimeError.unavailable(answer.code == nil ? "Git did not get an answer in time." : "Git says: \(Self.reason(answer.errors))") }
        return answer.output
    }

    /// Git's own reason, without its advice.
    private static func reason(_ text: String) -> String {
        let lines = TerminalText.plain(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
        let first = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") || $0.hasPrefix("ERROR:") } ?? lines.last ?? "nothing"
        return FleetBrief.line(first, 300)
    }

    /// Reads the repository without the network, and changes nothing.
    private func read(_ arguments: [String], failing: Set<Int32> = [1, 128]) async throws -> String? {
        try await reader.optionalText(command: arguments, in: url, acceptedFailureStatuses: failing, configurationOverrides: [])
    }

    /// The same for what others wrote: a letter in it may be no letter at all.
    private func text(_ arguments: [String]) async throws -> String {
        String(decoding: try await reader.run(arguments, in: url, configurationOverrides: []).stdout, as: UTF8.self)
    }

    // MARK: Reading along

    /// The branches on GitHub with their last commits.
    public func branches() async throws -> [String: String] {
        var branches: [String: String] = [:]
        for line in try await own(["ls-remote", "--heads", "origin"], timeout: 60).split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count == 2, parts[1].hasPrefix("refs/heads/"), Self.isCommit(parts[0]) else { continue }
            branches[String(parts[1].dropFirst(11))] = String(parts[0])
        }
        return branches
    }

    /// The branch of a session: the one it was told to use, or one that has the
    /// session's own ID in its name.
    static func branch(of session: CloudSession, in branches: [String: String]) -> String? {
        if branches[session.branch] != nil { return session.branch }
        guard let id = session.nativeID?.split(separator: "_").last, id.count >= 12 else { return nil }
        return branches.keys.filter { $0.localizedCaseInsensitiveContains(id) }.min()
    }

    /// Looks whether something new has come. Nil: nothing of it is on GitHub.
    /// `known`: what was read last, and is not read twice.
    public func news(of session: CloudSession, in branches: [String: String], known: CloudNews? = nil) async throws -> CloudNews? {
        guard let branch = Self.branch(of: session, in: branches), Self.isBranch(branch), let tip = branches[branch] else { return nil }
        if let known, known.tip == tip, known.branch == branch { return known }
        var references = ["+refs/heads/\(branch):\(Self.remote(branch))"]
        // Where it began may have moved on since the owner fetched last.
        if session.base == nil, let start = session.startBranch, start != branch, Self.isBranch(start), branches[start] != nil { references.append("+refs/heads/\(start):\(Self.remote(start))") }
        try await fetch(references)
        guard let tip = try await read(["rev-parse", "--verify", Self.remote(branch)]) else { return nil }
        let base = try await base(of: session, tip: tip)
        let log = try await text(["log", "--max-count=\(Self.shownCommits)", "--no-show-signature", "--no-color", "--format=%x1e%H%x00%ct%x00%s%x00%b", "\(base)..\(tip)", "--"])
        let count = try await read(["rev-list", "--count", "\(base)..\(tip)", "--"]).flatMap(Int.init) ?? 0
        let changes = try await text(["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", base, tip, "--"])
        return CloudNews(branch: branch, tip: tip, base: base, count: count, commits: Self.commits(log), files: Self.files(changes))
    }

    private func fetch(_ references: [String]) async throws {
        try await own(["fetch", "--quiet", "--no-tags", "--no-prune", "--no-prune-tags", "--no-recurse-submodules", "--no-write-fetch-head", "origin"] + references)
    }

    /// The commit its work begins after: the last one that it shares with where
    /// it began. The nearer one counts, because GitHub may have more.
    private func base(of session: CloudSession, tip: String) async throws -> String {
        if let base = session.base, Self.isCommit(base[...]), try await isWithin(base, tip) { return base }
        var nearest: (commit: String, count: Int)?
        for point in [session.startBranch.map(Self.remote), session.startCommit, "refs/remotes/origin/HEAD"].compactMap({ $0 }) {
            guard let shared = try await read(["merge-base", point, tip]), let count = try await read(["rev-list", "--count", "\(shared)..\(tip)", "--"]).flatMap(Int.init) else { continue }
            if nearest.map({ count < $0.count }) ?? true { nearest = (shared, count) }
        }
        if let nearest { return nearest.commit }
        // It shares nothing with this Mac, so only its last commit is shown.
        return try await read(["rev-parse", "--verify", "--quiet", "\(tip)^"]) ?? tip
    }

    static func commits(_ log: String) -> [CloudCommit] {
        log.split(separator: "\u{1e}").compactMap { entry in
            let parts = entry.split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, isCommit(parts[0][...]), let seconds = TimeInterval(parts[1]) else { return nil }
            return CloudCommit(id: parts[0], date: Date(timeIntervalSince1970: seconds), subject: parts[2], message: parts[3].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func files(_ changes: String) -> [CloudFile] {
        changes.split(separator: "\0").prefix(shownFiles).compactMap { entry in
            let parts = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[2].isEmpty else { return nil }
            return CloudFile(path: ApprovalDisplay.visible(String(parts[2])).text, added: Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)), removed: Int(parts[1]))
        }
    }

    // MARK: Bringing it home

    /// Makes the branch of a session one of this Mac, and opens it if nothing
    /// of the owner's could get lost. Uncommitted work is never touched.
    public func bringHome(_ session: CloudSession, opens: Bool) async throws -> CloudHome {
        let branch = session.branch, remote = Self.remote(branch), own = "refs/heads/\(branch)"
        guard Self.isBranch(branch) else { throw AgentRuntimeError.unavailable("The name of its branch cannot be used here.") }
        try await fetch(["+refs/heads/\(branch):\(remote)"])
        let current = try await read(["symbolic-ref", "--quiet", "--short", "HEAD"])
        let obstacle = try await hindrance()
        if current == branch {
            // Its files are open here already.
            if try await isWithin(remote, own) { return .open(branch: branch) }
            guard try await isWithin(own, remote) else { return .beside(branch: branch, reason: Self.ownCommits(branch)) }
            if let obstacle { return .beside(branch: branch, reason: obstacle) }
            try await self.own(["merge", "--ff-only", "--quiet", remote], timeout: 600)
            return .open(branch: branch)
        }
        if try await read(["rev-parse", "--verify", "--quiet", own]) == nil {
            try await self.own(["branch", "--quiet", "--track", branch, remote])
        } else if try await !isWithin(remote, own) {
            guard try await isWithin(own, remote) else { return .beside(branch: branch, reason: Self.ownCommits(branch)) }
            // Only forward, and never while it is open in another folder.
            try await self.own(["fetch", "--quiet", "--no-tags", "--no-prune", "--no-prune-tags", "--no-write-fetch-head", ".", "\(remote):\(own)"])
        }
        guard opens else { return .beside(branch: branch, reason: "") }
        if let obstacle { return .beside(branch: branch, reason: obstacle) }
        do { try await self.own(["switch", "--quiet", "--no-guess", branch], timeout: 600) }
        catch { return .beside(branch: branch, reason: error.localizedDescription) }
        return .open(branch: branch)
    }

    private static func ownCommits(_ branch: String) -> String { "Your own branch “\(FleetBrief.line(branch, 100))” has commits that the cloud does not have. Put the two together yourself." }

    /// Why the files of the project have to stay as they are.
    private func hindrance() async throws -> String? {
        let status = try await own(["status", "--porcelain=v2", "-z", "--untracked-files=no"], timeout: 60)
        if !status.isEmpty { return "There is work in this project that is not committed, so its files stay as they are." }
        guard let folder = try await read(["rev-parse", "--absolute-git-dir"]) else { return nil }
        let busy = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply"]
        return busy.contains { FileManager.default.fileExists(atPath: folder + "/" + $0) } ? "Git is in the middle of something in this project, so its files stay as they are." : nil
    }

    private func isWithin(_ older: String, _ newer: String) async throws -> Bool {
        do { _ = try await reader.run(["merge-base", "--is-ancestor", older, newer], in: url, configurationOverrides: []); return true }
        catch let GitClientError.commandFailed(_, status, _) where status == 1 || status == 128 { return false }
    }

    // MARK: Names

    static func remote(_ branch: String) -> String { "refs/remotes/origin/\(branch)" }
    static func isCommit(_ text: Substring) -> Bool { (text.count == 40 || text.count == 64) && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    /// A name that Git takes, and that can be nothing but a name on a command
    /// line.
    public static func isBranch(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 200 && !name.hasPrefix("-") && !name.hasPrefix("/") && !name.hasSuffix("/") && !name.hasSuffix(".") && !name.hasSuffix(".lock")
            && !name.contains("..") && !name.contains("//") && !name.contains("@{") && !name.contains("/.") && !name.hasPrefix(".") && name != "@"
            && !name.unicodeScalars.contains { $0.value <= 32 || $0.value == 127 || " ~^:?*[\\".unicodeScalars.contains($0) } && !ApprovalDisplay.visible(name).hadHidden
    }
}
