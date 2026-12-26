import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum RuntimeProcessEvent: Sendable {
    case line(Data), diagnostic(Data), exited(Int32), invalidOutput
}

/// Foundation's Process is confined behind locks; no provider is launched through a shell.
final class RuntimeProcess: @unchecked Sendable {
    let events: AsyncStream<RuntimeProcessEvent>
    private let continuation: AsyncStream<RuntimeProcessEvent>.Continuation
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var buffer = Data()
    /// How much of `buffer` is known to hold no line feed.
    private var searched = 0
    private var stdoutEnded = false
    private var stderrEnded = false
    private var exitCode: Int32?
    private var finished = false
    private let maximumLine: Int
    /// Large messages, such as pictures, must not hold up whoever sends them.
    private let sending = DispatchQueue(label: "app.projectcontrol.runtime.input")

    init(maximumLine: Int = 8 << 20) {
        self.maximumLine = maximumLine
        let pair = AsyncStream<RuntimeProcessEvent>.makeStream()
        events = pair.stream; continuation = pair.continuation
    }

    func launch(executable: String, arguments: [String], cwd: String?, environment: [String: String]) throws {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw AgentRuntimeError.unavailable("The tool was not found, or cannot be run: \(executable)")
        }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // A write after the tool exits (for example Allow just as it crashes)
        // would otherwise raise SIGPIPE and terminate
        // the whole app; with this flag the write throws EPIPE instead.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receive(handle.availableData, isError: false)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receive(handle.availableData, isError: true)
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.lock.lock(); self.exitCode = process.terminationStatus; self.finishIfReady(); self.lock.unlock()
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
    }

    func write(_ value: RuntimeJSON) throws {
        var data = try JSONEncoder().encode(value)
        guard data.count <= maximumLine else { throw AgentRuntimeError.protocolFailure("The instruction exceeds the runtime message limit.") }
        data.append(10)
        writeLock.lock(); defer { writeLock.unlock() }
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    /// Writes in order without waiting for the other side to read. When the
    /// process is gone the write is lost; `exited` tells that.
    func post(_ value: RuntimeJSON) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= maximumLine else { throw AgentRuntimeError.protocolFailure("This is too large to send.") }
        post(data)
    }

    /// The same for a line of plain text, as somebody would type it.
    func post(line: String) { post(Data(line.utf8)) }

    private func post(_ line: Data) {
        sending.async { [self] in
            writeLock.lock(); defer { writeLock.unlock() }
            try? input.fileHandleForWriting.write(contentsOf: line + [10])
        }
    }

    func closeInput() { try? input.fileHandleForWriting.close() }
    /// Closes the input after everything posted so far.
    func finishInput() {
        sending.async { [self] in
            writeLock.lock(); defer { writeLock.unlock() }
            try? input.fileHandleForWriting.close()
        }
    }
    func interrupt() { if process.isRunning { process.interrupt() } }
    func terminate() { if process.isRunning { process.terminate() } }
    var isRunning: Bool { process.isRunning }
    var processIdentifier: Int32? { process.isRunning ? process.processIdentifier : nil }

    private func receive(_ data: Data, isError: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if data.isEmpty {
            if isError { stderrEnded = true; errors.fileHandleForReading.readabilityHandler = nil }
            else {
                stdoutEnded = true; output.fileHandleForReading.readabilityHandler = nil
                if !buffer.isEmpty { continuation.yield(.line(buffer)); buffer.removeAll(); searched = 0 }
            }
            finishIfReady(); return
        }
        if isError { continuation.yield(.diagnostic(Data(data.prefix(16_384)))); return }
        buffer.append(data)
        // Each byte is looked at once, however long a line grows.
        var start = buffer.startIndex
        while let newline = buffer[(buffer.startIndex + max(searched, start - buffer.startIndex))...].firstIndex(of: 10) {
            if newline > start { continuation.yield(.line(Data(buffer[start..<newline]))) }
            start = newline + 1
            searched = start - buffer.startIndex
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        searched = buffer.count
        if buffer.count > maximumLine {
            buffer.removeAll(); searched = 0
            continuation.yield(.invalidOutput)
            process.terminate()
        }
    }

    private func finishIfReady() {
        if let exitCode, stdoutEnded, stderrEnded, !finished {
            finished = true; continuation.yield(.exited(exitCode)); continuation.finish()
        }
    }
}

public struct AgentRuntimeConfiguration: Sendable {
    public var provider: AgentProvider
    public var executablePath: String
    public var environment: [String: String]
    public var requestTimeoutSeconds: Double
    /// How long a tool may take to say which version it is, or who is signed in.
    public var checkTimeoutSeconds = 15.0
    public init(provider: AgentProvider, executablePath: String, environment: [String: String] = ProcessInfo.processInfo.environment, requestTimeoutSeconds: Double = 30) {
        self.provider = provider; self.executablePath = executablePath
        self.environment = environment; self.requestTimeoutSeconds = requestTimeoutSeconds
    }
}

enum RuntimeProcessProbe {
    /// Asks a tool, and takes nothing for its answer that it was stopped at.
    static func ask(_ tool: AgentRuntimeConfiguration, _ arguments: [String]) async throws -> (Int32, String) {
        let end = ContinuousClock.now + .seconds(tool.checkTimeoutSeconds)
        let answer = try await run(executable: tool.executablePath, arguments: arguments, environment: tool.environment, timeout: tool.checkTimeoutSeconds)
        guard ContinuousClock.now < end else { throw AgentRuntimeError.noAnswer(tool.provider) }
        return answer
    }

    static func run(executable: String, arguments: [String], environment: [String: String], timeout: Double = 15) async throws -> (Int32, String) {
        let process = RuntimeProcess()
        try process.launch(executable: executable, arguments: arguments, cwd: nil, environment: environment)
        process.closeInput()
        let cancellation = Task { try? await Task.sleep(for: .seconds(timeout)); if !Task.isCancelled { process.terminate() } }
        defer { cancellation.cancel() }
        var output = ""
        for await event in process.events {
            switch event {
            case let .line(data): if output.utf8.count < 2_000_000 { output += String(decoding: data, as: UTF8.self) + "\n" }
            case let .exited(code): return (code, output)
            case .invalidOutput: throw AgentRuntimeError.protocolFailure("The tool sent a message that is too large.")
            case .diagnostic: break
            }
        }
        throw AgentRuntimeError.protocolFailure("The tool ended without an answer.")
    }
}
