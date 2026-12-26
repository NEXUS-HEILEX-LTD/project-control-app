import AppKit
import ProjectControlCore
@testable import ProjectControlApp
import SwiftUI
import Testing

/// The window can be 980 points wide and its sidebar 420: then a page has 560.
@MainActor
@Suite("The narrowest page there can be", .serialized)
struct NarrowWindowTests {
    /// The controls of a page that lie, in part or whole, outside of it.
    private func outside(_ view: some View, width: CGFloat = 560) async -> (count: Int, outside: [String]) {
        let size = NSRect(x: 40_000, y: 40_000, width: width, height: 900)
        let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentViewController = NSHostingController(rootView: view.frame(width: width, height: 900))
        window.setFrame(size, display: true); window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
        try? await Task.sleep(for: .milliseconds(400))
        window.contentView?.layoutSubtreeIfNeeded()
        func controls(_ view: NSView) -> [NSView] {
            (view is NSControl || view is NSTextView ? [view] : []) + view.subviews.filter { !$0.isHidden }.flatMap(controls)
        }
        let all = window.contentView.map(controls) ?? []
        return (all.count, all.compactMap { control in
            let place = control.convert(control.bounds, to: nil)
            return place.minX < -1 || place.maxX > width + 1 ? "\(type(of: control)) from \(Int(place.minX)) to \(Int(place.maxX))" : nil
        })
    }

    @Test("Every control lies inside the page")
    func inside() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let model = place.model, center = model.center
        await model.addApprovedRoots([place.root])
        await model.workspace.setEngineAccess(true)
        model.workspace.updateSessions { $0.isEnabled = true }
        let project = try #require(model.projects.first)
        model.workspace.newPlan(projectID: project.id, provider: .codex)
        for (name, found) in await [
            ("Home", outside(HomeView(model: model))), ("Projects", outside(ProjectsView(model: model))),
            ("a project", outside(ProjectPage(model: model, project: project))), ("Tasks", outside(WorkView(model: model))),
            ("Tokens", outside(UsageView(model: model))), ("the plans", outside(ManagerView(workspace: model.workspace, center: center))), ("the Manager", outside(ManagerPage(model: model))),
            ("Settings", outside(WorkspaceSettingsView(model: model))),
        ] {
            print("NARROW", name, found.count, found.outside)
            #expect(found.outside.isEmpty, "\(name)")
        }
        // With its side column open, a session has as little as this.
        center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        let asks = center.new(.claude, in: place.atlas), done = center.new(.codex, in: place.atlas)
        asks.send(text: "permission"); done.send(text: "hello")
        try #require(await place.waitUntil { asks.hasRequest && !done.isWorking && done.context != nil })
        for (name, found) in await [("a session that asks", outside(SessionPage(model: model, session: asks), width: 332)), ("a session", outside(SessionPage(model: model, session: done), width: 332))] {
            print("NARROW", name, found.count, found.outside)
            #expect(found.outside.isEmpty, "\(name)")
        }
        await center.shutdown()
    }

    @Test("The buttons of a card go on in the next line before one of them would be cut")
    func buttons() {
        // The permission to run a command: a link, the gap, and three answers.
        let card: [CGFloat?] = [125, nil, 91, 125, 90]
        typealias Line = ActionRow.Line
        #expect(ActionRow.lines(card, in: 500) == [Line(left: [0], right: [2, 3, 4])])
        #expect(ActionRow.lines(card, in: 440) == [Line(left: [0]), Line(right: [2, 3, 4])])
        #expect(ActionRow.lines(card, in: 252) == [Line(left: [0]), Line(right: [2, 3]), Line(right: [4])])
        #expect(ActionRow.lines(card, in: 100).count == 4)
        #expect(ActionRow.lines([nil, 40, 60], in: 300) == [Line(right: [1, 2])])
        #expect(ActionRow.lines([40, 60], in: 300) == [Line(left: [0, 1])])
    }

    @Test("The table of projects leaves the names their room, however wide the page is")
    func names() {
        for width in stride(from: CGFloat(500), through: 1_100, by: 10) {
            // The columns beside the name, the gaps between them, and the margins.
            let beside = ActivityStrip.width(ProjectTable.days(in: width)) + 84 + 104 + 3 * 16 + 2 * 12
            #expect(width - beside >= 135, "\(width)")
        }
        #expect([500, 700, 1_000].map { ProjectTable.days(in: $0) } == [7, 14, 30])
    }
}
