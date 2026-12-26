import Foundation
import Testing
@testable import ProjectControlCore

/// Signing in to both tools from here, against the stand-in that plays them
/// (Tests/RuntimeFixtures/live-engine.py). No browser opens, no real account is
/// touched, and nothing leaves this Mac.
@Suite("Signing in to the tools")
struct ToolSignInTests {
    typealias Watch = LiveSessionConnectionTests.Watch

    /// A folder for one test, with the accounts the stand-in knows.
    struct Place {
        let folder: URL
        let live: LiveSessionConnectionTests.Place
        init() throws {
            live = try LiveSessionConnectionTests.Place()
            folder = live.folder.appendingPathComponent("accounts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        func configuration(_ provider: AgentProvider, extra: [String: String] = [:]) -> AgentRuntimeConfiguration {
            live.configuration(provider, extra: ["FIXTURE_ACCOUNTS": folder.path].merging(extra) { $1 })
        }
        private func file(_ provider: AgentProvider, _ suffix: String = "") -> URL { folder.appendingPathComponent(provider.rawValue + suffix) }
        func account(_ provider: AgentProvider) -> String? { try? String(contentsOf: file(provider), encoding: .utf8) }
        /// Somebody signs in with the tool itself, somewhere else.
        func set(_ provider: AgentProvider, _ account: String) throws { try Data(account.utf8).write(to: file(provider)) }
        /// The owner finishes on the page in their browser.
        func approve(_ provider: AgentProvider, as account: String = "plan") throws { try Data(account.utf8).write(to: file(provider, "-page"), options: .atomic) }
        func told(_ method: String) -> Int { live.heard("in").count { $0["method"].stringValue == method } }
        func remove() { live.remove() }
    }

    private func newSignIn(_ provider: AgentProvider, _ place: Place, extra: [String: String] = [:], patience: Duration = .seconds(60)) -> any ToolSignIn {
        let configuration = place.configuration(provider, extra: extra)
        return provider == .claude ? ClaudeSignIn(configuration: configuration, patience: patience)
            : CodexSignIn(hub: CodexHub(configuration: configuration), patience: patience)
    }

    private func reason(_ work: () async throws -> Void) async -> String {
        do { try await work(); return "" } catch { return error is CancellationError ? "cancelled" : error.localizedDescription }
    }

    private func eventually(_ predicate: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<3_000 { if await predicate() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return false
    }

    // MARK: The way there and back

    @Test("The tool names its maker's page, and has the sign-in once the owner is done there", arguments: AgentProvider.allCases)
    func signsIn(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        let signIn = newSignIn(provider, place)
        let page = try await signIn.begin()
        let address = try #require(page.address)
        #expect(address.scheme == "https" && address.host == (provider == .claude ? "claude.ai" : "auth.openai.com"))
        // Claude Code opens the browser by itself; Codex leaves it to the app.
        #expect(page.isOpen == (provider == .claude) && page.takesCode == (provider == .claude))
        #expect(place.account(provider) == nil)
        try place.approve(provider)
        try await signIn.finish()
        #expect(place.account(provider) == "plan")
        // What a surrounding Claude Code session leaves behind stays out.
        #expect(place.live.heard("start").allSatisfy { $0["nested"].boolValue == false } || provider == .codex)
    }

    @Test("A sign-in that is taken back ends, and the one before stays", arguments: AgentProvider.allCases)
    func cancels(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        try place.set(provider, "plan")
        let signIn = newSignIn(provider, place)
        _ = try await signIn.begin()
        async let end = reason { try await signIn.finish() }
        await signIn.cancel()
        #expect(await end == "cancelled")
        #expect(place.account(provider) == "plan")
        if provider == .codex { #expect(place.told("account/login/cancel") == 1) }
        // Taken back before it began, nothing starts.
        let early = newSignIn(provider, place)
        await early.cancel()
        #expect(await reason { _ = try await early.begin() } == "cancelled")
    }

    @Test("Nobody has to wait for ever", arguments: AgentProvider.allCases)
    func timesOut(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        let signIn = newSignIn(provider, place, patience: .milliseconds(150))
        _ = try await signIn.begin()
        #expect(await reason { try await signIn.finish() } == "Nobody finished the sign-in in time.")
    }

    @Test("Claude Code takes the code a page shows, broken into lines or not, and says when it is wrong")
    func code() async throws {
        let place = try Place(); defer { place.remove() }
        let right = newSignIn(.claude, place)
        _ = try await right.begin()
        for nonsense in ["", " \n", "jalapeño", "a\u{0}b", String(repeating: "x", count: 4_097)] {
            #expect(await reason { try await right.enter(nonsense) } == "This is not the code from the page. Copy it again.")
        }
        try await right.enter(" right#\n  code\n")
        try await right.finish()
        #expect(place.account(.claude) == "plan" && place.live.heard("in").map { $0["code"].stringValue } == ["right#code"])

        let wrong = newSignIn(.claude, place)
        _ = try await wrong.begin()
        try await wrong.enter("other")
        #expect(await reason { try await wrong.finish() } == "That code wasn't accepted. Sign in again to get a new code.")
        #expect(await reason { try await newSignIn(.codex, place).enter("1234") }.hasPrefix("Codex takes no code"))
    }

    @Test("A second sign-in to Codex takes the place of the first")
    func again() async throws {
        let place = try Place(); defer { place.remove() }
        let hub = CodexHub(configuration: place.configuration(.codex))
        let first = CodexSignIn(hub: hub), second = CodexSignIn(hub: hub)
        _ = try await first.begin()
        async let end = reason { try await first.finish() }
        _ = try await second.begin()
        #expect(await end == "cancelled")
        try place.approve(.codex)
        try await second.finish()
        #expect(await !hub.lacksSignIn())
        await hub.close()
    }

    @Test("A tool that is not there, or ends, says so")
    func missing() async throws {
        let place = try Place(); defer { place.remove() }
        let nowhere = AgentRuntimeConfiguration(provider: .claude, executablePath: "/nonexistent/claude", environment: [:])
        #expect(await reason { _ = try await ClaudeSignIn(configuration: nowhere).begin() }.contains("/nonexistent/claude"))
        let broken = AgentRuntimeConfiguration(provider: .claude, executablePath: "/usr/bin/false", environment: [:])
        #expect(await reason { _ = try await ClaudeSignIn(configuration: broken).begin() } == "Claude Code ended the sign-in (exit 1).")
        #expect(await !reason { _ = try await CodexSignIn(hub: CodexHub(configuration: broken)).begin() }.isEmpty)

        // The service goes while the owner is still at the page.
        let hub = CodexHub(configuration: place.configuration(.codex)), signIn = CodexSignIn(hub: hub)
        _ = try await signIn.begin()
        async let end = reason { try await signIn.finish() }
        await hub.close()
        #expect(await end == "cancelled")
    }

    // MARK: Which pages

    @Test("Only the makers' own sign-in pages are opened")
    func addresses() {
        for good in ["https://claude.ai/oauth/authorize?code=true", "https://claude.com/cai/oauth/authorize", "https://platform.claude.com/oauth", "https://CLAUDE.ai:443/x"] {
            #expect(SignInAddress.checked(good, for: .claude) != nil, "\(good)")
        }
        #expect(SignInAddress.checked("https://auth.openai.com/oauth/authorize?x=1", for: .codex)?.host == "auth.openai.com")
        for bad in ["http://claude.ai/oauth", "https://claude.ai.example.com/oauth", "https://example.com/?claude.ai", "https://claude.ai@example.com/", "https://me:word@claude.ai/",
                    "https://claude.ai:8443/", "https://notclaude.ai/", "javascript:alert(1)", "file:///etc/passwd", "claude.ai/oauth", "", "https://claude.ai/" + String(repeating: "a", count: 9_000)] {
            #expect(SignInAddress.checked(bad, for: .claude) == nil, "\(bad.prefix(60))")
        }
        // Each tool has its own.
        #expect(SignInAddress.checked("https://claude.ai/oauth", for: .codex) == nil && SignInAddress.checked("https://auth.openai.com/", for: .claude) == nil)
    }

    @Test("A page that belongs to somebody else is not handed on")
    func foreignPage() async throws {
        let place = try Place(); defer { place.remove() }
        let foreign = ["FIXTURE_ADDRESS": "https://auth.openai.com.example.com/oauth"]
        let codex = newSignIn(.codex, place, extra: foreign)
        #expect(await reason { _ = try await codex.begin() }.contains("not one of OpenAI's sign-in pages"))
        #expect(await eventually { place.told("account/login/cancel") == 1 }, "Codex must not go on waiting for it")
        // Claude Code opened its own page already. Only the other way is unknown.
        let claude = newSignIn(.claude, place, extra: foreign)
        #expect(try await claude.begin() == SignInPage(address: nil, isOpen: true, takesCode: true))
        await claude.cancel()
    }

    // MARK: Sessions without a sign-in

    private func newSession(_ provider: AgentProvider, _ place: Place, hub: CodexHub? = nil) -> (any SessionConnection, Watch) {
        let target = SessionTarget(provider: provider, folder: place.live.folder.path, isTrusted: true)
        let connection: any SessionConnection = provider == .codex ? CodexSessionConnection(hub: hub ?? CodexHub(configuration: place.configuration(.codex)), target: target)
            : ClaudeSessionConnection(configuration: place.configuration(.claude), home: place.live.home, target: target)
        let watch = Watch()
        Task { for await update in connection.updates { await watch.apply(update) } }
        return (connection, watch)
    }

    @Test("A session says that nobody is signed in before it takes a prompt, and works after a sign-in made elsewhere", arguments: AgentProvider.allCases)
    func signedOut(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = newSession(provider, place)
        for _ in 0..<2 {
            do { try await session.ready(); Issue.record("It took a prompt") } catch AgentRuntimeError.signedOut(let tool) { #expect(tool == provider) }
        }
        #expect(!place.live.heard("in").contains { $0["type"].stringValue == "user" || $0["method"].stringValue == "thread/start" })
        #expect(await watch.phase == .idle)
        // In a terminal, for example. A Codex service that runs does not notice.
        try place.set(provider, "plan")
        try await session.ready()
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.answers == ["Hello from the fixture"])
        await session.close()
    }

    @Test("A Claude Console account is billed per use, so it counts as no sign-in")
    func consoleAccount() async throws {
        let place = try Place(); defer { place.remove() }
        try place.set(.claude, "console")
        let (session, _) = newSession(.claude, place)
        await #expect(throws: AgentRuntimeError.self) { try await session.ready() }
        #expect(!place.live.heard("in").contains { $0["type"].stringValue == "user" })
        // A plan, another provider, and a key that no sign-in would replace.
        for account in [#"{"apiProvider":"firstParty","subscriptionType":"pro"}"#, #"{"apiProvider":"bedrock","tokenSource":"none"}"#,
                        #"{"apiProvider":"firstParty","apiKeySource":"apiKeyHelper"}"#, "{}"] {
            #expect(!ClaudeSessionConnection.needsSignIn(try RuntimeJSON.parse(Data(account.utf8))), "\(account)")
        }
        await session.close()
    }

    @Test("A sign-in that is not taken any more ends the turn in plain words, and the next prompt uses the new one", arguments: AgentProvider.allCases)
    func expired(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        try place.set(provider, "expired")
        let (session, watch) = newSession(provider, place)
        try await session.ready()
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.isDone(.failed) })
        let end = await watch.timeline.entries.compactMap { if case let .turnEnd(end) = $0.content { end } else { nil } }.last
        #expect(end?.message?.hasPrefix("\(provider.displayName) needs you to sign in. It says: “") == true && end?.message?.contains("/login") == false)
        #expect(await watch.other.contains(.signedOut([])))
        #expect(await watch.answers.isEmpty)
        let native = await watch.identity

        try place.set(provider, "plan")
        await session.renew()
        try await session.ready()
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.isDone(.failed, .finished) })
        #expect(await watch.identity == native, "It is still the same session")
        await session.close()
    }

    @Test("What waits behind a turn that breaks off comes back instead of failing too")
    func waitingBehind() async throws {
        let place = try Place(); defer { place.remove() }
        try place.set(.codex, "expired")
        let (session, watch) = newSession(.codex, place)
        await session.send(SessionPrompt(text: "permission"))
        #expect(await eventually { await !watch.requests.isEmpty })
        let waiting = SessionPrompt(text: "and then this", timing: .later)
        await session.send(waiting)
        try await session.answer(try #require(await watch.requests.first).id, .allow)
        #expect(await eventually { await watch.other.contains(.signedOut([waiting])) })
        #expect(await watch.prompts.map(\.text) == ["permission"])
        #expect(await watch.ends == [.failed])
        #expect(place.told("turn/start") == 1)
        await session.close()
    }

    @Test("A Codex service without a good sign-in starts again, but never while something works in it")
    func busyService() async throws {
        let place = try Place(); defer { place.remove() }
        try place.set(.codex, "expired")
        let hub = CodexHub(configuration: place.configuration(.codex))
        let (working, first) = newSession(.codex, place, hub: hub), (refused, second) = newSession(.codex, place, hub: hub)
        await working.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await first.phase.isWorking && place.told("turn/start") == 1 })
        await refused.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await second.isDone(.failed) })
        try place.set(.codex, "plan")
        try await refused.ready()
        #expect(place.live.heard("start").count == 1)
        #expect(await first.phase.isWorking)

        await working.stop()
        #expect(await eventually { await first.isDone(.stopped) })
        try await refused.ready()
        #expect(place.live.heard("start").count == 2)
        await refused.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await second.isDone(.failed, .finished) })
        await working.close(); await refused.close(); await hub.close()
    }

    // MARK: What is said

    @Test("The words of the tool are kept, without the command that works only in a terminal")
    func words() {
        #expect(SignInNeeds.message(.claude, words: "Login expired · Please run /login") == "Claude Code needs you to sign in. It says: “Login expired”")
        #expect(SignInNeeds.message(.codex, words: nil) == "Codex needs you to sign in.")
        #expect(SignInNeeds.message(.codex, words: "First line\nsecond") == "Codex needs you to sign in. It says: “First line”")
        #expect(SignInNeeds.message(.claude, words: "\u{1B}[31m" + String(repeating: "a", count: 400)).count < 320)
        #expect(AgentRuntimeError.signedOut(.claude).localizedDescription == "You are not signed in to Claude Code with your Claude plan.")
        #expect(AgentRuntimeError.signedOut(.codex).localizedDescription == "You are not signed in to Codex.")
    }

    // MARK: The Manager's runtime

    private func planner(_ provider: AgentProvider, _ place: Place, account: String?) throws -> NativeAgentRuntime {
        if let account { try place.set(provider, account) }
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return NativeAgentRuntime(configuration: AgentRuntimeConfiguration(provider: provider, executablePath: tests.appendingPathComponent("RuntimeFixtures/coding-engine.py").path,
            environment: ["PATH": "/usr/bin:/bin", "FIXTURE_PROVIDER": provider.rawValue, "FIXTURE_ACCOUNTS": place.folder.path]))
    }

    @Test("Whether a tool only needs a sign-in is told apart from everything else", arguments: AgentProvider.allCases)
    func readiness(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        for (account, isReady) in [(nil, false), ("plan", true)] as [(String?, Bool)] {
            let runtime = try planner(provider, place, account: account)
            let status = try await runtime.readiness()
            #expect(status.authenticated == isReady && status.needsSignIn == !isReady && status.installed, "\(account ?? "nobody")")
            await runtime.shutdown()
        }
        if provider == .claude {
            let status = try await planner(provider, place, account: "console").readiness()
            #expect(status.needsSignIn && status.detail.contains("another kind of account"))
        }
        let nowhere = NativeAgentRuntime(configuration: AgentRuntimeConfiguration(provider: provider, executablePath: "/nonexistent/tool", environment: [:]))
        #expect(try await !nowhere.readiness().needsSignIn)
    }

    @Test("A tool that is too slow says neither that it is too old nor that nobody is signed in", arguments: ["--version", "auth"])
    func slow(question: String) async throws {
        let place = try Place(); defer { place.remove() }
        let tool = place.folder.appendingPathComponent("slow-tool")
        try Data("#!/bin/sh\n[ \"$1\" = \(question) ] && exec sleep 30\necho '2.1.999 (Claude Code)'\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        var configuration = AgentRuntimeConfiguration(provider: .claude, executablePath: tool.path, environment: ["PATH": "/usr/bin:/bin"])
        configuration.checkTimeoutSeconds = 1
        do { Issue.record("It said \(try await NativeAgentRuntime(configuration: configuration).readiness())") } catch AgentRuntimeError.noAnswer(.claude) {}
    }

    @Test("A question to the Manager says when the sign-in is missing or not taken", arguments: AgentProvider.allCases)
    func planning(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        let request = AgentSessionRequest(conversationID: "c", projectID: nil, workspacePath: place.live.folder.path)
        let nobody = try planner(provider, place, account: nil)
        do { _ = try await nobody.start(request); Issue.record("It started") } catch AgentRuntimeError.signedOut {}
        await nobody.shutdown()
        let runtime = try planner(provider, place, account: "expired"), events = await runtime.events()
        let reading = Task { () -> (Bool, String?) in
            var isSignedOut = false
            for await event in events {
                if case .signedOut = event { isSignedOut = true }
                if case let .completed(_, status, result, _) = event { return (isSignedOut && status == .failed, result) }
            }
            return (false, nil)
        }
        _ = try await runtime.start(request)
        _ = try await runtime.send(AgentTurnRequest(prompt: "Question", runID: "r"))
        let (isRight, result) = await reading.value
        #expect(isRight && result?.hasPrefix("\(provider.displayName) needs you to sign in.") == true)
        await runtime.shutdown()
    }
}
