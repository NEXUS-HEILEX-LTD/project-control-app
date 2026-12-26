import Foundation

/// A repository on github.com: there a cloud gets a project's files, and there
/// its work comes back to.
public struct CloudRepository: Codable, Equatable, Hashable, Sendable {
    public let owner: String
    public let name: String

    /// Reads the address of a Git remote in any of its forms. Nil for every
    /// other host, also for a name of the owner's own that stands for GitHub in
    /// their SSH settings: the tools would not know it either.
    public init?(remote: String) {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let path: Substring
        if text.contains("://") {
            guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["https", "http", "ssh", "git"].contains(scheme),
                  ["github.com", "www.github.com", "ssh.github.com"].contains(parts.host?.lowercased() ?? "") else { return nil }
            path = parts.path.drop { $0 == "/" }
        } else {
            // git@github.com:owner/name.git
            guard let colon = text.firstIndex(of: ":"), text[..<colon].split(separator: "@").last?.lowercased() == "github.com" else { return nil }
            path = text[text.index(after: colon)...].drop { $0 == "/" }
        }
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard names.count == 2 || names.count == 3 && names[2].isEmpty else { return nil }
        let name = names[1].hasSuffix(".git") ? String(names[1].dropLast(4)) : names[1]
        func isPlain(_ text: String, _ others: String) -> Bool {
            !text.isEmpty && text.utf8.count <= 100 && text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || others.unicodeScalars.contains($0)) }
        }
        guard isPlain(names[0], "-_"), isPlain(name, "-_."), name != ".", name != ".." else { return nil }
        owner = names[0]; self.name = name
    }

    public var shown: String { "\(owner)/\(name)" }
    /// GitHub's own page on which a branch becomes a pull request, with what the
    /// owner wrote already. An address cannot be endless.
    public func pullRequestPage(for branch: String, into base: String? = nil, title: String = "", text: String = "") -> URL? {
        guard var parts = URLComponents(string: "https://github.com") else { return nil }
        parts.path = "/\(owner)/\(name)/compare/" + (base.map { $0 + "..." } ?? "") + branch
        parts.queryItems = [URLQueryItem(name: "expand", value: "1")] + (title.isEmpty ? [] : [URLQueryItem(name: "title", value: String(title.prefix(250)))])
            + (text.isEmpty ? [] : [URLQueryItem(name: "body", value: String(text.prefix(4_000)))])
        // GitHub reads a plus sign as a blank.
        let query = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts.percentEncodedQuery = query
        return parts.url
    }
}

/// A session on the computers of a tool's maker instead of this Mac. It goes on
/// while the Mac sleeps or is off. No list on this Mac has it, so this much is
/// kept in the encrypted checkpoint. The prompts are not in it, and the
/// conversation stays with the tool.
public struct CloudSession: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable, CaseIterable {
        /// The tool was asked to start it and has not said yet that it did.
        case starting
        case working
        /// It ended a step, and says that it can go on without the owner.
        case paused
        case needsOwner, done, failed, stopped
        /// Nobody here can tell whether it runs.
        case unclear

        /// Whether something may still come of it by itself.
        public var isOpen: Bool { self == .starting || self == .working || self == .unclear }
    }

    /// Stays the same, whatever the tool calls it.
    public let id: String
    public let provider: AgentProvider
    /// The tool's own name for it, once it has said so.
    public var nativeID: String?
    /// The folder of the project on this Mac.
    public var folder: String
    public var repository: CloudRepository
    public var title: String
    /// Where its work comes back.
    public var branch: String
    /// The branch and the commit that were open on this Mac when it began.
    public var startBranch: String?
    public var startCommit: String?
    public var startedAt: Date
    /// When the owner sent it something last.
    public var askedAt: Date
    /// When something came from it last.
    public var newsAt: Date?
    public var state = State.starting
    /// How far it is in its own words, or why it did not begin.
    public var words = ""
    /// Whether it said so itself, in the form it was asked for.
    public var saysHowFar = false
    /// What the tool said about its files when it began.
    public var notes: [String] = []
    /// The commit its own work begins after, and the last one of it.
    public var base: String?
    public var tip: String?
    /// The last commit whose words were read.
    public var readTip: String?
    public var commits = 0
    public var files = 0
    public var added = 0
    public var removed = 0
    /// The last commit that the owner brought home.
    public var homeTip: String?
    public var homeAt: Date?
    public var request: PullRequest?
    /// The owner knows that nothing came for so long.
    public var silenceKnownAt: Date?

    /// Without a sign for this long it no longer counts as working.
    public static let silence: TimeInterval = 3 * 3_600
    static let maximumWords = 1_000

    public init(id: String = "cloud-" + UUID().uuidString.lowercased(), provider: AgentProvider, folder: String, repository: CloudRepository, title: String,
                branch: String, startBranch: String? = nil, startCommit: String? = nil, startedAt: Date = Date()) {
        self.id = id; self.provider = provider; self.folder = folder; self.repository = repository; self.title = title; self.branch = branch
        self.startBranch = startBranch; self.startCommit = startCommit; self.startedAt = startedAt; askedAt = startedAt
    }

    /// The ID the lists of this app use.
    public var recordID: String { AgentSessionRecord.identifier(provider: provider, nativeID: id) }
    public var hasWork: Bool { commits > 0 }
    /// Whether the last of its work is here already.
    public var isHome: Bool { tip != nil && tip == homeTip }

    /// The last sign of life: something that came from it or went to it.
    public var lastSign: Date { max(askedAt, newsAt ?? .distantPast) }
    /// It should have said something by now.
    public func isSilent(now: Date = Date()) -> Bool {
        state == .working && now.timeIntervalSince(lastSign) > Self.silence
    }

    /// How long to wait before looking for its work again. Nil: there is
    /// nothing to wait for.
    public func pause(now: Date = Date()) -> TimeInterval? {
        let quiet = now.timeIntervalSince(lastSign), later: TimeInterval = quiet < 86_400 ? 600 : 3_600
        guard quiet < 14 * 86_400 else { return nil }
        return switch state {
        case .working, .unclear: quiet < Self.silence ? 60 : later
        // The owner may have answered it on its own page.
        case .paused, .needsOwner: later
        // Or gone on with it there.
        case .done: quiet < 3_600 ? 600 : nil
        case .starting, .failed, .stopped: nil
        }
    }

    // MARK: What happens to it

    static func shortened(_ words: String) -> String {
        let words = ReadableText.shown(TerminalText.plain(words)).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.count > maximumWords ? words.prefix(maximumWords) + "…" : words
    }

    public mutating func change(to state: State, _ words: String = "") { self.state = state; self.words = Self.shortened(words) }

    /// The tool has started it.
    public mutating func began(as native: String, notes: [String] = []) {
        nativeID = native
        self.notes = notes.prefix(4).map { String(Self.shortened($0).prefix(400)) }
        // It is quick: its work may be here before the tool on this Mac ended.
        if state == .starting || state == .unclear { change(to: .working) }
    }

    /// Something new went to it, so it works again. Its answer may be here
    /// already: a tool can take its time to say that something arrived.
    public mutating func asked(now: Date = Date()) {
        if newsAt.map({ $0 <= now }) ?? true { change(to: .working) }
        askedAt = now; silenceKnownAt = nil
    }

    /// It said how far it is, or that it is over.
    public mutating func told(_ report: WorkReport?, else words: String, over isOver: Bool, now: Date = Date()) {
        newsAt = now; saysHowFar = report != nil
        switch report?.state {
        case .done: change(to: .done, report?.words ?? "")
        case .goOn: change(to: .paused, report?.words ?? "")
        case .needsOwner: change(to: .needsOwner, report?.words ?? "")
        case nil: change(to: isOver ? .done : .working, words)
        }
    }

    /// What its branch shows. `isWatched`: the tool itself tells how far it is.
    public mutating func take(_ news: CloudNews, isWatched: Bool = false, now: Date = Date()) {
        base = news.base; commits = news.count; files = news.files.count
        added = news.files.reduce(0) { $0 + ($1.added ?? 0) }; removed = news.files.reduce(0) { $0 + ($1.removed ?? 0) }
        branch = news.branch
        if nativeID == nil, let native = news.commits.lazy.compactMap(\.session).first { nativeID = native }
        tip = news.tip
        // While the tool tells how far it is, commits are only counted. Where
        // it falls silent, the last one is read after all.
        guard !isWatched, tip != readTip else { return }
        readTip = tip
        // Nothing of its own yet: the branch only stands where it began.
        guard let last = news.commits.first, state != .stopped else { return }
        let date = min(now, max(last.date, startedAt))
        // Older than what the owner sent last: that is still to be read there.
        // Git counts in whole seconds.
        if askedAt > startedAt, date.timeIntervalSince1970 < askedAt.timeIntervalSince1970.rounded(.down) { newsAt = max(date, newsAt ?? date); return }
        // The tool has said itself how it ended, after this commit.
        if !state.isOpen, let newsAt, date < newsAt { return }
        told(last.report, else: last.subject, over: false, now: date)
    }

    /// The owner sends it once more, because it did not begin. It gets a branch
    /// of its own: the first one may have been used after all.
    public mutating func again(now: Date = Date()) {
        change(to: .starting)
        branch = CloudBrief.branch(for: title, provider)
        startedAt = now; askedAt = now; newsAt = nil; base = nil; tip = nil; notes = []
    }

    /// The app ended while the tool was still asked. It may have begun.
    public mutating func interrupted() {
        if state == .starting { change(to: .unclear, "Project Control was closed while it began.") }
    }

    /// How it stands in the lists, beside the sessions of this Mac.
    public func record(now: Date = Date()) -> AgentSessionRecord {
        let activity: AgentSessionActivity, waitingFor: String?
        switch state {
        case .starting: (activity, waitingFor) = (.working, nil)
        case .working:
            // What the owner has read once does not come up again.
            let isOld = silenceKnownAt.map { $0 >= lastSign } ?? false
            (activity, waitingFor) = !isSilent(now: now) ? (.working, nil) : isOld ? (.past, nil) : (.needsAnswer, "No news for hours")
        case .paused: (activity, waitingFor) = (.needsAnswer, "It can go on")
        case .needsOwner: (activity, waitingFor) = (.needsAnswer, words.isEmpty ? "It needs you" : FleetBrief.line(words, 120))
        case .unclear: (activity, waitingFor) = (.needsAnswer, "Perhaps it did not begin")
        case .done: (activity, waitingFor) = (.finished, nil)
        case .failed: (activity, waitingFor) = (.failed, nil)
        case .stopped: (activity, waitingFor) = (.past, nil)
        }
        var record = AgentSessionRecord(provider: provider, nativeID: id, title: title, folder: folder, activity: activity, waitingFor: waitingFor,
            startedAt: startedAt, lastActivityAt: lastSign, branch: branch, isOpen: activity == .working || activity == .needsAnswer)
        record.isInCloud = true
        record.workingSince = activity == .working ? askedAt : nil
        return record
    }
}

/// What is stored about sessions in the cloud.
public struct CloudState: Codable, Equatable, Sendable {
    /// Newest first.
    public private(set) var sessions: [CloudSession]
    /// The tools of which the owner was told what leaves this Mac, and said yes.
    public private(set) var agreed: Set<String>
    /// Whether Claude Code may send the repository from this Mac where
    /// Anthropic cannot read it on GitHub.
    public var maySendRepository: Bool

    static let maximumSessions = 400

    public init(sessions: [CloudSession] = [], agreed: Set<String> = [], maySendRepository: Bool = false) {
        self.sessions = sessions; self.agreed = agreed; self.maySendRepository = maySendRepository
    }

    private enum CodingKeys: String, CodingKey { case sessions, agreed, maySendRepository }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sessions: try container.decodeIfPresent([CloudSession].self, forKey: .sessions) ?? [],
            agreed: try container.decodeIfPresent(Set<String>.self, forKey: .agreed) ?? [],
            maySendRepository: try container.decodeIfPresent(Bool.self, forKey: .maySendRepository) ?? false)
    }

    public func hasAgreed(to provider: AgentProvider) -> Bool { agreed.contains(provider.rawValue) }
    public mutating func agree(to provider: AgentProvider, _ isAgreed: Bool = true) {
        if isAgreed { agreed.insert(provider.rawValue) } else { agreed.remove(provider.rawValue) }
    }
    mutating func forgetConsent() {
        agreed = []; maySendRepository = false
        for index in sessions.indices { sessions[index].request?.forgetConsent() }
    }

    /// One that may still work, or waits for the owner, is never dropped for
    /// room.
    public mutating func keep(_ sessions: [CloudSession]) {
        var places = Self.maximumSessions
        self.sessions = sessions.filter { session in
            places -= 1
            return places >= 0 || session.state.isOpen || session.state == .paused || session.state == .needsOwner
        }
    }
}
