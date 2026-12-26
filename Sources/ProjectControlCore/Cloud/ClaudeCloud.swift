import Foundation

/// How asking a tool to start a session in the cloud ended.
public enum CloudStart: Equatable, Sendable {
    /// `notes`: what it said about the files it begins with.
    case began(id: String, notes: [String])
    case needsSignIn(String)
    /// It did not begin, and the tool said why.
    case refused(String)
    /// It may have begun, and nobody here can tell.
    case unclear(String)
}

/// How sending something to a session in the cloud ended.
public enum CloudDelivery: Equatable, Sendable {
    case sent
    case needsSignIn(String)
    case refused(String)
    /// It may have arrived.
    case unclear(String)
}

/// Claude Code's own ways into its cloud. A new session: `claude --cloud
/// "task"`, which works only in a terminal. A message to one that is there:
/// `claude -p --cloud <ID>`. It has no way to list, read, or stop them from
/// another program.
public actor ClaudeCloudStart {
    private let configuration: AgentRuntimeConfiguration
    private let folder: String
    private let prompt: String
    private let maySendRepository: Bool
    private let run = TerminalRun()
    /// How long it may take, how long it may be silent, and how long it may go
    /// on once the session is there.
    private let patience: Duration, quiet: Duration, farewell: Duration
    private var shown = ""
    private var lastShownAt = ContinuousClock.now
    private var isOver = false
    private var isCancelled = false
    private var ending: Task<Void, Never>?

    /// `maySendRepository`: without it, the files can only come from GitHub.
    public init(_ prompt: String, in folder: String, configuration: AgentRuntimeConfiguration, maySendRepository: Bool = false, patience: Duration = .seconds(600), quiet: Duration = .seconds(60), farewell: Duration = .seconds(8)) {
        self.prompt = prompt; self.folder = folder; self.configuration = configuration; self.maySendRepository = maySendRepository
        self.patience = patience; self.quiet = quiet; self.farewell = farewell
    }

    static func arguments(_ prompt: String) -> [String] { ["--cloud", prompt] }

    static func environment(_ base: [String: String], maySendRepository: Bool) -> [String: String] {
        // Plain lines instead of a drawn window: Claude Code's own setting for
        // screen readers.
        var values = ClaudeCloud.environment(base).merging(["CLAUDE_AX_SCREEN_READER": "1", "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "1"]) { $1 }
        values["CCR_FORCE_BUNDLE"] = nil
        // Claude Code sends no repository without its feature flags, says its
        // documentation, and starts the session from GitHub all the same. The
        // second name is for versions before 2.1.319.
        if !maySendRepository { values["CLAUDE_CODE_DISABLE_FEATURE_FLAGS"] = "1"; values["DISABLE_GROWTHBOOK"] = "1" }
        return values
    }

    /// Asks once, and never again by itself. `progress` gets its last words.
    public func begin(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> CloudStart {
        do {
            try run.launch(executable: configuration.executablePath, arguments: Self.arguments(prompt), folder: folder, environment: Self.environment(configuration.environment, maySendRepository: maySendRepository))
        } catch { return .refused(error.localizedDescription) }
        let watching = Task { await watch() }
        defer { watching.cancel(); ending?.cancel() }
        var last = "", code: Int32?
        for await event in run.events {
            switch event {
            case let .shown(text):
                shown = text; lastShownAt = .now
                if let line = TerminalRun.words(text).split(separator: "\n").last.map(String.init), line != last, Self.session(in: text, prompt) == nil { last = line; progress(FleetBrief.line(line, 200)) }
                // The session is there. What the program does from now on is for
                // somebody who looks at it.
                if Self.session(in: text, prompt) != nil { letGoSoon() }
            case let .ended(status): code = status
            }
        }
        isOver = true
        return Self.outcome(shown, prompt, code: code ?? -1, wasEnded: isCancelled)
    }

    /// The owner does not want to wait. It may have begun all the same.
    public func cancel() async { isCancelled = true; await run.hangUp() }

    private func letGoSoon() {
        guard ending == nil else { return }
        ending = Task { [run, farewell] in
            try? await Task.sleep(for: farewell)
            if !Task.isCancelled { await run.hangUp() }
        }
    }

    private func watch() async {
        let deadline = ContinuousClock.now + patience
        while !Task.isCancelled, !isOver {
            try? await Task.sleep(for: min(quiet / 4, .seconds(2)))
            guard !Task.isCancelled, !isOver, ending == nil else { return }
            if ContinuousClock.now > deadline || ContinuousClock.now - lastShownAt > quiet { return await cancel() }
        }
    }

    /// The ID of the new session: the first one it names that is not in the
    /// owner's own words. Where the text may go on, it is not whole yet.
    static func session(in shown: String, _ prompt: String) -> String? {
        let shown = TerminalRun.open(shown), own = Set(CloudAddress.sessions(in: prompt)), found = CloudAddress.sessions(in: shown).filter { !own.contains($0) }
        return (found.first { shown.contains("claude.ai/code/\($0)") } ?? found.first).flatMap { shown.hasSuffix($0) ? nil : $0 }
    }

    static func outcome(_ shown: String, _ prompt: String, code: Int32, wasEnded: Bool) -> CloudStart {
        // At its end every ID is whole.
        if let id = session(in: shown + "\n", prompt) { return .began(id: id, notes: notes(shown)) }
        let words = TerminalRun.words(shown), lines = words.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("[Screen Reader Mode") }
        let said = (lines.last { $0.contains("Error:") } ?? lines.suffix(10).joined(separator: "\n")).replacing("Error: ", with: "")
        if ClaudeCloud.lacksSignIn(said) { return .needsSignIn(CloudSession.shortened(said)) }
        if wasEnded { return .unclear(said.isEmpty ? "Claude Code did not answer." : "Claude Code waited, and said last:\n" + said) }
        guard code != 0, !said.isEmpty else { return .unclear(said.isEmpty ? "Claude Code ended without a word." : "Claude Code named no session. It says:\n" + said) }
        return ClaudeCloud.brokeOff(said) ? .unclear("Claude Code says: " + said) : .refused("Claude Code says: " + said)
    }

    /// Where it does not begin with what is on this Mac.
    static func notes(_ shown: String) -> [String] {
        TerminalRun.words(shown).split(separator: "\n").map(String.init).filter { $0.contains("is not on GitHub") || $0.contains("Left on this machine") }
    }
}

public enum ClaudeCloud {
    /// A session in the cloud always uses the owner's plan. A key for the API
    /// would only make Claude Code ask here whether to use it.
    static func environment(_ base: [String: String]) -> [String: String] {
        let keys = NativeAgentRuntime.claudeAPIOverrides(in: base)
        return ClaudeSessionConnection.environment(base).filter { !keys.contains($0.key) }
    }

    /// Sends one message. It is queued there, and an answer comes only through
    /// the branch.
    public static func send(_ text: String, to session: String, in folder: String, configuration: AgentRuntimeConfiguration, timeout: Double = 90) async -> CloudDelivery {
        guard CloudAddress.isSession(session) else { return .refused("The ID of this session is not known.") }
        let answer: CloudProcess.Answer
        do {
            answer = try await CloudProcess.run(configuration.executablePath, ["-p", "--cloud", session, "--output-format", "json"], in: folder,
                environment: environment(configuration.environment), input: text, timeout: timeout)
        } catch is CancellationError { return .unclear("It was broken off on its way.") } catch { return .refused(error.localizedDescription) }
        let result = answer.output.split(separator: "\n").reversed().lazy.compactMap { try? RuntimeJSON.parse(Data($0.utf8)) }.first { $0["ok"].boolValue != nil }
        if result?["ok"].boolValue == true { return .sent }
        guard answer.code != nil else { return .unclear("Claude Code did not say in time whether it arrived.") }
        let words = CloudSession.shortened(result?["error"].stringValue ?? answer.words.replacing("Error: ", with: ""))
        if lacksSignIn(words) { return .needsSignIn(words) }
        if answer.code == 0 || brokeOff(words) { return .unclear(words.isEmpty ? "Claude Code did not say whether it arrived." : "Claude Code says: " + words) }
        return .refused("Claude Code says: " + (words.isEmpty ? "nothing (exit \(answer.code ?? -1))." : words))
    }

    static func lacksSignIn(_ words: String) -> Bool {
        words.contains("claude.ai sign-in") || words.contains("claude auth login") || words.contains("Unable to get organization UUID")
    }

    /// The line broke while it was asked, so it may have heard it.
    static func brokeOff(_ words: String) -> Bool {
        let words = words.lowercased()
        return ["timeout", "timed out", "socket", "econn", "network", "fetch failed", "aborted", "status code 5", "internal server error", "bad gateway"].contains(where: words.contains)
    }
}
