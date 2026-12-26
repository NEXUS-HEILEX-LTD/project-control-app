import AppKit
import ProjectControlCore
import SwiftUI
import UserNotifications

@main
struct ProjectControlApp: App {
    @NSApplicationDelegateAdaptor(ProjectControlAppDelegate.self) private var delegate
    @StateObject private var model = PortfolioModel()
    @Environment(\.openWindow) private var openWindow

    /// A test launch has a window and view choices of its own, so that it
    /// changes nothing the owner set up.
    private static let isTest = PortfolioModel.smokeReceiptURL() != nil
    static let windowID = isTest ? "test" : "main"
    static let viewChoices: UserDefaults = {
        let name = "app.projectcontrol.local.test"
        guard isTest, let own = UserDefaults(suiteName: name) else { return .standard }
        own.removePersistentDomain(forName: name)
        return own
    }()

    var body: some Scene {
        WindowGroup("Project Control", id: Self.windowID) {
            PortfolioRootView(model: model)
                .frame(minWidth: 980, minHeight: 680)
                .defaultAppStorage(Self.viewChoices)
                .onAppear {
                    delegate.model = model
                    delegate.openMainWindow = { openWindow(id: Self.windowID) }
                }
        }
        .defaultSize(width: 1_280, height: 860)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.open(.settings) }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) { NewCommands(model: model, sessions: model.sessions) }
            SidebarCommands()
            CommandGroup(before: .sidebar) { CheckCommand(model: model, sessions: model.sessions); Divider() }
            CommandGroup(replacing: .textEditing) { FindCommands(model: model) }
            CommandMenu("Session") { SessionCommands(model: model, center: model.center, sessions: model.sessions).defaultAppStorage(Self.viewChoices) }
            CommandMenu("Go") {
                ProjectCommands(model: model, sessions: model.sessions, center: model.center).defaultAppStorage(Self.viewChoices)
                Divider()
                ForEach(model.pages) { section in
                    let key = PortfolioSection.key(section)
                    if key < 10 {
                        Button(section.title) { model.open(section) }.keyboardShortcut(KeyEquivalent(Character(String(key))), modifiers: .command)
                    } else { Button(section.title) { model.open(section) } }
                }
            }
        }

        MenuBarExtra {
            MenuBarSummaryView(model: model)
        } label: {
            MenuBarLabel(sessions: model.sessions)
        }
    }
}

private struct NewCommands: View {
    let model: PortfolioModel
    @ObservedObject var sessions: SessionCenter

    var body: some View {
        Button("New Session") { model.newSession() }.keyboardShortcut("n")
        Button("New Task…") { model.writeTask() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(sessions.today.projects.isEmpty)
        Button("Go to Anything…") { model.showsSwitcher.toggle() }.keyboardShortcut("k")
    }
}

private struct CheckCommand: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter

    var body: some View {
        Button("Check Now") { model.checkNow() }.keyboardShortcut("r").disabled(!model.isPersistenceReady || sessions.isChecking)
    }
}

/// From one project to the next, and from tab to tab inside one.
private struct ProjectCommands: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let center: CommandCenter
    @AppStorage(ProjectList.orderKey) private var order = ProjectList.Order.activity
    @AppStorage(ProjectList.showsAllKey) private var showsAll = false

    var body: some View {
        Button("Next Tab") { model.moveTab(by: 1) }.keyboardShortcut(.tab, modifiers: .control)
        Button("Previous Tab") { model.moveTab(by: -1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
        Button("Next Project") { move(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
        Button("Previous Project") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
    }

    /// In the order of the sidebar.
    private func move(_ step: Int) {
        let list = ProjectList(sessions.today, choices: center.choices, open: model.place, showsAll: showsAll, order: order)
        list.next(to: model.place, by: step).map { model.go(to: $0, in: list) }
    }
}

private struct FindCommands: View {
    @ObservedObject var model: PortfolioModel

    var body: some View {
        let search = (model.openSession ?? model.openManager)?.search
        Button("Find…") { model.find() }.keyboardShortcut("f")
        Button("Find Earlier") { search?.move(-1) }.keyboardShortcut("g").disabled(search?.found.isEmpty != false)
        Button("Find Later") { search?.move(1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(search?.found.isEmpty != false)
    }
}

/// What the keyboard can do with the session that is open.
private struct SessionCommands: View {
    @ObservedObject var model: PortfolioModel
    let center: CommandCenter
    @ObservedObject var sessions: SessionCenter
    @AppStorage(Transcript.showsStepsKey) private var showsSteps = false
    @AppStorage(SessionPage.showsInspectorKey) private var showsInspector = false

    var body: some View {
        let session = model.openSession, any = session ?? model.openManager, waiting = sessions.today.needsAnswer + sessions.today.news
        Button("Next That Needs You") {
            let index = waiting.firstIndex { $0.id == session?.recordID }.map { ($0 + 1) % waiting.count } ?? 0
            sessions.open(waiting[index])
        }.keyboardShortcut("j").disabled(waiting.isEmpty || waiting.map(\.id) == [session?.recordID])
        Divider()
        Button("Stop") { if any?.isWorking == true { any?.stop() } else { any?.interrupt() } }.keyboardShortcut(".")
            .disabled(any?.canStop != true)
        Menu("Permissions") {
            ForEach(PermissionLevel.everyday) { level in
                Button { session?.setLevel(level) } label: { if session?.settings.level == level { Label(level.title, systemImage: "checkmark") } else { Text(level.title) } }
            }
        }.disabled(session == nil)
        Toggle("Show Every Step", isOn: $showsSteps).keyboardShortcut("o", modifiers: .control)
        Toggle("Show Changes and Details", isOn: $showsInspector).keyboardShortcut("i", modifiers: [.command, .option]).disabled(session == nil)
        Divider()
        Button("Continue in the Other Tool") { if let session { model.show(center.handOver(session)) } }.disabled(session?.rows.isEmpty != false)
        Button("Change the Last Prompt…") { if let session, let last = session.lastPromptID { model.tryAgain(last, of: session) } }.disabled(session?.lastPromptID == nil)
        Divider()
        Button("Back to the Page Behind") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
        Button("Close Here") { if let session { model.close(session) } }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(session == nil)
    }
}

@MainActor
final class ProjectControlAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: PortfolioModel?
    var openMainWindow: (() -> Void)?
    private var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Every session holds some files open, and there may be a hundred.
        MacRoom.allowManyFiles()
        // Folders left by "Open in Claude Code" before an earlier quit.
        WorkspaceModel.removeStaleOpenScripts()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if !event.modifierFlags.isDisjoint(with: [.command, .control]) { Self.refreshMenus() }
            return event
        }
        if SessionNotifier.isAvailable { UNUserNotificationCenter.current().delegate = self }
    }
    /// SwiftUI brings a menu up to date when it opens. A key does not open it
    /// and would meet it as it was then: grey, or for the session before.
    static func refreshMenus() {
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openMainWindow?() }
        sender.activate(ignoringOtherApps: true)
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if terminating { return .terminateLater }
        guard Self.mayStop(model.center.working, model.center.runningCommands) else { return .terminateCancel }
        terminating = true
        Task {
            model.pulls.letGo()
            model.routines.letGo()
            await model.cloud.letGo()
            await model.center.shutdown()
            model.storeRuns()
            await model.stopAutomaticRefresh()
            await model.workspace.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension ProjectControlAppDelegate {
    /// Sessions work inside this app, so quitting stops them. The owner has to
    /// say so first.
    private static func mayStop(_ working: [LiveSession], _ commands: [ShellRun]) -> Bool {
        guard !working.isEmpty || !commands.isEmpty, !UIAuditLaunchConfiguration.isRequested, PortfolioModel.smokeReceiptURL() == nil else { return true }
        let alert = NSAlert(), names = working.map(\.title) + commands.map { "! " + ApplicationVisibleText.shown(String($0.command.prefix(80))) }
        let sessions = working.count == 1 ? "One session is still working" : "\(working.count) sessions are still working"
        let own = commands.count == 1 ? "a command of yours" : "\(commands.count) commands of yours"
        alert.messageText = commands.isEmpty ? sessions : (working.isEmpty ? own.capitalizedFirst + (commands.count == 1 ? " is still running" : " are still running") : sessions + ", and \(own) too")
        alert.informativeText = names.prefix(5).map { "• " + $0 }.joined(separator: "\n") + (names.count > 5 ? "\n• and \(names.count - 5) more" : "")
            + "\n\nThey stop when Project Control quits." + (working.isEmpty ? "" : " What the sessions have done so far stays, and you can go on with them later.")
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Stop and Quit")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// A click on a notification goes straight to the session it is about.
extension ProjectControlAppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.content.userInfo[SessionNotifier.sessionKey] as? String
        await openNotified(id)
    }

    private func openNotified(_ id: String?) {
        guard let model else { return }
        model.open(notified: id)
        openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }
}
