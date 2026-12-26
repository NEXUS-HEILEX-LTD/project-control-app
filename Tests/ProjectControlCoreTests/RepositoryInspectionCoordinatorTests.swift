import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Bounded repository inspection")
struct RepositoryInspectionCoordinatorTests {
    @Test("The app inspection scheduler never exceeds four concurrent repositories")
    func enforcesDefaultConcurrencyLimit() async {
        let probe = ConcurrencyProbe()
        let coordinator = RepositoryInspectionCoordinator(inspector: probe)
        let repositories = (0..<12).map { index in
            DiscoveredRepository(
                workspaceURL: URL(fileURLWithPath: "/approved/project-\(index)"),
                markerKind: .directory
            )
        }

        let results = await coordinator.inspect(
            repositories,
            approvedRoots: [URL(fileURLWithPath: "/approved")]
        )
        let allSucceeded = results.allSatisfy { $0.succeeded }
        let maximumObserved = await probe.maximumObserved()

        #expect(results.count == repositories.count)
        #expect(allSucceeded)
        #expect(
            results.map(\.repository.workspaceURL)
                == repositories.map(\.workspaceURL)
        )
        #expect(maximumObserved == 4)
    }
}

private actor ConcurrencyProbe: GitRepositoryInspecting {
    private var active = 0
    private var maximumActive = 0

    func inspect(
        repositoryAt repositoryURL: URL,
        approvedRoots: [URL]
    ) async throws -> GitRepositoryMetadata {
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }

        try await Task.sleep(for: .milliseconds(30))
        return GitRepositoryMetadata(
            topLevel: repositoryURL.path,
            gitDirectory: repositoryURL.appendingPathComponent(".git").path,
            gitCommonDirectory: repositoryURL.appendingPathComponent(".git").path,
            head: String(repeating: "a", count: 40),
            branch: "main",
            isDirty: false,
            dirtyFingerprint: String(repeating: "0", count: 64),
            statusWasTruncated: false,
            originURL: nil,
            identityFingerprint: String(repeating: "1", count: 64),
            isLinkedWorktree: false,
            worktrees: []
        )
    }

    func maximumObserved() -> Int {
        maximumActive
    }
}
