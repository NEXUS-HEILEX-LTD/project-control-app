import Foundation

/// The work in a copy, compared with the branch it goes back to.
public struct CopyWork: Equatable, Sendable {
    /// The branch that is open in the copy. Nil: none is.
    public var branch: String?
    public var tip: String
    /// The commit its own work begins after.
    public var base: String
    public var count: Int
    /// Newest first, and not all of a long row.
    public var commits: [CloudCommit]
    /// Everything changed since it began, committed or not.
    public var files: [CloudFile]
    public var uncommitted: Int
    /// The branch that is open in the project's folder now: there the work goes.
    public var target: String?
    /// How many commits that branch has more since then.
    public var behind: Int
    /// All of it is in a branch of the project.
    public var isHome: Bool
    /// That branch. Another one can be open in the project's folder by now.
    public var home: String?
    /// Where the project lies on GitHub.
    public var repository: CloudRepository?

    public init(branch: String?, tip: String, base: String, count: Int = 0, commits: [CloudCommit] = [], files: [CloudFile] = [], uncommitted: Int = 0,
                target: String? = nil, behind: Int = 0, isHome: Bool = false, home: String? = nil, repository: CloudRepository? = nil) {
        self.branch = branch; self.tip = tip; self.base = base; self.count = count; self.commits = commits; self.files = files
        self.uncommitted = uncommitted; self.target = target; self.behind = behind; self.isHome = isHome; self.home = home; self.repository = repository
    }

    public var hasWork: Bool { count > 0 || uncommitted > 0 }
    public var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    public var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }
}

public enum CopyProblem: Error, Equatable, LocalizedError, Sendable {
    /// The owner's Git does not know who a commit is by.
    case needsAuthor
    /// Both branches changed these files, so Git cannot put the two together.
    case conflicts([String], with: String)
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .needsAuthor: "Git does not know your name and e-mail yet. Every commit names who made it."
        case let .conflicts(files, target):
            "“\(FleetBrief.line(target, 80))” has changed the same places since: \(FleetBrief.line(files.prefix(4).joined(separator: ", "), 200))\(files.count > 4 ? ", and \(files.count - 4) more" : ""). Nothing was changed."
        case let .refused(reason): reason
        }
    }
}

/// A file that a merge could not put together.
public struct CopyConflict: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Git has marked both sides in it.
        case marks
        /// It has no marks, for example because it is no text. What the session
        /// had lies in the folder.
        case kept
        /// One side has deleted it, and the other one has changed it.
        case deletedThere, deletedHere
        case other
    }
    public let path: String
    public let kind: Kind

    public init(path: String, kind: Kind) { self.path = path; self.kind = kind }
}

/// Makes a copy, reads the work in it, and takes that work into the project's
/// branch. It uses the owner's own Git. Every change to the project's folder
/// goes forward to a commit that is complete already, so Git never stands in the
/// middle of a merge there, and work that is not committed is never touched.
public struct CopyGit: Sendable {
    public let copy: WorkCopy
    private let project: OwnGit
    private let own: OwnGit

    public init(_ copy: WorkCopy, environment: [String: String]) {
        self.copy = copy
        project = OwnGit(folder: copy.origin, environment: environment); own = OwnGit(folder: copy.root, environment: environment)
    }

    // MARK: Making one

    /// Where the copies lie: outside of every project, on a path without blanks,
    /// because some build tools cannot take one.
    public static func home(_ home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".project-control/copies", isDirectory: true)
    }

    /// Only plain letters: the name becomes a folder.
    static func plain(_ name: String) -> String {
        let name = String(name.folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.map { scalar -> Character in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_") ? Character(scalar) : "-"
        }.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return name.isEmpty ? "project" : name
    }

    /// A new branch from the last commit of what is open in `folder`, in a
    /// folder below `home`. `missing`: what it could not take along.
    public static func make(from folder: String, title: String, provider: AgentProvider, home: URL, environment: [String: String],
                            mark: String = CloudBrief.mark()) async throws -> (copy: WorkCopy, missing: [String]) {
        var origin = SessionListingState.canonicalFolder(folder)
        let git = OwnGit(folder: origin, environment: environment)
        guard let top = try await git.read(["rev-parse", "--show-toplevel"]), top.hasPrefix("/") else { throw CopyProblem.refused(CopyPlace.noRepository) }
        guard let commit = try await git.read(["rev-parse", "--verify", "HEAD"]) else { throw CopyProblem.refused(CopyPlace.noCommit) }
        // The way from the top to the folder, where the project is only a part.
        let below = try await git.read(["rev-parse", "--show-prefix"]).map { "/" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }.flatMap { $0 == "/" ? nil : $0 } ?? ""
        // A link can lead into the middle of a repository.
        if !origin.hasSuffix(below) { origin = SessionListingState.canonicalFolder(top + below) }
        let branch = CloudBrief.branch(for: title, provider, mark: mark)
        let place = home.appendingPathComponent(plain((top as NSString).lastPathComponent), isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The part of the branch's name behind the tool.
        let root = place.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(branch.split(separator: "/").last.map(String.init) ?? mark, isDirectory: true).path
        guard !FileManager.default.fileExists(atPath: root) else { throw CopyProblem.refused("There is a folder of this name already: \(root)") }
        let start = try await git.openBranch()
        do {
            try await git.run(["worktree", "add", "--quiet", "--no-track", "-b", branch, root, commit], timeout: 900)
            // The part of the repository that is the project may be missing in the last commit.
            guard FileManager.default.fileExists(atPath: root + below) else { throw CopyProblem.refused("This project's folder is in no commit yet, so there is nothing that a branch could begin with.") }
        } catch {
            // It was made a moment ago, so nothing is lost with it.
            _ = try? await git.answer(["worktree", "remove", "--force", root])
            if (try? await git.read(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"])) == commit { _ = try? await git.answer(["branch", "-D", branch]) }
            throw error
        }
        let copy = WorkCopy(origin: origin, root: root, folder: root + below, branch: branch, startBranch: start, startCommit: commit, title: title, provider: provider)
        return (copy, await CopyFiles.bringAlong(from: top, to: root))
    }

    // MARK: Reading its work

    public func work() async throws -> CopyWork {
        guard FileManager.default.fileExists(atPath: copy.root) else { throw CopyProblem.refused("The folder of this branch is gone.") }
        guard let shown = try await own.read(["rev-parse", "--verify", "HEAD"]) else { throw CopyProblem.refused("Its folder cannot be read as a Git repository.") }
        let target = try await project.openBranch(), goal = target.map { "refs/heads/" + $0 }, isAside = try await looksElsewhere()
        // What it did stands on its branch, whatever its folder shows meanwhile.
        let tip = isAside ? try await own.read(["rev-parse", "--verify", "--quiet", "refs/heads/\(copy.branch)"]) ?? shown : shown
        var work = CopyWork(branch: try await own.openBranch(), tip: tip, base: copy.startCommit, target: target)
        if let goal, let shared = try await own.read(["merge-base", goal, tip]) { work.base = shared }
        else if try await !own.isWithin(copy.startCommit, tip) { work.base = tip }
        // What was taken in is no new work, also when it went there as one commit.
        let keeper = try await keeper(target), isTaken = keeper != nil && copy.homeTip == tip
        if let home = copy.homeTip, !isTaken, keeper != nil, target == nil || keeper == target, try await own.isWithin(work.base, home), try await own.isWithin(home, tip) { work.base = home }
        if !isTaken, work.base != tip {
            work.count = try await own.read(["rev-list", "--count", "\(work.base)..\(tip)", "--"]).flatMap(Int.init) ?? 0
            work.commits = CloudGit.commits(try await own.text(["log", "--max-count=\(CloudGit.shownCommits)", "--no-show-signature", "--no-color", "--format=%x1e%H%x00%ct%x00%s%x00%b", "\(work.base)..\(tip)", "--"]))
        }
        if let goal { work.behind = try await own.read(["rev-list", "--count", "\(tip)..\(goal)", "--"]).flatMap(Int.init) ?? 0 }
        let place = URL(fileURLWithPath: copy.root, isDirectory: true), open = try await GitClient.working.workingChanges(in: place, ignoring: own.ignoreList())
        work.uncommitted = open?.files.count ?? 0
        // A merge that is in no commit yet is work too, also where it changes no file.
        if work.uncommitted == 0, try await own.isInTheMiddle(of: ["MERGE_HEAD"]) { work.uncommitted = 1 }
        let filters = try await GitClient.working.neutralizingFilterConfiguration(in: place), since = isTaken ? tip : work.base
        let changes = try await GitClient.working.run(["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", since] + (isAside ? [tip] : []) + ["--"], in: place, configurationOverrides: filters)
        work.files = CloudGit.files(String(decoding: changes.stdout, as: UTF8.self))
            + (open?.files ?? []).filter(\.isUntracked).prefix(CloudGit.shownFiles).map { CloudFile(path: ApprovalDisplay.visible($0.path).text, added: $0.added, removed: $0.removed) }
        work.isHome = !work.hasWork && (isTaken || tip != copy.startCommit || copy.homeTip != nil)
        work.home = !work.isHome ? nil : isTaken ? keeper : target
        // As it is written, and else as Git reads it with the owner's shortcuts.
        if let address = try await own.read(["config", "--get", "remote.origin.url"]) {
            work.repository = CloudRepository(remote: address)
            if work.repository == nil { work.repository = try await own.read(["remote", "get-url", "origin"]).flatMap(CloudRepository.init(remote:)) }
        }
        return work
    }

    /// No branch is open in its folder, and what it shows is on some branch
    /// already: its session only looks at that commit.
    private func looksElsewhere() async throws -> Bool {
        guard try await own.openBranch() == nil, let shown = try await own.read(["rev-parse", "--verify", "--quiet", "HEAD"]) else { return false }
        return try await isOnABranch(shown)
    }

    /// The branch that has what was taken in last: the one that is open in the
    /// project, or else the one it went into. Nil: the owner has undone it there.
    private func keeper(_ target: String?) async throws -> String? {
        guard let commit = copy.homeCommit else { return nil }
        for branch in [target, copy.homeBranch].compactMap({ $0 }) where try await project.isWithin(commit, "refs/heads/\(branch)") { return branch }
        return nil
    }

    // MARK: Committing

    /// Whether the owner's Git knows who a commit is by.
    public func knowsAuthor() async throws -> Bool { try await own.answer(["-c", "user.useConfigOnly=true", "var", "GIT_AUTHOR_IDENT"]).code == 0 }

    private func author(_ known: GitAuthor?) async throws -> [String] {
        if try await knowsAuthor() { return [] }
        guard let known, known.isUsable else { throw CopyProblem.needsAuthor }
        return known.arguments
    }

    /// Commits everything in the copy that is not committed, except what the
    /// owner or the project tells Git to ignore. Afterwards all of its work is on
    /// a branch. Returns whether there was something.
    @discardableResult
    public func commitRest(_ message: String, by known: GitAuthor?) async throws -> Bool {
        guard try await !own.isInTheMiddle(of: ["CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply"]) else {
            throw CopyProblem.refused("Git is in the middle of something in the folder of this branch. Ask the session to end it.")
        }
        let open = try await conflicts()
        guard open.isEmpty else { throw CopyProblem.refused(Self.unfinished(open)) }
        let isMerging = try await own.isInTheMiddle(of: ["MERGE_HEAD"])
        let status = try await own.run(["status", "--porcelain=v2", "-z", "--untracked-files=normal"], timeout: 120)
        // Git changes no branch in the middle of a merge, so there it comes last.
        if !isMerging { try await openBranch(isClean: status.isEmpty) }
        guard !status.isEmpty || isMerging else { return false }
        try await checkForRepositories()
        try await checkSubmodules()
        let author = try await author(known)
        try await own.run(["add", "--all", "--", "."], timeout: 600)
        try await own.run(author + ["commit", "--quiet", "--no-verify"] + (isMerging ? ["-m", mergeTitle()] : []) + ["-m", Self.message(message)], timeout: 600)
        if isMerging { try await openBranch(isClean: true) }
        return true
    }

    /// What Git has written down for the merge that was begun, in one line.
    private func mergeTitle() async throws -> String {
        let file = try await own.read(["rev-parse", "--absolute-git-dir"]).map { $0 + "/MERGE_MSG" }
        let line = file.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.split(separator: "\n").first
        return line.map { FleetBrief.line(String($0), 200) } ?? "Merge the project's branch"
    }

    /// A commit that is on no branch goes with the folder, and never gets to
    /// GitHub. So where a session has left its branch, for example to look at
    /// another commit, the branch goes forward to what the folder shows.
    private func openBranch(isClean: Bool) async throws {
        guard try await own.openBranch() == nil else { return }
        let mine = "refs/heads/\(copy.ownBranch)", isThere = try await own.read(["rev-parse", "--verify", "--quiet", mine]) != nil
        if copy.branch == copy.ownBranch {
            var goesForward = !isThere
            if isThere { goesForward = try await own.isWithin(mine, "HEAD") }
            if goesForward { try await own.run(["switch", "--quiet", "--no-guess", "-C", copy.ownBranch]); return }
        }
        // It only looks at another commit, so nothing is lost when the folder
        // shows its branch again.
        if isClean, try await looksElsewhere(), try await own.read(["rev-parse", "--verify", "--quiet", "refs/heads/\(copy.branch)"]) != nil {
            try await own.run(["switch", "--quiet", "--no-guess", "--no-overwrite-ignore", copy.branch], timeout: 600)
            return
        }
        throw CopyProblem.refused("No branch is open in the folder of this session, and what it did does not follow “\(FleetBrief.line(copy.ownBranch, 80))”. Ask it to put its work on that branch.")
    }

    /// Whether some branch has a commit, here or on GitHub.
    private func isOnABranch(_ commit: String) async throws -> Bool {
        let found = try await project.read(["for-each-ref", "--count=1", "--format=%(refname)", "--contains", commit, "refs/heads", "refs/remotes"])
        return found?.isEmpty == false
    }

    /// What a merge in the copy still waits for. Git says that of every file that
    /// nobody has added. A sandbox can keep a session from Git's own folder, so a
    /// file also counts as put together when it is gone, or when both sides had
    /// it, its marks are gone, and it is not simply what the session had before.
    public func conflicts() async throws -> [CopyConflict] {
        var sides: [String: [Int: (mode: Substring, id: Substring)]] = [:], paths: [String] = []
        for entry in try await own.text(["ls-files", "--unmerged", "-z"]).split(separator: "\0") {
            let parts = entry.split(separator: "\t", maxSplits: 1), facts = parts[0].split(separator: " ")
            guard parts.count == 2, facts.count == 3, let stage = Int(facts[2]) else { continue }
            let path = String(parts[1])
            if sides[path] == nil { paths.append(path) }
            sides[path, default: [:]][stage] = (facts[0], facts[1])
        }
        var open: [CopyConflict] = []
        for path in paths {
            if let kind = try await conflict(path, sides[path] ?? [:]) { open.append(CopyConflict(path: path, kind: kind)) }
        }
        return open
    }

    /// `sides`: 1 is what both began with, 2 the session's, and 3 the other one.
    private func conflict(_ path: String, _ sides: [Int: (mode: Substring, id: Substring)]) async throws -> CopyConflict.Kind? {
        // A name that is no text cannot be looked up.
        if path.contains("\u{FFFD}") { return .other }
        let place = copy.root + "/" + path
        guard let type = (try? FileManager.default.attributesOfItem(atPath: place))?[.type] as? FileAttributeType else { return nil }
        guard let mine = sides[2] else { return sides[1] == nil ? .other : .deletedHere }
        guard let theirs = sides[3] else { return sides[1] == nil ? .other : .deletedThere }
        guard type == .typeRegular, mine.mode.hasPrefix("100"), theirs.mode.hasPrefix("100"), let data = FileManager.default.contents(atPath: place) else { return .other }
        if data.prefix(8_000).contains(0) { return .kept }
        if Self.hasMarks(data) { return .marks }
        return try await own.run(["hash-object", "--", path]).trimmingCharacters(in: .whitespacesAndNewlines) == mine.id ? .kept : nil
    }

    /// Git writes these into a file that it could not put together. A project can
    /// want them longer than usual.
    static func hasMarks(_ data: Data) -> Bool {
        data.split(separator: UInt8(ascii: "\n")).contains { line in
            guard let sign = line.first, sign == UInt8(ascii: "<") || sign == UInt8(ascii: ">") else { return false }
            let rest = line.drop { $0 == sign }
            return line.count - rest.count >= 7 && rest.first == UInt8(ascii: " ")
        }
    }

    static func unfinished(_ files: [CopyConflict]) -> String {
        "A merge is not finished in the folder of this branch: \(FleetBrief.line(files.prefix(4).map(\.path).joined(separator: ", "), 200))\(files.count > 4 ? ", and \(files.count - 4) more" : ""). Ask the session to finish it."
            + (files.contains { $0.kind != .marks } ? " Where a file has no marks in it, it tells Git with “git add” or “git rm” what is right." : "")
    }

    // MARK: Repositories inside of it

    static func hasRepository(_ path: String) -> String {
        "“\(FleetBrief.line(path, 120))” has a Git repository of its own, so its files would not come along. Ask the session to take the folder “.git” out of it, or to have Git ignore it."
    }

    /// Git would only write down that there is one, and its files would stay
    /// behind.
    private func checkForRepositories() async throws {
        let names = try await GitClient.working.run(["ls-files", "--others", "--exclude-standard", "-z"], in: URL(fileURLWithPath: copy.root, isDirectory: true),
            configurationOverrides: GitClient.leavingOut(own.ignoreList()))
        // It lists files, and the folder only where it is another repository.
        if let inner = String(decoding: names.stdout, as: UTF8.self).split(separator: "\0").first(where: { $0.hasSuffix("/") }) { throw CopyProblem.refused(Self.hasRepository(String(inner.dropLast()))) }
    }

    /// What is not committed inside of a submodule would stay behind too.
    private func checkSubmodules() async throws {
        guard try await !submodules().isEmpty else { return }
        for line in try await own.run(["-c", "core.quotePath=false", "status", "--porcelain=v2", "--untracked-files=normal"], timeout: 120).split(separator: "\n") {
            // "1 .M S.MU <modes and commits> lib": M for changed, and U for new files in it.
            let facts = line.split(separator: " ", maxSplits: 8)
            guard facts.count == 9, facts[0] == "1", facts[2].hasPrefix("S"), facts[2].contains("M") || facts[2].contains("U") else { continue }
            throw CopyProblem.refused("The submodule “\(FleetBrief.line(String(facts[8]), 120))” has work that is not committed, so it would not come along. Ask the session to commit it there and to push it, or to have Git ignore it.")
        }
    }

    /// The same for what a session has committed itself. A submodule may name
    /// only a commit that others can get.
    private func checkRepositories(from goal: String, to tip: String) async throws {
        let parts = try await own.text(["diff", "--raw", "-z", "--no-renames", "--no-abbrev", "\(goal)...\(tip)", "--"]).split(separator: "\0")
        var known: Set<String>?
        for index in stride(from: 0, to: parts.count - 1, by: 2) {
            // ":100644 160000 <before> <now> M", and then its name.
            let facts = parts[index].split(separator: " "), path = String(parts[index + 1])
            guard facts.count == 5, facts[1] == "160000" else { continue }
            if known == nil { known = try await Set(submodules()) }
            if facts[0] != ":160000", known?.contains(path) != true { throw CopyProblem.refused(Self.hasRepository(path)) }
            if let inner = repository(path), try await !isElsewhere([String(facts[3])], in: inner) {
                throw CopyProblem.refused("The submodule “\(FleetBrief.line(path, 120))” has commits that are only in this folder. Ask the session to push them from there first.")
            }
        }
    }

    /// The names that the project gives its submodules.
    private func submodules() async throws -> [String] {
        guard FileManager.default.fileExists(atPath: copy.root + "/.gitmodules") else { return [] }
        let answer = try await own.answer(["config", "--file", ".gitmodules", "-z", "--get-regexp", #"^submodule\..*\.path$"#])
        // Each entry is a key, a new line, and the path.
        return answer.output.split(separator: "\0").compactMap { entry in
            let parts = entry.drop { $0 == "\n" }.split(separator: "\n", maxSplits: 1)
            return parts.count == 2 ? String(parts[1]) : nil
        }
    }

    /// The repository of a submodule, if it is there. It never lies outside of
    /// the copy, whatever the project says.
    private func repository(_ path: String) -> OwnGit? {
        let place = copy.root + "/" + path, top = URL(fileURLWithPath: copy.root).resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath: place + "/.git"), URL(fileURLWithPath: place).resolvingSymlinksInPath().path.hasPrefix(top + "/") else { return nil }
        return OwnGit(folder: place, environment: own.environment)
    }

    private func isElsewhere(_ commits: [String], in inner: OwnGit) async throws -> Bool {
        try await inner.read(["rev-list", "--count", "--max-count=1"] + commits + ["--not", "--remotes", "--tags", "--"]) == "0"
    }

    /// Whether a submodule has nothing that would be gone with the folder.
    private func hasNothingOfItsOwn(_ inner: OwnGit) async throws -> Bool {
        let open = try await GitClient.working.workingChanges(in: URL(fileURLWithPath: inner.folder, isDirectory: true), ignoring: own.ignoreList())
        guard open?.files.isEmpty == true, try await inner.read(["rev-parse", "--verify", "--quiet", "refs/stash"]) == nil else { return false }
        return try await isElsewhere(["HEAD", "--branches"], in: inner)
    }

    /// The session's title may be long, or no words at all.
    static func message(_ text: String) -> String {
        let text = ReadableText.shown(TerminalText.plain(text)).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Work of a session" : text.count > 5_000 ? String(text.prefix(5_000)) + "…" : text
    }

    // MARK: Taking it in

    /// Puts its work into the branch that is open in the project's folder. What
    /// is not committed in the copy is committed first. `asOne`: as one commit
    /// with this message, and else with its own ones. `expected`: the branch that
    /// the owner was shown. `commit`: the one that has the work from now on.
    public func takeIn(_ message: String, into expected: String? = nil, asOne: Bool, by known: GitAuthor?) async throws -> (branch: String, tip: String, commit: String) {
        guard let target = try await project.openBranch() else {
            throw CopyProblem.refused("No branch is open in the project's folder, so there is none to take the work into.")
        }
        if let expected, expected != target { throw CopyProblem.refused(Self.moved(from: expected, to: target)) }
        guard try await !project.isInTheMiddle() else { throw CopyProblem.refused("Git is in the middle of something in the project's folder. Finish that first.") }
        try await commitRest(message, by: known)
        guard let tip = try await own.read(["rev-parse", "--verify", "HEAD"]), let goal = try await project.read(["rev-parse", "--verify", "refs/heads/\(target)"]) else {
            throw CopyProblem.refused("Its commits cannot be read.")
        }
        if try await project.isWithin(tip, goal) { return (target, tip, goal) }
        try await checkRepositories(from: goal, to: tip)
        var next = tip
        let goesForward = try await project.isWithin(goal, tip)
        if asOne || !goesForward {
            let tree = try await together(goal, tip, named: target)
            // The branch has all of it already, though in other commits.
            if try await project.read(["rev-parse", "--verify", "\(goal)^{tree}"]) == tree { return (target, tip, goal) }
            var arguments = try await author(known) + ["commit-tree"]
            if try await project.answer(["config", "--type=bool", "--get", "commit.gpgsign"]).output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" { arguments.append("-S") }
            arguments += [tree, "-p", goal] + (asOne ? [] : ["-p", tip]) + ["-m", asOne ? Self.message(message) : "Merge branch '\(copy.branch)'\n\n" + Self.message(message)]
            next = try await project.run(arguments).trimmingCharacters(in: .whitespacesAndNewlines)
            guard CloudGit.isCommit(next[...]) else { throw CopyProblem.refused("Git did not make the commit.") }
        }
        // Git moves the branch that is open, and the owner can open another one.
        let open = try await project.openBranch()
        guard open == target else { throw CopyProblem.refused(Self.moved(from: target, to: open)) }
        let answer = try await project.answer(OwnGit.forward + [next], timeout: 600)
        guard answer.code == 0 else { throw CopyProblem.refused(Self.refusal(answer.errors)) }
        guard try await project.read(["rev-parse", "--verify", "HEAD"]) == next else { throw CopyProblem.refused("Git did not take the work in, and does not say why. Look at the project's folder.") }
        return (target, tip, next)
    }

    private static func moved(from old: String, to new: String?) -> String {
        "The project has \(new.map { "“\(FleetBrief.line($0, 80))”" } ?? "no branch") open now, and “\(FleetBrief.line(old, 80))” no longer. Look at it once more, and then take the work in."
    }

    /// Both branches in one tree. Nothing of it is in a folder yet.
    private func together(_ goal: String, _ tip: String, named target: String) async throws -> String {
        let command = ["merge-tree", "--write-tree", "--name-only", "--no-messages"]
        // What went there as one commit has no common commit with the branch, and
        // would count as a change of both sides. From there on the two differ, as
        // long as the branch has that commit.
        var since: [String] = []
        if let home = copy.homeTip, let commit = copy.homeCommit, try await project.isWithin(commit, goal), try await project.isWithin(home, tip), try await !project.isWithin(home, goal) {
            since = ["--merge-base=\(home)"]
        }
        var answer = try await project.answer(command + since + [goal, tip], timeout: 300)
        // An older Git does not know that.
        if !since.isEmpty, answer.code > 1 { answer = try await project.answer(command + [goal, tip], timeout: 300) }
        let lines = answer.output.split(separator: "\n").map(String.init)
        switch answer.code {
        case 0:
            guard let tree = lines.first, CloudGit.isCommit(tree[...]) else { throw CopyProblem.refused("Git did not put the two branches together.") }
            return tree
        case 1: throw CopyProblem.conflicts(lines.dropFirst().map { ApprovalDisplay.visible($0).text }, with: target)
        default: throw CopyProblem.refused("Git says: \(OwnGit.reason(answer.errors))")
        }
    }

    /// Git names the files that stand in the way in lines of their own.
    /// `isInCopy`: there only those are left that Git ignores.
    static func refusal(_ errors: String, isInCopy: Bool = false) -> String {
        let files = errors.split(separator: "\n").filter { $0.hasPrefix("\t") }.map { ApprovalDisplay.visible($0.trimmingCharacters(in: .whitespaces)).text }
        return files.isEmpty ? "Git says: \(OwnGit.reason(errors))" : inTheWay(files, isInCopy: isInCopy)
    }

    private static func inTheWay(_ files: [String], isInCopy: Bool) -> String {
        let names = FleetBrief.line(files.prefix(4).joined(separator: ", "), 200) + (files.count > 4 ? ", and \(files.count - 4) more" : "")
        return isInCopy ? "The folder of this branch has files that Git ignores, and the other branch has files in their place: \(names). Ask the session to put them elsewhere. Nothing was changed."
            : "The project's folder has work in the same files that is not committed: \(names). Commit it first, or ask a session there to. Nothing was changed."
    }

    // MARK: Bringing the other branch in

    /// Brings another branch into this one, as far as Git can do that alone: a
    /// sandbox can keep the session from Git's own folder and from the network.
    /// What is not committed is committed first. Returns what its session has to
    /// put together. Nothing: the two fit, and that is a commit already.
    public func bringIn(_ target: String, isOnGitHub: Bool, _ message: String, by known: GitAuthor?) async throws -> [CopyConflict] {
        guard CloudGit.isBranch(target), target != copy.branch else { throw CopyProblem.refused("“\(FleetBrief.line(target, 80))” cannot be brought into this branch.") }
        // One that was begun before waits for the same.
        let begun = try await conflicts()
        if !begun.isEmpty { return begun }
        try await commitRest(message, by: known)
        if isOnGitHub { try await CloudGit(own).fetch(branch: target) }
        guard let other = try await own.read(["rev-parse", "--verify", "--quiet", isOnGitHub ? CloudGit.remote(target) : "refs/heads/\(target)"]) else {
            throw CopyProblem.refused("“\(FleetBrief.line(target, 80))” cannot be read.")
        }
        if try await own.isWithin(other, "HEAD") { return [] }
        let hidden = try await ignoredFiles(inTheWayOf: other)
        guard hidden.isEmpty else { throw CopyProblem.refused(Self.inTheWay(hidden, isInCopy: true)) }
        let author = try await author(known), words = "Merge branch '\(target)' into \(try await own.openBranch() ?? copy.branch)"
        let answer = try await own.answer(author + ["merge", "--ff", "--commit", "--no-squash", "--no-autostash", "--no-overwrite-ignore", "--no-verify", "--quiet", "-m", words, other], timeout: 600)
        if answer.code == 0 { return [] }
        let open = try await conflicts()
        if !open.isEmpty { return open }
        guard try await own.isInTheMiddle(of: ["MERGE_HEAD"]) else { throw CopyProblem.refused(Self.refusal(answer.errors, isInCopy: true)) }
        // The owner's Git can remember how the same conflict was solved before.
        try await commitRest(message, by: known)
        return []
    }

    /// Files in the copy that Git ignores, and that another commit brings along.
    /// A merge writes over them without a word, and they can be the owner's keys.
    private func ignoredFiles(inTheWayOf other: String) async throws -> [String] {
        func names(_ filter: String, _ range: [String]) async throws -> [Substring] {
            try await own.text(["diff", "--name-only", "-z", "--no-renames", "--diff-filter=" + filter] + range + ["--"]).split(separator: "\0")
        }
        // What only this side has taken out of Git stays out of it.
        let changed = try await Set(names("AM", ["HEAD...\(other)"]))
        var seen = Set<String>(), there: [String] = []
        for name in try await names("A", ["HEAD", other]) where changed.contains(name) {
            // A file can also lie where the other one has a folder.
            var place = ""
            for part in name.split(separator: "/") {
                place += (place.isEmpty ? "" : "/") + part
                guard seen.insert(place).inserted else { continue }
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: copy.root + "/" + place, isDirectory: &isFolder) else { break }
                if !isFolder.boolValue || place.utf8.count == name.utf8.count { there.append(place) }
            }
        }
        var ignored: [String] = []
        for start in stride(from: 0, to: there.count, by: 500) {
            ignored += try await own.answer(["-c", "core.quotePath=false", "check-ignore", "--"] + there[start..<min(start + 500, there.count)]).output.split(separator: "\n").map { ApprovalDisplay.visible(String($0)).text }
        }
        return ignored
    }

    // MARK: Putting it away

    /// Takes the folder away, with everything in it that Git ignores. Without
    /// `evenWork` only where all else is committed. The branch that was made for
    /// it goes too where its work is in the project's branch or the owner throws
    /// it away; `keepsBranch`: it stays. Returns the last commit, with which the
    /// owner could still find the work again.
    @discardableResult
    public func remove(evenWork: Bool, keepsBranch: Bool) async throws -> String? {
        let tip = try await project.read(["rev-parse", "--verify", "--quiet", "refs/heads/\(copy.ownBranch)"])
        var last: String?
        if FileManager.default.fileExists(atPath: copy.root) {
            last = try await own.read(["rev-parse", "--verify", "--quiet", "HEAD"])
            var isSure = evenWork
            if !evenWork { isSure = try await isFreeToGo(last) }
            try await project.run(["worktree", "remove"] + (isSure ? ["--force"] : []) + [copy.root], timeout: 600)
        } else {
            // Git forgets this folder, and no other: one of the owner's can lie on
            // a disk that is not there now.
            _ = try await project.answer(["worktree", "remove", copy.root])
        }
        if evenWork, let last { try await forget(tip, keepsBranch); return last }
        guard !keepsBranch, let tip else { return tip }
        if !evenWork {
            // Only what another branch or GitHub has as well may go.
            var isElsewhere = try await isKept(tip)
            if !isElsewhere, let open = try await project.openBranch() { isElsewhere = try await project.isWithin(tip, "refs/heads/\(open)") }
            guard isElsewhere else { return tip }
        }
        try await forget(tip, keepsBranch)
        return tip
    }

    private func forget(_ tip: String?, _ keepsBranch: Bool) async throws {
        if tip != nil, !keepsBranch { try await project.run(["branch", "-D", "--quiet", copy.ownBranch]) }
    }

    /// Its work up to this commit went elsewhere, or there was none.
    private func isKept(_ commit: String) async throws -> Bool {
        if commit == copy.startCommit || copy.request?.state == .merged && copy.request?.tip == commit { return true }
        guard copy.homeTip == commit else { return false }
        return try await keeper(project.openBranch()) != nil
    }

    /// Throws where something would be gone with the folder. Git looks for files
    /// that are not committed itself, but it holds back every folder with a
    /// submodule in it. Returns whether all of that was looked at here instead.
    private func isFreeToGo(_ last: String?) async throws -> Bool {
        if let last, try await own.openBranch() == nil, try await !isKept(last), try await !isOnABranch(last) {
            throw CopyProblem.refused("The last commits in the folder of this session are on no branch, and would be gone with it. Ask it to put them on its branch.")
        }
        let names = try await submodules().filter { repository($0) != nil }
        guard !names.isEmpty else { return false }
        guard try await own.run(["status", "--porcelain=v2", "-z", "--untracked-files=normal", "--ignore-submodules=none"], timeout: 120).isEmpty else {
            throw CopyProblem.refused("There is work in the folder of this branch that is not committed.")
        }
        for name in names {
            guard let inner = repository(name), try await hasNothingOfItsOwn(inner) else {
                throw CopyProblem.refused("The submodule “\(FleetBrief.line(name, 120))” has work that is only in this folder. Ask the session to push it from there first.")
            }
        }
        return true
    }

    /// Makes the folder again, so that its session can go on: with its branch,
    /// or where that is gone with a new one of the same name from the last
    /// commit of the project's folder. Returns the branch.
    public func restore() async throws -> String {
        guard !FileManager.default.fileExists(atPath: copy.root) else { return copy.branch }
        try FileManager.default.createDirectory(atPath: (copy.root as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Git may still know the folder that is gone. It forgets no other one.
        _ = try await project.answer(["worktree", "remove", copy.root])
        for branch in [copy.branch, copy.ownBranch] where try await project.read(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"]) != nil {
            try await project.run(["worktree", "add", "--quiet", copy.root, branch], timeout: 900)
            _ = await CopyFiles.bringAlong(from: copy.top, to: copy.root)
            return branch
        }
        try await project.run(["worktree", "add", "--quiet", "--no-track", "-b", copy.ownBranch, copy.root, "HEAD"], timeout: 900)
        _ = await CopyFiles.bringAlong(from: copy.top, to: copy.root)
        return copy.ownBranch
    }

    // MARK: GitHub

    /// Sends the branch to GitHub, and only forward. Nothing else goes along,
    /// whatever the owner's settings add to a push: a tag can start a release.
    public func push() async throws {
        guard CloudGit.isBranch(copy.branch) else { throw CopyProblem.refused("The name of its branch cannot be used on GitHub.") }
        let name = "refs/heads/\(copy.branch)", remote = CloudGit.remote(copy.branch)
        var isIts = try await own.openBranch() == copy.branch
        if !isIts { isIts = try await looksElsewhere() }
        guard isIts, let tip = try await own.read(["rev-parse", "--verify", "--quiet", name]) else {
            throw CopyProblem.refused("“\(FleetBrief.line(copy.branch, 80))” is not open in the folder of this session, so what it did would not go along. Ask it to put its work on that branch.")
        }
        try await checkRepositories(from: copy.startCommit, to: tip)
        let answer = try await own.answer(["push", "--quiet", "--no-follow-tags", "--recurse-submodules=no", "--set-upstream", "origin", "\(name):\(name)"], timeout: 600)
        guard answer.code == 0 else {
            throw CopyProblem.refused(answer.errors.contains("[rejected]") || answer.errors.contains("non-fast-forward") ? "GitHub has commits of this branch that are not here. Ask the session to bring them in first." : "Git says: \(OwnGit.reason(answer.errors))")
        }
        // A clone that follows only one branch keeps no trace of the others, and
        // nobody would know later what GitHub does not have yet.
        let known = try await own.read(["rev-parse", "--verify", "--quiet", remote])
        if known == nil { _ = try await own.answer(["update-ref", remote, tip]) }
        else if let known, known != tip, try await own.isWithin(known, tip) { _ = try await own.answer(["update-ref", remote, tip, known]) }
    }

    /// Whether its session made this branch, or gave its own one another name.
    /// Git writes down when a branch begins and how it was called before.
    public func hasMade(_ branch: String) async throws -> Bool {
        guard CloudGit.isBranch(branch) else { return false }
        if branch == copy.ownBranch { return true }
        // Newest first: "name@{1893456000} branch: Created from HEAD".
        let history = try await own.read(["reflog", "show", "--date=unix", "--format=%gd %gs", "refs/heads/\(branch)"])?.split(separator: "\n") ?? []
        if history.contains(where: { $0.contains("} Branch: renamed refs/heads/\(copy.ownBranch) to refs/heads/") }) { return true }
        guard let first = history.last, let time = first.firstMatch(of: #/@\{(\d+)\} /#).flatMap({ TimeInterval($0.1) }) else { return false }
        return time >= copy.madeAt.timeIntervalSince1970.rounded(.down)
    }

    /// Fetches the branch that a pull request went into, and moves the one of
    /// this Mac forward to it. Nothing that is only here gets lost: where it
    /// would, nothing is changed.
    public func catchUp(with base: String) async throws { try await CloudGit(project).catchUp(with: base) }

    /// Every commit that would come to GitHub with this branch, also what the
    /// project's own branch has and GitHub does not.
    public func outgoing() async throws -> Int {
        try await own.read(["rev-list", "--count", "HEAD", "--not", "--remotes=origin", "--"]).flatMap(Int.init) ?? 0
    }

    /// Commits of the copy that GitHub does not have, as far as this Mac knows.
    /// Nil: GitHub has no such branch.
    public func unpushed() async throws -> Int? {
        guard try await own.read(["rev-parse", "--verify", "--quiet", CloudGit.remote(copy.branch)]) != nil else { return nil }
        // The branch counts, and not what the folder shows: only the branch is sent.
        return try await own.read(["rev-list", "--count", "\(CloudGit.remote(copy.branch))..refs/heads/\(copy.branch)", "--"]).flatMap(Int.init) ?? 0
    }
}

/// Files that Git ignores and a session still needs, such as settings with keys
/// for trying things out. The project names them in `.worktreeinclude`, as it
/// does for Claude Code itself. Only what Git ignores is taken along.
enum CopyFiles {
    static let list = ".worktreeinclude"
    private static let maximumEntries = 2_000

    /// Returns what could not be copied.
    static func bringAlong(from top: String, to root: String) async -> [String] {
        guard FileManager.default.fileExists(atPath: top + "/" + list) else { return [] }
        let url = URL(fileURLWithPath: top, isDirectory: true)
        func names(_ rule: String) async -> [String] {
            guard let output = try? await GitClient.working.run(["ls-files", "-z", "--others", "--ignored", "--directory", rule], in: url, configurationOverrides: []) else { return [] }
            return String(decoding: output.stdout, as: UTF8.self).split(separator: "\0").map(String.init)
        }
        let wanted = await names("--exclude-from=" + list), ignored = await names("--exclude-standard"), files = both(wanted, ignored)
        return await Task.detached(priority: .userInitiated) {
            files.compactMap { name in
                let from = URL(fileURLWithPath: top, isDirectory: true).appendingPathComponent(name), to = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name)
                do {
                    guard !FileManager.default.fileExists(atPath: to.path) else { return nil }
                    try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // On the same disk this takes no room until one of the two is changed.
                    try FileManager.default.copyItem(at: from, to: to)
                    return nil
                } catch { return ApprovalDisplay.visible(name).text }
            }
        }.value
    }

    /// What both lists have. A name that ends with "/" stands for all below it.
    static func both(_ wanted: [String], _ ignored: [String]) -> [String] {
        func isIn(_ name: String, _ folder: String) -> Bool { name == folder || folder.hasSuffix("/") && name.hasPrefix(folder) }
        var found: [String] = [], seen = Set<String>()
        for name in wanted.prefix(maximumEntries) {
            for other in ignored where isIn(name, other) || isIn(other, name) {
                let deeper = isIn(name, other) ? name : other, plain = deeper.hasSuffix("/") ? String(deeper.dropLast()) : deeper
                guard !plain.isEmpty, !plain.hasPrefix("/"), !plain.split(separator: "/").contains(".."), plain != ".git", seen.insert(plain).inserted, found.count < maximumEntries else { continue }
                found.append(plain)
            }
        }
        return found
    }
}
