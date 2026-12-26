import Foundation
import Synchronization
import Testing
@testable import ProjectControlCore

@Suite("Work that waits for a program or a disk")
struct BlockingWorkTests {
    @Test("Everything has its turn, and no more at the same time than there is room for")
    func turns() async throws {
        let pool = BlockingWork(most: 3), now = Mutex((running: 0, most: 0))
        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for number in 0..<40 {
                // Without "@Sendable", Xcode 26 takes no Mutex along.
                group.addTask { @Sendable in
                    try await pool.run {
                        now.withLock { $0.running += 1; $0.most = max($0.most, $0.running) }
                        Thread.sleep(forTimeInterval: 0.002)
                        now.withLock { $0.running -= 1 }
                        return number
                    }
                }
            }
            return try await group.reduce(into: Set<Int>()) { $0.insert($1) }
        }
        #expect(results == Set(0..<40))
        #expect(now.withLock { $0.most } == 3)
        await #expect(throws: CocoaError.self) { try await pool.run { throw CocoaError(.fileNoSuchFile) } }
    }

    @Test("While all of it waits, the rest of the app goes on")
    func sharedThreads() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount * 2, pool = BlockingWork(most: count)
        let answer = DispatchSemaphore(value: 0)
        let waiting = (0..<count).map { _ in Task { try await pool.run { answer.wait() } } }
        // This needs a shared thread. Were they all waiting, it would never run.
        await Task.detached { for _ in 0..<count { answer.signal() } }.value
        for task in waiting { try await task.value }
    }
}
