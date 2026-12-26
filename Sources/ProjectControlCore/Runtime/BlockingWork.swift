import Foundation
import Synchronization

/// Work that waits for a program or a disk. It must not wait on the threads that
/// Swift shares: there are only as many as the Mac has cores, and while all of
/// them wait, nothing else in the app goes on.
final class BlockingWork: Sendable {
    static let shared = BlockingWork(most: max(4, ProcessInfo.processInfo.activeProcessorCount))

    private struct State { var running = 0; var waiting: [@Sendable () -> Void] = [] }
    private let state = Mutex(State())
    /// How many may wait at the same time. The next ones take their turn.
    private let most: Int

    init(most: Int) { self.most = most }

    func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            start { continuation.resume(with: Result { try work() }) }
        }
    }

    private func start(_ job: @escaping @Sendable () -> Void) {
        let hasRoom = state.withLock { state in
            guard state.running < most else { state.waiting.append(job); return false }
            state.running += 1
            return true
        }
        guard hasRoom else { return }
        let thread = Thread { [self] in
            var next: (@Sendable () -> Void)? = job
            while let job = next {
                autoreleasepool { job() }
                next = state.withLock { state in
                    guard state.waiting.isEmpty else { return state.waiting.removeFirst() }
                    state.running -= 1
                    return nil
                }
            }
        }
        thread.qualityOfService = .utility
        thread.start()
    }
}
