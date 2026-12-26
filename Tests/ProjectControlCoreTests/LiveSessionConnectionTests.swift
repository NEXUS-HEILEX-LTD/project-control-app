import Foundation
import Testing
@testable import ProjectControlCore

/// Live sessions with both tools, against a stand-in that speaks their
/// protocols. No real tool runs and nothing is sent anywhere.
@Suite("Live sessions")
struct LiveSessionConnectionTests {
    /// Collects what a connection reports, the way the app does.
    actor Watch {
        private(set) var timeline = SessionTimeline()
        private(set) var requests: [SessionRequest] = []
        private(set) var phase = SessionPhase.idle
        private(set) var other: [SessionUpdate] = []
        private(set) var closed: [String?] = []
        /// How many turns were over each time it came to rest.
        private(set) var rests: [Int] = []

        func apply(_ update: SessionUpdate) {
            // The owner would miss it until the next message.
            if case let .remove(id) = update { Issue.record("\(id) was taken away and did not come back with it") }
            if timeline.apply(update) { return }
            switch update {
            case let .request(request): requests.append(request)
            case let .requestGone(id): requests.removeAll { $0.id == id }
            case let .phase(new): phase = new; if new == .idle { rests.append(ends.count) }
            case let .closed(message): closed.append(message); timeline.settle()
            default: other.append(update)
            }
        }
        var answers: [String] { timeline.entries.compactMap { if case let .answer(text) = $0.content { text } else { nil } } }
        var ends: [TimelineTurnEnd.Outcome] { timeline.entries.compactMap { if case let .turnEnd(end) = $0.content { end.outcome } else { nil } } }
        var steps: [TimelineStep] { timeline.entries.compactMap { if case let .step(step) = $0.content { step } else { nil } } }
        var prompts: [TimelinePrompt] { timeline.entries.compactMap { if case let .prompt(prompt) = $0.content { prompt } else { nil } } }
        func isDone(_ ends: TimelineTurnEnd.Outcome...) -> Bool { phase == .idle && self.ends == ends }
        func isDone(turns: Int) -> Bool { phase == .idle && ends.count == turns }
        var identity: String? { other.compactMap { if case let .identity(id) = $0 { id } else { nil } }.last }
        var level: PermissionLevel? { other.compactMap { if case let .level(level) = $0 { level } else { nil } }.last }
        var commands: [SessionCommand] { other.compactMap { if case let .commands(commands) = $0 { commands } else { nil } }.last ?? [] }
        var models: [SessionModelChoice] { other.compactMap { if case let .models(models) = $0 { models } else { nil } }.last ?? [] }
        var returned: [String] { other.flatMap { if case let .returned(prompts) = $0 { prompts.map(\.text) } else { [String]() } } }
        var context: SessionContextUse? { other.compactMap { if case let .context(use) = $0 { use } else { nil } }.last }
    }

    struct Place {
        let folder: URL, home: URL, log: URL
        init() throws {
            folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("live-" + UUID().uuidString)
            home = folder.appendingPathComponent("claude-home"); log = folder.appendingPathComponent("log.jsonl")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        func configuration(_ provider: AgentProvider, extra: [String: String] = [:], timeout: Double = 30) -> AgentRuntimeConfiguration {
            let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return AgentRuntimeConfiguration(provider: provider, executablePath: tests.appendingPathComponent("RuntimeFixtures/live-engine.py").path,
                environment: ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": home.path, "FIXTURE_LOG": log.path, "CLAUDECODE": "1"].merging(extra) { $1 }, requestTimeoutSeconds: timeout)
        }
        /// What the stand-in was started with and told, in order.
        func heard(_ kind: String) -> [RuntimeJSON] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? RuntimeJSON.parse(Data($0.utf8)) }
                .filter { $0["kind"].stringValue == kind }.map { $0["value"] }
        }
        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    private func claude(_ place: Place, _ target: (inout SessionTarget) -> Void = { _ in }, quietTime: Duration = .seconds(600)) -> (ClaudeSessionConnection, Watch) {
        var wanted = SessionTarget(provider: .claude, folder: place.folder.path, isTrusted: true)
        target(&wanted)
        let connection = ClaudeSessionConnection(configuration: place.configuration(.claude), home: place.home, target: wanted, quietTime: quietTime)
        return (connection, watch(connection))
    }

    private func watch(_ connection: some SessionConnection) -> Watch {
        let watch = Watch()
        Task { for await update in connection.updates { await watch.apply(update) } }
        return watch
    }

    private func codex(_ place: Place, extra: [String: String] = [:], timeout: Double = 30,
                       _ target: (inout SessionTarget) -> Void = { _ in }) -> (CodexHub, CodexSessionConnection, Watch) {
        let hub = CodexHub(configuration: place.configuration(.codex, extra: extra, timeout: timeout))
        var wanted = SessionTarget(provider: .codex, folder: place.folder.path, isTrusted: true)
        target(&wanted)
        let connection = CodexSessionConnection(hub: hub, target: wanted)
        return (hub, connection, watch(connection))
    }

    private func eventually(_ predicate: @Sendable () async -> Bool) async -> Bool {
        // Long enough for a Mac that is busy with other things.
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline { if await predicate() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return await predicate()
    }

    @Test("A command the owner ran reaches each tool before the prompt, in its own form", arguments: ["claude", "codex", "old codex"])
    func ownCommands(tool: String) async throws {
        let place = try Place(); defer { place.remove() }
        let runs = ["first", "second"].map { ShellRun(command: $0, root: "/x", folder: "/x", output: "out of " + $0, status: .ended, exitCode: 0) }
        let prompt = SessionPrompt(text: "hello", runs: runs)
        guard tool != "claude" else {
            let (session, watch) = claude(place)
            await session.send(prompt)
            #expect(await eventually { await watch.isDone(.finished) })
            let content = try #require(place.heard("in").first { $0["type"].stringValue == "user" })["message"]["content"].arrayValue ?? []
            #expect(content.map { $0["text"].stringValue } == [runs[0].claudeText, runs[1].claudeText, "hello"])
            return await session.close()
        }
        let (hub, session, watch) = codex(place, extra: tool == "codex" ? [:] : ["FIXTURE_OLD_CODEX": "1"])
        await session.send(prompt)
        #expect(await eventually { await watch.isDone(turns: 1) })
        let requests = place.heard("in"), start = try #require(requests.firstIndex { $0["method"].stringValue == "turn/start" })
        let told = try #require(requests.firstIndex { $0["method"].stringValue == "thread/inject_items" }), items = requests[told]["params"]["items"].arrayValue ?? []
        #expect(told < start && items.map { $0["content"].arrayValue?.first?["text"].stringValue } == runs.map(\.codexText) && items.allSatisfy { $0["role"].stringValue == "user" })
        // A Codex that does not know this gets it with the prompt.
        let input = (requests[start]["params"]["input"].arrayValue ?? []).map { $0["text"].stringValue }
        #expect(input == (tool == "codex" ? ["hello"] : runs.map(\.codexText) + ["hello"]))
        // The same words are not told twice, but how a command ended is news.
        var ended = runs[0]; ended.tellings = 1
        await session.send(SessionPrompt(text: "again", runs: [runs[1], ended]))
        #expect(await eventually { await watch.isDone(turns: 2) })
        let later = place.heard("in").dropFirst(requests.count).flatMap { $0["params"]["items"].arrayValue ?? [] }.map { $0["content"].arrayValue?.first?["text"].stringValue }
        #expect(tool != "codex" || later == [ended.codexText])
        await session.close(); await hub.close()
    }

    // MARK: A session that only reads

    @Test("A session that only reads has the tools for it and the named folders, asks for nothing more, and does not show what the app tells it", arguments: AgentProvider.allCases)
    func reading(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        let folders = ["atlas", "harbor"].map { place.folder.appendingPathComponent($0).path }
        for folder in folders {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data("Tide tables.\n".utf8).write(to: URL(fileURLWithPath: folder + "/README.md"))
        }
        func facts(_ folder: String) -> String { #"Facts\#n[{"id":"p1","name":"atlas","versions":[],"reads":"\#(folder)"}]"# }
        // Whatever the settings say about permissions and other folders does not count.
        func only(_ target: inout SessionTarget) {
            target.reading = [folders[0], "/not/there"]; target.settings.level = .full; target.allowsFullAccess = true; target.folders = [folders[1]]; target.instructions = "You are the Manager."
        }
        // The owner's own settings are left out, but not their model.
        try FileManager.default.createDirectory(at: place.home, withIntermediateDirectories: true)
        try Data(#"{"model":"own-model","permissions":{"allow":["Bash(*)"]}}"#.utf8).write(to: place.home.appendingPathComponent("settings.json"))
        let session: any SessionConnection, watch: Watch, hub: CodexHub?
        if provider == .claude { let (made, its) = claude(place, only); (session, watch, hub) = (made, its, nil) }
        else { let (service, made, its) = codex(place, only); (session, watch, hub) = (made, its, service) }

        try await session.prepare()
        await session.send(SessionPrompt(text: "Which have to do with tide tables?", facts: facts(folders[0])))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.prompts.map(\.text) == ["Which have to do with tide tables?"])
        #expect(await watch.prompts.map(\.delivery) == [.sent])
        #expect(await watch.steps.map(\.kind) == [.search, .read])
        #expect(await watch.answers.last?.contains("**atlas**: `README.md`") == true)
        #expect(await eventually { await watch.commands.map(\.name).first == "compact" })
        #expect(place.heard("asked").first?["prompt"].stringValue?.hasPrefix("<project-control-facts>\nFacts\n") == true && !place.heard("asked").isEmpty)

        // Another folder counts from the next message on. The stand-in would not
        // take a folder that it was not given.
        await session.read(in: [folders[1]])
        try await session.change(SessionSettings(model: "fixture-model", level: .full))
        await session.send(SessionPrompt(text: "permission", facts: facts(folders[1])))
        #expect(await eventually { await watch.isDone(.finished, .finished) })
        #expect(await watch.answers.last == "Then without it.")
        #expect(await watch.requests.isEmpty)
        await session.send(SessionPrompt(text: "How many are there?", facts: facts(folders[1])))
        #expect(await eventually { await watch.isDone(turns: 3) })
        #expect(await watch.answers.last == "1 projects.")
        try await session.change(SessionSettings(level: .full))

        if provider == .claude {
            let starts = place.heard("start").map { ($0["args"].arrayValue ?? []).compactMap(\.stringValue) }
            func value(_ arguments: [String], _ name: String) -> String? { arguments.firstIndex(of: name).map { arguments[$0 + 1] } }
            for arguments in starts {
                #expect(value(arguments, "--tools") == "Read,Grep,Glob" && value(arguments, "--disallowedTools") == "mcp__*" && value(arguments, "--mcp-config") == #"{"mcpServers":{}}"#)
                #expect(value(arguments, "--permission-mode") == "default" && value(arguments, "--permission-prompts") == "none" && arguments.contains("--restricted") && arguments.contains("--strict-mcp-config"))
                for name in ["--permission-prompt-tool", "--allow-dangerously-skip-permissions", "--setting-sources", "--add-dir"] { #expect(!arguments.contains(name), "\(name)") }
            }
            let rules = try starts.map { try RuntimeJSON.parse(Data(try #require(value($0, "--settings")).utf8)) }
            // One that is gone would keep it from starting.
            #expect(rules.map { ($0["permissions"]["additionalDirectories"].arrayValue ?? []).compactMap(\.stringValue) } == [[folders[0]], [folders[1]]])
            #expect(!rules.contains { $0["disableAllHooks"].boolValue != true || $0["permissions"]["deny"].arrayValue?.contains(.string("Read(//**/*.pem)")) != true || $0["permissions"]["allow"] != .null })
            #expect(value(starts[1], "--resume") == value(starts[0], "--session-id"))
            #expect(starts.map { value($0, "--model") } == ["own-model", "fixture-model"])
            #expect(place.heard("to the Manager").map { $0["request"] }.last { $0["subtype"].stringValue == "set_model" }?["model"].stringValue == "own-model")
        } else {
            let told = place.heard("to the Manager"), start = try #require(told.first { $0["method"].stringValue == "thread/start" })["params"]
            #expect(start["sandbox"] == .null && start["approvalPolicy"].stringValue == "never" && start["permissions"].stringValue == "project_control_reading")
            #expect(start["config"]["mcp_servers.files.enabled"].boolValue == false && start["developerInstructions"].stringValue == "You are the Manager.")
            let rules = start["config"]["permissions"]["project_control_reading"]
            #expect(rules["network"]["enabled"].boolValue == false && rules["filesystem"][":workspace_roots"] == .object([".": .string("read")]) && rules["filesystem"]["/"]["**/.env"].stringValue == "deny")
            #expect(!rules.compactText.contains("write") && rules["filesystem"][":tmpdir"].stringValue == "deny" && rules["filesystem"][":slash_tmp"].stringValue == "deny")
            let turns = told.filter { $0["method"].stringValue == "turn/start" }.map { $0["params"] }
            #expect(turns.map { ($0["runtimeWorkspaceRoots"].arrayValue ?? []).compactMap(\.stringValue).dropFirst().first } == [folders[0], folders[1], folders[1]])
            #expect(!turns.contains { $0["sandboxPolicy"] != .null || $0["approvalPolicy"].stringValue != "never" || $0["collaborationMode"]["mode"].stringValue == "plan" })
        }
        await session.close(); await hub?.close()
    }

    @Test("Of Claude Code's own settings only the name of a model is taken")
    func ownModel() throws {
        let place = try Place(); defer { place.remove() }
        let file = place.home.appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: place.home, withIntermediateDirectories: true)
        #expect(ReadingOnly.claudeModel(home: place.home) == nil)
        for (settings, model) in [(#"{"model":"opus[1m]"}"#, "opus[1m]"), (#"{"model":"claude-opus-5-6"}"#, "claude-opus-5-6"), (#"{"model":"vendor.model/v1:0"}"#, "vendor.model/v1:0"),
                                  (#"{"model":"default"}"#, nil), (#"{"model":""}"#, nil), (#"{"model":"--settings"}"#, nil), (#"{"model":"a b"}"#, nil), (#"{"model":5}"#, nil), ("{", nil), ("{}", nil)] as [(String, String?)] {
            try Data(settings.utf8).write(to: file)
            #expect(ReadingOnly.claudeModel(home: place.home) == model, "\(settings)")
        }
        // Many keep their settings elsewhere, with a link to them.
        let real = place.folder.appendingPathComponent("mine.json")
        try Data(#"{"model":"haiku"}"#.utf8).write(to: real)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        #expect(ReadingOnly.claudeModel(home: place.home) == "haiku")
    }

    @Test("A Codex that does not say that it keeps to reading gets no word of the owner's")
    func unkept() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_OLD_CODEX": "1"]) { $0.reading = [] }
        await session.send(SessionPrompt(text: "How many are there?", facts: "[]"))
        @Sendable func reason(_ watch: Watch) async -> String { if case let .failed(reason)? = await watch.prompts.first?.delivery { reason } else { "" } }
        #expect(await eventually { await reason(watch).contains("cannot be kept to reading in your projects") })
        #expect(await watch.phase == .idle)
        #expect(!place.heard("to the Manager").contains { $0["method"].stringValue == "turn/start" })
        await session.close(); await hub.close()

        let (later, reads, seen) = codex(place) { $0.reading = [] }
        await reads.send(SessionPrompt(text: "/review"))
        #expect(await eventually { await reason(seen).contains("no changes to review here") })
        await reads.close(); await later.close()
    }

    // MARK: Claude Code

    @Test("A prompt to Claude Code shows at once, is confirmed, and its answer streams in once")
    func claudeTurn() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place) { $0.settings = SessionSettings(model: "fixture-model", effort: "high", level: .ask) }
        await session.send(SessionPrompt(text: "hello"))
        #expect(await watch.prompts.first?.text == "hello")
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.answers == ["Hello from the fixture"])
        #expect(await watch.prompts.map(\.delivery) == [.sent])
        #expect(await watch.commands.map(\.name) == ["compact", "hello"])
        #expect(await watch.models.last?.efforts == ["low", "high"])
        #expect(await watch.context == SessionContextUse(tokens: 120, window: nil))
        let start = try #require(place.heard("start").first)
        let arguments = (start["args"].arrayValue ?? []).compactMap(\.stringValue)
        for pair in [["--permission-mode", "default"], ["--model", "fixture-model"], ["--effort", "high"], ["--permission-prompt-tool", "stdio"]] {
            let index = try #require(arguments.firstIndex(of: pair[0]))
            #expect(arguments[index + 1] == pair[1])
        }
        #expect(!arguments.contains("--allow-dangerously-skip-permissions") && !arguments.contains("--setting-sources"))
        #expect(start["cwd"].stringValue?.hasSuffix(place.folder.path) == true)
        #expect(start["stateEvents"].stringValue == "1" && start["nested"].boolValue == false)
        await session.close()
    }

    @Test("In a folder nobody vouched for, the project's own settings, hooks, and servers stay off")
    func untrustedFolder() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, _) = claude(place) { $0.isTrusted = false }
        try await session.prepare()
        let arguments = (place.heard("start").first?["args"].arrayValue ?? []).compactMap(\.stringValue)
        let index = try #require(arguments.firstIndex(of: "--setting-sources"))
        #expect(arguments[index + 1] == "user")
        await session.close()
    }

    @Test("Settings that would bill an API account stop the session before anything starts")
    func billing() async throws {
        let place = try Place(); defer { place.remove() }
        let connection = ClaudeSessionConnection(configuration: place.configuration(.claude, extra: ["ANTHROPIC_API_KEY": "made-up"]), home: place.home,
            target: SessionTarget(provider: .claude, folder: place.folder.path))
        let watch = watch(connection)
        await connection.send(SessionPrompt(text: "hello"))
        #expect(await eventually { if case .failed = await watch.prompts.first?.delivery { true } else { false } })
        #expect(place.heard("start").isEmpty)
        await connection.close()
    }

    @Test("A session that would bill an API account in another way ends before it gets the prompt", arguments: [
        (#"{"apiProvider":"firstParty","apiKeySource":"apiKeyHelper"}"#, "apiKeyHelper"),
        (#"{"apiProvider":"firstParty","tokenSource":"ANTHROPIC_AUTH_TOKEN"}"#, "ANTHROPIC_AUTH_TOKEN"),
        (#"{"apiProvider":"bedrock"}"#, "bedrock")
    ])
    func otherAccount(account: String, name: String) async throws {
        let place = try Place(); defer { place.remove() }
        let connection = ClaudeSessionConnection(configuration: place.configuration(.claude, extra: ["FIXTURE_ACCOUNT": account]), home: place.home,
            target: SessionTarget(provider: .claude, folder: place.folder.path))
        let watch = watch(connection)
        await connection.send(SessionPrompt(text: "hello"))
        #expect(await eventually { if case .failed = await watch.prompts.first?.delivery { true } else { false } })
        if case let .failed(message) = await watch.prompts.first?.delivery { #expect(message.contains("would not use your Claude plan") && message.contains(name)) }
        #expect(!place.heard("in").contains { $0["type"].stringValue == "user" })
        await connection.close()
    }

    @Test("A plan, a gateway, and a tool that says nothing about its account are left alone")
    func ownAccount() throws {
        for account in [#"{}"#, #"{"apiProvider":"firstParty","subscriptionType":"pro"}"#, #"{"apiProvider":"gateway","apiKeySource":"none"}"#] {
            #expect(ClaudeSessionConnection.otherAccount(try RuntimeJSON.parse(Data(account.utf8))) == nil)
        }
    }

    @Test("Claude Code waits for a permission; allowing it once, for good, or not at all reaches it as such", arguments: ["once", "always", "words", "no"])
    func claudePermission(choice: String) async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place)
        await session.send(SessionPrompt(text: "permission"))
        #expect(await eventually { await watch.requests.count == 1 })
        let request = try #require(await watch.requests.first)
        guard case let .permission(ask) = request.content else { Issue.record("Not a permission"); return }
        #expect(ask.subject == "make release" && ask.kind == .command && ask.note == "Build it")
        let standing = try #require(ask.standing.first)
        #expect(standing.label == "commands that start with “make”, in this project")
        #expect(await watch.steps.first?.status == .running)
        let answer: SessionAnswer = switch choice {
        case "once": .allow
        case "always": .allowAlways(standing)
        case "words": .deny(message: "Use the script")
        default: .deny(message: "")
        }
        try await session.answer(request.id, answer)
        #expect(await eventually { await !watch.ends.isEmpty })
        #expect(await watch.requests.isEmpty)
        let sent = try #require(place.heard("in").last { $0["type"].stringValue == "control_response" })["response"]["response"]
        switch choice {
        case "once":
            #expect(sent["behavior"].stringValue == "allow" && sent["updatedPermissions"] == .null && sent["updatedInput"]["command"].stringValue == "make release")
            #expect(await watch.steps.first?.status == .succeeded)
            #expect(await watch.steps.first?.output == "built")
        case "always": #expect(sent["updatedPermissions"].arrayValue?.first?["rules"].arrayValue?.first?["ruleContent"].stringValue == "make:*")
        case "words":
            #expect(sent["message"].stringValue?.hasSuffix("They said: Use the script") == true && sent["interrupt"].boolValue == false)
            #expect(await watch.answers == ["Then differently."])
            #expect(await watch.steps.first?.status == .declined)
        default:
            #expect(sent["interrupt"].boolValue == true)
            #expect(await watch.ends == [.stopped])
        }
        await #expect(throws: AgentRuntimeError.self) { try await session.answer(request.id, .allow) }
        await session.close()
    }

    @Test("Claude Code's questions and plans are answered in the session")
    func claudeQuestions() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place) { $0.settings.level = .plan }
        await session.send(SessionPrompt(text: "question"))
        #expect(await eventually { await watch.requests.count == 1 })
        let first = try #require(await watch.requests.first)
        guard case let .questions(questions) = first.content else { Issue.record("Not a question"); return }
        #expect(questions.first?.options.map(\.label) == ["First", "Second"])
        try await session.answer(first.id, .answers(["Which one?": ["Second"]]))
        #expect(await eventually { await watch.isDone(turns: 1) })
        #expect(await watch.steps.first?.output == "Which one?\n→ Second")

        await session.send(SessionPrompt(text: "plan"))
        #expect(await eventually { await watch.requests.count == 1 })
        let second = try #require(await watch.requests.first)
        #expect(second.content == .plan("1. Do it"))
        await #expect(throws: AgentRuntimeError.self) { try await session.answer(second.id, .startPlan(.full)) }
        try await session.answer(second.id, .startPlan(.edit))
        #expect(await eventually { await watch.ends.count == 2 })
        #expect(await watch.level == .edit)
        let sent = try #require(place.heard("in").last { $0["type"].stringValue == "control_response" })["response"]["response"]
        #expect(sent["updatedPermissions"].arrayValue?.first?["mode"].stringValue == "acceptEdits")
        await session.close()
    }

    @Test("A prompt during a turn is read on the way; one for later waits, and stopping gives it back")
    func claudeQueue() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place)
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "on the way"))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.answers == ["Read it on the way."])
        #expect(await watch.prompts.map(\.text) == ["hang", "on the way"])

        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.last?.delivery == .sent })
        let later = SessionPrompt(text: "for later", timing: .later), dropped = SessionPrompt(text: "dropped", timing: .later)
        await session.send(later); await session.send(dropped)
        #expect(await eventually { await watch.prompts.suffix(2).map(\.delivery) == [.waiting, .waiting] })
        #expect(await session.withdraw(dropped.id))
        await session.stop()
        #expect(await eventually { await watch.isDone(.finished, .stopped) })
        #expect(await eventually { await watch.returned == ["dropped", "for later"] })
        #expect(await eventually { await watch.prompts.map(\.text) == ["hang", "on the way", "hang"] })
        await session.close()
    }

    @Test("A quiet session lets its process go and resumes with the next prompt, under the same ID")
    func claudeSleeps() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place, quietTime: .milliseconds(200))
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.closed.count == 1 })
        #expect(await watch.closed == [nil])
        #expect(await !session.isAwake)
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.ends.count == 2 })
        let starts = place.heard("start").map { ($0["args"].arrayValue ?? []).compactMap(\.stringValue) }
        #expect(starts.count == 2)
        let id = try #require(starts[0].firstIndex(of: "--session-id").map { starts[0][$0 + 1] })
        #expect(starts[1].firstIndex(of: "--resume").map { starts[1][$0 + 1] } == id)
        #expect(await watch.identity == id)
        await session.close()
    }

    @Test("A copy leaves the original alone, and an unknown session says so")
    func claudeCopy() async throws {
        let place = try Place(); defer { place.remove() }
        let (first, firstWatch) = claude(place)
        await first.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await firstWatch.ends.count == 1 })
        let original = try #require(await firstWatch.identity)
        await first.close()
        let (copy, copyWatch) = claude(place) { $0.start = .copy(of: original) }
        await copy.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await copyWatch.ends.count == 1 })
        #expect(await copyWatch.identity != original)
        let arguments = (place.heard("start").last?["args"].arrayValue ?? []).compactMap(\.stringValue)
        #expect(arguments.contains("--fork-session") && arguments.firstIndex(of: "--resume").map { arguments[$0 + 1] } == original)
        await copy.close()

        let cut = ClaudeSessionConnection.arguments(for: SessionTarget(provider: .claude, folder: "/x", start: .copy(of: "old", through: "message")), sessionID: "new")
        #expect(cut.joined(separator: " ").contains("--resume old --fork-session --session-id new --resume-session-at message"))
        // What is no ID never reaches the command line.
        let launches = place.heard("start").count
        for start in [SessionTarget.Start.resume("--settings"), .copy(of: "--settings"), .copy(of: original, through: "--settings")] {
            let (odd, oddWatch) = claude(place) { $0.start = start }
            await odd.send(SessionPrompt(text: "hello"))
            #expect(await eventually { await oddWatch.prompts.first?.delivery == .failed("Claude Code no longer has this session.") })
            await odd.close()
        }
        #expect(launches > 0 && place.heard("start").count == launches)

        let (lost, lostWatch) = claude(place) { $0.start = .copy(of: original, through: UUID().uuidString.lowercased()) }
        await lost.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await lostWatch.prompts.first?.delivery == .failed("Claude Code cannot go back to this place in the session any more. Choose a later prompt.") })
        await lost.close()

        let (gone, goneWatch) = claude(place) { $0.start = .resume(UUID().uuidString.lowercased()) }
        await gone.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await goneWatch.prompts.first?.delivery == .failed("Claude Code no longer has this session.") })
        await gone.close()
    }

    @Test("Settings change while it runs, and full access needs the owner's switch")
    func claudeSettings() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, _) = claude(place)
        try await session.prepare()
        try await session.change(SessionSettings(model: "fixture-model", effort: "low", level: .auto))
        #expect(place.heard("in").compactMap { $0["request"]["subtype"].stringValue }.suffix(3) == ["set_permission_mode", "set_model", "apply_flag_settings"])
        await #expect(throws: AgentRuntimeError.self) { try await session.change(SessionSettings(level: .full)) }
        await session.allow(fullAccess: true, trust: true)
        try await session.change(SessionSettings(level: .full))
        try await session.prepare()
        let arguments = (place.heard("start").last?["args"].arrayValue ?? []).compactMap(\.stringValue)
        #expect(arguments.contains("--allow-dangerously-skip-permissions") && arguments.contains("bypassPermissions"))
        await session.close()
    }

    @Test("Nothing starts with full access as long as the owner's switch is off", arguments: AgentProvider.allCases)
    func fullAccessOff(provider: AgentProvider) async throws {
        let place = try Place(); defer { place.remove() }
        @Sendable func isRefused(_ watch: Watch) async -> Bool { await watch.prompts.first?.delivery == .failed("Full access is switched off in Settings.") }
        if provider == .claude {
            let (session, watch) = claude(place) { $0.settings.level = .full }
            await session.send(SessionPrompt(text: "hello"))
            #expect(await eventually { await isRefused(watch) })
            #expect(place.heard("start").isEmpty)
            await session.close()
        } else {
            let (hub, session, watch) = codex(place) { $0.settings.level = .full }
            await session.send(SessionPrompt(text: "hello"))
            #expect(await eventually { await isRefused(watch) })
            #expect(!place.heard("in").contains { ["thread/start", "turn/start"].contains($0["method"].stringValue) })
            await session.close(); await hub.close()
        }
    }

    @Test("When Claude Code crashes, the turn ends with its words and unread prompts are marked")
    func claudeCrash() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place)
        await session.send(SessionPrompt(text: "crash"))
        #expect(await eventually { await watch.isDone(.failed) })
        guard case let .turnEnd(end)? = await watch.timeline.entries.last?.content else { Issue.record("No end"); return }
        #expect(end.message == "Claude Code ended (exit 3): The fixture was told to crash")
        // The session goes on with the next prompt.
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.ends == [.failed, .finished] })
        await session.close()
    }

    // MARK: Codex

    @Test("A prompt to Codex starts a thread, and its answer streams in once")
    func codexTurn() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place) { $0.settings = SessionSettings(model: "fixture-model", effort: "low", level: .edit) }
        try await session.prepare()
        #expect(await eventually { await watch.models.map(\.id) == ["fixture-model"] })
        #expect(await watch.commands.map(\.id) == ["/compact", "/review", "$tidy"])
        // Looking around leaves no thread behind.
        #expect(!place.heard("in").contains { $0["method"].stringValue == "thread/start" })
        await session.send(SessionPrompt(text: "hello", skills: [SessionCommand(name: "tidy", detail: "", skillPath: "/skills/tidy/SKILL.md")]))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.answers == ["Hello from the fixture"])
        #expect(await watch.prompts.map(\.delivery) == [.sent])
        #expect(await watch.context?.share == 0.1)
        let turn = try #require(place.heard("in").last { $0["method"].stringValue == "turn/start" })["params"]
        #expect(turn["approvalPolicy"].stringValue == "on-request" && turn["approvalsReviewer"].stringValue == "user")
        #expect(turn["sandboxPolicy"]["type"].stringValue == "workspaceWrite" && turn["sandboxPolicy"]["networkAccess"].boolValue == false)
        #expect(turn["collaborationMode"]["mode"].stringValue == "default" && turn["effort"].stringValue == "low")
        #expect(turn["input"].arrayValue?.last?["path"].stringValue == "/skills/tidy/SKILL.md")
        await session.close(); await hub.close()
    }

    @Test("Codex: a copy ends after a whole turn, never before a prompt that was read on the way")
    func codexCut() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        let first = SessionPrompt(text: "hang"), onTheWay = SessionPrompt(text: "and this"), last = SessionPrompt(text: "hello")
        await session.send(first)
        #expect(await eventually { await watch.phase.isWorking })
        await session.send(onTheWay)
        #expect(await eventually { await watch.ends.count == 1 })
        await session.send(last)
        #expect(await eventually { await watch.ends.count == 2 })
        let thread = try #require(await watch.identity)
        #expect(try await hub.cut(before: first.id, in: thread) == .start)
        await #expect(throws: AgentRuntimeError.self) { try await hub.cut(before: onTheWay.id, in: thread) }
        await #expect(throws: AgentRuntimeError.self) { try await hub.cut(before: "unknown", in: thread) }
        guard case let .after(turn) = try await hub.cut(before: last.id, in: thread) else { Issue.record("No turn before the last prompt"); return }

        let copy = CodexSessionConnection(hub: hub, target: SessionTarget(provider: .codex, folder: place.folder.path, start: .copy(of: thread, through: turn), isTrusted: true))
        let copyWatch = self.watch(copy)
        await copy.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await copyWatch.ends.count == 1 })
        let fork = try #require(place.heard("in").last { $0["method"].stringValue == "thread/fork" })["params"]
        #expect(fork["threadId"].stringValue == thread && fork["lastTurnId"].stringValue == turn)
        let identity = try #require(await copyWatch.identity)
        #expect(identity != thread)
        #expect(try await hub.history(of: identity).history.timeline.prompts == ["hang", "and this", "hello"])
        await copy.close(); await session.close(); await hub.close()
    }

    @Test("Ask first keeps Codex in a read-only sandbox, and an untrusted folder stays untrusted")
    func codexSafety() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place) { $0.isTrusted = false }
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.ends == [.finished] })
        let start = try #require(place.heard("in").first { $0["method"].stringValue == "thread/start" })["params"]
        #expect(start["sandbox"].stringValue == "read-only" && start["disableImplicitProjectTrust"].boolValue == true)
        let turn = try #require(place.heard("in").last { $0["method"].stringValue == "turn/start" })["params"]
        #expect(turn["sandboxPolicy"]["type"].stringValue == "readOnly")
        await #expect(throws: AgentRuntimeError.self) { try await session.change(SessionSettings(level: .full)) }
        await session.close(); await hub.close()
    }

    @Test("Codex waits for a permission; the answer reaches it as the owner meant it", arguments: ["once", "always", "words", "no"])
    func codexPermission(choice: String) async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "permission"))
        #expect(await eventually { await watch.requests.count == 1 })
        let request = try #require(await watch.requests.first)
        guard case let .permission(ask) = request.content else { Issue.record("Not a permission"); return }
        #expect(ask.subject == "make release" && ask.reason == "It needs the network")
        #expect(ask.warnings == ["Runs outside the sandbox, with access to your files and the network."])
        #expect(ask.standing.map(\.label) == ["commands that start with “make”, in all your projects", "exactly this, in this session"])
        let answer: SessionAnswer = switch choice {
        case "once": .allow
        case "always": .allowAlways(ask.standing[0])
        case "words": .deny(message: "Use the script")
        default: .deny(message: "")
        }
        try await session.answer(request.id, answer)
        #expect(await eventually { await watch.isDone(turns: 1) })
        let sent = try #require(place.heard("in").last { $0["method"] == .null })["result"]["decision"]
        switch choice {
        case "once": #expect(sent.stringValue == "accept"); #expect(await watch.steps.first?.status == .succeeded)
        case "always": #expect(sent["acceptWithExecpolicyAmendment"]["execpolicy_amendment"] == .array([.string("make")]))
        case "words":
            #expect(sent.stringValue == "decline")
            // The owner's words follow into the same turn.
            #expect(await watch.prompts.map(\.text) == ["permission", "Use the script"])
            #expect(await watch.steps.first?.status == .declined)
        default: #expect(sent.stringValue == "cancel"); #expect(await watch.ends == [.stopped])
        }
        await session.close(); await hub.close()
    }

    @Test("What an agent of a Codex session asks reaches the owner in that session")
    func codexAgent() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "agent"))
        #expect(await eventually { await watch.requests.first?.asker == "Ada" })
        let request = try #require(await watch.requests.first)
        try await session.answer(request.id, .allow)
        #expect(await eventually { await watch.ends == [.finished] })
        await session.close(); await hub.close()
    }

    @Test("What nobody here can answer is refused, so that nothing waits for it and nothing is allowed by it")
    func codexStray() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "stray"))
        #expect(await eventually { await watch.ends == [.finished] })
        @Sendable func answers() -> [RuntimeJSON] { place.heard("in").filter { $0["id"].stringValue?.hasPrefix("stray-") == true } }
        #expect(await eventually { answers().count == 3 })
        #expect(answers().allSatisfy { $0["error"]["code"] == .number(-32_601) && $0["result"] == .null })
        #expect(Set(answers().compactMap { $0["id"].stringValue }).count == 3)
        #expect(await watch.requests.isEmpty)
        await session.close(); await hub.close()
    }

    @Test("Codex's questions are answered, its plan is shown, and a failed turn says why")
    func codexQuestions() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place) { $0.settings.level = .plan }
        await session.send(SessionPrompt(text: "question"))
        #expect(await eventually { await watch.requests.count == 1 })
        let request = try #require(await watch.requests.first)
        try await session.answer(request.id, .answers(["q1": ["First"]]))
        #expect(await eventually { await watch.isDone(turns: 1) })
        #expect(place.heard("in").last { $0["method"] == .null }?["result"]["answers"]["q1"]["answers"] == .array([.string("First")]))
        await session.send(SessionPrompt(text: "plan"))
        #expect(await eventually { await watch.isDone(turns: 2) })
        #expect(await watch.timeline.entries.contains { $0.content == .proposal("1. Do it") })
        #expect(place.heard("in").last { $0["method"].stringValue == "turn/start" }?["params"]["collaborationMode"]["mode"].stringValue == "plan")
        await session.send(SessionPrompt(text: "fail"))
        #expect(await eventually { await watch.ends.last == .failed })
        guard case let .turnEnd(end)? = await watch.timeline.entries.last?.content else { Issue.record("No end"); return }
        #expect(end.message == "The plan's limit is reached")
        await session.close(); await hub.close()
    }

    @Test("Two Codex sessions share one service and never mix")
    func codexTwoThreads() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, first, firstWatch) = codex(place)
        let second = CodexSessionConnection(hub: hub, target: SessionTarget(provider: .codex, folder: place.folder.path))
        let secondWatch = watch(second)
        await first.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await firstWatch.phase.isWorking })
        await second.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await secondWatch.ends == [.finished] })
        #expect(await firstWatch.answers.isEmpty)
        #expect(await firstWatch.phase.isWorking)
        await first.send(SessionPrompt(text: "on the way"))
        #expect(await eventually { await firstWatch.ends == [.finished] })
        #expect(await firstWatch.prompts.map(\.text) == ["hang", "on the way"])
        #expect(place.heard("start").count == 1)
        await first.close(); await second.close(); await hub.close()
    }

    @Test("A Codex prompt for later follows the turn, and stopping gives it back")
    func codexQueue() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "for later", timing: .later))
        await session.stop()
        #expect(await eventually { await watch.isDone(.stopped) })
        #expect(await eventually { await watch.returned == ["for later"] })
        await session.send(SessionPrompt(text: "/compact"))
        #expect(await eventually { await watch.ends == [.stopped, .finished] })
        #expect(place.heard("in").contains { $0["method"].stringValue == "thread/compact/start" })
        await session.close(); await hub.close()
    }

    /// What Codex was asked for, in a few words and in order.
    private func asked(_ place: Place) -> [String] {
        place.heard("in").compactMap { message in
            let words = (message["params"]["input"].arrayValue ?? []).compactMap { $0["text"].stringValue }.joined(separator: " + ")
            return switch message["method"].stringValue {
            case "turn/start": "start " + words
            case "turn/steer": "steer " + words
            case "turn/interrupt": "stop"
            case "thread/compact/start": "compact"
            case "review/start": "review"
            default: nil
            }
        }
    }

    private func shown(_ watch: Watch) async -> [String] {
        await watch.timeline.entries.map { entry in
            switch entry.content { case let .prompt(prompt): prompt.text; case .turnEnd: "end"; default: "work" }
        }
    }

    @Test("A command of Claude Code's own stands before what it says, also when it had to wait")
    func claudeOwnCommand() async throws {
        let place = try Place(); defer { place.remove() }
        let (session, watch) = claude(place)
        await session.send(SessionPrompt(text: "/context"))
        #expect(await eventually { await watch.isDone(.finished) })
        await session.send(SessionPrompt(text: "permission"))
        #expect(await eventually { await watch.requests.count == 1 })
        await session.send(SessionPrompt(text: "/context")); await session.send(SessionPrompt(text: "hello"))
        try await session.answer(#require(await watch.requests.first).id, .allow)
        #expect(await eventually { await watch.isDone(turns: 4) })
        #expect(await shown(watch) == ["/context", "work", "end", "permission", "work", "work", "end", "/context", "work", "end", "hello", "work", "end"])
        await session.close()
    }

    @Test("A Codex prompt for later stands behind all that was done before its turn")
    func codexLater() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "for later", timing: .later))
        await session.send(SessionPrompt(text: "on the way"))
        #expect(await eventually { await watch.isDone(.finished, .finished) })
        #expect(asked(place) == ["start hang", "steer on the way", "start for later"])
        #expect(await shown(watch) == ["hang", "on the way", "work", "end", "for later", "work", "end"])
        // Nobody hears of a rest while something waits for the end of the turn.
        #expect(await !watch.rests.contains(1))
        await session.close(); await hub.close()
    }

    @Test("A Codex session whose waiting prompt is taken back comes to rest, whenever that happens")
    func codexTakenBack() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        var turns = 0
        for number in 0..<12 {
            await session.send(SessionPrompt(text: "permission"))
            #expect(await eventually { await watch.requests.count == 1 })
            let later = SessionPrompt(text: "for later", timing: .later), request = try #require(await watch.requests.first)
            await session.send(later)
            // From well before the turn ends to well after the next one began.
            async let isBack = { try? await Task.sleep(for: .microseconds(number * 400)); return await session.withdraw(later.id) }()
            try await session.answer(request.id, .allow)
            turns += await isBack ? 1 : 2
            let all = turns
            try #require(await eventually { await watch.isDone(turns: all) })
        }
        await session.close(); await hub.close()
    }

    @Test("A prompt that comes just as the turn ends joins those that waited, in the order they were written")
    func codexTooLate() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "for later", timing: .later))
        await session.send(SessionPrompt(text: "too late"))
        #expect(await eventually { await watch.isDone(.finished, .finished) })
        #expect(asked(place) == ["start hang", "steer too late", "start for later + too late"])
        #expect(await shown(watch) == ["hang", "end", "for later", "too late", "work", "end"])
        #expect(await watch.prompts.allSatisfy { $0.delivery == .sent })
        #expect(await !watch.rests.contains(1))
        await session.close(); await hub.close()
    }

    @Test("What is a request of its own in Codex waits for the turn and never reaches the model as words")
    func codexOwnRequests() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "one", timing: .later)); await session.send(SessionPrompt(text: "two", timing: .later))
        await session.send(SessionPrompt(text: "/compact")); await session.send(SessionPrompt(text: "/review the names"))
        await session.send(SessionPrompt(text: "three", timing: .later))
        #expect(await watch.phase.isWorking && asked(place) == ["start hang"])
        await session.send(SessionPrompt(text: "on the way"))
        #expect(await eventually { await watch.isDone(turns: 5) })
        #expect(asked(place) == ["start hang", "steer on the way", "start one + two", "compact", "review", "start three"])
        #expect(await shown(watch) == ["hang", "on the way", "work", "end", "one", "two", "work", "end", "/compact", "work", "end", "/review the names", "work", "end", "three", "work", "end"])
        #expect(await watch.prompts.allSatisfy { $0.delivery == .sent })
        await session.close(); await hub.close()
    }

    @Test("A review takes no words: it is asked once, and what was written meanwhile goes out after it, in its order")
    func codexReview() async throws {
        let place = try Place(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go"), refuse = place.folder.appendingPathComponent("refuse")
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_HOLD_REVIEW": go.path, "FIXTURE_HOLD_STEER": refuse.path])
        await session.send(SessionPrompt(text: "/review"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "one", timing: .later))
        let second = Task { await session.send(SessionPrompt(text: "two")) }
        #expect(await eventually { asked(place) == ["review", "steer two"] })
        let third = Task { await session.send(SessionPrompt(text: "three", timing: .later)) }
        #expect(await eventually { await watch.prompts.count == 4 })
        try Data().write(to: refuse)
        await second.value; await third.value
        await session.send(SessionPrompt(text: "four"))
        try Data().write(to: go)
        #expect(await eventually { await watch.isDone(.finished, .finished) })
        #expect(asked(place) == ["review", "steer two", "start one + two + three + four"])
        #expect(await watch.prompts.map(\.text) == ["/review", "one", "two", "three", "four"])
        #expect(await watch.prompts.map(\.delivery) == Array(repeating: .sent, count: 5))
        await session.close(); await hub.close()
    }

    @Test("What is written before Codex says that a turn began is read in that turn")
    func codexTurnBegins() async throws {
        let place = try Place(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_HOLD_TURN": go.path])
        await session.send(SessionPrompt(text: "hang")); await session.send(SessionPrompt(text: "on the way"))
        #expect(asked(place) == ["start hang"])
        try Data().write(to: go)
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(asked(place) == ["start hang", "steer on the way"])
        await session.close(); await hub.close()
    }

    @Test("A stop that Codex does not confirm holds nothing back")
    func codexRefusedStop() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_REFUSES": "turn/interrupt"])
        await session.send(SessionPrompt(text: "hang"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.stop()
        await session.send(SessionPrompt(text: "on the way"))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(asked(place) == ["start hang", "stop", "steer on the way"])
        await session.close(); await hub.close()
    }

    @Test("A prompt that Codex has read did not fail, whatever becomes of the request it came with")
    func codexLateError() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "late"))
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(await watch.prompts.map(\.delivery) == [.sent])
        await session.close(); await hub.close()
    }

    @Test("What is written while Codex opens a turn waits for it, and goes on without it when it fails")
    func codexRefusedTurn() async throws {
        let place = try Place(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_HOLD": go.path, "FIXTURE_REFUSES": "turn/start"])
        let first = Task { await session.send(SessionPrompt(text: "first")) }
        #expect(await eventually { place.heard("in").contains { $0["method"].stringValue == "thread/start" } })
        let second = Task { await session.send(SessionPrompt(text: "second")) }
        #expect(await eventually { await watch.prompts.map(\.delivery) == [.sending, .waiting] })
        try Data().write(to: go)
        await first.value; await second.value
        #expect(await eventually { await watch.isDone(.finished) })
        #expect(asked(place) == ["start first", "start second"])
        #expect(await watch.prompts.map(\.delivery) == [.failed("not now"), .sent])
        await session.close(); await hub.close()
    }

    @Test("What the owner writes after they stopped Codex is for the next turn, and not for the one that ends")
    func codexAfterStop() async throws {
        let place = try Place(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_HOLD_STOP": go.path])
        await session.send(SessionPrompt(text: "busy"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: "before"))
        await session.stop()
        await session.send(SessionPrompt(text: "instead"))
        #expect(await eventually { await watch.prompts.map(\.delivery) == [.sent, .waiting, .waiting] })
        try Data().write(to: go)
        #expect(await eventually { await watch.isDone(.stopped, .finished) })
        #expect(asked(place) == ["start busy", "steer before", "stop", "start instead"])
        #expect(await watch.returned == ["before"])
        #expect(await watch.prompts.map(\.text) == ["busy", "instead"])
        await session.close(); await hub.close()
    }

    @Test("What Codex took into a turn and did not read is dropped there when the turn is stopped, so it comes back")
    func codexUnread() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "busy"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        for text in ["one", "two"] { await session.send(SessionPrompt(text: text)) }
        #expect(await eventually { await watch.prompts.map(\.delivery) == [.sent, .waiting, .waiting] })
        await session.stop()
        #expect(await eventually { await watch.isDone(.stopped) })
        #expect(await eventually { await watch.returned == ["one", "two"] })
        #expect(await watch.prompts.map(\.text) == ["busy"])
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.isDone(.stopped, .finished) })
        #expect(place.heard("in").filter { $0["method"].stringValue == "turn/start" }.count == 2, "Nothing started by itself")
        await session.close(); await hub.close()
    }

    @Test("Stopping while Codex opens the thread gives the prompt back at once, and no turn starts")
    func codexStoppedWhileOpening() async throws {
        let place = try Place(); defer { place.remove() }
        let go = place.folder.appendingPathComponent("go")
        let (hub, session, watch) = codex(place, extra: ["FIXTURE_HOLD": go.path])
        let sending = Task { await session.send(SessionPrompt(text: "hello")) }
        #expect(await eventually { place.heard("in").contains { $0["method"].stringValue == "thread/start" } })
        await session.stop()
        #expect(await eventually { await watch.returned == ["hello"] })
        try Data().write(to: go)
        await sending.value
        #expect(await eventually { await watch.phase == .idle })
        #expect(asked(place).isEmpty)
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.isDone(.finished) })
        await session.close(); await hub.close()
    }

    @Test("Many sessions that start together share one Codex, and ask it for the account once")
    func codexTogether() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, first, _) = codex(place)
        let sessions = [first] + (0..<19).map { _ in CodexSessionConnection(hub: hub, target: SessionTarget(provider: .codex, folder: place.folder.path, isTrusted: true)) }
        let watches = sessions.dropFirst().map(watch)
        await withTaskGroup(of: Void.self) { group in
            for session in sessions { group.addTask { try? await session.ready(); await session.send(SessionPrompt(text: "hello")) } }
        }
        for watch in watches { #expect(await eventually { await watch.isDone(.finished) }) }
        #expect(place.heard("start").count == 1)
        #expect(place.heard("in").count { $0["method"].stringValue == "account/read" } == 1)
        for session in sessions { await session.close() }
        await hub.close()
    }

    @Test("A prompt that Codex may have taken is never sent a second time", arguments: ["crash", "silence"])
    func codexUnknown(end: String) async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place, timeout: 10)
        await session.send(SessionPrompt(text: "busy"))
        #expect(await eventually { await watch.prompts.first?.delivery == .sent })
        await session.send(SessionPrompt(text: end))
        #expect(await eventually { if case .failed = await watch.prompts.last?.delivery { true } else { false } })
        await session.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await watch.prompts.map(\.text) == ["busy", end])
        #expect(await watch.returned.isEmpty)
        #expect(place.heard("start").count == 1 && place.heard("in").filter { $0["method"].stringValue == "turn/start" }.count == 1)
        await session.close(); await hub.close()
    }

    @Test("When the Codex service ends, every session says so and starts it again with the next prompt")
    func codexCrash() async throws {
        let place = try Place(); defer { place.remove() }
        let (hub, session, watch) = codex(place)
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.ends.count == 1 })
        let id = try #require(await watch.identity)
        await session.send(SessionPrompt(text: "crash"))
        #expect(await eventually { await watch.isDone(.finished, .failed) })
        await session.send(SessionPrompt(text: "hello"))
        #expect(await eventually { await watch.ends.count == 3 })
        #expect(place.heard("in").last { $0["method"].stringValue == "thread/resume" }?["params"]["threadId"].stringValue == id)
        await session.close(); await hub.close()
    }

    @Test("Stored Codex threads show their conversation without being loaded, and folders trusted there are known")
    func codexStore() async throws {
        let place = try Place(); defer { place.remove() }
        let hub = CodexHub(configuration: place.configuration(.codex))
        let history = try await hub.history(of: "stored").history
        #expect(history.timeline.entries.map(\.content) == [.prompt(TimelinePrompt(text: "Old question")), .answer("Old answer"), .turnEnd(TimelineTurnEnd(.finished, seconds: 5))])
        #expect(await hub.trustedFolders() == ["/trusted/in/codex"])
        #expect(!place.heard("in").contains { $0["method"].stringValue == "thread/resume" })
        await hub.close()
    }
}
