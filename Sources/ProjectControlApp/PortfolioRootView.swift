import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

struct PortfolioRootView: View {
    @ObservedObject var model: PortfolioModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if UIAuditLaunchConfiguration.isRequested,
               !UIAuditLaunchConfiguration.isValid {
                ContentUnavailableView {
                    Label(
                        "UI audit configuration rejected",
                        systemImage: "exclamationmark.shield"
                    )
                } description: {
                    Text(
                        "The audit fixtures, database, receipt, and Keychain service must share one private temporary directory."
                    )
                }
                .accessibilityIdentifier(
                    "project-control.ui-audit-invalid-configuration"
                )
            } else if model.isPersistenceLoading {
                ProgressView("Opening your records…").frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.canvas)
                    .accessibilityIdentifier("project-control.persistence-loading")
            } else if let persistenceError = model.persistenceError {
                PersistenceRecoveryView(model: model, message: persistenceError)
            } else {
                NavigationSplitView {
                    Sidebar(model: model)
                } detail: {
                    if let session = model.openSession { SessionPage(model: model, session: session).id(session.id) }
                    else if let session = model.openCloudSession { CloudPage(model: model, session: session).id(session.id) } else { page }
                }
                .overlay { if model.showsSwitcher { switcher } }
                .modifier(SignInWindow(center: model.center))
                .modifier(CloudWindow(cloud: model.cloud))
                .modifier(CopyWindow(copies: model.copies))
                .modifier(PullWindows(pulls: model.pulls, copies: model.copies))
                .modifier(ProjectDialogs(model: model))
            }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            model.refreshFreshness()
            Task { await model.workspace.tick() }
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            model.refreshFreshness()
            Task { await model.refreshAfterReturning() }
            Task { await model.workspace.tick() }
        }
        .task {
            guard
                !UIAuditLaunchConfiguration.isRequested
                    || UIAuditLaunchConfiguration.isValid
            else {
                return
            }
            await model.preparePersistence()
            await runUISmokeIfRequested()
        }
    }

    @ViewBuilder private var page: some View {
        switch model.selection {
        case .home: HomeView(model: model)
        case .projects: ProjectsView(model: model)
        case .work: WorkView(model: model)
        case .usage: UsageView(model: model)
        case .manager:
            if model.showsPlans {
                ManagerView(workspace: model.workspace, center: model.center, openSettings: { model.open(.settings) }, command: { model.commandAll($0) }, back: { model.showsPlans = false })
            } else { ManagerPage(model: model) }
        case .attention: AttentionView(model: model)
        case .overview: OverviewView(model: model)
        case .relationships: RelationshipsView(model: model)
        case .reports: ReportsView(model: model)
        case .sources: SourcesView(model: model)
        case .settings: WorkspaceSettingsView(model: model)
        }
    }

    private var switcher: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { model.showsSwitcher = false }.accessibilityHidden(true)
            QuickSwitcher(model: model) { model.showsSwitcher = false }.padding(.top, 90).padding(.horizontal, 20)
        }
    }

    @MainActor
    private func runUISmokeIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let outputURL = PortfolioModel.smokeReceiptURL() else {
            return
        }

        var visitedSections: [String] = []
        if arguments.contains("--workspace-flow") {
            visitedSections.append(await model.runWorkspaceFlowSmoke())
        }
        for section in model.pages {
            model.selection = section
            try? await Task.sleep(for: .milliseconds(100))
            visitedSections.append(section.rawValue)
        }

        let persistenceStatus = model.isPersistenceReady
            ? "persistence-ready"
            : "persistence-locked"
        let receipt = (
            ["project-control-ui-smoke-v1", persistenceStatus]
                + visitedSections
        )
            .joined(separator: "\n") + "\n"
        try? Data(receipt.utf8).write(to: outputURL, options: .atomic)
    }
}

struct PersistenceRecoveryView: View {
    @ObservedObject var model: PortfolioModel
    let message: String
    @State private var isChoosingRestore = false
    @State private var pendingRestoreURL: URL?
    @State private var isConfirmingRestore = false
    @State private var recoveryCode = ""
    @State private var isChoosingRecoveryKit = false
    @State private var pendingRecoveryKitURL: URL?
    @State private var isConfirmingRecoveryKit = false

    private var isKeyWithheld: Bool { message == PortfolioModel.keyWithheldMessage }

    @ViewBuilder private var retry: some View {
        let button = Button("Try again") { Task { await model.retryPersistence() } }
            .help("Reads the key in the Keychain and opens the storage again")
            .accessibilityIdentifier("project-control.recovery-retry")
        if isKeyWithheld { button.buttonStyle(.bordered) } else { button.buttonStyle(.borderedProminent) }
    }

    var body: some View {
        Page(maximumWidth: 620, isCentered: true) { _ in
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(Palette.needsYou)
                    .frame(width: 64, height: 64).background(Palette.needsYou.opacity(0.14), in: Circle()).accessibilityHidden(true)
                Text("Your records are locked").font(.system(size: 24, weight: .semibold))
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityIdentifier("project-control.recovery-message")
                HStack(spacing: 10) {
                    if isKeyWithheld {
                        Button("Let macOS ask…") { Task { await model.retryPersistence(askingOwner: true) } }
                            .buttonStyle(.borderedProminent)
                            .help("macOS shows its own window. Project Control never sees what you type there.")
                            .accessibilityIdentifier("project-control.recovery-ask")
                    }
                    retry
                }
                .controlSize(.large).disabled(model.isManagingPersistence)
            }
            .frame(maxWidth: .infinity).padding(.top, 28)
            PanelSection("If the key is lost", footer: "Whatever you choose is checked completely before it replaces anything.") {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("From a backup").fontWeight(.medium)
                        Text("Works while the original key is still in this Mac's Keychain.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore backup…") {
                        if UIAuditLaunchConfiguration.isRequested {
                            guard let backup = UIAuditLaunchConfiguration
                                .existingArtifact(.backup) else { return }
                            pendingRestoreURL = backup
                            isConfirmingRestore = true
                        } else {
                            isChoosingRestore = true
                        }
                    }
                    .disabled(model.isManagingPersistence)
                    .accessibilityIdentifier("project-control.recovery-restore")
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("From a recovery kit").fontWeight(.medium)
                        Text("Restores the records and their key. Enter the code you stored apart from the kit.").font(.callout).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        SecureField("43-character recovery code", text: $recoveryCode)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Recovery code")
                            .accessibilityHint("Enter the 43-character code stored separately from the recovery kit.")
                            .accessibilityIdentifier("project-control.recovery-code")
                        Button("Restore kit…") {
                            if UIAuditLaunchConfiguration.isRequested {
                                guard let recoveryKit = UIAuditLaunchConfiguration
                                    .existingArtifact(.recoveryKit) else { return }
                                pendingRecoveryKitURL = recoveryKit
                                isConfirmingRecoveryKit = true
                            } else {
                                isChoosingRecoveryKit = true
                            }
                        }
                        .disabled(model.isManagingPersistence || (try? RecoveryCode(encoded: recoveryCode)) == nil)
                        .accessibilityIdentifier("project-control.recovery-kit-restore")
                    }
                }
            }
            if let activity = model.persistenceActivityMessage {
                Notice(activity, kind: .information).accessibilityIdentifier("project-control.recovery-activity")
            }
        }
        .accessibilityIdentifier("project-control.persistence-recovery")
        .fileImporter(
            isPresented: $isChoosingRestore,
            allowedContentTypes: [UTType(filenameExtension: "sqlite") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let backupURL = urls.first else {
                return
            }
            pendingRestoreURL = backupURL
            isConfirmingRestore = true
        }
        .fileImporter(
            isPresented: $isChoosingRecoveryKit,
            allowedContentTypes: [
                UTType(filenameExtension: "pcrk") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result,
                  let artifactURL = urls.first else {
                return
            }
            pendingRecoveryKitURL = artifactURL
            isConfirmingRecoveryKit = true
        }
        .confirmationDialog(
            "Restore this backup?",
            isPresented: $isConfirmingRestore,
            titleVisibility: .visible
        ) {
            Button("Restore backup", role: .destructive) {
                guard let pendingRestoreURL else { return }
                Task { await model.restoreBackup(from: pendingRestoreURL) }
                self.pendingRestoreURL = nil
            }
            .accessibilityIdentifier(
                "project-control.recovery-backup-confirm"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingRestoreURL = nil
            }
            .accessibilityIdentifier(
                "project-control.recovery-backup-cancel"
            )
        } message: {
            Text(RestoreText.backup(pendingRestoreURL))
        }
        .confirmationDialog(
            "Restore this recovery kit?",
            isPresented: $isConfirmingRecoveryKit,
            titleVisibility: .visible
        ) {
            Button("Restore recovery kit", role: .destructive) {
                guard let pendingRecoveryKitURL else { return }
                let submittedCode = recoveryCode
                self.pendingRecoveryKitURL = nil
                Task {
                    await model.restoreRecoveryKit(
                        from: pendingRecoveryKitURL,
                        recoveryCode: submittedCode
                    )
                }
            }
            .accessibilityIdentifier(
                "project-control.recovery-kit-confirm"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingRecoveryKitURL = nil
            }
            .accessibilityIdentifier(
                "project-control.recovery-kit-cancel"
            )
        } message: {
            Text(RestoreText.kit(pendingRecoveryKitURL))
        }
    }
}

/// The menu bar: how many sessions wait and run, and the way to each of them.
struct MenuBarSummaryView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @Environment(\.openWindow) private var openWindow

    init(model: PortfolioModel) { self.model = model; sessions = model.sessions }

    var body: some View {
        let waiting = sessions.today.needsAnswer + sessions.today.news
        if sessions.isEnabled {
            Section(waiting.isEmpty ? "Nothing waits for you" : "Needs you") {
                ForEach(waiting.prefix(8)) { item($0) }
            }
            Section(sessions.today.working.isEmpty ? "No session is running" : "Working now") {
                ForEach(sessions.today.working.prefix(8)) { item($0) }
            }
            Divider()
        }
        Button("New Session") { show { model.newSession() } }.keyboardShortcut("n")
        Button("Open Project Control") { show() }.keyboardShortcut("o")
        Button("Quit Project Control") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func item(_ session: AgentSessionRecord) -> some View {
        let project = sessions.project(for: session).map { model.projectName($0) + ": " } ?? ""
        return Button { show { sessions.open(session) } } label: {
            Image(systemName: SessionText.symbol(session.activity))
            Text("\(project)\(session.title.prefix(60))")
            Text(LiveStatusText.text(session, model.center.session(session.id)).prefix(80))
        }
    }

    /// The window may be closed or behind other apps.
    private func show(_ change: () -> Void = {}) {
        change()
        openWindow(id: ProjectControlApp.windowID)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The menu bar icon with the number of sessions that wait for the owner.
struct MenuBarLabel: View {
    @ObservedObject var sessions: SessionCenter
    var body: some View {
        let count = sessions.waitingCount
        Label(count == 0 ? "Project Control" : "\(count)", systemImage: count == 0 ? "tray" : "tray.full.fill")
            .labelStyle(.titleAndIcon)
            .accessibilityLabel(count == 0 ? "Project Control, nothing waits for you" : "Project Control, \(count.of("session")) \(count == 1 ? "waits" : "wait") for you")
    }
}

/// The pages, in the order of the Go menu. The first nine have Command-1 to
/// Command-9, also where one of them is not there.
enum PortfolioSection: String, CaseIterable, Identifiable {
    case home, projects, work, usage, manager
    case attention, overview, relationships, reports, sources, settings

    static let everyDay: [PortfolioSection] = [.home, .projects, .work, .usage, .manager]
    /// Everything else but Settings, which has a row of its own at the foot of
    /// the sidebar.
    static var records: [PortfolioSection] { allCases.filter { !everyDay.contains($0) && $0 != .settings } }
    /// The digit that opens it with Command.
    static func key(_ section: PortfolioSection) -> Int { (allCases.firstIndex(of: section) ?? 0) + 1 }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .projects: "Projects"
        case .work: "Tasks"
        case .usage: "Tokens"
        case .manager: "Manager"
        case .attention: "Attention"
        case .overview: "Evidence"
        case .relationships: "Relationships"
        case .reports: "Reports"
        case .sources: "Sources & Privacy"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .projects: "square.grid.2x2"
        case .work: "checklist"
        case .usage: "chart.bar.xaxis"
        case .manager: "brain"
        case .attention: "exclamationmark.bubble"
        case .overview: "checkmark.seal"
        case .relationships: "point.3.connected.trianglepath.dotted"
        case .reports: "doc.text"
        case .sources: "externaldrive.badge.checkmark"
        case .settings: "gearshape"
        }
    }
}
