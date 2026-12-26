import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Repository discovery")
struct DiscoveryScannerTests {
    @Test("Stops at repository roots, skips caches, and never follows symlinks")
    func scannerBoundaries() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("project")
            let nestedRepository = repository.appendingPathComponent("nested")
            let cachedRepository = root
                .appendingPathComponent("node_modules")
                .appendingPathComponent("dependency")
            let outside = root
                .deletingLastPathComponent()
                .appendingPathComponent("outside-\(UUID().uuidString)")

            try FileManager.default.createDirectory(
                at: nestedRepository,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: cachedRepository,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: outside,
                withIntermediateDirectories: true
            )
            defer { try? FileManager.default.removeItem(at: outside) }

            try await GitTestSupport.run(["init", "-b", "main"], in: repository)
            try await GitTestSupport.run(["init", "-b", "main"], in: nestedRepository)
            try await GitTestSupport.run(["init", "-b", "main"], in: cachedRepository)
            try await GitTestSupport.run(["init", "-b", "main"], in: outside)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("symlink-trap"),
                withDestinationURL: outside
            )

            let repositories = try await RepositoryScanner().discover(in: [root])

            #expect(repositories == [
                DiscoveredRepository(workspaceURL: repository, markerKind: .directory)
            ])
        }
    }

    @Test("Recognizes linked worktree git files")
    func worktreeMarker() async throws {
        try await withTemporaryDirectory { root in
            let main = root.appendingPathComponent("main")
            let linked = root.appendingPathComponent("linked")
            try await GitTestSupport.createRepository(at: main)
            try await GitTestSupport.run(
                ["worktree", "add", "-b", "feature", linked.path],
                in: main
            )

            let repositories = try await RepositoryScanner().discover(in: [root])

            #expect(repositories.contains(
                DiscoveredRepository(workspaceURL: main, markerKind: .directory)
            ))
            #expect(repositories.contains(
                DiscoveredRepository(workspaceURL: linked, markerKind: .file)
            ))
        }
    }

    @Test("Rejects an approved root that is itself a symlink")
    func symlinkRoot() async throws {
        try await withTemporaryDirectory { root in
            let target = root.appendingPathComponent("target")
            let link = root.appendingPathComponent("link")
            try FileManager.default.createDirectory(
                at: target,
                withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(
                at: link,
                withDestinationURL: target
            )

            do {
                _ = try await RepositoryScanner().discover(in: [link])
                Issue.record("Expected a symbolic-link root to be rejected")
            } catch {
                #expect(
                    error as? RepositoryScannerError
                        == .rootIsSymbolicLink(link.standardizedFileURL.path)
                )
            }
        }
    }

    @Test("A folder that is gone and one that cannot be opened are named, and the rest is still read")
    func unavailableFolders() async throws {
        try await withTemporaryDirectory { root in
            let code = root.appendingPathComponent("code"), gone = root.appendingPathComponent("gone")
            let closed = code.appendingPathComponent("closed")
            for path in ["atlas/.git", "closed/hidden/.git", "zebra/.git"] {
                try FileManager.default.createDirectory(at: code.appendingPathComponent(path), withIntermediateDirectories: true)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }

            let discovery = try await RepositoryScanner().discoverAvailable(in: [gone, code])
            #expect(discovery.repositories.map(\.workspaceURL.lastPathComponent) == ["atlas", "zebra"])
            #expect(discovery.missingRoots.map(\.lastPathComponent) == ["gone"])
            #expect(discovery.unreadableFolders.map { URL(fileURLWithPath: $0).lastPathComponent } == ["closed"])
            #expect(discovery.gaps.map(\.code) == ["root_missing", "folder_unreadable"])
            // These words are stored and published, so they name no folder.
            #expect(!discovery.gaps.contains { $0.detail.contains("gone") || $0.detail.contains("closed") })

            // The strict form still refuses an incomplete answer.
            await #expect(throws: RepositoryScannerError.rootDoesNotExist(gone.standardizedFileURL.path)) {
                _ = try await RepositoryScanner().discover(in: [gone, code])
            }
            await #expect(throws: CocoaError.self) { _ = try await RepositoryScanner().discover(in: [code]) }
            let whole = try await RepositoryScanner().discoverAvailable(in: [code.appendingPathComponent("atlas")])
            #expect(whole.gaps.isEmpty)
        }
    }

    @Test("Fails closed when the directory traversal budget is exhausted")
    func directoryBudget() async throws {
        try await withTemporaryDirectory { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("one"),
                withIntermediateDirectories: true
            )

            let scanner = RepositoryScanner(maximumVisitedDirectories: 1)
            await #expect(throws: RepositoryScannerError.directoryLimitExceeded(1)) {
                _ = try await scanner.discover(in: [root])
            }
        }
    }

    @Test("Fails closed when the entry traversal budget is exhausted")
    func entryBudget() async throws {
        try await withTemporaryDirectory { root in
            try Data("one".utf8).write(to: root.appendingPathComponent("one.txt"))
            try Data("two".utf8).write(to: root.appendingPathComponent("two.txt"))

            let scanner = RepositoryScanner(maximumVisitedEntries: 1)
            await #expect(throws: RepositoryScannerError.entryLimitExceeded(1)) {
                _ = try await scanner.discover(in: [root])
            }
        }
    }

    @Test("Fails closed when the repository result budget is exhausted")
    func repositoryBudget() async throws {
        try await withTemporaryDirectory { root in
            try await GitTestSupport.run(
                ["init", "-b", "main"],
                in: root.appendingPathComponent("one")
            )
            try await GitTestSupport.run(
                ["init", "-b", "main"],
                in: root.appendingPathComponent("two")
            )

            let scanner = RepositoryScanner(maximumRepositories: 1)
            await #expect(throws: RepositoryScannerError.repositoryLimitExceeded(1)) {
                _ = try await scanner.discover(in: [root])
            }
        }
    }
}

func withTemporaryDirectory<T: Sendable>(
    _ operation: @Sendable (URL) async throws -> T
) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ProjectControlTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await operation(root)
}

enum GitTestSupport {
    static func createRepository(at url: URL) async throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await run(["init", "-b", "main"], in: url)
        let readme = url.appendingPathComponent("README.md")
        try Data("# Fixture\n".utf8).write(to: readme)
        try await run(["add", "README.md"], in: url)
        try await run(
            [
                "-c", "user.name=Project Control Tests",
                "-c", "user.email=project-control-tests@example.invalid",
                "commit", "-m", "fixture",
            ],
            in: url
        )
    }

    /// It holds no thread while Git works: Swift shares only as many as the Mac
    /// has cores, and the other tests need them.
    @discardableResult
    static func run(_ arguments: [String], in url: URL) async throws -> String {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let answer = try await CloudProcess.run(
            "/usr/bin/git", arguments, in: url.path,
            environment: [
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_NOSYSTEM": "1",
                "LANG": "C",
                "LC_ALL": "C",
                "PATH": "/usr/bin:/bin",
            ],
            timeout: 120
        )
        guard answer.code == 0 else { throw GitFixtureError.commandFailed(arguments, answer.errors) }
        return answer.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum GitFixtureError: Error {
    case commandFailed([String], String)
}
