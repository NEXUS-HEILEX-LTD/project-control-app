import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Draws a view off the screen, in light and dark. It has to show something, and
/// dark is not light.
@MainActor
func draw(_ name: String, _ view: some View, size: CGSize = CGSize(width: 900, height: 700)) throws {
    var pictures: [Data] = []
    for look in [NSAppearance.Name.aqua, .darkAqua] {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40_000, y: 40_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true; window.collectionBehavior = [.transient, .ignoresCycle]
        window.appearance = NSAppearance(named: look)
        window.contentViewController = NSHostingController(rootView: view.frame(width: size.width, height: size.height).background(Palette.canvas))
        window.setContentSize(size); window.setFrameOrigin(CGPoint(x: 40_000, y: 40_000)); window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        let content = try #require(window.contentView), picture = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        #expect(colours(in: picture) > 12, "\(name) shows nothing")
        let data = try #require(picture.representation(using: .png, properties: [:]))
        pictures.append(data)
        // For whoever wants to look at them.
        if let folder = ProcessInfo.processInfo.environment["PROJECT_CONTROL_PICTURES"] {
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(look == .aqua ? "light" : "dark").png"))
        }
    }
    #expect(pictures[0] != pictures[1])
}

private func colours(in picture: NSBitmapImageRep) -> Int {
    var found: Set<Int> = []
    for y in stride(from: 0, to: picture.pixelsHigh, by: 5) {
        for x in stride(from: 0, to: picture.pixelsWide, by: 5) {
            guard let colour = picture.colorAt(x: x, y: y) else { continue }
            found.insert(Int(colour.redComponent * 31) << 10 | Int(colour.greenComponent * 31) << 5 | Int(colour.blueComponent * 31))
        }
    }
    return found.count
}

/// A folder of its own with two projects in it, encrypted storage in memory,
/// and a stand-in for both tools. Nothing here opens a window, a browser, or
/// the Keychain, starts a real tool, or writes outside the folder.
@MainActor
final class TestPlace {
    /// Which stand-in plays Codex and Claude Code.
    enum Engine: String {
        /// Says who is signed in, lists sessions, and answers the Manager.
        case lists = "coding-engine.py"
        /// Holds live sessions.
        case sessions = "live-engine.py"
    }

    /// With the names the tools report: links are resolved.
    let folder: URL
    /// The folder that holds the projects.
    let root: URL
    let store: ProjectControlStore
    private(set) var model: PortfolioModel
    private var earlier: [PortfolioModel] = []
    /// Set by a test for the stand-in, on top of its own environment.
    var environment: [String: String] = [:]
    /// Something else in place of the stand-in.
    var executable: String?
    var engine: Engine
    /// What would have opened in the owner's browser.
    private(set) var openedPages: [URL] = []
    /// How often the app came to the front again.
    private(set) var returns = 0
    private let claudeFolder: String

    init(_ engine: Engine = .lists, claudeFolder: String = "code/atlas") async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pc-place-\(UUID().uuidString)", isDirectory: true)
        for name in ["code", "notes", "claude-home", "shell-home"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        folder = base.resolvingSymlinksInPath().standardizedFileURL
        root = folder.appendingPathComponent("code", isDirectory: true)
        self.engine = engine
        self.claudeFolder = claudeFolder
        store = try ProjectControlStore(inMemoryWithCipher: AESGCMCipher(keyData: Data(repeating: 7, count: 32)))
        model = PortfolioModel(snapshotWriter: DiscardingSnapshotWriter())
        for name in ["atlas", "harbor"] { try await repository(name) }
        model = newModel()
        try await model.open(store)
    }

    /// The app as it would start again with the same storage.
    func newModel() -> PortfolioModel {
        let model = PortfolioModel(snapshotWriter: DiscardingSnapshotWriter())
        model.workspace.planningFolder = folder.appendingPathComponent("planning", isDirectory: true)
        // As in a build with the token companion.
        model.workspace.hasTokenCounter = true
        // Sessions hold on to their model without owning it, so both stay
        // until the test process ends.
        model.workspace.runtimeConfigurationOverride = { self.configuration($0) }
        model.center.openPage = { self.openedPages.append($0) }
        model.center.comeBack = { self.returns += 1 }
        model.center.farewell = .milliseconds(200)
        // How busy the real Mac is changes nothing.
        model.fleet.room = { MacRoom(memory: 48 << 30, processors: 16) }
        // Branches of their own have their folders here, and beside the projects.
        model.copies.home = folder.appendingPathComponent("copies", isDirectory: true)
        // GitHub's own program, which would know the owner, is never used.
        model.pulls.findTool = { _ in nil }
        model.pulls.openTerminal = { _ in false }
        // The owner's own start files are never read.
        let home = folder.appendingPathComponent("shell-home").path
        model.center.shellCommand = { ShellCommand($0, folder: $1, shell: "/bin/zsh", environment: ["HOME": home, "ZDOTDIR": home, "PATH": "/usr/bin:/bin"]) }
        return model
    }

    /// The same, and from now on it is the one the test asks. The one before stays
    /// as well: what it was doing may go on for a moment.
    func restart() -> PortfolioModel { earlier.append(model); model = newModel(); return model }

    private func configuration(_ provider: AgentProvider) -> AgentRuntimeConfiguration {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RuntimeFixtures")
        return AgentRuntimeConfiguration(provider: provider, executablePath: executable ?? fixtures.appendingPathComponent(engine.rawValue).path, environment: [
            "PATH": "/usr/bin:/bin", "FIXTURE_PROVIDER": provider.rawValue, "FIXTURE_WORKSPACE": folder.appendingPathComponent(claudeFolder).path,
            "FIXTURE_LOG": log.path, "CLAUDE_CONFIG_DIR": claudeHome.path,
        ].merging(environment) { $1 })
    }

    var claudeHome: URL { folder.appendingPathComponent("claude-home", isDirectory: true) }
    private var log: URL { folder.appendingPathComponent("log.jsonl") }

    /// What the live stand-in was started with ("start") or told ("in").
    func heard(_ kind: String) -> [RuntimeJSON] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? RuntimeJSON.parse(Data($0.utf8)) }
            .filter { $0["kind"].stringValue == kind }.map { $0["value"] }
    }

    /// What reached the tools, in order. Codex may get one twice: for the turn
    /// that runs, and as a turn of its own when that one is over just then.
    var prompts: [String] {
        var seen = Set<String>()
        return heard("in").compactMap { message in
            let isClaude = message["type"].stringValue == "user", values = message["params"]
            guard isClaude || ["turn/start", "turn/steer"].contains(message["method"].stringValue ?? ""),
                  seen.insert((isClaude ? message["uuid"] : values["clientUserMessageId"]).stringValue ?? "").inserted else { return nil }
            // A command the owner ran stands in a block before the prompt.
            return isClaude ? message["message"]["content"].arrayValue?.last?["text"].stringValue : values["input"].arrayValue?.first?["text"].stringValue
        }
    }

    /// Commands of the owner that reached the tools, in the form each gets.
    var toldRuns: [String] {
        heard("in").flatMap { message -> [String] in
            if message["type"].stringValue == "user" { return (message["message"]["content"].arrayValue ?? []).dropLast().compactMap { $0["text"].stringValue } }
            guard message["method"].stringValue == "thread/inject_items" else { return [] }
            return (message["params"]["items"].arrayValue ?? []).compactMap { $0["content"].arrayValue?.first?["text"].stringValue }
        }
    }

    func forgetLog() { try? FileManager.default.removeItem(at: log) }

    func repository(_ name: String, in parent: URL? = nil) async throws {
        let url = (parent ?? root).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("# \(name)\n".utf8).write(to: url.appendingPathComponent("README.md"))
        for arguments in [["init", "-q", "-b", "main"], ["add", "."],
                          ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-q", "-m", "fixture"]] { try await Self.git(arguments, at: url) }
    }

    @discardableResult
    func git(_ arguments: [String], in name: String) async throws -> String { try await Self.git(arguments, at: root.appendingPathComponent(name, isDirectory: true)) }
    @discardableResult
    func git(_ arguments: [String], at folder: String) async throws -> String { try await Self.git(arguments, at: URL(fileURLWithPath: folder, isDirectory: true)) }

    /// It holds no thread while Git works: on the main thread, all other tests
    /// would wait as well.
    @discardableResult
    private static func git(_ arguments: [String], at url: URL) async throws -> String {
        let answer = try await CloudProcess.run("/usr/bin/git", arguments, in: url.path,
            environment: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"], timeout: 120)
        try #require(answer.code == 0, "git \(arguments.joined(separator: " ")): \(answer.errors)")
        return answer.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// It returns as soon as it is so. The limit is for a Mac that is very busy.
    func waitUntil(_ timeout: Duration = .seconds(60), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    nonisolated func remove() { try? FileManager.default.removeItem(at: folder) }
}

private struct DiscardingSnapshotWriter: SnapshotWriting {
    func write(_ snapshot: AgentSnapshot) throws {}
}
