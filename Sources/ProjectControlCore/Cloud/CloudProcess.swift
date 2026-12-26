import Foundation

/// Runs one program to its end and gives back what it printed.
enum CloudProcess {
    struct Answer: Sendable {
        /// Nil: it did not end in time, and was ended.
        var code: Int32?
        var output = ""
        var errors = ""
        /// Its last words, whichever way they came.
        var words: String { CloudSession.shortened(errors.isEmpty ? output : errors) }
    }

    private static let limit = 4 << 20

    /// `keepsEnd`: of a long output the end counts, and not the beginning.
    static func run(_ executable: String, _ arguments: [String], in folder: String, environment: [String: String], input: String? = nil, timeout: Double, keepsEnd: Bool = false) async throws -> Answer {
        let process = RuntimeProcess()
        try process.launch(executable: executable, arguments: arguments, cwd: folder, environment: environment)
        if let input { process.post(line: input) }
        process.finishInput()
        let clock = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return false }
            process.terminate()
            return true
        }
        var answer = Answer(), lines: [String] = [], first = 0, size = 0
        for await event in process.events {
            switch event {
            case let .line(data):
                guard keepsEnd || size < limit else { continue }
                lines.append(String(decoding: data, as: UTF8.self)); size += data.count + 1
                while keepsEnd, size > limit, first < lines.count - 1 { size -= lines[first].utf8.count + 1; lines[first] = ""; first += 1 }
            case let .diagnostic(data): answer.errors = String((answer.errors + String(decoding: data, as: UTF8.self)).suffix(16_384))
            case .invalidOutput: throw AgentRuntimeError.protocolFailure("The tool sent a message that is too large.")
            case let .exited(code): answer.code = code
            }
        }
        answer.output = lines[first...].reduce(into: "") { $0 += $1 + "\n" }
        clock.cancel()
        // Whoever asked no longer waits, so there is no answer to give.
        if Task.isCancelled { process.terminate(); throw CancellationError() }
        if await clock.value { answer.code = nil }
        return answer
    }
}
