import Foundation

/// What a Codex or Claude Code session is doing, taken from what the tool
/// itself reports. Nothing here is inferred from conversation text.
public enum AgentSessionActivity: String, CaseIterable, Sendable {
    /// The tool waits for the owner: a permission, a question, an open dialog.
    case needsAnswer
    /// A turn is running.
    case working
    /// The last turn ended with an error.
    case failed
    /// The last turn finished and the owner may not have seen the result: the
    /// session is still open, or the tool marks it unread.
    case finished
    /// Not open and nothing unread. It can be continued.
    case past
}

/// One session as Codex or Claude Code lists it. Titles usually come from the
/// owner's first prompt, so records stay in memory and are never written to
/// the database, the MCP snapshot, or a log.
public struct AgentSessionRecord: Identifiable, Equatable, Sendable {
    public var provider: AgentProvider
    public var nativeID: String
    public var title: String
    /// The folder the session runs in.
    public var folder: String
    public var activity: AgentSessionActivity
    /// Why the tool waits, in plain words. Only with `needsAnswer`.
    public var waitingFor: String?
    public var startedAt: Date?
    public var lastActivityAt: Date?
    /// When the turn that runs began. The tools' lists do not tell; it is known
    /// for sessions that work in this app.
    public var workingSince: Date?
    public var branch: String?
    /// The folder's Git remote when the session started, if the tool recorded
    /// one. Used only to find the project; never shown or stored.
    public var originURL: String?
    /// The running process, for a session open in a terminal.
    public var processID: Int32?
    /// Whether the tool reports the session as open right now.
    public var isOpen: Bool
    /// Started in the background rather than in a terminal window.
    public var isBackground: Bool
    /// What `claude attach` takes to open a background session.
    public var backgroundID: String?
    /// Whether the tool itself knows if the owner has read the result.
    public var hasNativeReadState: Bool
    /// It runs on the computers of the tool's maker, and not on this Mac.
    public var isInCloud = false

    public var id: String { Self.identifier(provider: provider, nativeID: nativeID) }

    public static func identifier(provider: AgentProvider, nativeID: String) -> String {
        provider.rawValue + ":" + nativeID
    }

    public init(
        provider: AgentProvider, nativeID: String, title: String, folder: String,
        activity: AgentSessionActivity, waitingFor: String? = nil,
        startedAt: Date? = nil, lastActivityAt: Date? = nil,
        branch: String? = nil, originURL: String? = nil, processID: Int32? = nil,
        isOpen: Bool = false, isBackground: Bool = false, backgroundID: String? = nil,
        hasNativeReadState: Bool = false
    ) {
        self.provider = provider; self.nativeID = nativeID; self.title = title; self.folder = folder
        self.activity = activity; self.waitingFor = waitingFor
        self.startedAt = startedAt; self.lastActivityAt = lastActivityAt
        self.branch = branch; self.originURL = originURL; self.processID = processID
        self.isOpen = isOpen; self.isBackground = isBackground; self.backgroundID = backgroundID
        self.hasNativeReadState = hasNativeReadState
    }

    /// A one-line title safe to draw: the first non-empty line, bounded, with
    /// invisible and direction-changing characters shown as escapes.
    public static func displayTitle(_ raw: String?, fallback: String) -> String {
        let line = (raw ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        let text = ApprovalDisplay.visible(line.map { String($0.prefix(maximumTitleCharacters)) } ?? "").text
        return text.isEmpty ? fallback : text
    }

    static let maximumTitleCharacters = 160
    public static let untitled = "Untitled session"

    /// The last component of the session's folder, for sessions without a title.
    public static func folderName(_ folder: String) -> String {
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return ApprovalDisplay.visible(name.isEmpty ? folder : name).text
    }
}

/// Whether one tool's session list could be read, and when.
public struct AgentSessionSourceState: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case ok
        /// The executable is not installed or not chosen.
        case notInstalled
        case failed(String)
    }
    public var status: Status
    public var checkedAt: Date
    public var sessionCount: Int
    /// Session files whose metadata could not be read.
    public var unreadableCount: Int

    public init(status: Status, checkedAt: Date, sessionCount: Int = 0, unreadableCount: Int = 0) {
        self.status = status; self.checkedAt = checkedAt
        self.sessionCount = sessionCount; self.unreadableCount = unreadableCount
    }
}

/// How much of a plan's allowance one tool reports as used.
public struct AgentPlanLimit: Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?
    public init(usedPercent: Double, windowMinutes: Int? = nil, resetsAt: Date? = nil) {
        self.usedPercent = usedPercent; self.windowMinutes = windowMinutes; self.resetsAt = resetsAt
    }
}

/// Every session both tools listed at one moment.
public struct AgentSessionCatalog: Equatable, Sendable {
    public var sessions: [AgentSessionRecord]
    public var sources: [AgentProvider: AgentSessionSourceState]
    public var codexLimits: [AgentPlanLimit]
    public init(sessions: [AgentSessionRecord] = [], sources: [AgentProvider: AgentSessionSourceState] = [:],
                codexLimits: [AgentPlanLimit] = []) {
        self.sessions = sessions; self.sources = sources; self.codexLimits = codexLimits
    }
}
