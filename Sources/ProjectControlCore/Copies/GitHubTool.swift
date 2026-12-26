import Foundation

/// GitHub's own program `gh`, where the owner has it. It uses their sign-in,
/// which this app never sees. Where it is missing, pull requests are made on
/// GitHub's own page instead.
public struct GitHubTool: Sendable {
    public let executable: String
    public let repository: CloudRepository
    private let environment: [String: String]

    public init(executable: String, repository: CloudRepository, environment: [String: String]) {
        self.executable = executable; self.repository = repository
        self.environment = OwnGit.environment(environment).filter { $0.key != "GH_REPO" && $0.key != "GH_HOST" && $0.key != "GH_DEBUG" }
            .merging(["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat", "GH_BROWSER": "false", "NO_COLOR": "1", "CLICOLOR": "0"]) { $1 }
    }

    /// Looks where the owner's terminal would, and in the places that programs
    /// are usually put.
    public static func find(environment: [String: String], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let own = environment["HOME"].map { [$0 + "/.local/bin", $0 + "/bin"] } ?? [home.path + "/.local/bin"]
        return ((environment["PATH"] ?? "").split(separator: ":").map(String.init) + own).filter { $0.hasPrefix("/") }.map { $0 + "/gh" }
            .first { path in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
            }
    }

    private func run(_ arguments: [String], input: String? = nil, timeout: Double = 60, keepsEnd: Bool = false) async throws -> CloudProcess.Answer {
        // It needs no folder: the repository is named in every call.
        let answer = try await CloudProcess.run(executable, arguments, in: "/", environment: environment, input: input, timeout: timeout, keepsEnd: keepsEnd)
        guard let code = answer.code else { throw AgentRuntimeError.unavailable("GitHub did not answer in time.") }
        guard code == 0 else { throw AgentRuntimeError.unavailable("GitHub says: \(Self.reason(answer.words))") }
        return answer
    }

    private static func reason(_ text: String) -> String {
        FleetBrief.line(TerminalText.plain(text).split(whereSeparator: \.isNewline).prefix(3).joined(separator: " "), 300)
    }

    private func json(_ arguments: [String]) async throws -> RuntimeJSON { try RuntimeJSON.parse(Data(try await run(arguments).output.utf8)) }

    /// Whether somebody is signed in to it for GitHub.
    public func isSignedIn() async -> Bool {
        (try? await CloudProcess.run(executable, ["auth", "status", "--active", "--hostname", "github.com"], in: "/", environment: environment, timeout: 30))?.code == 0
    }

    // MARK: Pull requests

    /// Opens a pull request for a branch that is on GitHub. Where there is one
    /// already, that one is taken.
    public func open(_ branch: String, into base: String, title: String, text: String, isDraft: Bool) async throws -> PullRequest {
        guard CloudGit.isBranch(branch), CloudGit.isBranch(base) else { throw AgentRuntimeError.unavailable("The name of the branch cannot be used on GitHub.") }
        let title = CopyGit.message(title).split(whereSeparator: \.isNewline).first.map { String($0.prefix(250)) } ?? branch
        if let known = try await number(of: branch) { return PullRequest(repository: repository, number: known, title: title, base: base, branch: branch) }
        let answer = try await run(["pr", "create", "-R", repository.shown, "--head", branch, "--base", base, "--title", title, "--body-file", "-"] + (isDraft ? ["--draft"] : []), input: text, timeout: 120)
        // It prints the address of the new page.
        let printed = answer.output.split(whereSeparator: \.isWhitespace).last { $0.hasPrefix("https://github.com/") }.flatMap { $0.split(separator: "/").last }.flatMap { Int($0) }
        let made: Int?
        if let printed { made = printed } else { made = try await number(of: branch) }
        guard let made else { throw AgentRuntimeError.unavailable("GitHub did not say which pull request it made. Look at the page of the repository.") }
        return PullRequest(repository: repository, number: made, title: title, base: base, branch: branch)
    }

    /// The open pull request of a branch, also when somebody else opened it.
    public func find(_ branch: String, into base: String) async throws -> PullRequest? {
        guard CloudGit.isBranch(branch) else { return nil }
        return try await number(of: branch).map { PullRequest(repository: repository, number: $0, title: branch, base: base, branch: branch) }
    }

    /// A copy of the repository that belongs to somebody else can have a branch
    /// of the same name. What they ask for is not the owner's.
    private func number(of branch: String) async throws -> Int? {
        try await json(["pr", "list", "-R", repository.shown, "--head", branch, "--state", "open", "--limit", "30", "--json", "number,isCrossRepository"]).arrayValue?
            .first { $0["isCrossRepository"].boolValue == false }?["number"].intValue
    }

    private static let fields = "number,title,state,isDraft,baseRefName,headRefName,headRefOid,statusCheckRollup,reviewDecision,mergeable,mergeStateStatus,autoMergeRequest,mergedAt,reviews,comments"

    /// Everything there is to know about one now.
    public func look(at request: PullRequest, now: Date = Date()) async throws -> PullNews {
        let answer = try await json(["pr", "view", String(request.number), "-R", repository.shown, "--json", Self.fields])
        let lines = request.state == .open ? try await json(["api", "repos/\(repository.shown)/pulls/\(request.number)/comments?per_page=100&sort=created&direction=desc"]) : .array([])
        let checks = Self.checks(answer["statusCheckRollup"])
        var news = PullNews(request: request, checks: checks, remarks: Self.remarks(answer, lines: lines))
        news.request.take(answer, checks: checks, now: now)
        news.follow(request)
        return news
    }

    /// The end of what a failed check printed.
    public func log(of check: PullCheck) async -> String {
        guard let job = check.job else { return "" }
        return (try? await run(["run", "view", "-R", repository.shown, "--job", job, "--log-failed"], timeout: 120, keepsEnd: true))?.output ?? ""
    }

    public enum Method: String, CaseIterable, Codable, Sendable, Identifiable {
        case merge, squash, rebase
        public var id: String { rawValue }
        public var title: String { switch self { case .merge: "With a merge commit"; case .squash: "As one commit"; case .rebase: "Its commits in a row" } }
    }

    /// The ways to merge that the repository allows, the owner's own first.
    public func methods() async throws -> [Method] {
        let answer = try await json(["repo", "view", repository.shown, "--json", "mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod"])
        let allowed: [Method] = [answer["mergeCommitAllowed"].boolValue == false ? nil : .merge, answer["squashMergeAllowed"].boolValue == false ? nil : .squash, answer["rebaseMergeAllowed"].boolValue == false ? nil : .rebase].compactMap { $0 }
        let usual = answer["viewerDefaultMergeMethod"].stringValue.flatMap { Method(rawValue: $0.lowercased()) }
        return allowed.filter { $0 == usual } + allowed.filter { $0 != usual }
    }

    /// Merges exactly the commit that the owner saw. `whenReady`: as soon as
    /// GitHub's own rules allow it. Where none stands in the way, that is at once.
    public func merge(_ request: PullRequest, _ method: Method, whenReady: Bool) async throws {
        guard let tip = request.tip else { throw AgentRuntimeError.unavailable("Look at the pull request first: its last commit is not known here.") }
        _ = try await run(["pr", "merge", String(request.number), "-R", repository.shown, "--" + method.rawValue, "--match-head-commit", tip] + (whenReady ? ["--auto"] : []), timeout: 120)
    }
    public func stopLanding(_ request: PullRequest) async throws { _ = try await run(["pr", "merge", String(request.number), "-R", repository.shown, "--disable-auto"]) }
    public func markReady(_ request: PullRequest) async throws { _ = try await run(["pr", "ready", String(request.number), "-R", repository.shown]) }

    // MARK: Reading what it says

    static func date(_ text: String) -> Date? { try? Date(text, strategy: .iso8601) }

    static func checks(_ json: RuntimeJSON) -> [PullCheck] {
        var latest: [String: PullCheck] = [:], order: [String] = []
        for entry in json.arrayValue ?? [] {
            let name: String, state: PullRequest.Checks
            if let context = entry["context"].stringValue {
                name = context
                state = switch entry["state"].stringValue { case "SUCCESS": .passed; case "PENDING", "EXPECTED": .running; default: .failed }
            } else {
                name = [entry["workflowName"].stringValue, entry["name"].stringValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
                state = switch (entry["status"].stringValue, entry["conclusion"].stringValue) {
                case ("COMPLETED", "SUCCESS"): .passed
                case ("COMPLETED", "NEUTRAL"), ("COMPLETED", "SKIPPED"): .none
                case ("COMPLETED", _): .failed
                default: .running
                }
            }
            guard !name.isEmpty else { continue }
            let shown = FleetBrief.line(name, 120), started = entry["startedAt"].stringValue.flatMap(date)
            let job = entry["detailsUrl"].stringValue.flatMap { $0.firstMatch(of: #/^https://github\.com/[^/]+/[^/]+/actions/runs/\d+/job/(\d{1,20})(?:$|[?#])/#).map { String($0.1) } }
            let check = PullCheck(name: shown, state: state, job: job, startedAt: started)
            if let known = latest[shown] {
                // One that was run again counts as it ended last.
                if (started ?? .distantFuture) >= (known.startedAt ?? .distantPast) { latest[shown] = check }
            } else { latest[shown] = check; order.append(shown) }
        }
        return order.compactMap { latest[$0] }
    }

    static func remarks(_ json: RuntimeJSON, lines: RuntimeJSON) -> [PullRemark] {
        func isColleague(_ word: String?) -> Bool { ["OWNER", "MEMBER", "COLLABORATOR"].contains(word ?? "") }
        /// The words of GitHub's own numbers in an address: `#issuecomment-12`.
        func number(_ address: String?) -> (id: Int, anchor: String)? {
            guard let anchor = address?.split(separator: "#").last, let id = Int(anchor.reversed().prefix { $0.isASCII && $0.isNumber }.reversed().map(String.init).joined()) else { return nil }
            return (id, String(anchor.prefix(80)))
        }
        var found: [PullRemark] = []
        for entry in json["comments"].arrayValue ?? [] {
            guard entry["isMinimized"].boolValue != true, let text = entry["body"].stringValue, !text.isEmpty, let place = number(entry["url"].stringValue) else { continue }
            found.append(PullRemark(id: place.id, author: entry["author"]["login"].stringValue ?? "Somebody", isByColleague: isColleague(entry["authorAssociation"].stringValue), text: text,
                file: nil, line: nil, date: entry["createdAt"].stringValue.flatMap(date), anchor: place.anchor))
        }
        for entry in json["reviews"].arrayValue ?? [] {
            // An approval without words asks for nothing.
            guard let text = entry["body"].stringValue, !text.isEmpty, let id = entry["id"].stringValue else { continue }
            found.append(PullRemark(id: stable(id), author: entry["author"]["login"].stringValue ?? "Somebody", isByColleague: isColleague(entry["authorAssociation"].stringValue), text: text,
                file: nil, line: nil, date: entry["submittedAt"].stringValue.flatMap(date), anchor: ""))
        }
        for entry in lines.arrayValue ?? [] {
            guard let id = entry["id"].intValue, let text = entry["body"].stringValue, !text.isEmpty else { continue }
            found.append(PullRemark(id: id, author: entry["user"]["login"].stringValue ?? "Somebody", isByColleague: isColleague(entry["author_association"].stringValue), text: text,
                file: entry["path"].stringValue, line: entry["line"].intValue ?? entry["original_line"].intValue, date: entry["created_at"].stringValue.flatMap(date), anchor: "discussion_r\(id)"))
        }
        return found.sorted { ($0.date ?? .distantPast, $0.id) < ($1.date ?? .distantPast, $1.id) }
    }

    /// Reviews have no number here, only a name. The same name gives the same
    /// number at every start.
    private static func stable(_ name: String) -> Int {
        Int(name.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } >> 2)
    }
}
