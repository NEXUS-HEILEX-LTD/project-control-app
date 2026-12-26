import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// The list of projects, with real clicks. Its window is off the screen, and
/// never comes to the front.
@MainActor @Suite("The list of projects", .serialized)
struct SidebarTests {
    /// The button goes up again as soon as something waits for that. An event
    /// that is posted instead ends the run loop, and with it the tests.
    private final class Window: NSWindow {
        var up: NSEvent?
        override func trackEvents(matching mask: NSEvent.EventTypeMask, timeout: TimeInterval, mode: RunLoop.Mode, handler: (NSEvent?, UnsafeMutablePointer<ObjCBool>) -> Void) {
            var isOver: ObjCBool = false
            handler(up, &isOver)
            up = nil
            if !isOver.boolValue { handler(nil, &isOver) }
        }
    }

    @MainActor
    final class List {
        private let window: Window
        init(_ model: PortfolioModel) async throws {
            window = Window(contentRect: NSRect(x: 40_000, y: 40_000, width: 268, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.alphaValue = 0; window.collectionBehavior = [.transient, .ignoresCycle]
            window.contentViewController = NSHostingController(rootView: Sidebar(model: model).frame(width: 268, height: 600))
            window.setFrameOrigin(NSPoint(x: 40_000, y: 40_000))
            window.orderFrontRegardless()
            for _ in 0..<3_000 where (table?.numberOfRows ?? 0) < 3 { try await Task.sleep(for: .milliseconds(20)) }
            _ = try #require(table)
        }
        func close() { window.orderOut(nil); window.contentViewController = nil; window.close() }

        private var table: NSTableView? {
            var next = [window.contentView].compactMap(\.self)
            while let view = next.popLast() { if let table = view as? NSTableView { return table }; next += view.subviews }
            return nil
        }
        var count: Int { table?.numberOfRows ?? 0 }

        /// On the name in a row, counted with the headings.
        func click(_ row: Int, down: CGFloat = 14, times: Int = 1) async {
            // The list follows what changed before.
            try? await Task.sleep(for: .milliseconds(150))
            guard let table, row < table.numberOfRows else { Issue.record("There is no such row"); return }
            let frame = table.rect(ofRow: row), place = table.convert(NSPoint(x: frame.minX + 90, y: frame.minY + down), to: nil)
            let counted = Sidebar.clickCount; defer { Sidebar.clickCount = counted }
            for count in 1...times {
                Sidebar.clickCount = { count }
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0)
                }
                window.up = event(.leftMouseUp)
                if let down = event(.leftMouseDown) { window.sendEvent(down) }
                if let up = window.up { window.up = nil; window.sendEvent(up) }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func record(_ title: String, _ folder: String, _ activity: AgentSessionActivity) -> AgentSessionRecord {
        AgentSessionRecord(provider: .codex, nativeID: "thread-" + title, title: title, folder: folder, activity: activity, startedAt: Date().addingTimeInterval(-3_600),
            lastActivityAt: Date().addingTimeInterval(-60), isOpen: activity != .past)
    }

    @Test("A click opens the task that a project names, also in the project the owner is in already")
    func clicks() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let model = place.model
        await model.addApprovedRoots([place.root])
        await model.workspace.setEngineAccess(true)
        model.workspace.updateSessions { $0.isEnabled = true }
        let atlas = try #require(place.project("atlas")?.id), harbor = try #require(place.project("harbor")?.id)
        let sessions = [record("Tiles", place.atlas, .working), record("Old", place.atlas, .past), record("Links", place.root.appendingPathComponent("harbor").path, .past)]
        model.sessions.show(AgentSessionCatalog(sessions: sessions, sources: [.codex: AgentSessionSourceState(status: .ok, checkedAt: Date(), sessionCount: 3)]))
        let list = try await List(model); defer { list.close() }
        // Home, the Manager, "Working", atlas, "Projects", harbor, and the way to all.
        #expect(list.count == 7)
        await list.click(3)
        #expect(model.openSession?.title == "Tiles" && model.place == .project(atlas))
        // The row says what goes on, and leads there from the project's page,
        // and from another session of it.
        model.show(atlas); await list.click(3)
        #expect(model.openSession?.title == "Tiles")
        model.sessions.open(sessions[1]); await list.click(3)
        #expect(model.openSession?.title == "Tiles")
        // It is on the screen already.
        await list.click(3)
        #expect(model.openSession?.title == "Tiles")

        // Where nothing goes on: to where it was left, and then to its page.
        await list.click(5)
        #expect(model.openSession == nil && model.place == .project(harbor))
        model.sessions.open(sessions[2])
        await list.click(0)
        #expect(model.openSession == nil && model.place == .page(.home))
        await list.click(1)
        #expect(model.place == .page(.manager) && !model.showsPlans)
        await list.click(5, times: 2)
        #expect(model.openSession?.title == "Links")
        await list.click(5)
        #expect(model.openSession == nil && model.place == .project(harbor))
        await model.center.shutdown()
    }

    @Test("What stands in the open project's row still does what it does, and a task of its own opens that one")
    func inside() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let model = place.model
        await model.addApprovedRoots([place.root])
        await model.workspace.setEngineAccess(true)
        model.workspace.updateSessions { $0.isEnabled = true }
        let atlas = try #require(place.project("atlas")?.id)
        let sessions = [record("Tiles", place.atlas, .needsAnswer), record("Legend", place.atlas, .working)]
        model.sessions.show(AgentSessionCatalog(sessions: sessions, sources: [.codex: AgentSessionSourceState(status: .ok, checkedAt: Date(), sessionCount: 2)]))
        model.show(atlas)
        let list = try await List(model); defer { list.close() }
        // The second line below the name.
        await list.click(3, down: 46)
        #expect(model.openSession?.title == "Legend")
        // Beside it, the row leads to what is most urgent.
        await list.click(3)
        #expect(model.openSession?.title == "Tiles")
        await model.center.shutdown()
    }
}
