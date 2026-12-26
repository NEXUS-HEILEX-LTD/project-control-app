import Foundation

/// A small fail-closed state machine for serializing actor-isolated operations.
///
/// Acquire a lease before the first suspension point and release that exact
/// lease with `defer`. A rejected acquisition never replaces the active
/// operation, and a stale lease can never release a newer operation.
public struct ExclusiveOperationGate<Operation: Equatable & Sendable>: Sendable {
    private var activeLease: ExclusiveOperationLease<Operation>?

    public init() {}

    public var activeOperation: Operation? {
        activeLease?.operation
    }

    public var isOccupied: Bool {
        activeLease != nil
    }

    public mutating func acquire(
        _ operation: Operation
    ) -> ExclusiveOperationLease<Operation>? {
        guard activeLease == nil else {
            return nil
        }
        let lease = ExclusiveOperationLease(
            operation: operation,
            token: UUID()
        )
        activeLease = lease
        return lease
    }

    /// Releases only the currently active lease.
    ///
    /// The boolean result lets callers and tests detect programming errors
    /// without weakening the fail-closed behavior.
    @discardableResult
    public mutating func release(
        _ lease: ExclusiveOperationLease<Operation>
    ) -> Bool {
        guard activeLease == lease else {
            return false
        }
        activeLease = nil
        return true
    }

    /// Synchronous convenience used by non-suspending operations. The lease is
    /// restored on every return and throw path.
    public mutating func perform<Value>(
        _ operation: Operation,
        _ body: () throws -> Value
    ) rethrows -> ExclusiveOperationAttempt<Operation, Value> {
        guard let lease = acquire(operation) else {
            return .rejected(activeOperation: activeOperation!)
        }
        defer { release(lease) }
        return .performed(try body())
    }
}

public struct ExclusiveOperationLease<Operation: Equatable & Sendable>:
    Equatable,
    Sendable
{
    public let operation: Operation
    fileprivate let token: UUID
}

public enum ExclusiveOperationAttempt<Operation, Value> {
    case performed(Value)
    case rejected(activeOperation: Operation)
}
