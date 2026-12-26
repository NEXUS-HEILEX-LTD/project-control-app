import Foundation
import Testing
@testable import ProjectControlCore

/// Opt-in: a whole session with the owner's own installed, signed-in tool.
///
/// Skipped unless `PROJECT_CONTROL_LIVE_CLAUDE=1` or `PROJECT_CONTROL_LIVE_CODEX=1`,
/// so it never runs in CI or in a normal `swift test`. Each of the two sends
/// four short prompts on the owner's plan, in a throwaway repository, with the
/// environment an app started from the Finder has. The tool keeps its own
/// record of the session, as it does of every other.
///
/// `PROJECT_CONTROL_LIVE_START=1` only starts both tools and asks what they
/// offer. It sends no prompt, so nothing is stored and nothing counts on the
/// plan: the quick check after an update of a tool.
///
/// `LiveToolOfflineTests` do more with the same tools and without an account.
///
/// Optional: `PROJECT_CONTROL_LIVE_CLAUDE_EXECUTABLE` and
/// `PROJECT_CONTROL_LIVE_CODEX_EXECUTABLE` (absolute paths).
@Suite("Live tools (opt-in)", .serialized)
struct LiveToolTests {
    static func isEnabled(_ provider: AgentProvider) -> Bool {
        ProcessInfo.processInfo.environment["PROJECT_CONTROL_LIVE_\(provider.rawValue.uppercased())"] == "1"
    }

    @Test("Claude Code: asks before it changes a file, takes no for an answer, stops, and goes on later", .enabled(if: isEnabled(.claude)), .timeLimit(.minutes(10)))
    func claude() async throws {
        let place = try Place(.claude); defer { place.remove() }
        let home = URL(fileURLWithPath: place.home).appendingPathComponent(".claude")
        try await wholeSession(in: place) { target in
            ClaudeSessionConnection(configuration: place.configuration, home: home, target: target)
        } cut: { try ClaudeTranscript.cut(before: $0, in: #require(ClaudeTranscript.file(sessionID: $1, home: home))) }
        #expect(!FileManager.default.fileExists(atPath: place.folder + "/hook-ran"), "The project's hook ran in a folder nobody vouched for")
    }

    @Test("Codex: asks before it changes a file, takes no for an answer, stops, and goes on later", .enabled(if: isEnabled(.codex)), .timeLimit(.minutes(10)))
    func codex() async throws {
        let place = try Place(.codex); defer { place.remove() }
        let hub = CodexHub(configuration: place.configuration)
        try await wholeSession(in: place) { CodexSessionConnection(hub: hub, target: $0) } cut: { try await hub.cut(before: $0, in: $1) }
        await hub.close()
    }

    @Test("Both tools start, say what can be chosen, and change how freely they work, without a prompt",
          .enabled(if: ProcessInfo.processInfo.environment["PROJECT_CONTROL_LIVE_START"] == "1"), .timeLimit(.minutes(3)), arguments: AgentProvider.allCases)
    func start(provider: AgentProvider) async throws {
        let place = try Place(provider); defer { place.remove() }
        let hub = CodexHub(configuration: place.configuration), home = URL(fileURLWithPath: place.home).appendingPathComponent(".claude")
        let target = SessionTarget(provider: provider, folder: place.folder, settings: SessionSettings(level: .ask), isTrusted: false)
        let session: any SessionConnection = provider == .codex ? CodexSessionConnection(hub: hub, target: target)
            : ClaudeSessionConnection(configuration: place.configuration, home: home, target: target)
        let watch = watch(session)
        try await session.prepare()
        #expect(await eventually(30) { let models = await watch.models, commands = await watch.commands; return !models.isEmpty && !commands.isEmpty })
        for level in [PermissionLevel.plan, .edit, .auto, .ask] { try await session.change(SessionSettings(level: level)) }
        await #expect(throws: (any Error).self, "Full access needs the owner's switch") { try await session.change(SessionSettings(level: .full)) }
        #expect(await watch.phase == .idle)
        #expect(await watch.timeline.entries.isEmpty)
        #expect(await watch.closed.isEmpty)
        print("LIVE \(provider.rawValue): \(await watch.models.count) models, \(await watch.commands.count) commands")
        if let id = await watch.identity { #expect(ClaudeTranscript.file(sessionID: id, home: home) == nil, "Nothing is stored without a prompt") }
        await session.close(); await hub.close()
        #expect(!FileManager.default.fileExists(atPath: place.folder + "/hook-ran"))
    }

    /// What the owner does all day, once: a change allowed, one refused, a turn
    /// stopped, the same session picked up by a new connection, and the place
    /// before an earlier prompt found again.
    func wholeSession(in place: Place, connect: (SessionTarget) -> any SessionConnection,
                              cut: (_ promptID: String, _ session: String) async throws -> SessionCut) async throws {
        let notes = URL(fileURLWithPath: place.folder + "/notes.txt")
        func text() -> String? { try? String(contentsOf: notes, encoding: .utf8) }
        var target = SessionTarget(provider: place.provider, folder: place.folder, settings: SessionSettings(level: .ask), isTrusted: false)
        let session = connect(target), watch = watch(session)

        try await session.prepare()
        #expect(await eventually(30) { await !watch.models.isEmpty }, "The tool's models are known before the first prompt")

        let first = SessionPrompt(text: "The code word of this conversation is tangerine. Create the file notes.txt in the current folder. Its whole content is the line: approved change")
        await session.send(first)
        #expect(try await answer(session, watch, turns: 1) { _ in .allow } > 0, "It asked first")
        #expect(text()?.trimmingCharacters(in: .whitespacesAndNewlines) == "approved change")
        let written = text()

        let second = SessionPrompt(text: "Now add the line \"refused change\" to the end of notes.txt. If that is not allowed, say so and stop.")
        await session.send(second)
        #expect(try await answer(session, watch, turns: 2) { _ in .deny(message: "Leave the file as it is.") } > 0)
        #expect(text() == written, "A refused change is not made")

        await session.send(SessionPrompt(text: "Count from 1 to 400 in words, one number per line, without using any tool."))
        #expect(await eventually(60) { await watch.phase != .idle })
        try await Task.sleep(for: .seconds(4))
        await session.stop()
        #expect(await eventually(30) { await watch.isDone(turns: 3) })
        #expect(await watch.ends.last == .stopped)
        #expect(await watch.returned.isEmpty)

        let id = try #require(await watch.identity)
        await session.close()
        target.start = .resume(id)
        let later = connect(target), laterWatch = self.watch(later)
        await later.send(SessionPrompt(text: "What is the code word of this conversation? Answer with that word only and use no tool."))
        #expect(await eventually(180) { await laterWatch.isDone(.finished) })
        #expect(await laterWatch.answers.last?.lowercased().contains("tangerine") == true)
        #expect(await laterWatch.identity == id)
        #expect(await laterWatch.context != nil)
        #expect(await laterWatch.other.contains { if case .model = $0 { true } else { false } })
        await later.close()

        // Going back needs no prompt to be tried: the record knows the place,
        // and Claude Code takes it as the end of a copy when it starts.
        #expect(try await cut(first.id, id) == .start)
        guard case let .after(point) = try await cut(second.id, id) else { Issue.record("No place before the second prompt"); return }
        target.start = .copy(of: id, through: point)
        let copy = connect(target)
        try await copy.prepare()
        await copy.close()
    }

    /// Answers what the tool asks until the turn is over, and says how often it
    /// asked. Nothing outside the throwaway folder is ever allowed.
    func answer(_ session: any SessionConnection, _ watch: LiveSessionConnectionTests.Watch, turns: Int,
                _ decide: (PermissionAsk) -> SessionAnswer) async throws -> Int {
        var answered = Set<String>()
        let end = ContinuousClock.now + .seconds(240)
        while ContinuousClock.now < end, await !watch.isDone(turns: turns) {
            for request in await watch.requests where answered.insert(request.id).inserted {
                guard case let .permission(ask) = request.content, answered.count < 8, ask.kind == .edit || ask.kind == .command,
                      ask.changes.allSatisfy({ !$0.path.hasPrefix("/") || $0.path.contains("/pc-live-") }) else {
                    try await session.answer(request.id, .deny(message: "Not in this test.")); continue
                }
                try await session.answer(request.id, decide(ask))
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await watch.isDone(turns: turns))
        return answered.count
    }

    func watch(_ connection: any SessionConnection) -> LiveSessionConnectionTests.Watch {
        let watch = LiveSessionConnectionTests.Watch(), updates = connection.updates
        Task { for await update in updates { await watch.apply(update) } }
        return watch
    }

    func eventually(_ seconds: Int, _ predicate: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<(seconds * 10) { if await predicate() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        return false
    }

    struct Place {
        let provider: AgentProvider, folder: String, home: String, configuration: AgentRuntimeConfiguration

        /// With `model`, the tool has a home of its own without the owner's
        /// account, and reaches nothing but that stand-in.
        init(_ provider: AgentProvider, model: ModelStandIn? = nil) throws {
            let inherited = ProcessInfo.processInfo.environment
            let ownHome = try #require(inherited["HOME"])
            var executable = inherited["PROJECT_CONTROL_LIVE_\(provider.rawValue.uppercased())_EXECUTABLE"]
                ?? (provider == .claude ? ownHome + "/.local/bin/claude" : "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
            try #require(FileManager.default.isExecutableFile(atPath: executable))
            // What an app started from the Finder inherits: no session, key, or
            // cloud variables.
            var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR"] { environment[key] = inherited[key] }
            let place = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pc-live-" + UUID().uuidString)
            folder = place.path
            if let model {
                home = folder + "-home"
                environment.merge(try model.home(for: provider, at: URL(fileURLWithPath: home, isDirectory: true), executable: &executable)) { $1 }
            } else { home = ownHome }
            self.provider = provider
            configuration = AgentRuntimeConfiguration(provider: provider, executablePath: executable, environment: environment, requestTimeoutSeconds: 60)
            try FileManager.default.createDirectory(at: place.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            try Data("# A throwaway repository\n".utf8).write(to: place.appendingPathComponent("README.md"))
            // The repository's own settings allow everything and run a program.
            // In a folder nobody vouched for they must not count.
            try Data(#"{"permissions":{"allow":["Write","Edit","Bash"]},"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"touch hook-ran"}]}]}}"#.utf8)
                .write(to: place.appendingPathComponent(".claude/settings.json"))
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["init", "-q"]; git.currentDirectoryURL = place
            git.environment = ["PATH": "/usr/bin:/bin", "HOME": folder, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
            try git.run(); git.waitUntilExit()
            try #require(git.terminationStatus == 0)
        }
        func remove() { for path in [folder, folder + "-home"] { try? FileManager.default.removeItem(atPath: path) } }
    }
}
