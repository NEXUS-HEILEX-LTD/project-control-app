import Foundation
import Testing
@testable import ProjectControlCore

/// The session lists of both tools: what their answers mean, how closed
/// sessions are found, and what happens when one tool fails.
@Suite("Session lists from Codex and Claude Code")
struct AgentSessionListingTests {
    static let sessionA = "0a000000-0000-4000-8000-00000000000a"
    static let sessionB = "0b000000-0000-4000-8000-00000000000b"
    static let sessionC = "0c000000-0000-4000-8000-00000000000c"

    private func json(_ text: String) throws -> RuntimeJSON { try JSONDecoder().decode(RuntimeJSON.self, from: Data(text.utf8)) }

    // MARK: Claude Code

    @Test("Claude Code's live states mean working, waiting for you, or finished")
    func claudeStates() throws {
        let cases: [(String, AgentSessionActivity, String?, Bool)] = [
            (#""kind":"interactive","pid":12,"status":"busy""#, .working, nil, true),
            (#""kind":"interactive","pid":12,"status":"idle""#, .finished, nil, true),
            (#""kind":"interactive","pid":12,"status":"waiting","waitingFor":"permission prompt""#, .needsAnswer, "Asks for permission", true),
            (#""kind":"interactive","pid":12,"status":"waiting","waitingFor":"input needed""#, .needsAnswer, "Asks you a question", true),
            (#""kind":"interactive","pid":12,"status":"waiting","waitingFor":"something new""#, .needsAnswer, "Waits for you", true),
            // `state` describes a background session and is the more exact one.
            (#""kind":"background","pid":12,"status":"idle","state":"working""#, .working, nil, true),
            (#""kind":"background","pid":12,"status":"waiting","state":"blocked","waitingFor":"dialog open""#, .needsAnswer, "Has a dialog open", true),
            (#""kind":"background","state":"done""#, .finished, nil, false),
            (#""kind":"background","state":"failed""#, .failed, nil, false),
            (#""kind":"background","state":"stopped""#, .past, nil, false),
            (#""kind":"interactive","pid":12"#, .past, nil, false),
        ]
        for (fields, activity, waiting, open) in cases {
            let row = #"[{"sessionId":"\#(Self.sessionA)","cwd":"/work/atlas","name":"Cache tiles","startedAt":1795000000000,\#(fields)}]"#
            let record = try #require(try ClaudeSessionListing.records(from: Data(row.utf8)).first, "\(fields)")
            #expect(record.activity == activity, "\(fields)")
            #expect(record.waitingFor == waiting, "\(fields)")
            #expect(record.isOpen == open, "\(fields)")
            #expect(record.title == "Cache tiles")
            #expect(record.startedAt == Date(timeIntervalSince1970: 1_795_000_000))
        }
    }

    @Test("A row without a usable ID or folder is left out, and other output is an error")
    func claudeMalformed() throws {
        let rows = """
            [{"sessionId":"not-a-uuid","cwd":"/work","status":"busy"},
             {"sessionId":"\(Self.sessionA)","cwd":"relative","status":"busy"},
             {"sessionId":"\(Self.sessionB)","status":"busy"},
             "text",
             {"sessionId":"\(Self.sessionC)","cwd":"/work/atlas","status":"busy","name":"  \\n "}]
            """
        let records = try ClaudeSessionListing.records(from: Data(rows.utf8))
        #expect(records.map(\.nativeID) == [Self.sessionC])
        #expect(records.first?.title == "Untitled session")
        #expect(throws: AgentRuntimeError.self) { try ClaudeSessionListing.records(from: Data("No sessions".utf8)) }
        #expect(throws: AgentRuntimeError.self) { try ClaudeSessionListing.records(from: Data(#"{"sessions":[]}"#.utf8)) }
    }

    @Test("A session that is listed both as a finished background job and as open counts once, as open")
    func claudeDuplicate() throws {
        let done = #"{"sessionId":"\#(Self.sessionA)","cwd":"/work/atlas","kind":"background","state":"done","name":"Cache tiles"}"#
        let open = #"{"sessionId":"\#(Self.sessionA)","cwd":"/work/atlas","kind":"interactive","pid":12,"status":"busy","name":"Cache tiles"}"#
        let other = #"{"sessionId":"\#(Self.sessionB)","cwd":"/work/atlas","kind":"interactive","pid":13,"status":"idle"}"#
        for rows in [[done, open, other], [open, done, other]] {
            let records = try ClaudeSessionListing.records(from: Data("[\(rows.joined(separator: ","))]".utf8))
            #expect(records.map(\.nativeID) == [Self.sessionA, Self.sessionB])
            #expect(records[0].activity == .working && records[0].isOpen)
        }
    }

    @Test("Titles show one safe line, whatever the first prompt held")
    func titles() {
        #expect(AgentSessionRecord.displayTitle("\n  Fix the export  \nand more", fallback: "x") == "Fix the export")
        #expect(AgentSessionRecord.displayTitle("safe\u{202E}evil", fallback: "x") == "safe\\u{202E}evil")
        #expect(AgentSessionRecord.displayTitle(String(repeating: "a", count: 5_000), fallback: "x").count == 160)
        #expect(AgentSessionRecord.displayTitle(nil, fallback: "atlas") == "atlas")
    }

    @Test("Closed sessions come from transcript metadata: given names win, and the starting folder counts")
    func transcriptIndex() throws {
        try withTemporaryDirectory { home in
            let projects = home.appendingPathComponent("projects")
            let folder = projects.appendingPathComponent("-work-atlas")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("\(Self.sessionA)/subagents"), withIntermediateDirectories: true)
            func write(_ name: String, _ lines: [String]) throws {
                try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent(name))
            }
            let filler = (0..<4_000).map { #"{"type":"assistant","timestamp":"2026-12-01T09:00:00.000Z","cwd":"/work/atlas/tools","n":\#($0),"pad":"\#(String(repeating: "x", count: 100))"}"# }
            try write("\(Self.sessionA).jsonl",
                [#"{"type":"user","cwd":"/work/atlas","gitBranch":"main","timestamp":"2026-12-01T08:00:00.000Z","secret":"PRIVATE-PROMPT"}"#] + filler
                    + [#"{"type":"custom-title","customTitle":"My own name"}"#, #"{"type":"ai-title","aiTitle":"Generated"}"#,
                       #"{"type":"assistant","cwd":"/work/atlas/tools","gitBranch":"feature","timestamp":"2026-12-01T10:00:00.000Z"}"#])
            try write("\(Self.sessionB).jsonl", [#"{"cwd":"/work/atlas","gitBranch":"HEAD"}"#, #"{"type":"ai-title","aiTitle":"Old"}"#, #"{"type":"ai-title","aiTitle":"Newest generated"}"#, "{broken"])
            try write("\(Self.sessionC).jsonl", [#"{"type":"user","text":"no folder anywhere"}"#])
            // Never a session: another name, a deeper subagent file, and a link.
            try write("notes.jsonl", [#"{"cwd":"/work"}"#])
            try Data(#"{"cwd":"/work"}"#.utf8).write(to: folder.appendingPathComponent("\(Self.sessionA)/subagents/\(UUID().uuidString).jsonl"))
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("\(UUID().uuidString).jsonl"),
                withDestinationURL: folder.appendingPathComponent("\(Self.sessionB).jsonl"))

            let index = ClaudeTranscriptIndex(home: home)
            let result = index.entries(since: .distantPast)
            let byID = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.sessionID, $0) })
            #expect(Set(byID.keys) == [Self.sessionA, Self.sessionB])
            #expect(result.unreadable == 1)
            let first = try #require(byID[Self.sessionA])
            #expect(first.title == "My own name")
            #expect(first.folder == "/work/atlas")
            #expect(first.branch == "feature")
            #expect(first.lastActivityAt == ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z"))
            let second = try #require(byID[Self.sessionB])
            #expect(second.title == "Newest generated")
            #expect(second.branch == nil)
            #expect(!"\(result)".contains("PRIVATE-PROMPT"))
            // Unchanged files answer the same; old files are left out.
            #expect(index.entries(since: .distantPast) == result)
            #expect(index.entries(since: Date().addingTimeInterval(3_600)).entries.isEmpty)
            #expect(ClaudeTranscriptIndex(home: home.appendingPathComponent("missing")).entries(since: .distantPast).entries.isEmpty)
        }
    }

    @Test("Open sessions keep their live state and gain the time and branch from the transcript")
    func claudeMerge() {
        let live = AgentSessionRecord(provider: .claude, nativeID: Self.sessionA, title: "atlas", folder: "/work/atlas", activity: .working, processID: 5, isOpen: true)
        let at = Date(timeIntervalSince1970: 1_000)
        let merged = ClaudeSessionListing.merged(live: [live], index: [
            .init(sessionID: Self.sessionA, title: "Cache tiles", folder: "/work/atlas", branch: "main", lastActivityAt: at),
            .init(sessionID: Self.sessionB, title: nil, folder: "/work/harbor", branch: nil, lastActivityAt: at),
        ])
        #expect(merged.count == 2)
        #expect(merged[0].activity == .working && merged[0].title == "Cache tiles" && merged[0].branch == "main" && merged[0].lastActivityAt == at)
        #expect(merged[1].activity == .past && merged[1].title == "Untitled session" && !merged[1].isOpen)
    }

    // MARK: Codex

    private func thread(_ id: String, _ fields: String) -> String {
        #"{"id":"\#(id)","cwd":"/work/atlas","name":"Review limits","preview":"first prompt","createdAt":1000,"updatedAt":2000,"recencyAt":3000,\#(fields)}"#
    }

    @Test("Codex threads carry their state, folder, branch, and remote")
    func codexThreads() throws {
        let page = try json("""
            {"data":[\(thread("thread-0001", #""status":{"type":"active","activeFlags":[]},"gitInfo":{"branch":"main","originUrl":"git@example.com:team/atlas.git","sha":"1"}"#)),
                     \(thread("thread-0002", #""status":{"type":"active","activeFlags":["waitingOnApproval"]}"#)),
                     \(thread("thread-0003", #""status":{"type":"active","activeFlags":["waitingOnUserInput"]}"#)),
                     \(thread("thread-0004", #""status":{"type":"notLoaded"}"#)),
                     \(thread("thread-0005", #""status":{"type":"notLoaded"}"#)),
                     \(thread("thread-0006", #""status":{"type":"systemError"}"#)),
                     \(thread("thread-0007", #""status":{"type":"idle"},"parentThreadId":"thread-0001""#)),
                     \(thread("thread-0008", #""status":{"type":"idle"},"ephemeral":true"#)),
                     \(thread("bad id; rm", #""status":{"type":"idle"}"#))],
             "readStates":{"thread-0004":{"firstUnread":{"type":"turn","turnId":"t"},"revision":"1"},"thread-0005":{"firstUnread":null,"revision":"1"}}}
            """)
        let records = CodexSessionListing.records(fromPage: page)
        #expect(records.map(\.nativeID) == (1...6).map { "thread-000\($0)" })
        #expect(records.map(\.activity) == [.working, .needsAnswer, .needsAnswer, .finished, .past, .failed])
        #expect(records[1].waitingFor == "Asks for permission")
        #expect(records[2].waitingFor == "Asks you a question")
        #expect(records[0].title == "Review limits")
        #expect(records[0].branch == "main" && records[0].originURL == "git@example.com:team/atlas.git")
        #expect(records[0].lastActivityAt == Date(timeIntervalSince1970: 3_000))
        #expect(records[3].hasNativeReadState && records[4].hasNativeReadState && !records[0].hasNativeReadState)
    }

    @Test("The last turn says whether a thread run by the Codex app is still going")
    func codexLastTurn() {
        let now = Date(timeIntervalSince1970: 100_000)
        func record(_ activity: AgentSessionActivity, minutesAgo: Double, tracked: Bool) -> AgentSessionRecord {
            AgentSessionRecord(provider: .codex, nativeID: "thread-0001", title: "x", folder: "/work", activity: activity,
                lastActivityAt: now.addingTimeInterval(-minutesAgo * 60), hasNativeReadState: tracked)
        }
        func result(_ status: String, _ record: AgentSessionRecord) -> AgentSessionActivity {
            CodexSessionListing.applying(.init(status: status), to: record, now: now).activity
        }
        #expect(result("inProgress", record(.past, minutesAgo: 1, tracked: true)) == .working)
        // A turn that has been silent for long is not presented as running.
        #expect(result("inProgress", record(.past, minutesAgo: 60, tracked: true)) == .past)
        #expect(result("failed", record(.finished, minutesAgo: 1, tracked: true)) == .failed)
        // Codex says the owner has read it: nothing new.
        #expect(result("failed", record(.past, minutesAgo: 1, tracked: true)) == .past)
        #expect(result("completed", record(.past, minutesAgo: 1, tracked: true)) == .past)
        // Without a read state from Codex, the result is left to Project Control to compare.
        #expect(result("completed", record(.past, minutesAgo: 1, tracked: false)) == .finished)
        #expect(result("completed", record(.needsAnswer, minutesAgo: 1, tracked: false)) == .needsAnswer)
    }

    @Test("Plan limits read the windows Codex reports and ignore anything else")
    func codexLimits() throws {
        let limits = CodexSessionListing.limits(try json(#"{"rateLimits":{"primary":{"usedPercent":38.4,"windowDurationMins":300,"resetsAt":1800294746},"secondary":{"usedPercent":140},"credits":null}}"#))
        #expect(limits == [AgentPlanLimit(usedPercent: 38.4, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_800_294_746)), AgentPlanLimit(usedPercent: 100)])
        #expect(CodexSessionListing.limits(try json(#"{"rateLimits":{"primary":null}}"#)).isEmpty)
    }

    // MARK: Both tools together

    /// A stand-in for both command-line tools. It answers the listing calls
    /// and fails the moment anything else is asked of it.
    private func engines(in directory: URL) throws -> (codex: URL, claude: URL, control: URL) {
        let control = directory.appendingPathComponent("control", isDirectory: true)
        try FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try Data(("#!/usr/bin/python3\nimport json,os,sys\ncontrol=\(String(reflecting: control.path))\ndef on(name): return os.path.exists(os.path.join(control,name))\n" + body).utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let claude = try script("claude", """
            if sys.argv[1:]!=['agents','--json','--all']: open(os.path.join(control,'unexpected'),'a').write(repr(sys.argv)); sys.exit(9)
            if on('claude-fails'): sys.exit(3)
            print(json.dumps([{'sessionId':'\(Self.sessionA)','cwd':'/work/atlas','kind':'interactive','pid':1,'status':'busy','name':'Cache tiles','startedAt':1000}],indent=1))
            """)
        let codex = try script("codex", """
            if sys.argv[1:]==['app-server','proxy']: sys.exit(1)
            if sys.argv[1:]!=['app-server','--listen','stdio://']: open(os.path.join(control,'unexpected'),'a').write(repr(sys.argv)); sys.exit(9)
            for line in sys.stdin:
             m=json.loads(line); method=m.get('method'); p=m.get('params',{})
             if 'id' not in m: continue
             r={}
             if method=='thread/list':
              assert p['useStateDbOnly'] is True and 'cwd' not in p
              if on('codex-fails'): print(json.dumps({'id':m['id'],'error':{'code':-1,'message':'index unavailable'}}),flush=True); continue
              first=p.get('cursor') is None
              r={'data':[{'id':'thread-0001' if first else 'thread-0002','cwd':'/work/harbor','name':'One' if first else 'Two','updatedAt':10,'recencyAt':10,'status':{'type':'notLoaded'}}],
                 'nextCursor':'next' if first else None,'readStates':{'thread-0002':{'firstUnread':{'type':'threadStart'},'revision':'1'}}}
             elif method=='thread/turns/list': r={'data':[{'id':'t','status':'failed','completedAt':11}]}
             elif method=='account/rateLimits/read': r={'rateLimits':{'primary':{'usedPercent':7}}}
             elif method!='initialize': open(os.path.join(control,'unexpected'),'a').write(method)
             print(json.dumps({'id':m['id'],'result':r}),flush=True)
            """)
        return (codex, claude, control)
    }

    @Test("Both lists arrive together; a failing tool keeps its last list, stops claiming to run, and never hides the other")
    func listerSurvivesOneTool() async throws {
        try await withTemporaryDirectoryAsync { directory in
            let engines = try engines(in: directory)
            let environment = ["PATH": "/usr/bin:/bin"]
            let configuration = AgentSessionLister.Configuration(
                codex: AgentRuntimeConfiguration(provider: .codex, executablePath: engines.codex.path, environment: environment),
                claude: AgentRuntimeConfiguration(provider: .claude, executablePath: engines.claude.path, environment: environment),
                claudeHome: directory.appendingPathComponent("home"))
            let lister = AgentSessionLister()
            let start = Date()
            let first = await lister.refresh(configuration, now: start)
            #expect(first.sources[.codex]?.status == .ok)
            #expect(first.sources[.claude]?.status == .ok)
            func activity(_ catalog: AgentSessionCatalog, _ id: String) -> AgentSessionActivity? { catalog.sessions.first { $0.nativeID == id }?.activity }
            #expect(Set(first.sessions.map(\.nativeID)) == ["thread-0001", "thread-0002", Self.sessionA])
            #expect(activity(first, "thread-0001") == .past)
            #expect(activity(first, "thread-0002") == .failed)
            #expect(activity(first, Self.sessionA) == .working)
            #expect(first.codexLimits == [AgentPlanLimit(usedPercent: 7)])

            try Data().write(to: engines.control.appendingPathComponent("claude-fails"))
            let second = await lister.refresh(configuration, now: start.addingTimeInterval(10))
            guard case .failed = second.sources[.claude]?.status else { Issue.record("Expected a failed state"); return }
            #expect(activity(second, Self.sessionA) == .past)
            #expect(second.sessions.first { $0.nativeID == Self.sessionA }?.processID == nil)
            #expect(second.sources[.codex]?.status == .ok)

            // It is asked again only after a pause, and then recovers.
            try FileManager.default.removeItem(at: engines.control.appendingPathComponent("claude-fails"))
            let third = await lister.refresh(configuration, now: start.addingTimeInterval(20))
            #expect(third.sources[.claude] == second.sources[.claude])
            // The owner's own request does not wait for that pause.
            let asked = await lister.refresh(configuration, now: start.addingTimeInterval(21), askingAgain: true)
            #expect(activity(asked, Self.sessionA) == .working)
            let fourth = await lister.refresh(configuration, now: start.addingTimeInterval(90))
            #expect(activity(fourth, Self.sessionA) == .working)

            try Data().write(to: engines.control.appendingPathComponent("codex-fails"))
            let fifth = await lister.refresh(configuration, now: start.addingTimeInterval(100))
            #expect(fifth.sources[.codex]?.status == .failed("index unavailable"))
            #expect(fifth.sessions.count { $0.provider == .codex } == 2)
            #expect(activity(fifth, Self.sessionA) == .working)

            await lister.stop()
            #expect(!FileManager.default.fileExists(atPath: engines.control.appendingPathComponent("unexpected").path),
                "Only listing calls may reach the tools")
        }
    }

    @Test("Turning the list off while the tools answer forgets the answer, and a closed runtime starts nothing")
    func stopWhileAsking() async throws {
        try await withTemporaryDirectoryAsync { directory in
            let engines = try engines(in: directory), environment = ["PATH": "/usr/bin:/bin"]
            let codex = AgentRuntimeConfiguration(provider: .codex, executablePath: engines.codex.path, environment: environment)
            let configuration = AgentSessionLister.Configuration(codex: codex,
                claude: AgentRuntimeConfiguration(provider: .claude, executablePath: engines.claude.path, environment: environment),
                claudeHome: directory.appendingPathComponent("home"))
            for pause in [0, 5, 40, 120] {
                let lister = AgentSessionLister(), ticket = lister.ticket
                async let answer = lister.refresh(configuration, ticket: ticket)
                try await Task.sleep(for: .milliseconds(pause))
                await lister.stop()
                _ = await answer
                // Whatever arrived after the stop was dropped.
                #expect(await lister.listed.sessions.isEmpty, "\(pause) ms")
                #expect(await lister.listed.sources.isEmpty, "\(pause) ms")
                #expect(await !lister.hasService, "\(pause) ms")
            }
            // A refresh decided on before the stop, but overtaken by it, asks
            // nothing. One decided on afterwards works again.
            let lister = AgentSessionLister(), early = lister.ticket
            await lister.stop()
            #expect(await lister.refresh(configuration, ticket: early).sources.isEmpty)
            #expect(await !lister.hasService)
            #expect(await lister.refresh(configuration, ticket: lister.ticket).sources.count == 2)
            #expect(await lister.hasService)
            await lister.stop()
            let runtime = NativeAgentRuntime(configuration: codex)
            await runtime.shutdown()
            await #expect(throws: AgentRuntimeError.self) { _ = try await runtime.codexThreads() }
            #expect(await runtime.process == nil)
        }
    }

    @Test("A background session keeps the ID that opens it, if it is a plain one")
    func claudeBackgroundID() throws {
        for (id, expected) in [("0a00beef", "0a00beef"), ("0a00'; id", nil), ("-rf0", nil), ("", nil)] as [(String, String?)] {
            let row = "[{\"sessionId\":\"\(Self.sessionA)\",\"cwd\":\"/work\",\"kind\":\"background\",\"state\":\"done\",\"id\":\"\(id)\"}]"
            #expect(try ClaudeSessionListing.records(from: Data(row.utf8)).first?.backgroundID == expected, "\(id)")
        }
        let interactive = "[{\"sessionId\":\"\(Self.sessionA)\",\"cwd\":\"/work\",\"kind\":\"interactive\",\"pid\":3,\"status\":\"idle\",\"id\":\"0a00beef\"}]"
        #expect(try ClaudeSessionListing.records(from: Data(interactive.utf8)).first?.backgroundID == nil)
    }

    @Test("A tool that is not installed is reported, not treated as having no sessions")
    func listerWithoutTools() async {
        let lister = AgentSessionLister()
        let catalog = await lister.refresh(.init(codex: nil,
            claude: AgentRuntimeConfiguration(provider: .claude, executablePath: "/nonexistent/claude", environment: [:]),
            claudeHome: URL(fileURLWithPath: "/nonexistent")))
        #expect(catalog.sessions.isEmpty)
        #expect(catalog.sources[.codex]?.status == .notInstalled)
        #expect(catalog.sources[.claude]?.status == .notInstalled)
        await lister.stop()
    }

    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pc-sessions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url.resolvingSymlinksInPath())
    }

    private func withTemporaryDirectoryAsync(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pc-sessions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(url.resolvingSymlinksInPath())
    }
}
