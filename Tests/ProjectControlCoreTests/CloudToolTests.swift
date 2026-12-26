import Foundation
import Synchronization
import Testing
@testable import ProjectControlCore

/// Both tools' ways into their clouds, against the stand-in. No real tool runs,
/// and nothing leaves this Mac.
@Suite("Asking the tools for their clouds")
struct CloudToolTests {
    private let prompt = CloudBrief.prompt("Fix the login page", branch: "claude/fix-abc234", from: "origin/main")

    private func begin(_ place: CloudWorkshop, _ kind: String, quiet: Duration = .seconds(60), _ prompt: String? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) async -> CloudStart {
        await ClaudeCloudStart(prompt ?? self.prompt, in: place.project.path, configuration: place.configuration(.claude, ["FIXTURE_CLOUD_START": kind]), quiet: quiet, farewell: .milliseconds(600)).begin(progress: progress)
    }
    private func id(_ start: CloudStart) -> String? { if case let .began(id, _) = start { id } else { nil } }

    @Test("A session begins in a terminal of its own, whether Claude Code ends then or stays", arguments: ["prints", "stays"])
    func begins(kind: String) async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let words = Mutex<[String]>([])
        let start = await begin(place, kind) { word in words.withLock { $0.append(word) } }
        let session = try #require(id(start), "\(start)")
        #expect(session.count == "session_".count + 24)
        let asked = try #require(place.heard("start").first)
        #expect(asked["args"].arrayValue?.compactMap(\.stringValue) == ["--cloud", prompt] && asked["cwd"].stringValue?.hasSuffix(place.project.path) == true)
        #expect(place.heard("start").count == 1)
        // The cloud works on without the program that asked it, and this Mac has
        // nothing of it until it asks.
        var isThere = false
        for _ in 0..<200 where !isThere {
            isThere = try await place.git(["ls-remote", "--heads", "origin"]).contains("refs/heads/claude/fix-abc234")
            if !isThere { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(isThere)
        #expect(try await place.git(["branch", "-a"]).contains("claude") == false)
        #expect(!words.withLock { $0 }.contains { $0.contains("\u{1B}") })
    }

    @Test("Claude Code gets no way to send the repository from this Mac, unless the owner allows it")
    func sending() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        _ = await begin(place, "refused")
        _ = await ClaudeCloudStart(prompt, in: place.project.path, configuration: place.configuration(.claude, ["FIXTURE_CLOUD_START": "refused", "CCR_FORCE_BUNDLE": "1"]), maySendRepository: true).begin()
        #expect(place.heard("start").map { $0["maySend"].boolValue } == [false, true])
        for maySend in [false, true] {
            let values = ClaudeCloudStart.environment(["CCR_FORCE_BUNDLE": "1", "ANTHROPIC_API_KEY": "none", "CLAUDE_CODE_USE_BEDROCK": "1", "PATH": "/bin"], maySendRepository: maySend)
            // Older versions know the switch by its older name only.
            #expect(["CLAUDE_CODE_DISABLE_FEATURE_FLAGS", "DISABLE_GROWTHBOOK"].allSatisfy { values[$0] == (maySend ? nil : "1") })
            #expect(["CCR_FORCE_BUNDLE", "ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK"].allSatisfy { values[$0] == nil } && values["PATH"] == "/bin")
        }
    }

    @Test("It says where it does not begin with what is on this Mac")
    func beside() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        guard case let .began(_, notes) = await begin(place, "beside") else { Issue.record("It did not begin"); return }
        #expect(notes == ["Branch feature is not on GitHub. The session starts from main instead."])
    }

    @Test("Without a sign-in, or where the maker refuses, nothing begins and the tool's words are kept")
    func refusals() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        guard case let .needsSignIn(words) = await begin(place, "signed-out") else { Issue.record("No sign-in was asked for"); return }
        #expect(words.hasPrefix("Cloud sessions need a claude.ai sign-in."))
        #expect(await begin(place, "refused") == .refused("Claude Code says: Cloud sessions are disabled by your organization's policy. Contact your organization admin to enable them."))
        // Here it may have begun: nobody says that it did not.
        #expect(await begin(place, "breaks") == .unclear("Claude Code says: fetch failed"))
        #expect(await begin(place, "silent") == .unclear("Claude Code ended without a word."))
        let missing = await ClaudeCloudStart(prompt, in: place.project.path, configuration: AgentRuntimeConfiguration(provider: .claude, executablePath: "/nonexistent/claude", environment: [:])).begin()
        guard case .refused = missing else { Issue.record("\(missing)"); return }
    }

    @Test("A question that only a terminal can answer is not answered, and shown")
    func asks() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let started = ContinuousClock.now
        guard case let .unclear(words) = await begin(place, "asks", quiet: .seconds(8)) else { Issue.record("It did not wait"); return }
        #expect(words.contains("Trust this folder?") && words.contains("Enter y/n:") && !words.contains("\u{1B}") && !words.contains("Screen Reader"))
        #expect(ContinuousClock.now - started < .seconds(60))
    }

    @Test("The owner can stop waiting")
    func cancels() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let start = ClaudeCloudStart(prompt, in: place.project.path, configuration: place.configuration(.claude, ["FIXTURE_CLOUD_START": "asks"]))
        async let outcome = start.begin()
        while place.heard("start").isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        await start.cancel()
        guard case .unclear = await outcome else { Issue.record("It went on"); return }
    }

    @Test("Of all that a terminal shows, only the new session's own ID counts, and only once it is whole")
    func ids() {
        let id = "session_01HJKLMNOPQRSTUVWXYZ", other = "cse_0123456789abcdefghij"
        #expect(ClaudeCloudStart.session(in: "\u{1B}[1m\(id)\u{1B}[0m", "") == id)
        #expect(ClaudeCloudStart.session(in: "\u{1B}]8;;https://claude.ai/code/\(id)\u{07}Open it\u{1B}]8;;\u{07}\n", "") == id)
        #expect(ClaudeCloudStart.session(in: "View: https://claude.ai/code/\(id)", "") == nil)
        #expect(ClaudeCloudStart.session(in: "“Look at \(other)”\nView: https://claude.ai/code/\(id)\n", "Look at \(other)") == id)
        #expect(ClaudeCloudStart.session(in: "Look at \(other)\n", "Look at \(other)") == nil)
        #expect(ClaudeCloudStart.session(in: "\(other)\nhttps://claude.ai/code/\(id)\n", "") == id)
        #expect(TerminalRun.words("\u{1B}7\u{1B}[2J\u{1B}[1mOne\u{1B}[0m\u{1B}[1Ctwo\u{1B}[2E three\r\n────\r\nthree\u{1B}8") == "One two\nthree")
    }

    @Test("A message goes to a session that is there, on its way in and not as an option")
    func sends() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let id = "session_01HJKLMNOPQRSTUVWXYZ"
        func send(_ kind: String, _ id: String = id, timeout: Double = 30) async -> CloudDelivery {
            await ClaudeCloud.send("--take the first\nname", to: id, in: place.folder.path, configuration: place.configuration(.claude, ["FIXTURE_CLOUD_SEND": kind]), timeout: timeout)
        }
        #expect(await send("ok") == .sent)
        #expect(place.heard("cloud").first?["text"].stringValue == "--take the first\nname\n" && place.heard("start").first?["args"].arrayValue?.compactMap(\.stringValue) == ["-p", "--cloud", id, "--output-format", "json"])
        #expect(await send("archived") == .refused("Claude Code says: cloud session \(id) is archived and cannot accept new messages"))
        guard case .needsSignIn = await send("signed-out") else { Issue.record("No sign-in was asked for"); return }
        #expect(await send("breaks") == .unclear("Claude Code says: fetch failed"))
        #expect(await send("slow", timeout: 1) == .unclear("Claude Code did not say in time whether it arrived."))
        let count = place.heard("start").count
        #expect(await send("ok", "'; x") == .refused("The ID of this session is not known.") && place.heard("start").count == count)
    }

    // MARK: Codex

    private func turn(_ place: CloudWorkshop, _ kind: String, thread: String? = nil, _ watch: (CodexCloudRun, CodexCloudRun.Event) -> Void = { _, _ in }) async -> [CodexCloudRun.Event] {
        let run = CodexCloudRun(thread == nil ? CloudBrief.prompt("Fix it", branch: "codex/fix-abc234") : "Go on", in: place.project.path, thread: thread, configuration: place.configuration(.codex, ["FIXTURE_CODEX_CLOUD": kind]))
        var events: [CodexCloudRun.Event] = []
        for await event in run.start() { events.append(event); watch(run, event) }
        return events
    }
    private func thread(_ events: [CodexCloudRun.Event]) -> String? { events.lazy.compactMap { if case let .began(id) = $0 { id } else { nil } }.first }

    @Test("Codex tells what its session does, and takes what comes next")
    func codex() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let events = await turn(place, "ok"), id = try #require(thread(events))
        #expect(events.last == .ended(.finished))
        #expect(events.contains(.step(CloudStep(id: "item_1", .ran(command: "ls", exitCode: nil), isRunning: true))) && events.contains(.step(CloudStep(id: "item_1", .ran(command: "ls", exitCode: 0)))))
        #expect(events.contains(.step(CloudStep(id: "item_2", .changed(["work.txt"])))))
        #expect(place.heard("start").first?["args"].arrayValue?.compactMap(\.stringValue) == ["exec", "--cloud", "--json", "-C", place.project.path, "-"])
        let next = await turn(place, "ok", thread: id)
        #expect(next.last == .ended(.finished) && thread(next) == id)
        #expect(place.heard("start").last?["args"].arrayValue?.compactMap(\.stringValue) == ["exec", "resume", "--cloud", "--json", id, "-"] && place.heard("cloud").last?["text"].stringValue == "Go on\n")
        #expect(await turn(place, "ok", thread: "--last") == [.ended(.refused("The ID of this session is not known."))])
    }

    @Test("Stopping ends the turn there, and letting go does not")
    func stops() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        func isWork(_ event: CodexCloudRun.Event) -> Bool { if case .step(CloudStep(id: "item_1", .ran(command: "ls", exitCode: 0))) = event { true } else { false } }
        let stopped = await turn(place, "hangs") { run, event in if case let .step(step) = event, case .said = step.content { run.stop() } }
        #expect(stopped.last == .ended(.stopped) && place.heard("cloud").last?["signal"].stringValue == "SIGINT")
        let left = await turn(place, "hangs") { run, event in if case let .step(step) = event, case .said = step.content { run.letGo() } }
        guard case .ended(.lost(_, hadBegun: true))? = left.last else { Issue.record("\(left)"); return }
        #expect(place.heard("cloud").last?["signal"].stringValue == "SIGTERM")
    }

    @Test("Codex says why a turn does not begin or cannot go on")
    func codexRefusals() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        #expect(await turn(place, "signed-out") == [.ended(.needsSignIn("Sign in with ChatGPT and reopen Codex to use Cloud."))])
        #expect(await turn(place, "refused") == [.ended(.refused("Codex says: remote thread already has an active turn"))])
        guard case .ended(.waits)? = await turn(place, "waits").last else { Issue.record("It does not wait"); return }
        guard case let .ended(.lost(words, hadBegun: false))? = await turn(place, "lost").last else { Issue.record("It is not lost"); return }
        #expect(words.contains("before retrying"))
    }

    @Test("What a program showed last is read before it counts as ended, however late that is", arguments: ["", "/bin/sleep 3 & "])
    func lastWords(before: String) async throws {
        let run = TerminalRun(readsLate: 1)
        try run.launch(executable: "/bin/sh", arguments: ["-c", before + "echo first; echo last"], folder: "/", environment: ["PATH": "/usr/bin:/bin"])
        var shown = "", code: Int32?
        for await event in run.events { switch event { case let .shown(text): shown = text; case let .ended(end): code = end } }
        #expect(TerminalRun.words(shown) == "first\nlast" && code == 0)
    }

    @Test("Only checked names reach the commands for Terminal")
    func terminal() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var one = await place.session()
        #expect(CloudTerminal.open(one, executable: "/bin/claude") == nil)
        one.nativeID = "session_01HJKLMNOPQRSTUVWXYZ"
        #expect(CloudTerminal.open(one, executable: "/o'k/claude") == "cd '\(place.project.path)' && '/o'\\''k/claude' '--teleport' 'session_01HJKLMNOPQRSTUVWXYZ'")
        #expect(CloudTerminal.open(one, executable: "claude") == nil && CloudTerminal.plain(in: "/nonexistent", executable: "/bin/claude") == nil)
        one.nativeID = "x; rm"
        #expect(CloudTerminal.open(one, executable: "/bin/claude") == nil)
        var other = await place.session(.codex); other.nativeID = "01900000-aaaa-7bbb-8ccc-0123456789ab"
        #expect(CloudTerminal.open(other, executable: "/bin/codex")?.hasSuffix("'/bin/codex' 'resume' '--cloud' '01900000-aaaa-7bbb-8ccc-0123456789ab'") == true)
    }
}
