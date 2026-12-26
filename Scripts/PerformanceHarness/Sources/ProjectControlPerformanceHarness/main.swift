import Foundation
import ProjectControlCore

private struct Measurement: Codable {
    let iteration: Int
    let repositories: Int
    let successfulInspections: Int
    let failedInspections: Int
    let elapsedMilliseconds: Int
}

private enum HarnessError: Error, CustomStringConvertible {
    case usage
    case invalidNumber(String)
    case repositoryCount(expected: Int, actual: Int)
    case inspectionFailures(Int)
    case durationExceeded(limit: Int, actual: Int)

    var description: String {
        switch self {
        case .usage:
            "usage: ProjectControlPerformanceHarness <root> <iterations> <expected-repositories> <maximum-milliseconds>"
        case let .invalidNumber(value):
            "invalid positive integer: \(value)"
        case let .repositoryCount(expected, actual):
            "expected \(expected) repositories but discovered \(actual)"
        case let .inspectionFailures(count):
            "\(count) repository inspections failed"
        case let .durationExceeded(limit, actual):
            "iteration took \(actual) ms, exceeding the \(limit) ms gate"
        }
    }
}

@main
private enum ProjectControlPerformanceHarness {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 5 else {
            throw HarnessError.usage
        }

        let iterations = try positiveInteger(arguments[2])
        let expectedRepositories = try positiveInteger(arguments[3])
        let maximumMilliseconds = try positiveInteger(arguments[4])
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
            .standardizedFileURL
        let scanner = RepositoryScanner()
        let inspector = RepositoryInspectionCoordinator()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        for iteration in 1...iterations {
            let startedAt = Date()
            // The ceiling must also bound an iteration that never returns:
            // past twice the limit, report and stop instead of hanging.
            let watchdog = Task.detached {
                try await Task.sleep(for: .milliseconds(maximumMilliseconds * 2))
                FileHandle.standardError.write(Data(
                    "Iteration \(iteration) exceeded twice the \(maximumMilliseconds) ms ceiling without finishing.\n".utf8))
                exit(EXIT_FAILURE)
            }
            defer { watchdog.cancel() }
            let repositories = try await scanner.discover(in: [root])
            guard repositories.count == expectedRepositories else {
                throw HarnessError.repositoryCount(
                    expected: expectedRepositories,
                    actual: repositories.count
                )
            }

            let results = await inspector.inspect(
                repositories,
                approvedRoots: [root]
            )
            let failures = results.count { !$0.succeeded }
            guard failures == 0 else {
                throw HarnessError.inspectionFailures(failures)
            }

            let elapsedMilliseconds = Int(
                Date().timeIntervalSince(startedAt) * 1_000
            )
            let measurement = Measurement(
                iteration: iteration,
                repositories: repositories.count,
                successfulInspections: results.count - failures,
                failedInspections: failures,
                elapsedMilliseconds: elapsedMilliseconds
            )
            print(String(decoding: try encoder.encode(measurement), as: UTF8.self))
            // A failure below throws out of async main, which traps without
            // flushing stdio; flush so the evidence file keeps every line.
            fflush(stdout)

            guard elapsedMilliseconds <= maximumMilliseconds else {
                throw HarnessError.durationExceeded(
                    limit: maximumMilliseconds,
                    actual: elapsedMilliseconds
                )
            }
        }
    }

    private static func positiveInteger(_ value: String) throws -> Int {
        guard let result = Int(value), result > 0 else {
            throw HarnessError.invalidNumber(value)
        }
        return result
    }
}
