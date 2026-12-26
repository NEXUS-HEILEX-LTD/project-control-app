import Foundation
import Synchronization

/// Something that a session in Codex's cloud did, as `codex exec --json` tells
/// it.
public struct CloudStep: Equatable, Identifiable, Sendable {
    public enum Content: Equatable, Sendable {
        case said(String)
        case ran(command: String, exitCode: Int?)
        case changed([String])
        case note(String)
    }
    public let id: String
    public var content: Content
    public var isRunning: Bool
    public init(id: String, _ content: Content, isRunning: Bool = false) { self.id = id; self.content = content; self.isRunning = isRunning }
}

/// Codex's own way into its cloud: `codex exec --cloud`, and `codex exec resume
/// --cloud <ID>` for what follows. It stays with the session as long as this
/// app runs and tells what goes on. When it goes, the session goes on.
public final class CodexCloudRun: Sendable {
    public enum Event: Equatable, Sendable {
        /// The session has this ID. The prompt goes out right after that.
        case began(String)
        /// The prompt has arrived, and it works on it.
        case took
        case step(CloudStep)
        case ended(End)
    }
    public enum End: Equatable, Sendable {
        case finished, stopped
        case failed(String)
        /// Something there waits for an answer that this way cannot give.
        case waits(String)
        case needsSignIn(String)
        /// Nothing went out, and Codex said why.
        case refused(String)
        /// The line to it is gone. `hadBegun`: it was at work, and may go on.
        /// Otherwise nobody here knows whether the prompt arrived.
        case lost(String, hadBegun: Bool)
    }

    private let process = RuntimeProcess()
    private let isStopped = Mutex(false)
    private let configuration: AgentRuntimeConfiguration
    private let folder: String
    private let prompt: String
    private let thread: String?

    /// `thread`: the session to go on with. Nil starts a new one.
    public init(_ prompt: String, in folder: String, thread: String? = nil, configuration: AgentRuntimeConfiguration) {
        self.prompt = prompt; self.folder = folder; self.thread = thread; self.configuration = configuration
    }

    static func arguments(folder: String, thread: String?) -> [String] {
        thread.map { ["exec", "resume", "--cloud", "--json", $0, "-"] } ?? ["exec", "--cloud", "--json", "-C", folder, "-"]
    }
    public static func isThread(_ id: String) -> Bool { UUID(uuidString: id) != nil }

    /// Asks once. The stream ends with how the turn did.
    public func start() -> AsyncStream<Event> {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        guard thread.map(Self.isThread) ?? true else {
            continuation.yield(.ended(.refused("The ID of this session is not known."))); continuation.finish()
            return events
        }
        do { try process.launch(executable: configuration.executablePath, arguments: Self.arguments(folder: folder, thread: thread), cwd: folder, environment: configuration.environment) }
        catch { continuation.yield(.ended(.refused(error.localizedDescription))); continuation.finish(); return events }
        process.post(line: prompt); process.finishInput()
        Task { [self] in
            var reader = Reader()
            for await event in process.events {
                switch event {
                case let .line(line): for event in reader.read(line) { continuation.yield(event) }
                case let .diagnostic(data): reader.note(String(decoding: data, as: UTF8.self))
                case .invalidOutput: reader.note("Codex sent a message that is too large.")
                case let .exited(code): continuation.yield(.ended(reader.end(code, isStopped: isStopped.withLock { $0 })))
                }
            }
            continuation.finish()
        }
        return events
    }

    /// Codex tells its cloud to stop the turn when it is interrupted.
    public func stop() { isStopped.withLock { $0 = true }; process.interrupt() }
    /// Only this app lets go. The session goes on.
    public func letGo() { process.terminate() }

    /// Makes sense of what Codex prints, one line at a time.
    struct Reader {
        private(set) var thread: String?
        private var hasBegun = false
        private var end: End?
        private var errors = ""
        private var lastError = ""

        mutating func note(_ text: String) { errors = String((errors + text).suffix(16_384)) }

        mutating func read(_ line: Data) -> [Event] {
            guard let value = try? RuntimeJSON.parse(line), let type = value["type"].stringValue else { return [] }
            switch type {
            case "thread.started":
                guard let id = value["thread_id"].stringValue, CodexCloudRun.isThread(id) else { return [] }
                thread = id.lowercased()
                return [.began(id.lowercased())]
            case "turn.started": return took()
            case "turn.completed": end = .finished
            case "turn.failed": end = .failed(CloudSession.shortened(value["error"]["message"].stringValue ?? "The turn ended with an error."))
            case "error": lastError = CloudSession.shortened(value["message"].stringValue ?? "")
            case "item.started", "item.updated", "item.completed":
                return took() + (Self.step(value["item"], isRunning: type != "item.completed").map { [.step($0)] } ?? [])
            default: break
            }
            return []
        }

        private mutating func took() -> [Event] {
            defer { hasBegun = true }
            return hasBegun ? [] : [.took]
        }

        private static func step(_ item: RuntimeJSON, isRunning: Bool) -> CloudStep? {
            guard let id = item["id"].stringValue else { return nil }
            func text(_ value: String?) -> String { String(ReadableText.shown(TerminalText.plain(value ?? "")).prefix(20_000)) }
            switch item["type"].stringValue {
            case "agent_message": return CloudStep(id: id, .said(text(item["text"].stringValue)), isRunning: isRunning)
            case "command_execution": return CloudStep(id: id, .ran(command: text(item["command"].stringValue), exitCode: item["exit_code"].intValue), isRunning: isRunning)
            case "file_change":
                return CloudStep(id: id, .changed((item["changes"].arrayValue ?? []).prefix(200).compactMap { $0["path"].stringValue.map { ApprovalDisplay.visible($0).text } }), isRunning: isRunning)
            case "error": return CloudStep(id: id, .note(text(item["message"].stringValue)))
            default: return nil
            }
        }

        func end(_ code: Int32, isStopped: Bool) -> End {
            if let end { return end }
            let lines = TerminalText.plain(errors).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let said = (lines.last { $0.hasPrefix("Error:") } ?? (lastError.isEmpty ? lines.last : lastError) ?? "").replacing("Error: ", with: ""), words = CloudSession.shortened(said)
            if words.contains("Sign in with ChatGPT") || words.contains("codex login") { return .needsSignIn(words) }
            if words.contains("waiting for approval or user input") { return .waits(words) }
            // Codex tells of a turn that was stopped only by the way it ends.
            if isStopped || hasBegun && code == 1 && words.isEmpty { return .stopped }
            if thread != nil || code != 1 || words.isEmpty || words.contains("before retrying") || ClaudeCloud.brokeOff(words) {
                return .lost(words.isEmpty ? "The connection to it ended." : "Codex says: " + words, hadBegun: hasBegun)
            }
            return .refused("Codex says: " + words)
        }
    }
}

/// The commands with which the owner opens a session of a cloud in Terminal.
public enum CloudTerminal {
    /// Claude Code brings the conversation and the branch to this Mac, and
    /// Codex opens the session where it is. Nil unless every part is what it
    /// should be, so nothing else can reach the shell.
    public static func open(_ session: CloudSession, executable: String) -> String? {
        guard let id = session.nativeID, session.provider == .claude ? CloudAddress.isSession(id) : CodexCloudRun.isThread(id) else { return nil }
        return command(in: session.folder, executable, session.provider == .claude ? ["--teleport", id] : ["resume", "--cloud", id])
    }

    /// Claude Code itself, so that it can ask whether the owner trusts a folder.
    public static func plain(in folder: String, executable: String) -> String? { command(in: folder, executable, []) }

    /// GitHub's own program, which asks there who the owner is and opens the
    /// page to sign in on.
    public static func signIn(to executable: String) -> String? {
        command(in: FileManager.default.homeDirectoryForCurrentUser.path, executable, ["auth", "login", "--hostname", "github.com", "--web"])
    }

    private static func command(in folder: String, _ executable: String, _ arguments: [String]) -> String? {
        guard folder.hasPrefix("/"), executable.hasPrefix("/"), !ApprovalDisplay.visible(folder).hadHidden, !ApprovalDisplay.visible(executable).hadHidden,
              FileManager.default.fileExists(atPath: folder) else { return nil }
        func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "cd \(quoted(folder)) && " + ([executable] + arguments).map(quoted).joined(separator: " ")
    }
}
