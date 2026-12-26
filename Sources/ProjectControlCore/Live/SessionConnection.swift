import Foundation

/// How to reach one session. The session itself belongs to the tool: it keeps
/// the conversation in its own store, where the tool's own apps find it too.
public struct SessionTarget: Equatable, Sendable {
    public enum Start: Equatable, Sendable {
        case new
        case resume(String)
        /// Leaves the original as it is and goes on in a copy: of all of it, or
        /// up to and with one message (Claude Code) or turn (Codex).
        case copy(of: String, through: String? = nil)
    }
    public var provider: AgentProvider
    public var folder: String
    public var start: Start
    public var settings: SessionSettings
    /// Whether the owner trusts the folder. Only then do the project's own
    /// settings, hooks, and servers load, because they can run programs.
    public var isTrusted: Bool
    /// Whether the owner allowed full access in Settings at all.
    public var allowsFullAccess: Bool
    /// What the owner wants every session of the project to know. The tool puts
    /// it beside its own instructions; it is no prompt, and stands on no command
    /// line, where every program could read it.
    public var instructions: String?
    /// Further folders whose files it may use as those of its own.
    public var folders: [String]
    /// Set where it only reads, in its own folder and in these, and never asks
    /// for more. What the settings say about permissions does not count then.
    public var reading: [String]?

    public init(provider: AgentProvider, folder: String, start: Start = .new, settings: SessionSettings = SessionSettings(),
                isTrusted: Bool = false, allowsFullAccess: Bool = false, instructions: String? = nil, folders: [String] = [], reading: [String]? = nil) {
        self.provider = provider; self.folder = folder; self.start = start; self.settings = settings
        self.isTrusted = isTrusted; self.allowsFullAccess = allowsFullAccess; self.instructions = instructions; self.folders = folders
        self.reading = reading
    }
}

/// Where a copy has to end to leave out one prompt and all that followed.
public enum SessionCut: Equatable, Sendable {
    /// Nothing stands before the prompt: a new session does.
    case start
    /// After this message or turn, by the tool's own name for it.
    case after(String)

    public static func missing(_ provider: AgentProvider) -> AgentRuntimeError {
        .unavailable("\(provider.displayName) has no place right before this prompt to go back to. Choose an earlier one.")
    }
}

/// What the owner sends.
public struct SessionPrompt: Equatable, Sendable, Identifiable {
    public struct Picture: Equatable, Sendable {
        /// Such as `image/png`.
        public var type: String
        public var data: Data
        public init(type: String, data: Data) { self.type = type; self.data = data }
    }
    public enum Timing: String, Sendable {
        /// Read as soon as the step that runs now is done.
        case next
        /// Read when the turn is over.
        case later
    }
    public let id: String
    public var text: String
    public var pictures: [Picture]
    /// Codex skills named in the text.
    public var skills: [SessionCommand]
    public var timing: Timing
    /// Commands the owner ran since the last prompt. The tool gets them as its
    /// own terminal would tell them, and not as words of the owner.
    public var runs: [ShellRun]
    /// What the app itself tells the tool along with it.
    public var facts: String?

    public init(id: String = UUID().uuidString.lowercased(), text: String, pictures: [Picture] = [], skills: [SessionCommand] = [], timing: Timing = .next, runs: [ShellRun] = [], facts: String? = nil) {
        self.id = id; self.text = text; self.pictures = pictures; self.skills = skills; self.timing = timing; self.runs = runs; self.facts = facts
    }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty }
    /// Whether the tool answers the words. Where it only makes room, or Codex
    /// begins a review apart from the conversation, what the owner ran would be
    /// lost, so it stays for the next prompt.
    public static func listens(_ provider: AgentProvider, to text: String) -> Bool {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isWhitespace }
        return word != "/compact" && (provider != .codex || word != "/review")
    }
    /// Whether the tool reads it only when the turn is over. Claude Code gives
    /// all that begins with "/" a turn of its own, even a path.
    public func waitsForTurn(_ provider: AgentProvider) -> Bool {
        timing == .later || (provider == .claude ? text.hasPrefix("/") : !Self.listens(provider, to: text))
    }
    func entry(_ delivery: TimelinePrompt.Delivery) -> TimelinePrompt {
        TimelinePrompt(text: text, attachments: pictures.count, delivery: delivery)
    }

    static let maximumTextBytes = 2_000_000
    static let maximumPictureBytes = 24 << 20

    func check() throws {
        guard !isEmpty else { throw AgentRuntimeError.protocolFailure("Write something first.") }
        guard text.utf8.count <= Self.maximumTextBytes else { throw AgentRuntimeError.protocolFailure("The text is too long to send. Save it as a file in the project and name the file instead.") }
        guard pictures.reduce(0, { $0 + $1.data.count }) <= Self.maximumPictureBytes else {
            throw AgentRuntimeError.protocolFailure("The pictures are too large to send together.")
        }
    }
}

/// One live session. Whatever happens in it arrives as `updates`.
public protocol SessionConnection: Actor {
    nonisolated var updates: AsyncStream<SessionUpdate> { get }

    /// Gets the tool ready without sending anything, so that commands and
    /// models are known and the first answer comes sooner.
    func prepare() async throws
    /// Makes sure that the tool can take a prompt. Throws `signedOut` when
    /// nobody is signed in to it.
    func ready() async throws
    /// The owner signed in, perhaps with another account: what comes next uses
    /// the new sign-in.
    func renew() async
    /// Shows the prompt in the timeline at once and sends it. A prompt that
    /// never reached the tool is marked so there; it is not sent again.
    func send(_ prompt: SessionPrompt) async
    /// Takes back a prompt the tool has not read yet. Returns whether that went:
    /// then it comes with `returned`.
    func withdraw(_ promptID: String) async -> Bool
    func answer(_ requestID: String, _ answer: SessionAnswer) async throws
    /// Stops the turn. What the tool has not read by then comes back as
    /// `returned`.
    func stop() async
    func change(_ settings: SessionSettings) async throws
    func rename(_ title: String) async throws
    func stopBackground(_ taskID: String) async throws
    /// What the owner decided in Settings, or about the folder, since.
    func allow(fullAccess: Bool, trust: Bool) async
    /// One that only reads does so in these folders from its next turn on.
    func read(in folders: [String]) async
    /// Ends the connection. The session stays in the tool's store.
    func close() async
}

extension SessionConnection {
    public func read(in folders: [String]) async {}
}

extension AsyncStream<SessionUpdate>.Continuation {
    /// Takes prompts out of the conversation and gives them back to the owner. In
    /// one message, so that they are never gone in between.
    func giveBack(_ prompts: [SessionPrompt]) { if !prompts.isEmpty { yield(.returned(prompts)) } }
}

/// Requests to a tool that wait for its answer.
struct PendingAnswers {
    private var waiting: [String: CheckedContinuation<RuntimeJSON, any Error>] = [:]
    private var last = 0

    var isEmpty: Bool { waiting.isEmpty }
    mutating func next() -> String { last += 1; return "pc-\(last)" }
    mutating func add(_ id: String, _ continuation: CheckedContinuation<RuntimeJSON, any Error>) { waiting[id] = continuation }
    mutating func resolve(_ id: String, _ result: Result<RuntimeJSON, any Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }
    mutating func failAll(_ error: any Error) {
        let all = waiting; waiting = [:]
        for continuation in all.values { continuation.resume(throwing: error) }
    }
}
