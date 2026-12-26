import Darwin
import Foundation
import Synchronization

/// Runs one program the way a terminal window does, and reads what it shows.
/// Claude Code starts a session in the cloud only in a terminal. Nothing is
/// ever typed into it: what it asks there is for the owner to answer.
final class TerminalRun: Sendable {
    enum Event: Sendable {
        /// Everything it has shown so far, with the signs that move the cursor.
        case shown(String)
        case ended(Int32)
    }

    private struct State {
        var bytes = Data()
        var hasEnded = false
    }

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let process = Process()
    private let state = Mutex(State())
    private static let limit = 512 * 1_024
    /// How long what it shows lies there unread, as on a busy Mac. For tests.
    private let readsLate: Double

    init(readsLate: Double = 0) {
        self.readsLate = readsLate
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
    }

    func launch(executable: String, arguments: [String], folder: String, environment: [String: String]) throws {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw AgentRuntimeError.unavailable("The tool was not found, or cannot be run: \(executable)") }
        // Wide, so that no address is broken into lines.
        var size = winsize(ws_row: 60, ws_col: 400, ws_xpixel: 0, ws_ypixel: 0), terminal: Int32 = -1, screen: Int32 = -1
        guard openpty(&terminal, &screen, nil, nil, &size) == 0 else { throw AgentRuntimeError.unavailable("macOS gave no terminal for it.") }
        for descriptor in [terminal, screen] { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        // The program's end stays open here as well: macOS throws away what nobody
        // has read half a second after the last one lets go of it.
        let own = FileHandle(fileDescriptor: terminal, closeOnDealloc: true), theirs = FileHandle(fileDescriptor: screen, closeOnDealloc: true)
        process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.environment = environment.merging(["TERM": "xterm-256color"]) { $1 }
        process.standardInput = theirs; process.standardOutput = theirs; process.standardError = theirs
        let reading = OutputReader(own, delay: readsLate) { [weak self] data in self?.take(data) }
        process.terminationHandler = { [self] process in
            reading.readRest(); reading.stop()
            try? theirs.close()
            finish(process.terminationStatus)
        }
        do { try process.run() } catch { reading.stop(); continuation.finish(); throw error }
    }

    private func take(_ data: Data) {
        let text = state.withLock { state -> String? in
            guard !state.hasEnded, !data.isEmpty else { return nil }
            state.bytes.append(data)
            if state.bytes.count > Self.limit { state.bytes = Data(state.bytes.suffix(Self.limit / 2)) }
            return String(decoding: state.bytes, as: UTF8.self)
        }
        if let text { continuation.yield(.shown(text)) }
    }

    private func finish(_ code: Int32) {
        state.withLock { $0.hasEnded = true }
        continuation.yield(.ended(code)); continuation.finish()
    }

    /// As when the owner closes the window. It ends in any case.
    func hangUp() async {
        for signal in [SIGHUP, SIGTERM, SIGKILL] where process.isRunning {
            Darwin.kill(process.processIdentifier, signal)
            for _ in 0..<30 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    // MARK: What it shows

    /// Only the colours and the moves of the cursor go. The address behind a
    /// link stays readable.
    static func open(_ shown: String) -> String {
        shown.replacingOccurrences(of: "\u{1B}\\[[0-?]*[ -/]*[@-~]", with: " ", options: .regularExpression)
    }

    /// The words without the signs of a terminal. A program that draws its
    /// window moves the cursor instead of writing spaces and line ends.
    static func words(_ shown: String) -> String {
        var result = "", rest = Substring(shown)
        while let escape = rest.firstIndex(of: "\u{1B}") {
            result += rest[..<escape]
            rest = rest[rest.index(after: escape)...]
            switch rest.first {
            case "[":
                guard let end = rest.dropFirst().firstIndex(where: { $0.unicodeScalars.allSatisfy { (0x40...0x7E).contains($0.value) } }) else { rest = ""; break }
                switch rest[end] {
                case "C", "G": result += " "
                case "A", "B", "E", "F", "H", "J", "f": result += "\n"
                default: break
                }
                rest = rest[rest.index(after: end)...]
            case "]":
                guard let end = rest.firstIndex(where: { $0 == "\u{07}" || $0 == "\u{1B}" }) else { rest = ""; break }
                rest = rest[rest.index(after: end)...]
                if rest.first == "\\" { rest = rest.dropFirst() }
            case "(", ")": rest = rest.dropFirst(2)
            // ESC 7 and ESC 8 keep the place of the cursor, and so on.
            default: rest = rest.dropFirst()
            }
        }
        result += rest
        let lines = result.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        // What is drawn again and again counts once.
        var kept: [String] = []
        for line in lines where !kept.suffix(12).contains(line) { kept.append(line) }
        return kept.joined(separator: "\n")
    }
}
