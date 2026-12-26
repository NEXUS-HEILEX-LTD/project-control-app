import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Draws what the owner sees of the cloud, off the screen, in light and dark.
@Suite("What a session in the cloud looks like", .timeLimit(.minutes(10)))
@MainActor
struct CloudViewTests {
    @Test("Its page, the command line, and the window about what leaves this Mac are drawn in light and dark")
    func drawn() async throws {
        let rig = try await CloudRig(["FIXTURE_CLOUD_WORK": "steps"]), model = rig.place.model, cloud = rig.cloud
        var page: CloudSession { cloud.sessions[0] }
        _ = try await rig.start("Fix the login page, and say why it broke.", with: .codex)
        #expect(await rig.wait(page.id, .done, commits: 2))
        #expect(try await cloud.bringHome(page.id, opens: false) == .beside(branch: page.branch, reason: ""))
        try draw("codex-done", CloudPage(model: model, session: page))

        rig.place.environment["FIXTURE_CLOUD_WORK"] = "needs"
        _ = try await rig.start("Rename the export, and keep the old name for a while.")
        #expect(await rig.wait(page.id, .needsOwner, commits: 1))
        cloud.talk(page.id) { $0.problem = "Claude Code says: cloud session is archived and cannot accept new messages" }
        try draw("claude-needs", CloudPage(model: model, session: page))

        rig.place.environment["FIXTURE_CLOUD_WORK"] = "goon"
        #expect(await cloud.answer("The first", to: page.id) == nil)
        #expect(await rig.wait(page.id, .paused, commits: 2))
        try draw("claude-paused", CloudPage(model: model, session: page))

        rig.place.environment["FIXTURE_CLOUD_WORK"] = "none"
        _ = try await rig.start("Write the tests that are missing.")
        #expect(await rig.wait(page.id, .working))
        try draw("claude-working", CloudPage(model: model, session: page))

        rig.place.environment["FIXTURE_CLOUD_START"] = "asks"
        _ = try await rig.start("Sort the settings.")
        #expect(await rig.place.waitUntil { !cloud.talk(page.id).progress.isEmpty })
        try draw("claude-starting", CloudPage(model: model, session: page))
        #expect(await cloud.stop(page.id) == nil)

        rig.place.environment["FIXTURE_CLOUD_START"] = "breaks"
        _ = try await rig.start("Look for texts that nobody can read.")
        #expect(await rig.wait(page.id, .unclear))
        try draw("claude-unclear", CloudPage(model: model, session: page))
        rig.place.environment["FIXTURE_CLOUD_START"] = "refused"
        _ = try await rig.start("Look for texts that nobody can read.")
        #expect(await rig.wait(page.id, .failed))
        try draw("claude-failed", CloudPage(model: model, session: page))

        // The command line, before and with an obstacle.
        try Data("mine\n".utf8).write(to: URL(fileURLWithPath: rig.atlas).appendingPathComponent("README.md"))
        let desk = model.center.desk
        desk.choose(folders: [rig.atlas]); desk.choose(tools: [.claude])
        cloud.choose(true, for: desk)
        await cloud.renewChecks(for: desk)
        try draw("line", PromptLine(model: model).padding(24), size: CGSize(width: 820, height: 260))
        desk.choose(folders: [rig.harbor])
        await cloud.renewChecks(for: desk)
        try draw("line-obstacle", PromptLine(model: model).padding(24), size: CGSize(width: 820, height: 260))
        try draw("sheet", CloudSheet(question: CloudQuestion(tools: [.claude]) {}, cloud: cloud), size: CGSize(width: 540, height: 660))
        try draw("sheet-both", CloudSheet(question: CloudQuestion(tools: AgentProvider.allCases), cloud: cloud), size: CGSize(width: 540, height: 660))

        // Home and the panel, with all of them.
        try draw("home", PortfolioRootView(model: model), size: CGSize(width: 1_180, height: 760))
        await rig.close()
    }

    /// Every view has to show something, and dark is not light.
    private func draw(_ name: String, _ view: some View, size: CGSize = CGSize(width: 900, height: 700)) throws {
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
}
