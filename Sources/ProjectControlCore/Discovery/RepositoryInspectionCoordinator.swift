import Foundation

public protocol GitRepositoryInspecting: Sendable {
    func inspect(
        repositoryAt repositoryURL: URL,
        approvedRoots: [URL]
    ) async throws -> GitRepositoryMetadata
}

extension GitClient: GitRepositoryInspecting {}

public struct RepositoryInspectionResult: Sendable {
    public let repository: DiscoveredRepository
    public let metadata: GitRepositoryMetadata?
    public let failure: RepositoryInspectionFailureCode?

    public init(
        repository: DiscoveredRepository,
        metadata: GitRepositoryMetadata?,
        failure: RepositoryInspectionFailureCode? = nil
    ) {
        self.repository = repository
        self.metadata = metadata
        self.failure = failure
    }

    public var succeeded: Bool {
        metadata != nil
    }
}

public enum RepositoryInspectionFailureCode: String, Codable, Sendable {
    case gitUnavailable = "git_unavailable"
    case launchFailed = "launch_failed"
    case timedOut = "timed_out"
    case commandFailed = "command_failed"
    case invalidOutput = "invalid_output"
    case invalidRepository = "invalid_repository"
    case outsideApprovedRoots = "outside_approved_roots"
    case safetyLimitExceeded = "safety_limit_exceeded"
    case unknown
}

/// Applies one explicit concurrency budget to repository inspection.
///
/// Keeping the scheduler in the core module makes the app's portfolio scan
/// limit deterministic and independently testable without launching SwiftUI.
public struct RepositoryInspectionCoordinator: Sendable {
    public static let defaultMaximumConcurrentInspections = 4

    private let inspector: any GitRepositoryInspecting
    public let maximumConcurrentInspections: Int

    public init(
        inspector: any GitRepositoryInspecting = GitClient(),
        maximumConcurrentInspections: Int = defaultMaximumConcurrentInspections
    ) {
        self.inspector = inspector
        self.maximumConcurrentInspections = max(1, maximumConcurrentInspections)
    }

    public func inspect(
        _ repositories: [DiscoveredRepository],
        approvedRoots: [URL]
    ) async -> [RepositoryInspectionResult] {
        guard !repositories.isEmpty else {
            return []
        }

        let inspector = inspector
        let limit = min(maximumConcurrentInspections, repositories.count)

        return await withTaskGroup(
            of: IndexedInspectionResult.self,
            returning: [RepositoryInspectionResult].self
        ) { group in
            var nextIndex = 0
            for index in 0..<limit {
                let repository = repositories[index]
                group.addTask {
                    await Self.inspect(
                        repository,
                        at: index,
                        approvedRoots: approvedRoots,
                        using: inspector
                    )
                }
                nextIndex += 1
            }

            var collected: [IndexedInspectionResult] = []
            collected.reserveCapacity(repositories.count)

            while let result = await group.next() {
                collected.append(result)
                if nextIndex < repositories.count {
                    let index = nextIndex
                    let repository = repositories[index]
                    group.addTask {
                        await Self.inspect(
                            repository,
                            at: index,
                            approvedRoots: approvedRoots,
                            using: inspector
                        )
                    }
                    nextIndex += 1
                }
            }

            return collected
                .sorted { $0.index < $1.index }
                .map(\.result)
        }
    }

    private static func inspect(
        _ repository: DiscoveredRepository,
        at index: Int,
        approvedRoots: [URL],
        using inspector: any GitRepositoryInspecting
    ) async -> IndexedInspectionResult {
        do {
            return IndexedInspectionResult(
                index: index,
                result: RepositoryInspectionResult(
                    repository: repository,
                    metadata: try await inspector.inspect(
                        repositoryAt: repository.workspaceURL,
                        approvedRoots: approvedRoots
                    )
                )
            )
        } catch {
            return IndexedInspectionResult(
                index: index,
                result: RepositoryInspectionResult(
                    repository: repository,
                    metadata: nil,
                    failure: failureCode(for: error)
                )
            )
        }
    }

    private static func failureCode(
        for error: Error
    ) -> RepositoryInspectionFailureCode {
        switch error {
        case GitClientError.executableUnavailable:
            .gitUnavailable
        case GitClientError.launchFailed(_):
            .launchFailed
        case GitClientError.timedOut(_):
            .timedOut
        case GitClientError.commandFailed(_, _, _):
            .commandFailed
        case GitClientError.invalidOutput(_):
            .invalidOutput
        case GitClientError.invalidRepositoryMetadata(_):
            .invalidRepository
        case GitClientError.pathOutsideApprovedRoots(_):
            .outsideApprovedRoots
        case GitClientError.configurationLimitExceeded(_):
            .safetyLimitExceeded
        default:
            .unknown
        }
    }
}

private struct IndexedInspectionResult: Sendable {
    let index: Int
    let result: RepositoryInspectionResult
}
