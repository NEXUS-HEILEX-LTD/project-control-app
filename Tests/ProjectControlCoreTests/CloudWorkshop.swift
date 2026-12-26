import Foundation
import Testing
@testable import ProjectControlCore

/// A folder for one test: a project, a bare repository that plays GitHub, and
/// the stand-in that plays both clouds (Tests/RuntimeFixtures/cloud-engine.py).
/// The project's "origin" is written as an address on github.com, and Git is
/// told to use the folder instead, so nothing here reaches the network.
struct CloudWorkshop {
    let folder: URL
    let project: URL
    var github: URL { folder.appendingPathComponent("github", isDirectory: true) }
    private var log: URL { folder.appendingPathComponent("log.jsonl") }

    init(remote: String = "https://github.com/example/atlas.git") async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pc-cloud-\(UUID().uuidString)", isDirectory: true)
        for name in ["github", "home", "atlas"] { try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true) }
        folder = base.resolvingSymlinksInPath().standardizedFileURL
        project = folder.appendingPathComponent("atlas", isDirectory: true)
        try await git(["init", "-q", "--bare", "-b", "main", github.appendingPathComponent("atlas.git").path], in: folder)
        try await git(["init", "-q", "-b", "main"])
        try await git(["config", "url.\(github.appendingPathComponent("atlas.git").path).insteadOf", remote])
        try await git(["remote", "add", "origin", remote])
        try await commit("README.md", "# atlas\n", "Begin")
        try await git(["push", "-q", "-u", "origin", "main"])
    }

    @discardableResult
    func git(_ arguments: [String], in place: URL? = nil) async throws -> String {
        try await GitTestSupport.run(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + arguments, in: place ?? project)
    }

    /// The branch whose files the project shows.
    var open: String { get async throws { try await git(["branch", "--show-current"]) } }
    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: project.appendingPathComponent(name)) }
    func read(_ name: String) -> String? { try? String(contentsOf: project.appendingPathComponent(name), encoding: .utf8) }
    func commit(_ name: String, _ text: String, _ message: String) async throws {
        try write(name, text)
        try await git(["add", name]); try await git(["commit", "-q", "-m", message])
    }

    var environment: [String: String] { ["PATH": "/usr/bin:/bin", "HOME": folder.appendingPathComponent("home").path] }
    func configuration(_ provider: AgentProvider, _ wishes: [String: String] = [:]) -> AgentRuntimeConfiguration {
        let engine = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RuntimeFixtures/cloud-engine.py")
        return AgentRuntimeConfiguration(provider: provider, executablePath: engine.path,
            environment: environment.merging(["FIXTURE_GITHUB": github.path, "FIXTURE_LOG": log.path, "FIXTURE_PROVIDER": provider.rawValue]) { $1 }.merging(wishes) { $1 })
    }

    /// What the stand-in was started with ("start") or told ("cloud").
    func heard(_ kind: String) -> [RuntimeJSON] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? RuntimeJSON.parse(Data($0.utf8)) }
            .filter { $0["kind"].stringValue == kind }.map { $0["value"] }
    }

    func session(_ provider: AgentProvider = .claude, branch: String = "claude/fix-abc234") async -> CloudSession {
        let commit = try? await git(["rev-parse", "HEAD"])
        return CloudSession(provider: provider, folder: project.path, repository: CloudRepository(remote: "https://github.com/example/atlas")!, title: "Fix it", branch: branch,
            startBranch: "main", startCommit: commit, startedAt: Date().addingTimeInterval(-60))
    }
    var cloudGit: CloudGit { CloudGit(folder: project.path, environment: environment) }
    /// One commit on a branch of GitHub, without this project knowing.
    func push(_ branch: String, _ file: String, _ text: String, _ message: String, from start: String = "main") async throws {
        let copy = folder.appendingPathComponent("copy-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try await git(["clone", "-q", github.appendingPathComponent("atlas.git").path, copy.path], in: folder)
        if try await git(["ls-remote", "--heads", "origin", branch], in: copy).isEmpty { try await git(["switch", "-q", "-c", branch, "origin/\(start)"], in: copy) } else { try await git(["switch", "-q", branch], in: copy) }
        try Data(text.utf8).write(to: copy.appendingPathComponent(file))
        try await git(["add", "."], in: copy); try await git(["commit", "-q", "--allow-empty", "-m", message], in: copy); try await git(["push", "-q", "origin", branch], in: copy)
    }
    func remove() { try? FileManager.default.removeItem(at: folder) }
}
