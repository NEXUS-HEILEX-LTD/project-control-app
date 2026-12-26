import Foundation

/// The owner's own Git, for what the network or their files need. It runs with
/// their settings and their sign-in, and only in folders they trust. No hook of
/// the repository runs, and nothing asks for a password. What only reads goes
/// through `GitClient`, which can neither write nor reach the network.
struct OwnGit: Sendable {
    let folder: String
    let environment: [String: String]
    private let reader = GitClient(timeout: .seconds(20), outputLimitBytes: 4 << 20)
    private var url: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    init(folder: String, environment: [String: String]) {
        self.folder = folder; self.environment = Self.environment(environment)
    }

    /// The owner's own way to GitHub stays. What a surrounding Git would leave
    /// behind goes: it leads to another repository.
    static func environment(_ base: [String: String]) -> [String: String] {
        let own: Set = ["GIT_SSH", "GIT_SSH_COMMAND", "GIT_SSH_VARIANT", "GIT_SSL_CAINFO", "GIT_SSL_CAPATH", "GIT_CONFIG_GLOBAL"]
        return base.filter { !$0.key.hasPrefix("GIT_") || own.contains($0.key) }
            .merging(["GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never", "SSH_ASKPASS_REQUIRE": "never", "GIT_PAGER": "cat", "GIT_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no", "LC_ALL": "C"]) { $1 }
    }

    /// A program of the owner's repository could run through these. And where
    /// their own changes stand in the way, Git says so, and puts none aside.
    private static let quiet = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "maintenance.auto=false", "-c", "gc.auto=0",
        "-c", "protocol.ext.allow=never", "-c", "advice.detachedHead=false", "-c", "merge.autoStash=false", "-c", "rebase.autoStash=false"]

    /// Moves the branch that is open forward to a commit, and does nothing else,
    /// whatever the settings of the owner or of that branch add to a merge.
    static let forward = ["merge", "--ff-only", "--quiet", "--commit", "--no-squash", "--no-autostash", "--no-overwrite-ignore"]

    /// What Git answered, whatever that was. Throws when it could not run, or
    /// did not end in time.
    func answer(_ arguments: [String], timeout: Double = 120) async throws -> (code: Int32, output: String, errors: String) {
        guard let git = GitClient.trustedGitExecutablePath else { throw AgentRuntimeError.unavailable("Git was not found on this Mac.") }
        let answer = try await CloudProcess.run(git, Self.quiet + arguments, in: folder, environment: environment, timeout: timeout)
        guard let code = answer.code else { throw AgentRuntimeError.unavailable("Git did not get an answer in time.") }
        return (code, answer.output, answer.errors)
    }

    @discardableResult
    func run(_ arguments: [String], timeout: Double = 120) async throws -> String {
        let answer = try await answer(arguments, timeout: timeout)
        guard answer.code == 0 else { throw AgentRuntimeError.unavailable("Git says: \(Self.reason(answer.errors))") }
        return answer.output
    }

    /// Git's own reason, without its advice.
    static func reason(_ text: String) -> String {
        let lines = TerminalText.plain(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
        let first = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") || $0.hasPrefix("ERROR:") } ?? lines.last ?? "nothing"
        return FleetBrief.line(first, 300)
    }

    /// Reads the repository without the network, and changes nothing.
    func read(_ arguments: [String], failing: Set<Int32> = [1, 128]) async throws -> String? {
        try await reader.optionalText(command: arguments, in: url, acceptedFailureStatuses: failing, configurationOverrides: [])
    }

    /// The same for what others wrote: a letter in it may be no letter at all.
    func text(_ arguments: [String]) async throws -> String {
        String(decoding: try await reader.run(arguments, in: url, configurationOverrides: []).stdout, as: UTF8.self)
    }

    /// Where the owner keeps the names that Git leaves out in all of their
    /// projects, such as `.DS_Store`. `GitClient` reads without their settings,
    /// and would call such a file a new one.
    func ignoreList() async -> String? {
        if let answer = try? await answer(["config", "--type=path", "--get", "core.excludesFile"]), answer.code == 0 {
            let path = answer.output.trimmingCharacters(in: .newlines)
            return path.isEmpty ? nil : path
        }
        let settings = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? environment["HOME"].map { $0 + "/.config" }
        return settings.map { $0 + "/git/ignore" }
    }

    func isWithin(_ older: String, _ newer: String) async throws -> Bool {
        do { _ = try await reader.run(["merge-base", "--is-ancestor", older, newer], in: url, configurationOverrides: []); return true }
        catch let GitClientError.commandFailed(_, status, _) where status == 1 || status == 128 { return false }
    }

    /// The branch whose files the folder shows. Nil: none is open.
    func openBranch() async throws -> String? { try await read(["symbolic-ref", "--quiet", "--short", "HEAD"]) }

    /// Whether files that Git knows are changed and not committed.
    func hasUncommittedWork() async throws -> Bool {
        try await !run(["status", "--porcelain=v2", "-z", "--untracked-files=no"], timeout: 60).isEmpty
    }

    /// Whether a merge, a rebase, or the like was begun and not ended.
    func isInTheMiddle(of steps: [String] = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply"]) async throws -> Bool {
        guard let folder = try await read(["rev-parse", "--absolute-git-dir"]) else { return false }
        return steps.contains { FileManager.default.fileExists(atPath: folder + "/" + $0) }
    }
}
