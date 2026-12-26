import Foundation
@testable import ProjectControlCore
import Testing

@Suite("Exclusive operation gate")
struct ExclusiveOperationGateTests {
    private enum Operation: Equatable, Sendable {
        case scan
        case restore
        case backup
    }

    private enum FixtureError: Error {
        case failed
    }

    @Test("overlapping operations are rejected without replacing the owner")
    func rejectsOverlap() throws {
        var gate = ExclusiveOperationGate<Operation>()
        let acquiredScan = gate.acquire(.scan)
        let scan = try #require(acquiredScan)

        #expect(gate.activeOperation == .scan)
        let overlappingRestore = gate.acquire(.restore)
        #expect(overlappingRestore == nil)
        #expect(gate.activeOperation == .scan)

        let releasedScan = gate.release(scan)
        #expect(releasedScan)
        #expect(!gate.isOccupied)
    }

    @Test("throwing operations restore the idle state")
    func restoresStateAfterError() {
        var gate = ExclusiveOperationGate<Operation>()

        do {
            _ = try gate.perform(.backup) {
                throw FixtureError.failed
            }
            Issue.record("throwing operation unexpectedly succeeded")
        } catch FixtureError.failed {
            // Expected. The assertion below verifies the deferred release.
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        #expect(!gate.isOccupied)
        #expect(gate.activeOperation == nil)
        let restore = gate.acquire(.restore)
        #expect(restore != nil)
    }

    @Test("a stale lease cannot release a later operation")
    func rejectsStaleRelease() throws {
        var gate = ExclusiveOperationGate<Operation>()
        let acquiredFirst = gate.acquire(.scan)
        let first = try #require(acquiredFirst)
        let releasedFirst = gate.release(first)
        #expect(releasedFirst)

        let acquiredSecond = gate.acquire(.restore)
        let second = try #require(acquiredSecond)
        let releasedStaleLease = gate.release(first)
        #expect(!releasedStaleLease)
        #expect(gate.activeOperation == .restore)
        let releasedSecond = gate.release(second)
        #expect(releasedSecond)
    }

    @Test("synchronous attempts report the active owner")
    func reportsActiveOwner() throws {
        var gate = ExclusiveOperationGate<Operation>()
        let acquired = gate.acquire(.scan)
        let active = try #require(acquired)

        let attempt = gate.perform(.backup) { 42 }
        switch attempt {
        case .performed:
            Issue.record("overlapping work unexpectedly ran")
        case let .rejected(activeOperation):
            #expect(activeOperation == .scan)
        }

        let released = gate.release(active)
        #expect(released)
    }
}
