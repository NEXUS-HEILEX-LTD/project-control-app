import Foundation
import Testing
@testable import ProjectControlCore

/// The Manager's planning conversations and the readiness check, against a
/// stand-in that fails when it is started with anything the Manager must not
/// have (Tests/RuntimeFixtures/coding-engine.py).
@Suite("The Manager's side of both tools")
struct AgentRuntimeTests {
    @Test("Codex says that it is ready, offers its models, and answers a planning question")
    func codexFlow() async throws {
        let engine = NativeAgentRuntime(configuration: config(.codex))
        let events = watch(engine)
        #expect(try await engine.readiness().authenticated)
        #expect(try await engine.models().first?.id == "fixture")
        let binding = try await engine.start(request())
        #expect(binding.mode == .planning && binding.isAppOwned == true)
        _ = try await engine.send(AgentTurnRequest(prompt: "Suggest priorities", runID: "run"))
        #expect(await eventually { await events.status == .succeeded })
        #expect(await events.text == "Hello")
        #expect(await events.usage?.totalTokens == 15)
        await engine.shutdown()
    }

    @Test("Whatever the Manager's Codex thread asks for is refused; what belongs to another app is left to it")
    func permissions() async throws {
        let engine = NativeAgentRuntime(configuration: config(.codex))
        let events = watch(engine)
        _ = try await engine.start(request())
        _ = try await engine.send(AgentTurnRequest(prompt: "permission"))
        #expect(await eventually { await events.status == .succeeded }, "The stand-in fails the turn for any other reply")
        await engine.shutdown()
    }

    @Test("A question that takes too long can be stopped, in both tools", arguments: AgentProvider.allCases)
    func stopping(provider: AgentProvider) async throws {
        let engine = NativeAgentRuntime(configuration: config(provider))
        let events = watch(engine)
        _ = try await engine.start(request())
        _ = try await engine.send(AgentTurnRequest(prompt: "hang"))
        await #expect(throws: AgentRuntimeError.self) { try await engine.send(AgentTurnRequest(prompt: "another")) }
        try await engine.interrupt()
        #expect(await eventually { await events.status == .interrupted })
        await engine.shutdown()
    }

    @Test("A planning thread goes on after a restart, also a paginated one, but never while it is in use elsewhere")
    func resuming() async throws {
        for history in ["legacy", "paginated"] {
            var configuration = config(.codex); configuration.environment["FIXTURE_HISTORY_MODE"] = history
            let engine = NativeAgentRuntime(configuration: configuration)
            #expect(try await engine.start(request(resuming: "started-here")).nativeSessionID == "started-here")
            await engine.shutdown()
        }
        var configuration = config(.codex); configuration.environment["FIXTURE_STATUS"] = "active"
        let busy = NativeAgentRuntime(configuration: configuration)
        do {
            _ = try await busy.start(request(resuming: "started-here"))
            Issue.record("A thread in use was resumed")
        } catch AgentRuntimeError.activeSession {}
        await busy.shutdown()
    }

    @Test("Without Codex's shared service it starts one of its own")
    func ownService() async throws {
        var configuration = config(.codex); configuration.environment["FIXTURE_PROXY_UNAVAILABLE"] = "1"
        let engine = NativeAgentRuntime(configuration: configuration)
        let events = watch(engine)
        #expect(try await engine.start(request(resuming: "existing")).nativeSessionID == "existing")
        _ = try await engine.send(AgentTurnRequest(prompt: "Continue"))
        #expect(await eventually { await events.status == .succeeded })
        await engine.shutdown()
    }

    @Test("A Codex that cannot say who is signed in right now is asked all the same")
    func unknownAccount() async throws {
        var configuration = config(.codex); configuration.environment["FIXTURE_REFUSES"] = "account/read"
        let engine = NativeAgentRuntime(configuration: configuration)
        let events = watch(engine)
        let readiness = try await engine.readiness()
        #expect(readiness.authenticated && readiness.needsSignIn != true && readiness.accountDescription == nil)
        _ = try await engine.start(request())
        _ = try await engine.send(AgentTurnRequest(prompt: "Suggest priorities"))
        #expect(await eventually { await events.status == .succeeded })
        await engine.shutdown()
    }

    @Test("Claude Code needs the owner's plan, never an API key, and its tokens add up over a conversation")
    func claudeFlow() async throws {
        let engine = NativeAgentRuntime(configuration: config(.claude))
        #expect(try await engine.readiness().authenticated)
        let events = watch(engine)
        _ = try await engine.start(request())
        for total in [17, 34] {
            _ = try await engine.send(AgentTurnRequest(prompt: "Plan"))
            #expect(await eventually { await events.status == .succeeded })
            #expect(await events.usage?.totalTokens == total)
            await events.forgetStatus()
        }
        await engine.shutdown()

        var overridden = config(.claude); overridden.environment["ANTHROPIC_API_KEY"] = "fixture-key"
        let forbidden = NativeAgentRuntime(configuration: overridden)
        let readiness = try await forbidden.readiness()
        #expect(!readiness.authenticated && readiness.detail.contains("ANTHROPIC_API_KEY") && !readiness.detail.contains("fixture-key"))
        await #expect(throws: AgentRuntimeError.self) { try await forbidden.start(request()) }
        await forbidden.shutdown()
    }

    @Test("A new Claude Code session can be resumed only once Claude Code has recorded it")
    func claudeSessionConfirmation() async throws {
        let engine = NativeAgentRuntime(configuration: config(.claude))
        // Until Claude accepts a message the app-created ID does not exist, so
        // a later process must create it instead of resuming it.
        #expect(try await engine.start(request()).nativeSessionConfirmed == false)
        let events = watch(engine)
        _ = try await engine.send(AgentTurnRequest(prompt: "Plan"))
        #expect(await eventually { await events.binding?.nativeSessionConfirmed == true })
        await engine.shutdown()

        let next = NativeAgentRuntime(configuration: config(.claude))
        #expect(try await next.start(request(resuming: "stored-session")).nativeSessionConfirmed == true)
        await next.shutdown()
    }

    @Test("A tool that ends in the middle of an answer leaves it open how it went")
    func processFailure() async throws {
        let engine = NativeAgentRuntime(configuration: config(.codex))
        let events = watch(engine)
        _ = try await engine.start(request())
        _ = try await engine.send(AgentTurnRequest(prompt: "crash"))
        #expect(await eventually { await events.status == .unknown })
        await engine.shutdown()
    }

    @Test("Only versions of Claude Code that know the restrictions are used", arguments: [
        ("2.1.259 (Claude Code)", true), ("2.1.356 (Claude Code)", true), ("3.0.0", true), ("2.1.258 (Claude Code)", false), ("1.9.999", false), ("", false),
    ])
    func versions(version: String, isUsed: Bool) {
        #expect(NativeAgentRuntime.supportsClaudeVersion(version) == isUsed)
    }

    // MARK: Helpers

    private func request(resuming id: String? = nil) -> AgentSessionRequest {
        AgentSessionRequest(conversationID: "conversation", workspacePath: FileManager.default.temporaryDirectory.path, nativeSessionID: id)
    }

    private func config(_ provider: AgentProvider) -> AgentRuntimeConfiguration {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return AgentRuntimeConfiguration(provider: provider, executablePath: tests.appendingPathComponent("RuntimeFixtures/coding-engine.py").path, environment: [
            "PATH": "/usr/bin:/bin", "FIXTURE_PROVIDER": provider.rawValue, "FIXTURE_WORKSPACE": FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path,
        ])
    }

    private func watch(_ engine: NativeAgentRuntime) -> EventLog {
        let log = EventLog()
        Task { for await event in await engine.events() { await log.record(event) } }
        return log
    }

    private func eventually(_ predicate: @Sendable () async -> Bool) async -> Bool {
        // Long enough for a Mac that is busy with other things.
        for _ in 0..<3_000 { if await predicate() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return false
    }
}

private actor EventLog {
    private(set) var status: AgentRunStatus?
    private(set) var text = ""
    private(set) var usage: RuntimeTokenUsage?
    private(set) var binding: AgentSessionBinding?
    func record(_ event: AgentRuntimeEvent) {
        switch event {
        case let .completed(_, status, _, _): self.status = self.status ?? status
        case let .textDelta(_, text): self.text += text
        case let .usage(usage): self.usage = usage
        case let .binding(binding): self.binding = binding
        default: break
        }
    }
    func forgetStatus() { status = nil }
}
