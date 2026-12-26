import Foundation

/// Where the owner signs in to a tool.
public struct SignInPage: Equatable, Sendable {
    /// Checked to belong to the maker of the tool. Nil when the tool named a
    /// page that is not known: it is neither opened nor shown here.
    public var address: URL?
    /// The tool opened the browser itself. `address` is then the way in for
    /// when that did not work.
    public var isOpen: Bool
    /// The page may end with a code for the tool.
    public var takesCode: Bool
    public init(address: URL?, isOpen: Bool, takesCode: Bool) {
        self.address = address; self.isOpen = isOpen; self.takesCode = takesCode
    }
}

/// One sign-in to a tool, the way its own console does it: the owner signs in
/// in their browser, on the page of the tool's maker, and the tool keeps what
/// comes back. No password and no token passes through this app.
public protocol ToolSignIn: Actor {
    /// Begins, and tells where the page is.
    func begin() async throws -> SignInPage
    /// Returns when the tool has the sign-in, and throws when it will not come:
    /// `CancellationError` after `cancel`.
    func finish() async throws
    /// Hands the tool a code that the page showed.
    func enter(_ code: String) async throws
    func cancel() async
}

/// The pages on which the makers of the tools let their users sign in. The
/// address comes from another program, so nothing else is ever opened.
public enum SignInAddress {
    static let hosts: [AgentProvider: Set<String>] = [
        .claude: ["claude.ai", "claude.com", "platform.claude.com", "console.anthropic.com"],
        .codex: ["auth.openai.com", "chatgpt.com"]
    ]

    static func checked(_ text: String, for provider: AgentProvider) -> URL? {
        guard text.utf8.count <= 8_192, let parts = URLComponents(string: text), parts.scheme == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), hosts[provider]?.contains(host) == true else { return nil }
        return parts.url
    }
}

/// What the tools say when nobody is signed in, or the sign-in is not taken.
enum SignInNeeds {
    /// How a turn ends that a tool turned down for want of a sign-in.
    static func message(_ provider: AgentProvider, words: String?) -> String {
        // "Login expired · Please run /login": the button here does that.
        let reason = TerminalText.plain(words ?? "").split(separator: "·").first?.split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return "\(provider.displayName) needs you to sign in." + (reason.isEmpty ? "" : " It says: “\(reason.count > 240 ? String(reason.prefix(240)) + "…" : reason)”")
    }

    /// Claude Code marks its answer with this.
    static func isClaude(_ message: RuntimeJSON) -> Bool { message["error"].stringValue == "authentication_failed" }
    /// Codex names the kind of every error that ends a turn.
    static func isCodex(_ error: RuntimeJSON) -> Bool { error["codexErrorInfo"].stringValue == "unauthorized" }
}

/// Signs in with `claude auth login`, the command Claude Code has for it. It
/// opens the browser and waits for the page to report back; when the browser
/// runs elsewhere, the page shows a code instead.
public actor ClaudeSignIn: ToolSignIn {
    private let configuration: AgentRuntimeConfiguration
    private let patience: Duration
    private let process = RuntimeProcess(maximumLine: 1 << 20)
    private var errorText = ""
    /// Why this app ended it.
    private var ending: (any Error)?

    /// `patience` is how long the owner may take.
    public init(configuration: AgentRuntimeConfiguration, patience: Duration = .seconds(900)) {
        self.configuration = configuration; self.patience = patience
    }

    public func begin() async throws -> SignInPage {
        if let ending { throw ending }
        try process.launch(executable: configuration.executablePath, arguments: ["auth", "login"], cwd: nil,
            environment: ClaudeSessionConnection.environment(configuration.environment))
        let limit = end(after: .seconds(40), "Claude Code did not say where to sign in.")
        defer { limit.cancel() }
        for await event in process.events {
            guard case let .line(line) = event else { try note(event); continue }
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix("http") else { continue }
            return SignInPage(address: SignInAddress.checked(text, for: .claude), isOpen: true, takesCode: true)
        }
        throw ending ?? CancellationError()
    }

    public func finish() async throws {
        let limit = end(after: patience, "Nobody finished the sign-in in time.")
        defer { limit.cancel() }
        for await event in process.events {
            if case .exited(0) = event { return }
            try note(event)
        }
        throw ending ?? CancellationError()
    }

    private func note(_ event: RuntimeProcessEvent) throws {
        switch event {
        case .line: break
        case let .diagnostic(data): errorText = String((errorText + String(decoding: data, as: UTF8.self)).suffix(8_192))
        case .invalidOutput: errorText = "Claude Code sent a message that is too large."
        case let .exited(code):
            if let ending { throw ending }
            let words = TerminalText.plain(errorText).trimmingCharacters(in: .whitespacesAndNewlines).replacing("Couldn't log in: ", with: "")
                .split(separator: "\n").suffix(3).joined(separator: "\n")
            throw AgentRuntimeError.unavailable(words.isEmpty ? "Claude Code ended the sign-in (exit \(code))." : words)
        }
    }

    public func enter(_ code: String) throws {
        // Copied from a narrow window it may have been broken into lines.
        let code = String(code.filter { !$0.isWhitespace })
        guard !code.isEmpty, code.utf8.count <= 4_096, code.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
            throw AgentRuntimeError.protocolFailure("This is not the code from the page. Copy it again.")
        }
        process.post(line: code)
    }

    public func cancel() { stop(CancellationError()) }

    private func stop(_ reason: any Error) {
        if ending == nil { ending = reason }
        process.terminate()
    }

    private func end(after time: Duration, _ reason: String) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: time)
            if !Task.isCancelled { stop(AgentRuntimeError.unavailable(reason)) }
        }
    }
}

/// Signs in through the Codex service that also runs the sessions here, so
/// they have the new sign-in at once. Codex names the page, and it reports back
/// to Codex by itself.
public actor CodexSignIn: ToolSignIn {
    private let hub: CodexHub
    private let patience: Duration
    private var attempt: (id: String, news: CodexHub.AccountNews)?
    private var ending: (any Error)?

    public init(hub: CodexHub, patience: Duration = .seconds(900)) { self.hub = hub; self.patience = patience }

    public func begin() async throws -> SignInPage {
        // Asked for first, so that no answer comes before somebody listens.
        let news = await hub.accountNews()
        do {
            let answer = try await hub.request("account/login/start", .object(["type": .string("chatgpt")]), timeout: 60)
            guard let id = answer["loginId"].stringValue, let text = answer["authUrl"].stringValue else {
                throw AgentRuntimeError.protocolFailure("Codex did not say where to sign in.")
            }
            attempt = (id, news)
            guard let address = SignInAddress.checked(text, for: .codex) else {
                throw AgentRuntimeError.unavailable("Codex named a page that is not one of OpenAI's sign-in pages, so it was not opened.")
            }
            if let ending { throw ending }
            return SignInPage(address: address, isOpen: false, takesCode: false)
        } catch {
            await stop(error)
            await hub.end(news)
            throw ending ?? error
        }
    }

    public func finish() async throws {
        guard let attempt else { throw ending ?? CancellationError() }
        let limit = Task {
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { await stop(AgentRuntimeError.unavailable("Nobody finished the sign-in in time.")) }
        }
        defer { limit.cancel() }
        var result: Result<Void, any Error> = .failure(CancellationError())
        for await event in attempt.news.events {
            if event.method == CodexEvent.disconnected {
                result = .failure(AgentRuntimeError.unavailable(event.values.stringValue ?? "Codex ended unexpectedly.")); break
            }
            // An earlier attempt that this one replaced ends here as well.
            guard event.method == "account/login/completed", event.values["loginId"].stringValue == attempt.id else { continue }
            if event.values["success"].boolValue == true { result = .success(()) } else {
                let words = TerminalText.plain(event.values["error"].stringValue ?? "").replacing("Login server error: ", with: "")
                result = .failure(AgentRuntimeError.unavailable(words.isEmpty ? "Codex ended the sign-in." : words))
            }
            break
        }
        await hub.end(attempt.news)
        if case .failure = result, let ending { throw ending }
        try result.get()
    }

    public func enter(_ code: String) throws { throw AgentRuntimeError.protocolFailure("Codex takes no code. Finish in the browser.") }

    public func cancel() async { await stop(CancellationError()) }

    private func stop(_ reason: any Error) async {
        if ending == nil { ending = reason }
        guard let attempt else { return }
        _ = try? await hub.request("account/login/cancel", .object(["loginId": .string(attempt.id)]), timeout: 5)
        await hub.end(attempt.news)
    }
}
