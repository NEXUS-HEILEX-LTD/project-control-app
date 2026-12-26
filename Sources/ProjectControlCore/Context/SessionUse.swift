import Foundation

/// Tokens that a session has used.
public struct SessionUse: Codable, Equatable, Sendable {
    /// All of them: what was read, also again from the cache, and what was
    /// written.
    public private(set) var total: Int
    /// Read again from the cache.
    public private(set) var cached: Int
    public private(set) var written: Int

    public init(total: Int = 0, cached: Int = 0, written: Int = 0) {
        self.total = Self.sane(total); self.cached = Self.sane(cached); self.written = Self.sane(written)
    }

    /// A tool's number never breaks the sum, whatever it says.
    private static func sane(_ count: Int) -> Int { min(max(0, count), 1 << 50) }

    public static func + (one: SessionUse, other: SessionUse) -> SessionUse {
        SessionUse(total: one.total + other.total, cached: one.cached + other.cached, written: one.written + other.written)
    }
    /// What came on top of an earlier number.
    public func since(_ earlier: SessionUse) -> SessionUse { SessionUse(total: total - earlier.total, cached: cached - earlier.cached, written: written - earlier.written) }

    /// Of the usage that Claude Code reports for one turn.
    static func claude(_ usage: RuntimeJSON) -> SessionUse? {
        let read = usage["cache_read_input_tokens"].intValue ?? 0, written = usage["output_tokens"].intValue ?? 0
        let use = SessionUse(total: sane(usage["input_tokens"].intValue ?? 0) + sane(usage["cache_creation_input_tokens"].intValue ?? 0) + sane(read) + sane(written), cached: read, written: written)
        return use.total > 0 ? use : nil
    }
    /// Of what each model has used so far, with the agents a session started.
    static func claude(models: RuntimeJSON) -> SessionUse? {
        let use = (models.objectValue ?? [:]).values.reduce(SessionUse()) { all, model in
            let read = model["cacheReadInputTokens"].intValue ?? 0, written = model["outputTokens"].intValue ?? 0
            return all + SessionUse(total: sane(model["inputTokens"].intValue ?? 0) + sane(model["cacheCreationInputTokens"].intValue ?? 0) + sane(read) + sane(written), cached: read, written: written)
        }
        return use.total > 0 ? use : nil
    }
    static func codex(_ usage: RuntimeJSON) -> SessionUse? {
        guard let total = usage["totalTokens"].intValue, total > 0 else { return nil }
        return SessionUse(total: total, cached: usage["cachedInputTokens"].intValue ?? 0, written: usage["outputTokens"].intValue ?? 0)
    }
}

/// What a tool says about it.
public struct SessionUseReport: Equatable, Sendable {
    /// All so far, as far as the tool knows. It may begin at zero again when the
    /// tool goes on with a session.
    public var soFar: SessionUse?
    /// Only what came last.
    public var last: SessionUse?
    public init(soFar: SessionUse? = nil, last: SessionUse? = nil) { self.soFar = soFar; self.last = last }
}

/// Adds up what a tool reports while it runs.
public struct SessionUseCount: Equatable, Sendable {
    private var said: SessionUse?
    public init() {}

    /// `isCopy`: the session began as a copy of another one.
    public mutating func add(_ report: SessionUseReport, to known: SessionUse, isCopy: Bool = false) -> SessionUse {
        guard let soFar = report.soFar else { return report.last.map { known + $0 } ?? known }
        defer { said = soFar }
        if let said { return known + soFar.since(said) }
        // The numbers of a copy begin with those of the original.
        if isCopy, known.total == 0 { return report.last ?? soFar }
        // A tool that goes on with a session goes on counting, unless it was
        // broken off before.
        return soFar.total >= known.total ? soFar : known + (report.last ?? soFar)
    }
}

/// What is stored about it.
public struct CountedUse: Codable, Equatable, Sendable {
    public var use: SessionUse
    public var provider: AgentProvider
    public var project: ProjectID?
    /// For the list, where the tool does not name the session any more.
    public var title: String
    public var at: Date
    public init(_ use: SessionUse, provider: AgentProvider, project: ProjectID?, title: String, at: Date = Date()) {
        self.use = use; self.provider = provider; self.project = project; self.title = String(title.prefix(200)); self.at = at
    }

    /// What the Manager of a project uses is counted like a session.
    public static func manager(of project: ProjectID) -> String { "manager:" + project.rawValue }
}
