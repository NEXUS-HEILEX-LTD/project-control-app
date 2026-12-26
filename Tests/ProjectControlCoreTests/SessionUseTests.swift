import Foundation
import Testing
@testable import ProjectControlCore

@Suite("What a session has used")
struct SessionUseTests {
    private func json(_ text: String) throws -> RuntimeJSON { try RuntimeJSON.parse(Data(text.utf8)) }
    private func reports(_ updates: [SessionUpdate]) -> [SessionUseReport] { updates.compactMap { if case let .used(report) = $0 { report } else { nil } } }

    @Test("Both tools' numbers are read, with those of the agents that a session started")
    func reading() throws {
        var claude = ClaudeTimelineReader()
        let told = reports(claude.read(try json(#"{"type":"result","subtype":"success","result":"","usage":{"input_tokens":10,"cache_creation_input_tokens":5,"cache_read_input_tokens":100,"output_tokens":7},"modelUsage":{"big":{"inputTokens":10,"cacheCreationInputTokens":5,"cacheReadInputTokens":100,"outputTokens":7,"contextWindow":200000},"small":{"inputTokens":30,"outputTokens":3}}}"#)))
        #expect(told == [SessionUseReport(soFar: SessionUse(total: 155, cached: 100, written: 10), last: SessionUse(total: 122, cached: 100, written: 7))])
        // An answer without numbers says nothing, and no number breaks the sum.
        #expect(reports(claude.read(try json(#"{"type":"result","subtype":"success","result":""}"#))).isEmpty)
        let wrong = try json(#"{"input_tokens":-5,"output_tokens":1e300}"#), huge = try json(#"{"input_tokens":9e18,"cache_read_input_tokens":9e18,"output_tokens":9e18}"#)
        #expect(SessionUse.claude(wrong) == nil && SessionUse.claude(huge)?.total == 1 << 50)
        var codex = CodexTimelineReader()
        let numbers = try json(#"{"threadId":"t","tokenUsage":{"total":{"totalTokens":5000,"inputTokens":4000,"cachedInputTokens":3000,"outputTokens":1000,"reasoningOutputTokens":0},"last":{"totalTokens":800,"inputTokens":700,"cachedInputTokens":600,"outputTokens":100,"reasoningOutputTokens":0},"modelContextWindow":10000}}"#), all = SessionUse(total: 5_000, cached: 3_000, written: 1_000)
        #expect(reports(codex.read("thread/tokenUsage/updated", numbers)) == [SessionUseReport(soFar: all, last: SessionUse())])
        _ = codex.read("turn/started", try json(#"{"threadId":"t","turn":{"id":"1","status":"inProgress","items":[]}}"#))
        #expect(reports(codex.read("thread/tokenUsage/updated", numbers)) == [SessionUseReport(soFar: all, last: SessionUse(total: 800, cached: 600, written: 100))])
    }

    @Test("It adds up also when the tool was started again, and a copy does not take over what the original used")
    func counting() {
        func report(_ all: Int, _ last: Int) -> SessionUseReport { SessionUseReport(soFar: SessionUse(total: all), last: SessionUse(total: last)) }
        var count = SessionUseCount(), use = count.add(report(100, 100), to: SessionUse())
        use = count.add(report(250, 150), to: use)
        #expect(use.total == 250)
        // The tool goes on with it and knows what was before.
        count = SessionUseCount(); use = count.add(report(300, 50), to: use)
        #expect(use.total == 300)
        // It was broken off, and knows nothing or less.
        count = SessionUseCount(); use = count.add(report(40, 40), to: use); use = count.add(report(90, 50), to: use)
        #expect(use.total == 390)
        count = SessionUseCount()
        #expect(count.add(report(1_050, 50), to: SessionUse(), isCopy: true).total == 50 && count.add(report(1_100, 50), to: SessionUse(total: 50), isCopy: true).total == 100)
        count = SessionUseCount()
        #expect(count.add(report(1_000, 0), to: SessionUse(), isCopy: true).total == 0 && count.add(report(1_050, 50), to: SessionUse(), isCopy: true).total == 50)
        // Without a sum, what came last is added. Without numbers nothing changes.
        count = SessionUseCount()
        #expect(count.add(SessionUseReport(last: SessionUse(total: 5)), to: SessionUse(total: 10)).total == 15 && count.add(SessionUseReport(), to: SessionUse(total: 10)).total == 10)
    }

    @Test("It is stored with the oldest left out at last, and the Manager's model with it")
    func storing() throws {
        var state = CommandState()
        for index in 0..<2_010 { state.count(CountedUse(SessionUse(total: index), provider: .claude, project: ProjectID(rawValue: "atlas"), title: "T", at: Date(timeIntervalSince1970: Double(index))), of: "claude:\(index)") }
        #expect(state.uses.count == 2_000 && state.uses["claude:5"] == nil && state.uses["claude:2009"]?.use.total == 2_009)
        state.keepsAwake = true; state.fleet.settings.managerModels = ["claude": "big"]
        #expect(try JSONDecoder().decode(CommandState.self, from: JSONEncoder().encode(state)) == state)
        let older = try JSONDecoder().decode(Mission.Settings.self, from: Data("{}".utf8))
        #expect(older == Mission.Settings() && older.managerModels.isEmpty)
    }
}
