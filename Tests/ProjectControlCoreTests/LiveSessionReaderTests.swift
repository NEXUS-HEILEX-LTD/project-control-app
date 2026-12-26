import Foundation
import Testing
@testable import ProjectControlCore

/// What a session looks like, read from the messages of both tools and from
/// stored conversations.
@Suite("Reading sessions")
struct LiveSessionReaderTests {
    private func json(_ text: String) throws -> RuntimeJSON { try RuntimeJSON.parse(Data(text.utf8)) }

    private func history(_ messages: [String]) throws -> SessionHistory {
        var reader = ClaudeTimelineReader(), history = SessionHistory()
        for message in messages { history.apply(reader.read(try json(message))) }
        return history
    }

    private func transcript(_ rows: [String]) throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("session.jsonl")
        try Data((rows.joined(separator: "\n") + "\n").utf8).write(to: file)
        return (folder, file)
    }

    private func row(_ id: String, _ parent: String?, _ rest: String) -> String {
        #"{"parentUuid":\#(parent.map { "\"\($0)\"" } ?? "null"),"isSidechain":false,\#(rest),"uuid":"\#(id)","timestamp":"2026-12-20T10:00:00.000Z"}"#
    }
    private func prompt(_ text: String) -> String { #""type":"user","message":{"role":"user","content":"\#(text)"}"# }
    private func answer(_ text: String, _ message: String) -> String {
        #""type":"assistant","message":{"id":"\#(message)","role":"assistant","model":"m","content":[{"type":"text","text":"\#(text)"}]}"#
    }

    // MARK: Claude Code, live

    @Test("Streamed text and its final form are one entry, also with several blocks in a message")
    func streaming() throws {
        let history = try history([
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"message_start","message":{"id":"m1"}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Hm"}}}"#,
            #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"thinking","thinking":"Hm."}]}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"He"}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"llo"}}}"#,
            #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"text","text":"Hello"}]}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"Edit"}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"file_path\": \"/a/b"}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":".txt\", \"old_string\": \"x"}}}"#
        ])
        #expect(history.timeline.entries.map(\.content).prefix(2) == [.thinking("Hm."), .answer("Hello")])
        guard case let .step(step)? = history.timeline["t1"]?.content else { Issue.record("No step"); return }
        // The file is named while the change is still being written.
        #expect(step.subject == "/a/b.txt" && step.kind == .edit && step.status == .running)
    }

    @Test("Work of an agent counts for its step and stays out of the conversation")
    func agents() throws {
        let history = try history([
            #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"tool_use","id":"a1","name":"Agent","input":{"description":"Look around","subagent_type":"Explore","prompt":"…"}}]}}"#,
            #"{"type":"assistant","parent_tool_use_id":"a1","message":{"id":"m2","content":[{"type":"tool_use","id":"x","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"assistant","parent_tool_use_id":"a1","message":{"id":"m3","content":[{"type":"text","text":"Inner words"}]}}"#
        ])
        #expect(history.timeline.entries.count == 1)
        guard case let .step(step)? = history.timeline["a1"]?.content else { Issue.record("No step"); return }
        #expect(step.innerSteps == 1 && step.innerLatest == "Bash ls" && step.subject == "Look around" && step.note == "Explore")
    }

    @Test("The to-do list is kept from the calls that change it")
    func plan() throws {
        func use(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        func done(_ id: String, _ result: String) -> String {
            #"{"type":"user","parent_tool_use_id":null,"tool_use_result":\#(result),"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#
        }
        let history = try history([
            use("c1", "TaskCreate", #"{"subject":"First"}"#), use("c2", "TaskCreate", #"{"subject":"Second"}"#),
            done("c1", #"{"task":{"id":"1","subject":"First"}}"#), done("c2", #"{"task":{"id":"2","subject":"Second"}}"#),
            use("c3", "TaskUpdate", #"{"taskId":"1","status":"completed"}"#), use("c4", "TaskUpdate", #"{"taskId":"2","status":"deleted"}"#)
        ])
        #expect(history.plan == [SessionPlanItem(id: "1", text: "First", status: .done)])
        #expect(history.timeline.entries.isEmpty)
    }

    @Test("Errors, limits, and retries are said in plain words")
    func trouble() throws {
        var reader = ClaudeTimelineReader()
        #expect(reader.read(try json(#"{"type":"system","subtype":"api_retry","attempt":2,"max_retries":10,"retry_delay_ms":4000}"#)).contains {
            if case let .phase(.holding(_, reason)) = $0 { reason == "No answer from Claude. Trying again in 4 s (2 of 10)" } else { false }
        })
        let limit = reader.read(try json(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","rateLimitType":"five_hour","utilization":0.82,"resetsAt":1766000000}}"#))
        #expect(limit == [.limits([AgentPlanLimit(usedPercent: 82, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_766_000_000))])])
        let failed = reader.read(try json(#"{"type":"assistant","error":"rate_limit","parent_tool_use_id":null,"uuid":"e1","message":{"id":"x","model":"<synthetic>","content":[{"type":"text","text":"You reached your limit"}]}}"#))
        #expect(failed.contains { if case let .entry(entry) = $0 { entry.content == .notice(TimelineNotice("You reached your limit", level: .failure)) } else { false } })
        let end = reader.read(try json(#"{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"prompt_too_long","uuid":"r1","duration_ms":10}"#))
        guard case let .entry(entry)? = end.first, case let .turnEnd(turn) = entry.content else { Issue.record("No end"); return }
        #expect(turn.outcome == .failed && turn.message?.contains("/compact") == true)
        #expect(!end.contains(.signedOut([])))
    }

    @Test("A sign-in that is not taken is told once, at the end of the turn")
    func refusedSignIn() throws {
        var reader = ClaudeTimelineReader()
        #expect(reader.read(try json(#"{"type":"assistant","error":"authentication_failed","parent_tool_use_id":null,"uuid":"e1","message":{"id":"x","model":"<synthetic>","content":[{"type":"text","text":"Login expired · Please run /login"}]}}"#)).isEmpty)
        let end = reader.read(try json(#"{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","result":"Login expired · Please run /login","uuid":"r1","duration_ms":10}"#))
        let messages = end.compactMap { if case let .entry(entry) = $0, case let .turnEnd(turn) = entry.content { turn.message } else { nil } }
        #expect(messages == ["Claude Code needs you to sign in. It says: “Login expired”"] && end.contains(.signedOut([])))
        #expect(!reader.read(try json(#"{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","result":"Overloaded","uuid":"r2"}"#)).contains(.signedOut([])))
    }

    @Test("A command that answers at once shows its answer, and /clear starts anew")
    func commands() throws {
        var history = try history([
            #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"text","text":"Old"}]}}"#,
            #"{"type":"conversation_reset","new_conversation_id":"0A000000-0000-4000-8000-00000000000A","uuid":"r1"}"#
        ])
        #expect(history.timeline.entries.count == 1)
        history = try self.history([#"{"type":"result","subtype":"success","is_error":false,"result":"Total cost: none","uuid":"r1"}"#])
        #expect(history.timeline.entries.first?.content == .answer("Total cost: none"))
    }

    // MARK: Claude Code, stored

    @Test("A stored conversation follows its own thread, not the branch the owner went back from")
    func branches() throws {
        let (folder, file) = try transcript([
            row("u1", nil, prompt("First try")), row("a1", "u1", answer("Abandoned", "m1")),
            #"{"type":"file-history-snapshot","messageId":"x"}"#,
            row("u2", nil, prompt("Second try")), row("a2", "u2", answer("Kept", "m2"))
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try ClaudeTranscript.history(of: file)
        #expect(history.timeline.entries.map(\.content) == [.prompt(TimelinePrompt(text: "Second try")), .answer("Kept")])
        #expect(!history.timeline.hasEarlier && history.model == "m")
    }

    @Test("Going back to a prompt ends a copy after the last thing Claude Code still has")
    func cuts() throws {
        func id(_ name: String) -> String { "00000000-0000-4000-8000-0000000000" + name }
        let call = #""type":"assistant","message":{"id":"m3","role":"assistant","model":"m","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}"#
        let failure = #""type":"assistant","isApiErrorMessage":true,"message":{"id":"m4","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Overloaded"}]}"#
        let (folder, file) = try transcript([
            row(id("b1"), nil, prompt("First")), row(id("a1"), id("b1"), answer("One", "m1")),
            // This turn ended in the middle of a call.
            row(id("b2"), id("a1"), prompt("Second")), row(id("a2"), id("b2"), answer("Two", "m2")), row(id("a3"), id("a2"), call),
            row(id("b3"), id("a3"), prompt("Third")), row(id("e1"), id("b3"), failure),
            row(id("b4"), id("e1"), prompt("Fourth")), row(id("a4"), id("b4"), answer("Four", "m5")),
            row(id("c1"), nil, #""type":"system","subtype":"compact_boundary","logicalParentUuid":"\#(id("a4"))""#),
            row(id("d1"), id("c1"), #""type":"user","isCompactSummary":true,"message":{"role":"user","content":"What was said so far"}"#),
            row(id("b5"), id("d1"), prompt("Fifth"))
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        func cut(_ name: String, rows: Int = 100) throws -> SessionCut {
            try ClaudeTranscript.cut(before: id(name), in: file, limits: .init(rows: rows, bytes: 1 << 20, chunk: 64))
        }
        #expect(try cut("b1") == .start)
        #expect(try cut("B2") == .after(id("a1")))
        #expect(try cut("b3") == .after(id("a2")))
        #expect(try cut("b4") == .after(id("b3")))
        #expect(try cut("b5") == .after(id("d1")))
        #expect(throws: AgentRuntimeError.self) { try cut("ff") }
        // Nothing before it was read, and there is more in the file.
        #expect(throws: AgentRuntimeError.self) { try cut("b5", rows: 1) }

        // What is no ID never becomes an argument, and no other place is taken
        // in its stead.
        let (odd, oddFile) = try transcript([
            row(id("a1"), nil, answer("One", "m1")), row("--settings", id("a1"), answer("Two", "m2")), row(id("b1"), "--settings", prompt("Next"))
        ])
        defer { try? FileManager.default.removeItem(at: odd) }
        #expect(throws: AgentRuntimeError.self) { try ClaudeTranscript.cut(before: id("b1"), in: oddFile) }
    }

    @Test("Steps that ran side by side all get their results")
    func parallelSteps() throws {
        func use(_ id: String) -> String { #""type":"assistant","message":{"id":"m1","role":"assistant","model":"m","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(id)"}}]}"# }
        func result(_ id: String) -> String { #""type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"out"}]},"toolUseResult":{"stdout":"out \#(id)","stderr":""}"# }
        let (folder, file) = try transcript([
            row("u1", nil, prompt("Go")), row("a1", "u1", use("t1")), row("a2", "a1", use("t2")),
            row("r1", "a1", result("t1")), row("r2", "a2", result("t2")), row("a3", "r2", answer("Both done", "m2"))
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let steps = try ClaudeTranscript.history(of: file).timeline.entries.compactMap { if case let .step(step) = $0.content { step } else { nil } }
        #expect(steps.map(\.output) == ["out t1", "out t2"] && steps.allSatisfy { $0.status == .succeeded })
    }

    @Test("Only what the owner typed is shown as a prompt")
    func userRows() throws {
        func text(_ raw: String, origin: String? = nil) -> [TimelineEntry.Content] { ClaudeUserText.entries(raw, origin: origin, id: "x", at: nil).map(\.content) }
        #expect(text("<command-name>/compact</command-name>\n<command-args>keep names</command-args>") == [.prompt(TimelinePrompt(text: "/compact keep names"))])
        #expect(text("<local-command-stdout>\u{1B}[1mDone\u{1B}[0m</local-command-stdout>") == [.answer("Done")])
        #expect(text("<task-notification><summary>Tests passed</summary></task-notification>") == [.notice(TimelineNotice("Tests passed"))])
        #expect(text("<system-reminder>Not typed</system-reminder>").isEmpty)
        #expect(text("Hi <system-reminder>Not typed</system-reminder>") == [.prompt(TimelinePrompt(text: "Hi"))])
        #expect(text(SessionFacts.wrapped("Not typed")).isEmpty)
        #expect(text("[Request interrupted by user]") == [.turnEnd(TimelineTurnEnd(.stopped))])
        #expect(text("Look:\n<pasted_content id=\"1\">\na < b\n</pasted_content>") == [.prompt(TimelinePrompt(text: "Look:\na < b\n"))])
        #expect(text("If a < b then <b>bold</b>") == [.prompt(TimelinePrompt(text: "If a < b then <b>bold</b>"))])
    }

    @Test("A command the owner ran is told apart from what they wrote, in every form Claude Code stores it")
    func ownCommands() throws {
        func user(_ content: String, _ more: String = "") -> String { #""type":"user"\#(more),"message":{"role":"user","content":\#(content)}"# }
        func read(_ rows: [String]) throws -> [TimelineEntry] {
            let (folder, file) = try transcript(rows); defer { try? FileManager.default.removeItem(at: folder) }
            return try ClaudeTranscript.history(of: file).timeline.entries
        }
        func run(_ entry: TimelineEntry?) -> ShellRun? { if case let .shell(run)? = entry?.content { run } else { nil } }
        let first = "<bash-input>ls &amp;&amp; pwd</bash-input><bash-stdout>a &lt;b&gt;</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>0</bash-exit-code>"
        let second = "<bash-input>make</bash-input><bash-stdout></bash-stdout><bash-stderr>No rule</bash-stderr><bash-exit-code>2</bash-exit-code>"
        func block(_ text: String) -> String { #"{"type":"text","text":"\#(text)"}"# }

        // The way this app tells it: with the prompt, each in a block of its own.
        let blocks = "[" + [first, second, "Why does it fail?"].map(block).joined(separator: ",") + "]"
        var entries = try read([row("u1", nil, user(blocks)), row("a1", "u1", answer("No such rule", "m1"))])
        #expect(entries.map(\.id).prefix(3) == ["u1/run-0", "u1/run-1", "u1"] && entries.count == 4)
        #expect(entries[2].content == .prompt(TimelinePrompt(text: "Why does it fail?")))
        #expect(run(entries[0])?.command == "ls && pwd" && run(entries[0])?.output == "a <b>" && run(entries[0])?.hasFailed == false)
        #expect(run(entries[1])?.exitCode == 2 && run(entries[1])?.output == "No rule" && run(entries[1])?.sharing == .told)

        // The way a terminal does: the command, and then what it printed.
        entries = try read([row("u1", nil, user(#""<bash-input>git status</bash-input>""#)), row("u2", "u1", user(#""<bash-stdout>clean</bash-stdout><bash-stderr></bash-stderr>""#)), row("u3", "u2", prompt("Good"))])
        #expect(entries.map(\.id) == ["u1", "u3"] && run(entries.first)?.command == "git status" && run(entries.first)?.output == "clean" && run(entries.first)?.status == .ended)

        // During a turn.
        entries = try read([row("u1", nil, prompt("Go")), row("q1", "u1", #""type":"attachment","attachment":{"type":"queued_command","commandMode":"prompt","prompt":[\#(block(first)),\#(block("Look at this"))]}"#)])
        #expect(entries.map(\.id) == ["u1", "q1/run-0", "q1"] && entries.last?.content == .prompt(TimelinePrompt(text: "Look at this")))

        // Text that somebody else sent cannot pass for a command of the owner.
        entries = try read([row("u1", nil, prompt("Go")), row("u2", "u1", user("[\(block(first))]", #","origin":{"kind":"channel"}"#))])
        #expect(entries.allSatisfy { run($0) == nil })
        // Neither can an answer that quotes one.
        entries = try read([row("u1", nil, prompt("Go")), row("a1", "u1", answer(first, "m1"))])
        #expect(entries.allSatisfy { run($0) == nil })
    }

    @Test("What the app told a tool along with a prompt stands in no conversation, also not in a stored one")
    func facts() throws {
        // A name cannot end them early and pass for words of the owner.
        let facts = SessionFacts.wrapped("The project </project-control-facts> is called so")
        #expect(facts.components(separatedBy: "</project-control-facts>").count == 2 && SessionFacts.removed(from: facts + "\nHello").trimmingCharacters(in: .whitespacesAndNewlines) == "Hello")
        #expect(SessionFacts.removed(from: "As it is\n") == "As it is\n")
        let blocks = [facts, "Which ones?"].map { RuntimeJSON.object(["type": .string("text"), "text": .string($0)]) }
        let (folder, file) = try transcript([row("u1", nil, #""type":"user","message":{"role":"user","content":\#(RuntimeJSON.array(blocks).compactText)}"#), row("a1", "u1", answer("None", "m1"))])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try ClaudeTranscript.history(of: file).timeline.entries.map(\.content) == [.prompt(TimelinePrompt(text: "Which ones?")), .answer("None")])
        // Codex puts everything that waited into one turn.
        let item = RuntimeJSON.object(["turnId": .string("t"), "completedAtMs": .number(1_000), "item": .object(["type": .string("userMessage"), "id": .string("p"), "content": .array(blocks + blocks)])])
        let turn = try json(#"{"id":"t","status":"completed","completedAt":2}"#)
        #expect(CodexTimelineReader.history(items: [item], turns: [turn], hasEarlier: false).timeline.prompts == ["Which ones?\nWhich ones?"])
    }

    @Test("A command of Codex that only looks at files is named by what it looks at")
    func codexLooks() throws {
        func step(_ actions: String) throws -> TimelineStep {
            try #require(CodexTimelineReader.step(try json(#"{"type":"commandExecution","command":"/bin/zsh -lc 'look here'","status":"completed","exitCode":0,"commandActions":[\#(actions)]}"#)))
        }
        func looks(_ action: String, _ kind: TimelineStep.Kind, _ subject: String) throws -> Bool {
            let step = try step(action)
            return step.kind == kind && step.subject == subject && step.note == "look here"
        }
        #expect(try looks(#"{"type":"read","command":"cat a.md","name":"a.md","path":"/code/atlas/a.md"}"#, .read, "/code/atlas/a.md"))
        #expect(try looks(#"{"type":"read","command":"cat a.md","name":"a.md","path":""}"#, .read, "a.md"))
        #expect(try looks(#"{"type":"search","command":"rg tiles","query":"tiles","path":"/code/atlas/Sources"}"#, .search, "tiles in /code/atlas/Sources"))
        #expect(try looks(#"{"type":"search","command":"rg tiles","query":"tiles","path":null}"#, .search, "tiles"))
        #expect(try looks(#"{"type":"listFiles","command":"ls","path":null}"#, .search, "files"))
        // Whatever else it does keeps the command in its line.
        for actions in ["", #"{"type":"unknown","command":"make"}"#, #"{"type":"search","command":"rg","query":null,"path":null}"#,
                        #"{"type":"read","command":"cat a","name":"a","path":"a"},{"type":"unknown","command":"rm a"}"#] {
            let step = try step(actions)
            #expect(step.kind == .command && step.subject == "look here" && step.note == nil, "\(actions)")
        }
    }

    @Test("A command typed in Codex itself is the owner's, and no turn of its own")
    func codexOwnCommands() throws {
        func item(_ turn: String, _ item: String, _ at: Int) -> String { #"{"turnId":"\#(turn)","completedAtMs":\#(at),"item":\#(item)}"# }
        let items = [
            item("t1", #"{"type":"commandExecution","id":"c1","source":"userShell","command":"/bin/zsh -lc 'git status'","status":"completed","exitCode":0,"durationMs":1500,"aggregatedOutput":"clean\n"}"#, 10_000),
            item("t2", #"{"type":"userMessage","id":"p","clientId":null,"content":[{"type":"text","text":"Go on"}]}"#, 20_000),
            item("t2", #"{"type":"commandExecution","id":"c2","source":"agent","command":"/bin/zsh -lc ls","status":"completed","exitCode":0,"aggregatedOutput":""}"#, 21_000)
        ]
        let turns = [#"{"id":"t1","status":"completed","completedAt":10}"#, #"{"id":"t2","status":"completed","completedAt":22}"#]
        let entries = CodexTimelineReader.history(items: try items.reversed().map(json), turns: try turns.map(json), hasEarlier: false).timeline.entries
        #expect(entries.map(\.id).prefix(3) == ["c1", "p", "c2"] && entries.count == 4)
        guard case let .shell(run)? = entries.first?.content, case .step? = entries.dropFirst(2).first?.content, case .turnEnd? = entries.last?.content else { Issue.record("Not as expected"); return }
        #expect(run.command == "git status" && run.output == "clean" && run.exitCode == 0 && run.seconds == 1.5 && run.sharing == .told)
    }

    @Test("Reading stops at its limit and says that there is more; a link instead of a file is refused")
    func bounds() throws {
        let rows = (0..<400).map { row("u\($0)", $0 == 0 ? nil : "u\($0 - 1)", prompt("Prompt \($0)")) }
        let (folder, file) = try transcript(rows)
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = try ClaudeTranscript.history(of: file, limits: .init(rows: 50, bytes: 1 << 20, chunk: 4_096))
        #expect(part.timeline.hasEarlier && part.timeline.prompts.last == "Prompt 399" && part.timeline.prompts.count < 100)
        let all = try ClaudeTranscript.history(of: file, limits: .init(rows: 1_000, bytes: 1 << 20, chunk: 777))
        #expect(all.timeline.prompts == (0..<400).map { "Prompt \($0)" } && !all.timeline.hasEarlier)
        let link = folder.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: AgentRuntimeError.self) { try ClaudeTranscript.history(of: link) }
        #expect(ClaudeTranscript.file(sessionID: "../../etc/passwd", home: folder) == nil)
    }

    // MARK: Permissions

    @Test("A standing permission says exactly what it covers, and nothing is offered that cannot be put in words")
    func standingLabels() throws {
        func label(_ text: String) throws -> String? { ClaudeRequests.label(try json(text).arrayValue ?? []) }
        #expect(try label(#"[{"type":"setMode","mode":"acceptEdits","destination":"session"}]"#) == "changes to files, in this session")
        #expect(try label(#"[{"type":"addRules","behavior":"allow","destination":"userSettings","rules":[{"toolName":"WebFetch","ruleContent":"domain:example.com"}]}]"#) == "pages on example.com, in all your projects")
        #expect(try label(#"[{"type":"addRules","behavior":"allow","destination":"projectSettings","rules":[{"toolName":"Bash","ruleContent":"npm test"}]},{"type":"addDirectories","directories":["/x"],"destination":"session"}]"#)
            == "the command “npm test” and the folder /x, in this project, for everyone who works on it and in this session")
        #expect(try label(#"[{"type":"setMode","mode":"bypassPermissions","destination":"session"}]"#) == nil)
        #expect(try label(#"[{"type":"somethingNew","destination":"session"}]"#) == nil)
        #expect(try label(#"[{"type":"addRules","behavior":"deny","destination":"session","rules":[{"toolName":"Bash","ruleContent":"npm test"}]}]"#) == nil)
        #expect(try label("[]") == nil)
    }

    @Test("A request outside the folder, or with characters that do not show, says so")
    func warnings() throws {
        let raw = try json(#"{"subtype":"can_use_tool","tool_name":"Write","tool_use_id":"t","default_to_no":true,"input":{"file_path":"/etc/hosts","content":"a\nb\n"},"decision_reason":"\u001b[31mNot in the folder\u001b[0m"}"#)
        guard case let .permission(ask)? = ClaudeRequests.request("1", raw, folder: "/tmp")?.content else { Issue.record("No request"); return }
        #expect(ask.warnings == ["Outside this session's folder: /etc/hosts"] && ask.needsCare && ask.reason == "Not in the folder")
        #expect(ask.changes.first?.counts.added == 2)
        #expect(ask.standing.isEmpty && !ask.hidesCharacters)
        let hidden = try json(#"{"subtype":"can_use_tool","tool_name":"Bash","tool_use_id":"t","input":{"command":"ls \u202e"}}"#)
        guard case let .permission(second)? = ClaudeRequests.request("1", hidden, folder: "/tmp")?.content else { Issue.record("No request"); return }
        #expect(second.hidesCharacters && second.fullRequest.contains("\\u{202E}"))
        #expect(!ask.takesOneKey && !second.takesOneKey)
    }

    @Test("What makes a request wider than usual is said, and where the tool warns nothing lasting is offered")
    func claudeWarnings() throws {
        func ask(_ input: String = #"{"command":"make"}"#, _ more: String = "") throws -> PermissionAsk {
            let rules = #"[{"type":"addRules","behavior":"allow","destination":"session","rules":[{"toolName":"Bash","ruleContent":"make"}]}]"#
            let raw = try json(#"{"subtype":"can_use_tool","tool_name":"Bash","tool_use_id":"t","input":\#(input),"permission_suggestions":\#(rules)\#(more)}"#)
            guard case let .permission(ask)? = ClaudeRequests.request("1", raw, folder: "/tmp")?.content else { throw AgentRuntimeError.protocolFailure("No request") }
            return ask
        }
        let usual = try ask()
        #expect(usual.warnings.isEmpty && usual.standing.map(\.label) == ["the command “make”, in this session"] && usual.takesOneKey)
        #expect(try ask(#"{"command":"make","dangerouslyDisableSandbox":true}"#).warnings == ["Asks to run outside its sandbox."])
        let unchecked = try ask(#"{"command":"make"}"#, #","auto_mode_unchecked":true"#)
        #expect(unchecked.warnings == ["The second model could not check this one, so it is up to you."] && unchecked.standing.isEmpty)
        #expect(try ask(#"{"command":"make"}"#, #","suppress_always_allow_rule":true"#).standing.isEmpty)
        #expect(try !ask(#"{"command":"make"}"#, #","requires_user_interaction":true"#).takesOneKey)
    }

    @Test("Codex says how far a request reaches, and a yes covers only what was asked")
    func codexWarnings() throws {
        func ask(_ method: String, _ values: String, step: TimelineStep? = nil) throws -> PermissionAsk {
            guard case let .permission(ask)? = CodexRequests.request("1", method, try json(values), step: step, folder: "/tmp", asker: nil)?.content else {
                throw AgentRuntimeError.protocolFailure("No request")
            }
            return ask
        }
        let command = "item/commandExecution/requestApproval", outside = "Runs outside the sandbox, with access to your files and the network."
        #expect(try ask(command, #"{"itemId":"1","command":"make","cwd":"/tmp/a"}"#).warnings == [outside])
        #expect(try ask(command, #"{"itemId":"1","command":"make","cwd":"/etc"}"#).warnings == ["Runs in a folder outside this session's: /etc", outside])
        #expect(try ask(command, #"{"itemId":"1","command":"make","cwd":"/tmp","networkApprovalContext":{"host":"example.com","protocol":"https"}}"#).warnings
            == ["Wants to reach example.com (https)."])
        let change = TimelineStep(kind: .edit, tool: "Edit", subject: "/etc/hosts", changes: [FileChange(path: "/etc/hosts", kind: .edited, diff: "+a")])
        #expect(try ask("item/fileChange/requestApproval", #"{"itemId":"1","grantRoot":"/etc"}"#, step: change).warnings
            == ["Outside this session's folder: /etc/hosts", "Asks to write anywhere under /etc from now on."])
        let access = "item/permissions/requestApproval", wish = #"{"itemId":"1","permissions":{"network":{"enabled":true}}}"#, values = try json(wish)
        #expect(try !ask(access, wish).takesOneKey && ask(access, wish).subject == "Use the network")
        let once = try CodexRequests.response(to: access, values, with: .allow), no = try CodexRequests.response(to: access, values, with: .deny(message: ""))
        #expect(once["scope"].stringValue == "turn" && once["permissions"] == values["permissions"] && no["permissions"] == .object([:]))
    }

    @Test("A request that names nothing is marked; what its step knows is used first")
    func unclearRequests() throws {
        func ask(_ method: String, step: TimelineStep?) throws -> PermissionAsk {
            let values = try RuntimeJSON.parse(Data(#"{"itemId":"1","threadId":"t","turnId":"u","startedAtMs":1}"#.utf8))
            guard case let .permission(ask)? = CodexRequests.request("1", method, values, step: step, folder: "/tmp", asker: nil)?.content else {
                throw AgentRuntimeError.protocolFailure("No request")
            }
            return ask
        }
        #expect(try ask("item/fileChange/requestApproval", step: nil).isUnclear && !ask("item/fileChange/requestApproval", step: nil).takesOneKey)
        #expect(try ask("item/commandExecution/requestApproval", step: nil).isUnclear)
        let change = TimelineStep(kind: .edit, tool: "Edit", subject: "a.txt", changes: [FileChange(path: "a.txt", kind: .edited, diff: "+a")])
        #expect(try !ask("item/fileChange/requestApproval", step: change).isUnclear)
        let command = try ask("item/commandExecution/requestApproval", step: TimelineStep(kind: .command, tool: "Shell", subject: "make"))
        #expect(!command.isUnclear && command.subject == "make")
        // A server's tool without details is named by its title.
        #expect(!PermissionAsk(kind: .other, tool: "Tickets: list", subject: "").isUnclear)
    }

    @Test("Servers' questions become fields or a page to open")
    func forms() throws {
        let form = try json(#"{"subtype":"elicitation","mcp_server_name":"shop","message":"Which size?","mode":"form","requested_schema":{"type":"object","required":["size"],"properties":{"size":{"type":"string","enum":["S","M"]},"gift":{"type":"boolean","title":"As a gift"}}}}"#)
        let request = try #require(ClaudeRequests.request("1", form, folder: "/"))
        #expect(request.asker == "shop" && request.content == .form(message: "Which size?", fields: [
            SessionFormField(id: "gift", label: "As a gift", kind: .truth), SessionFormField(id: "size", label: "size", kind: .choice(["S", "M"]), isRequired: true)]))
        #expect(try ClaudeRequests.response(to: form, with: .submit(["size": .string("M")]))["content"]["size"].stringValue == "M")
        #expect(throws: AgentRuntimeError.self) { try ClaudeRequests.response(to: form, with: .startPlan(.edit)) }
        let tool = try json(#"{"threadId":"t","serverName":"shop","mode":"form","message":"Allow shop to run order?","requestedSchema":{"type":"object","properties":{}}}"#)
        guard case let .permission(ask)? = CodexRequests.request("1", "mcpServer/elicitation/request", tool, step: nil, folder: "/", asker: nil)?.content else { Issue.record("No permission"); return }
        #expect(ask.tool == "shop" && ask.subject == "Allow shop to run order?")
    }

    // MARK: Codex

    @Test("Codex's commands lose the shell around them, and new files show as added lines")
    func codexSteps() throws {
        #expect(ShellText.inner(#"/bin/zsh -lc "git commit -m \"It's \$HOME\"""#) == #"git commit -m "It's $HOME""#)
        #expect(ShellText.inner("/bin/zsh -lc 'echo '\\''hi'\\'''") == "echo 'hi'")
        #expect(ShellText.inner("/bin/zsh -lc pwd") == "pwd")
        #expect(ShellText.inner("python3 -c 'print(1)'") == nil)
        #expect(ShellText.inner("/bin/zsh -lc 'open") == nil)
        let step = try #require(CodexTimelineReader.step(try json(#"{"type":"fileChange","id":"1","status":"completed","changes":[{"path":"/a","kind":{"type":"add"},"diff":"x\ny\n"},{"path":"/b","kind":{"type":"update","move_path":"/c"},"diff":"@@ -1,1 +1,1 @@\n-a\n+b\n"}]}"#)))
        #expect(step.changes.map(\.kind) == [.added, .moved] && step.changes[0].counts.added == 2 && step.changes[1].movedTo == "/c")
        #expect(CodexRequests.wishes(try json(#"{"network":{"enabled":true},"fileSystem":{"entries":[{"access":"write","path":{"type":"path","path":"/x"}}]}}"#)) == ["Use the network", "Change /x"])
    }

    @Test("Each level means the same freedom in both tools, and only full access lifts the sandbox")
    func levels() {
        for level in PermissionLevel.allCases {
            #expect(PermissionLevel(claudeMode: level.claudeMode) == level)
            #expect((level.codexAccess.sandbox == "danger-full-access") == (level == .full))
            #expect((level.codexAccess.approval == "never") == (level == .full))
        }
        #expect(PermissionLevel.plan.codexAccess.sandbox == "read-only" && PermissionLevel.ask.codexAccess.sandbox == "read-only")
        #expect(!PermissionLevel.everyday.contains(.full))
    }

    // MARK: Text

    @Test("Changes are read with their line numbers")
    func diffs() {
        let lines = DiffText.lines("--- a\n+++ b\n@@ -3,2 +3,3 @@ func\n same\n-old\n+new\n+more\n\\ No newline at end of file\n")
        #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added, .added])
        #expect(lines.map(\.old) == [nil, 3, 4, nil, nil] && lines.map(\.new) == [nil, 3, nil, 4, 5])
        let change = DiffText.replacing("a\nb\nc\n", with: "a\nx\nc\n")
        #expect(change == "@@ -1,3 +1,3 @@\n a\n-b\n+x\n c\n" && DiffText.counts(change) == (1, 1))
        // A removed line that starts with dashes is not a file header.
        #expect(DiffText.counts("@@ -1,1 +0,0 @@\n--- x\n") == (0, 1))
        #expect(DiffText.whole("", isAdded: true).isEmpty && DiffText.replacing("a", with: "a").isEmpty)
    }

    @Test("Command output loses its colours and shows progress as it last looked")
    func terminalText() {
        #expect(TerminalText.plain("\u{1B}[31mred\u{1B}[0m\r\n10%\r100%\nab\u{8}c") == "red\n100%\nac")
        #expect(TerminalText.plain("\u{1B}]0;title\u{7}x\u{1B}]8;;http://a\u{1B}\\link") == "xlink")
        #expect(TerminalText.plain("open \u{1B}[") == "open ")
    }

    @Test("An answer's Markdown becomes blocks; it cannot load pictures or open anything but web pages")
    func markdown() {
        let blocks = MarkdownBlock.blocks("""
        # Title

        Some **bold** and `code`.

        1. One
           - Inner
        2. Two

        ```swift
        let a = 1
        ```

        | A | B |
        |---|---|
        | 1 | 2 |

        > Quoted

        ![alt](https://example.com/a.png) [ok](https://example.com) [bad](file:///etc/passwd)
        """)
        #expect(blocks.map(\.marker) == [nil, nil, "1.", "•", "2.", nil, nil, nil, nil])
        #expect(blocks.map(\.depth) == [0, 0, 1, 2, 1, 0, 0, 0, 0])
        guard case let .heading(level, title) = blocks[0].content else { Issue.record("No heading"); return }
        #expect(level == 1 && String(title.characters) == "Title")
        #expect(blocks[5].content == .code(language: "swift", "let a = 1"))
        guard case let .table(header, rows) = blocks[6].content else { Issue.record("No table"); return }
        #expect(header.map { String($0.characters) } == ["A", "B"] && rows.map { $0.map { String($0.characters) } } == [["1", "2"]])
        #expect(blocks[7].isQuote)
        guard case let .text(links) = blocks[8].content else { Issue.record("No text"); return }
        #expect(links.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com"])
        #expect(links.runs.allSatisfy { $0.imageURL == nil })
    }

    @Test("What turns the reading order around or hides words is written out; emoji and other scripts stay")
    func readable() {
        #expect(ReadableText.shown("a\u{202E}b") == "a\\u{202E}b")
        #expect(ReadableText.shown("Done\u{E0041}") == "Done\\u{E0041}")
        #expect(ReadableText.shown("H\u{FE01}i\u{FE0F}\u{E0101} a\u{200B}b\u{200D}\u{FEFF}") == "H\\u{FE01}i\\u{FE0F}\\u{E0101} a\\u{200B}b\\u{200D}\\u{FEFF}")
        // Two in a row say nothing about the letter before them.
        #expect(ReadableText.shown("é\u{200B}\u{200C}") == "é\u{200B}\\u{200C}")
        for text in ["👩‍💻 ❤️ é\n\t", "🏳️‍🌈 👍🏽 ❤️‍🔥 1️⃣ ✔︎", "می‌خواهم", "क्‍ष", "שלום", "你好，世界"] { #expect(ReadableText.shown(text) == text, "\(text)") }
    }

    // MARK: Files and folders

    @Test("Changes are listed with their numbers, since the last commit or an earlier one, and new files show their text")
    func workingChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("changes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func git(_ arguments: String...) async throws {
            try await GitTestSupport.run(["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments, in: folder)
        }
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        #expect(try await GitClient.working.workingChanges(in: folder) == nil)
        try await git("init", "-q", "-b", "main")
        try write("a.txt", "one\ntwo\n"); try write("sub/gone.txt", "x\n"); try write(".gitignore", "ignored\n"); try write("ignored", "x")
        #expect(try await GitClient.working.workingChanges(in: folder)?.files.map(\.path) == [".gitignore", "a.txt", "sub/gone.txt"])
        try await git("add", "."); try await git("commit", "-q", "-m", "Start")
        try write("a.txt", "one\n2\n3\n"); try write("sub/new file.txt", "n\n")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("sub/gone.txt"))
        let changes = try #require(try await GitClient.working.workingChanges(in: folder.appendingPathComponent("sub")))
        #expect(changes.branch == "main" && changes.files.map(\.path) == ["a.txt", "sub/gone.txt", "sub/new file.txt"])
        #expect(changes.files.map(\.kind) == [.edited, .deleted, .added] && changes.files.map(\.added) == [2, 0, 1] && changes.files.map(\.removed) == [1, 1, 0])
        #expect(try await GitClient.working.workingDiff(of: changes.files[0], in: changes).counts == (2, 1))
        #expect(DiffText.lines(try await GitClient.working.workingDiff(of: changes.files[2], in: changes).diff).last?.text == "n")
        #expect(Set(await ProjectFiles.list(in: folder)) == [".gitignore", "a.txt", "sub/gone.txt", "sub/new file.txt"])
        // All that came since an earlier commit, whether it is committed or not.
        let start = try await GitTestSupport.run(["rev-parse", "HEAD"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
        try write("long name.txt", (0..<20).map { "line \($0)\n" }.joined()); try await git("add", "."); try await git("commit", "-q", "-m", "More")
        let moved = try await GitTestSupport.run(["rev-parse", "HEAD"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
        try await git("mv", "long name.txt", "sub/moved.txt"); try write("late.txt", "l\n")
        let all = try #require(try await GitClient.working.workingChanges(in: folder, since: start))
        #expect(all.files.map(\.path) == ["a.txt", "late.txt", "sub/gone.txt", "sub/moved.txt", "sub/new file.txt"] && all.files.map(\.added) == [2, 1, 0, 20, 1] && all.since == start)
        #expect(all.files.map(\.kind) == [.edited, .added, .deleted, .added, .added] && all.files.map(\.isUntracked) == [false, true, false, false, false])
        #expect(try await GitClient.working.workingDiff(of: all.files[0], in: all).counts == (2, 1))
        let last = try #require(try await GitClient.working.workingChanges(in: folder, since: moved))
        #expect(last.files.map(\.path) == ["late.txt", "sub/moved.txt"] && last.files.last?.kind == .moved && last.files.last?.movedFrom == "long name.txt")
        // Only a commit's own number counts.
        #expect(try await GitClient.working.workingChanges(in: folder, since: "--output=x")?.since == nil)
    }

    @Test("Naming a file finds the likeliest first")
    func fileNames() {
        let files = ["Sources/App/TasksView.swift", "Tests/TaskTests.swift", "task.md", "docs/a/task/readme.md", "Sources/Other.swift"]
        #expect(ProjectFiles.matching("task", in: files).prefix(2) == ["task.md", "Tests/TaskTests.swift"])
        #expect(ProjectFiles.matching("tvs", in: files) == ["Sources/App/TasksView.swift"])
        #expect(ProjectFiles.matching("zzz", in: files).isEmpty && ProjectFiles.matching("", in: files).first == "task.md")
    }

    @Test("Trust covers a folder and what is in it, but the home folder never covers everything")
    func trust() throws {
        #expect(FolderTrust.covers(["/work/app"], folder: "/work/app/sub", home: "/Users/me"))
        #expect(!FolderTrust.covers(["/work/app"], folder: "/work/application", home: "/Users/me"))
        #expect(!FolderTrust.covers(["/Users/me", "/", "/Users"], folder: "/Users/me/downloads/x", home: "/Users/me"))
        #expect(FolderTrust.covers(["/Users/me"], folder: "/Users/me", home: "/Users/me"))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("trust-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(FolderTrust.claudeFolders(home: home, environment: [:]).isEmpty)
        try Data(#"{"projects":{"/yes":{"hasTrustDialogAccepted":true},"/no":{"hasTrustDialogAccepted":false},"/unset":{}}}"#.utf8).write(to: home.appendingPathComponent(".claude.json"))
        #expect(FolderTrust.claudeFolders(home: home, environment: [:]) == ["/yes"])
        #expect(FolderTrust.claudeFolders(home: URL(fileURLWithPath: "/nowhere"), environment: ["CLAUDE_CONFIG_DIR": home.path]) == ["/yes"])
    }

    @Test("Only the search path is taken from the login shell")
    func searchPath() async {
        #expect(LoginShell.path(from: "Welcome!\nproject-control-path=/opt/homebrew/bin:relative:/usr/bin\n") == "/opt/homebrew/bin:/usr/bin")
        #expect(LoginShell.path(from: "Welcome!") == nil)
        #expect(LoginShell.joined("/a:/usr/bin", "/usr/bin:/b") == "/a:/usr/bin:/b:/opt/homebrew/bin:/usr/local/bin:/bin:/usr/sbin:/sbin")
        #expect(await LoginShell.searchPath(shell: "/bin/sh", environment: ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"])?.contains("/usr/bin") == true)
    }

    @Test("A timeline replaces, adds, removes, and settles")
    func timeline() {
        var timeline = SessionTimeline()
        timeline.apply(.entry(TimelineEntry(id: "a", content: .answer("x"), isStreaming: true)))
        timeline.apply(.text(id: "a", "y")); timeline.apply(.text(id: "missing", "z"))
        timeline.apply(.entry(TimelineEntry(id: "s", content: .step(TimelineStep(kind: .command, tool: "Bash", subject: "ls")))))
        timeline.apply(.entry(TimelineEntry(id: "p", content: .prompt(TimelinePrompt(text: "hi")))))
        timeline.apply(.remove(id: "a"))
        #expect(timeline.entries.map(\.id) == ["s", "p"] && timeline["p"]?.content == .prompt(TimelinePrompt(text: "hi")))
        // What goes back to the owner leaves it with the same message.
        for back in [SessionUpdate.returned, SessionUpdate.signedOut] {
            timeline.apply(.entry(TimelineEntry(id: "b", content: .prompt(TimelinePrompt(text: "back")))))
            #expect(!timeline.apply(back([SessionPrompt(id: "b", text: "back"), SessionPrompt(id: "missing", text: "")])) && timeline.entries.map(\.id) == ["s", "p"])
        }
        timeline.settle()
        guard case let .step(step)? = timeline["s"]?.content else { Issue.record("No step"); return }
        #expect(step.status == .stopped)
        timeline.prepend([TimelineEntry(id: "z", content: .answer("old")), TimelineEntry(id: "s", content: .answer("known"))], hasEarlier: true)
        #expect(timeline.entries.map(\.id) == ["z", "s", "p"] && timeline.hasEarlier)
        // What was read again may go on up to now, with other names for what is
        // here already. Only what stands before that is new.
        timeline.prepend(["y", "z", "s-stored", "p-stored"].map { TimelineEntry(id: $0, content: .answer($0)) }, hasEarlier: false)
        #expect(timeline.entries.map(\.id) == ["y", "z", "s", "p"] && !timeline.hasEarlier)
    }

    @Test("A prompt stands where the tool read it, and what the owner ran after it stays behind it")
    func reading() {
        var timeline = SessionTimeline()
        func add(_ id: String, _ content: TimelineEntry.Content = .answer("x")) { timeline.apply(.entry(TimelineEntry(id: id, date: Date(timeIntervalSince1970: 100), content: content))) }
        func write(_ ids: String..., as delivery: TimelinePrompt.Delivery = .waiting) { for id in ids { add(id, .prompt(TimelinePrompt(text: id, delivery: delivery))) } }
        func read(_ id: String, before first: String? = nil) {
            timeline.apply(.read(TimelinePrompt(text: id, delivery: .waiting), id: id, at: Date(timeIntervalSince1970: 200), before: first))
            #expect(timeline[id]?.content == .prompt(TimelinePrompt(text: id)))
        }
        var order: [String] { timeline.entries.map(\.id) }
        // Nothing was done meanwhile, so it stays.
        write("one"); add("ran", .shell(ShellRun(command: "ls"))); write("two"); write("lost", as: .failed("No"))
        read("one")
        #expect(order == ["one", "ran", "two", "lost"] && timeline["one"]?.date == Date(timeIntervalSince1970: 100))
        // The tool said something before it read the next one.
        add("said"); read("two")
        #expect(order == ["one", "ran", "lost", "said", "two"] && timeline["two"]?.date == Date(timeIntervalSince1970: 200))
        // The tool does not read them in the order they were written.
        write("later"); write("now", as: .sending)
        read("now"); read("later")
        #expect(order.suffix(3) == ["two", "now", "later"])
        // What came of one is there already, whether it was written before that or after.
        write("/first"); add("end"); add("shown"); read("/first", before: "shown")
        #expect(order.suffix(4) == ["later", "end", "/first", "shown"] && timeline["/first"]?.date == Date(timeIntervalSince1970: 100))
        add("end 2"); write("/second"); add("shown 2"); read("/second", before: "shown 2")
        add("end 3"); add("shown 3"); write("/third"); read("/third", before: "shown 3")
        #expect(order.suffix(6) == ["end 2", "/second", "shown 2", "end 3", "/third", "shown 3"])
        // One that nobody knew here, and an entry that is not there any more.
        read("other"); read("late", before: "gone")
        #expect(order.suffix(3) == ["shown 3", "other", "late"] && order.allSatisfy { timeline[$0]?.id == $0 })
    }

    @Test("Claude Code echoes a command of its own after the answer, and it stands before that")
    func ownCommandEcho() throws {
        var reader = ClaudeTimelineReader(), timeline = SessionTimeline()
        func read(_ text: String) throws { for update in reader.read(try json(text)) { timeline.apply(update) } }
        func write(_ id: String, _ text: String) {
            let prompt = TimelinePrompt(text: text, delivery: .waiting)
            reader.outgoing[id] = prompt; timeline.apply(.entry(TimelineEntry(id: id, content: .prompt(prompt))))
        }
        func echo(_ id: String) throws { try read(#"{"type":"user","isReplay":true,"uuid":"\#(id)","message":{"content":[]}}"#) }
        func say(_ text: String) throws { try read(#"{"type":"assistant","uuid":"\#(text)","message":{"id":"\#(text)","content":[{"type":"text","text":"\#(text)"}]}}"#) }
        func notice(_ text: String) throws { try read(#"{"type":"system","subtype":"informational","level":"warning","uuid":"\#(text)","content":"\#(text)"}"#) }
        func end(_ ids: String...) throws { try read(#"{"type":"result","subtype":"success","uuid":"end \#(ids[0])","user_message_uuids":["\#(ids.joined(separator: #"",""#))"]}"#) }
        var shown: [String] {
            timeline.entries.map { entry in
                switch entry.content { case let .prompt(prompt): prompt.text; case let .answer(text): text; case let .notice(notice): notice.text; case .turnEnd: "end"; default: "?" }
            }
        }
        write("a", "hello")
        try read(#"{"type":"system","subtype":"init"}"#); try echo("a"); try say("one")
        write("b", "/context"); write("c", "and then"); write("d", "/cost"); write("e", "/usr/lib is empty")
        try say("two"); try echo("c"); try say("three"); try end("a", "c")
        // What comes between two turns is of neither.
        try notice("between")
        try read(#"{"type":"system","subtype":"init"}"#); try say("half full"); try echo("b"); try end("b")
        // One that is never echoed is named at the end of its turn.
        try read(#"{"type":"system","subtype":"init"}"#); try say("nothing"); try end("d")
        // What only looks like a command is echoed first.
        try read(#"{"type":"system","subtype":"init"}"#); try echo("e"); try say("so it is"); try end("e")
        #expect(shown == ["hello", "one", "two", "and then", "three", "end", "between", "/context", "half full", "end", "/cost", "nothing", "end", "/usr/lib is empty", "so it is", "end"])
        #expect(reader.outgoing.isEmpty)
    }

    @Test("What only this app knows stands where its time belongs")
    func placing() {
        func entry(_ id: String, _ second: Double?) -> TimelineEntry { TimelineEntry(id: id, date: second.map(Date.init(timeIntervalSince1970:)), content: .answer(id)) }
        var timeline = SessionTimeline([entry("a", 10), entry("b", nil), entry("c", 30)], hasEarlier: false)
        for new in [entry("early", 5), entry("between", 20), entry("late", 40)] { timeline.place(new) }
        #expect(timeline.entries.map(\.id) == ["early", "a", "b", "between", "c", "late"])
        timeline.place(TimelineEntry(id: "between", date: Date(timeIntervalSince1970: 99), content: .answer("changed")))
        #expect(timeline.entries.map(\.id) == ["early", "a", "b", "between", "c", "late"] && timeline["between"]?.content == .answer("changed"))
        timeline.apply(.remove(id: "a"))
        #expect(timeline["late"]?.content == .answer("late") && timeline.entries.count == 5)
        // What is still on its way stays behind the others, in its own order.
        timeline.putLast(["between", "early", "unknown"])
        #expect(timeline.entries.map(\.id) == ["b", "c", "late", "early", "between"] && timeline["early"]?.content == .answer("early"))
        let same = timeline; timeline.putLast([]); timeline.putLast(["between", "early"])
        #expect(timeline == same)
        // A command that the owner ran after a prompt goes with it, and one before it stays.
        timeline = SessionTimeline()
        func add(_ id: String, _ content: TimelineEntry.Content = .answer("x")) { timeline.apply(.entry(TimelineEntry(id: id, content: content))) }
        let run = TimelineEntry.Content.shell(ShellRun(command: "ls")), prompt = TimelineEntry.Content.prompt(TimelinePrompt(text: "hello", delivery: .sending))
        add("a", run); add("one", prompt); add("b", run); add("two", prompt); add("said")
        timeline.putLast(["one", "two"])
        #expect(timeline.entries.map(\.id) == ["a", "said", "one", "b", "two"])
    }
}
