import Darwin
import Foundation
import Synchronization

/// Reads what a program writes, as it comes. When the program has ended, its last
/// words may still lie there unread, above all on a busy Mac: `readRest` takes
/// them then, and never waits for more.
final class OutputReader: Sendable {
    private enum Found { case some, nothing, end }

    private let handle: FileHandle
    /// Held while a piece is read and taken in, so that each comes in its order.
    private let hasEnded = Mutex(false)
    /// Gets each piece, and nothing at the very end.
    private let take: @Sendable (Data) -> Void

    /// `delay` is how long everything lies there unread. For tests.
    init(_ handle: FileHandle, delay: Double = 0, take: @escaping @Sendable (Data) -> Void) {
        self.handle = handle; self.take = take
        let descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        handle.readabilityHandler = { [weak self] handle in
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            guard let self, self.read(handle.fileDescriptor) != .end else { handle.readabilityHandler = nil; return }
        }
    }

    /// Takes in what is there now. Who prints without end keeps nobody.
    func readRest() {
        var pieces = 0
        while pieces < 32, read(handle.fileDescriptor) == .some { pieces += 1 }
    }

    func stop() { handle.readabilityHandler = nil }

    private func read(_ descriptor: Int32) -> Found {
        hasEnded.withLock { hasEnded in
            guard !hasEnded else { return .end }
            var buffer = [UInt8](repeating: 0, count: 65_536), count = 0
            repeat { count = Darwin.read(descriptor, &buffer, buffer.count) } while count < 0 && errno == EINTR
            if count > 0 { take(Data(buffer[..<count])); return .some }
            if count < 0, errno == EAGAIN { return .nothing }
            // A terminal fails here instead, once nobody has its other end.
            hasEnded = true; take(Data())
            return .end
        }
    }
}
