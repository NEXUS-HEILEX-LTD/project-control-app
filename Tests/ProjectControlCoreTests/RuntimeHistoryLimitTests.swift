import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Runtime history limits")
struct RuntimeHistoryLimitTests {
    @Test("oversized finished text is truncated with a marker and stays within the limit")
    func truncatesFinishedText() {
        var state = RuntimeState(
            runs: [RuntimeRun(id: "done", conversationID: "c", status: .succeeded)],
            messages: [
                RuntimeMessage(id: "tool", conversationID: "c", runID: "done", role: "tool", text: String(repeating: "x", count: 5_000)),
                RuntimeMessage(id: "small", conversationID: "c", runID: "done", role: "assistant", text: "short"),
            ]
        )
        state.runs[0].result = String(repeating: "r", count: 4_000)
        let changed = state.applyHistoryLimits(
            RuntimeHistoryLimits(maximumToolMessageBytes: 1_000, maximumRunResultBytes: 500)
        )
        #expect(changed)
        let tool = state.messages.first { $0.id == "tool" }?.text ?? ""
        #expect(tool.utf8.count <= 1_000)
        #expect(tool.contains("5000 bytes in total"))
        #expect(state.messages.first { $0.id == "small" }?.text == "short")
        #expect((state.runs[0].result?.utf8.count ?? .max) <= 500)
        // Applying again changes nothing.
        let changedAgain = state.applyHistoryLimits(
            RuntimeHistoryLimits(maximumToolMessageBytes: 1_000, maximumRunResultBytes: 500)
        )
        #expect(!changedAgain)
    }

    @Test("the oldest messages go first, per conversation and overall, never an active run's")
    func dropsOldestFinishedMessages() {
        var messages: [RuntimeMessage] = []
        for index in 0..<6 {
            messages.append(RuntimeMessage(id: "a\(index)", conversationID: "a", runID: "a-done", role: "user", text: "\(index)"))
        }
        for index in 0..<3 {
            messages.append(RuntimeMessage(id: "b\(index)", conversationID: "b", runID: "b-active", role: "tool", text: "\(index)"))
        }
        for index in 0..<3 {
            messages.append(RuntimeMessage(id: "c\(index)", conversationID: "c", runID: "c-done", role: "user", text: "\(index)"))
        }
        var state = RuntimeState(
            runs: [
                RuntimeRun(id: "a-done", conversationID: "a", status: .succeeded),
                RuntimeRun(id: "b-active", conversationID: "b", status: .running),
                RuntimeRun(id: "c-done", conversationID: "c", status: .failed),
            ],
            messages: messages
        )

        state.applyHistoryLimits(RuntimeHistoryLimits(maximumMessagesPerConversation: 4, maximumMessages: 8))

        // Conversation a first keeps its newest four (a2...a5); the global cap of
        // eight then drops the two oldest finished messages overall (a2, a3).
        // The active run's messages in b are never dropped.
        #expect(state.messages.map(\.id) == ["a4", "a5", "b0", "b1", "b2", "c0", "c1", "c2"])
    }

    @Test("an active run's growing message is never truncated")
    func activeRunUntouched() {
        var state = RuntimeState(
            runs: [RuntimeRun(id: "run", conversationID: "c", status: .running)],
            messages: [RuntimeMessage(conversationID: "c", runID: "run", role: "assistant", text: String(repeating: "y", count: 10_000))]
        )
        let changed = state.applyHistoryLimits(RuntimeHistoryLimits(maximumMessageBytes: 100))
        #expect(!changed)
        #expect(state.messages[0].text.count == 10_000)
    }
}
