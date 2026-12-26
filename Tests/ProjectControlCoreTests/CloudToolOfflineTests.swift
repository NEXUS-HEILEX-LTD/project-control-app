import Foundation
import Testing
@testable import ProjectControlCore

/// Opt-in: the owner's installed tools, for real, as far as they get without a
/// network, a sign-in, the Keychain, or a browser. `PROJECT_CONTROL_LIVE_OFFLINE=1`
/// runs them. It shows that the commands of this app are still taken, and that
/// the way through a terminal works. No session can begin this way, and nothing
/// leaves this Mac.
@Suite("Real tools before their clouds (opt-in)", .enabled(if: ProcessInfo.processInfo.environment["PROJECT_CONTROL_LIVE_OFFLINE"] == "1"), .timeLimit(.minutes(2)))
struct CloudToolOfflineTests {
    /// The tool behind a wall, in an empty home.
    private func configuration(_ provider: AgentProvider, _ place: CloudWorkshop, trusts: Bool = true) throws -> AgentRuntimeConfiguration {
        let inherited = ProcessInfo.processInfo.environment
        let tool = inherited["PROJECT_CONTROL_LIVE_\(provider.rawValue.uppercased())_EXECUTABLE"]
            ?? (provider == .claude ? FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/claude" : "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        try #require(FileManager.default.isExecutableFile(atPath: tool))
        let home = place.folder.appendingPathComponent("home"), script = place.folder.appendingPathComponent(provider.rawValue)
        let wall = "(version 1)(allow default)(deny network*)(deny process-exec (literal \"/usr/bin/open\") (literal \"/usr/bin/security\"))(deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\"))"
        try Data("#!/bin/sh\nexec /usr/bin/sandbox-exec -p '\(wall)' '\(tool)' \"$@\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        // Its first questions are answered, and nobody is signed in.
        let folder = place.project.path, both = trusts ? [folder, "/private" + folder] : []
        let settings: [String: Any] = ["hasCompletedOnboarding": true, "theme": "dark", "projects": Dictionary(uniqueKeysWithValues: both.map { ($0, ["hasTrustDialogAccepted": true]) })]
        try JSONSerialization.data(withJSONObject: settings).write(to: home.appendingPathComponent(".claude.json"))
        return AgentRuntimeConfiguration(provider: provider, executablePath: script.path,
            environment: place.environment.merging(["CLAUDE_CONFIG_DIR": home.path, "CODEX_HOME": home.path, "LANG": "en_US.UTF-8"]) { $1 })
    }

    @Test("Claude Code takes the task in a terminal, and asks for a sign-in")
    func claudeStarts() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let start = try await ClaudeCloudStart(CloudBrief.prompt("Say hello", branch: "claude/hello-abc234"), in: place.project.path, configuration: configuration(.claude, place), quiet: .seconds(20)).begin()
        guard case let .needsSignIn(words) = start else { Issue.record("\(start)"); return }
        #expect(words.contains("claude.ai sign-in"))
    }

    @Test("Claude Code asks about a folder that it does not know, and nobody answers for the owner")
    func claudeAsks() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let start = try await ClaudeCloudStart(CloudBrief.prompt("Say hello", branch: "claude/hello-abc234"), in: place.project.path, configuration: configuration(.claude, place, trusts: false), quiet: .seconds(6)).begin()
        guard case let .unclear(words) = start else { Issue.record("\(start)"); return }
        #expect(words.contains("Trust this folder?"))
    }

    @Test("A message to a session asks for a sign-in as well")
    func claudeSends() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let sent = try await ClaudeCloud.send("Say hello", to: "session_01HJKLMNOPQRSTUVWXYZ", in: place.folder.path, configuration: configuration(.claude, place))
        guard case .needsSignIn = sent else { Issue.record("\(sent)"); return }
    }

    @Test("Codex takes both commands, and asks for a sign-in", arguments: [nil, "01900000-aaaa-7bbb-8ccc-0123456789ab"])
    func codex(thread: String?) async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var last: CodexCloudRun.Event?
        for await event in try CodexCloudRun("Say hello", in: place.project.path, thread: thread, configuration: configuration(.codex, place)).start() { last = event }
        guard case .ended(.needsSignIn)? = last else { Issue.record("\(String(describing: last))"); return }
    }
}
