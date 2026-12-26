import AppKit
import ProjectControlCore
import SwiftUI

struct WorkspaceSettingsView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var sessions: SessionCenter
    /// Edited paths take effect only through "Save and check".
    @State private var drafts: [AgentProvider: String] = [:]
    @State private var gitMinutes = 1_440.0
    @State private var providerMinutes = 60.0
    @State private var evidenceDays = 365
    @State private var eventDays = 90
    @State private var pendingRootRemoval: URL?
    @State private var pendingDisconnect: PassiveSourceConnection?
    @State private var notificationProblem = false
    /// What waits for the owner's word, because sessions are at work.
    @State private var pendingStop: PendingStop?
    @State private var isAllowingFullAccess = false

    private enum PendingStop: Identifiable { case work, list; var id: Self { self } }
    private var center: CommandCenter { model.center }

    init(model: PortfolioModel) { self.model = model; workspace = model.workspace; sessions = model.sessions }

    var body: some View {
        Page(maximumWidth: 720) { _ in
            if let error = workspace.error { Notice(text: error) { Button("Dismiss") { workspace.error = nil } } }
            sessionList
            if center.isOn { permissions; everyProject; inTheCloud }
            folders
            tools
            records
            if !model.passiveSourceConnections.isEmpty { connections }
            decisions
        }
        .navigationTitle("Settings")
        .accessibilityIdentifier("project-control.view.settings")
        .confirmationDialog("Remove access to this folder?", isPresented: Binding(
            get: { pendingRootRemoval != nil }, set: { if !$0 { pendingRootRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRootRemoval) { root in
            Button("Remove access", role: .destructive) { pendingRootRemoval = nil; model.removeDiscoveryRoot(root) }
                .accessibilityIdentifier("project-control.settings.remove-root-confirm")
            Button("Cancel", role: .cancel) { pendingRootRemoval = nil }
        } message: { root in
            Text("Project Control stops reading \(SortSessionsView.shortPath(root.path)) and no longer lists the projects in it. Their plans and history are kept, and come back if you add the folder again.")
        }
        .confirmationDialog("Disconnect this import?", isPresented: Binding(
            get: { pendingDisconnect != nil }, set: { if !$0 { pendingDisconnect = nil } }
        ), titleVisibility: .visible, presenting: pendingDisconnect) { connection in
            Button("Disconnect", role: .destructive) { pendingDisconnect = nil; model.disconnectSource(connection.id) }
                .accessibilityIdentifier("project-control.settings.disconnect-confirm")
            Button("Cancel", role: .cancel) { pendingDisconnect = nil }
        } message: { connection in
            Text("What was imported from \(connection.provider.title) is kept, but its source is marked as unavailable and no longer decides what counts as current.")
        }
        .confirmationDialog(stopQuestion, isPresented: Binding(
            get: { pendingStop != nil }, set: { if !$0 { pendingStop = nil } }
        ), titleVisibility: .visible, presenting: pendingStop) { pending in
            Button("Stop and turn off", role: .destructive) { pendingStop = nil; turnOff(pending) }
            Button("Cancel", role: .cancel) { pendingStop = nil }
        } message: { _ in Text("What they have done so far stays, and the sessions stay with their tools.") }
        .confirmationDialog("Allow full access?", isPresented: $isAllowingFullAccess, titleVisibility: .visible) {
            Button("Allow full access", role: .destructive) { center.setFullAccess(true) }
                .accessibilityIdentifier("project-control.settings.full-access-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can then choose “Full access” in a session. That session runs any command and changes any file on this Mac, without asking you and without a sandbox. A web page or a file it reads could tell it to do harm.")
        }
        .onAppear {
            for provider in AgentProvider.allCases { drafts[provider] = saved(provider) }
            gitMinutes = model.freshnessSettings.localGitSeconds / 60; providerMinutes = model.freshnessSettings.providerSeconds / 60
            evidenceDays = model.retentionSettings.evidenceDays; eventDays = model.retentionSettings.providerEventDays
        }
        .onChange(of: workspace.state.preferences) { old, new in
            // Turning a switch on fills in the paths it found.
            if drafts[.codex] == old.codexExecutable { drafts[.codex] = new.codexExecutable }
            if drafts[.claude] == old.claudeExecutable { drafts[.claude] = new.claudeExecutable }
        }
    }

    // MARK: The everyday choices

    private var sessionList: some View {
        PanelSection("Sessions") {
            SettingToggle(title: "Show my Codex and Claude Code sessions",
                detail: "Asks the two installed tools for their session lists: title, folder, state, and last activity. It runs claude agents --json and Codex's local session service, and reads Claude's transcript files. A conversation is read when you open it. It sends no prompt and starts no work. Titles and conversations stay in memory.",
                isOn: Binding(get: { sessions.isEnabled }, set: { enabled in
                    if enabled { Task { await sessions.setEnabled(true) } } else { ask(.list) }
                }),
                identifier: "project-control.settings.session-list").disabled(!workspace.isReady)
            SettingToggle(title: "Work in them here",
                detail: "Runs the two tools you installed, with your own sign-in and in the folder you choose, when you send something or scheduled it. Their own rules and settings apply, and what those do not allow is asked here. While this is off, Project Control starts no session. Tasks\(workspace.hasTokenCounter ? " and token counting" : "") work without it.",
                isOn: Binding(get: { center.isOn }, set: { enabled in
                    if enabled { Task { await sessions.connect() } } else { ask(.work) }
                }),
                identifier: "project-control.settings.engine-access").disabled(!workspace.isReady)
            SettingToggle(title: "Keep this Mac awake while a session works",
                detail: "It then does not go to sleep by itself in the middle of a turn. The display still turns off, and closing the lid still puts the Mac to sleep. For commands to all projects and for scheduled prompts this is always so.",
                isOn: Binding(get: { center.choices.keepsAwake }, set: { isOn in center.update { $0.keepsAwake = isOn }; model.fleet.stayAwake() }),
                identifier: "project-control.settings.keep-awake").disabled(!workspace.isReady)
            SettingToggle(title: "Notify me when a session starts waiting",
                detail: "A notification shows the project and the session's title. macOS keeps it in Notification Center until you clear it.",
                isOn: Binding(get: { workspace.state.sessions.notifies }, set: { enabled in Task { notificationProblem = await !sessions.setNotifications(enabled) } }),
                identifier: "project-control.settings.session-notifications").disabled(!workspace.isReady || !sessions.isEnabled)
            if notificationProblem {
                Label { Text("macOS does not allow notifications from Project Control. Allow them in System Settings, under Notifications.") }
                    icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }
            }
        }
    }

    // MARK: Turning off while something works

    private var stopQuestion: String {
        let count = center.working.count
        return count == 1 ? "Stop the session that is working here?" : "Stop the \(count) sessions that are working here?"
    }

    private func ask(_ pending: PendingStop) { if center.working.isEmpty { turnOff(pending) } else { pendingStop = pending } }

    private func turnOff(_ pending: PendingStop) {
        Task { if pending == .list { await sessions.setEnabled(false) } else { await sessions.disconnect() } }
    }

    // MARK: What sessions may do

    private var permissions: some View {
        PanelSection("What sessions may do", footer: "How freely a session works is chosen beside its prompt. Project Control remembers your last choice for each tool.") {
            LabeledContent {
                Picker("Start new sessions with", selection: Binding(get: { workspace.state.preferences.preferredProvider }, set: { provider in
                    var state = workspace.state; state.preferences.preferredProvider = provider
                    _ = workspace.save(planning: workspace.planning, state: state)
                })) { ForEach(AgentProvider.allCases.reversed()) { Text($0.displayName).tag($0) } }.labelsHidden().fixedSize()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Start new sessions with").fontWeight(.medium)
                    Text("In a folder you have worked in, the tool you used there last comes first.").font(.callout).foregroundStyle(.secondary)
                }
            }
            SettingToggle(title: "Allow full access",
                detail: "Adds “Full access” to a session's choices. Such a session never asks, and nothing keeps it inside its folder. It is never the choice a new session starts with.",
                isOn: Binding(get: { center.allowsFullAccess }, set: { allowed in
                    if allowed { isAllowingFullAccess = true } else { center.setFullAccess(false) }
                }),
                identifier: "project-control.settings.full-access")
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Folders you trust").fontWeight(.medium)
                    Text("In a trusted folder, the project's own settings, hooks, and servers load, and those can run programs. Folders you already trusted in Claude Code or Codex count too, and are not listed here.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(center.choices.trustedFolders.sorted(), id: \.self) { folder in
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(SortSessionsView.shortPath(folder)).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(folder)
                        Spacer()
                        Button("Forget") { center.forgetTrust(folder) }.accessibilityLabel("Forget \(AgentSessionRecord.folderName(folder))")
                    }
                }
                if center.choices.trustedFolders.isEmpty { Text("None yet. You are asked the first time a session starts in a folder.").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private var everyProject: some View {
        PanelSection("Commands to all projects", footer: "The sessions work where you choose: in each project's folder, on branches of their own, or in the cloud. They push, publish, and delete nothing unless your command says so. In the cloud each pushes a branch of its own, and nothing else.") {
            SettingToggle(title: "Start at once",
                detail: "The Manager's plan is carried out without showing it to you first. It then looks only into folders that you have said you trust.",
                isOn: Binding(get: { model.fleet.settings.startsAtOnce }, set: { isOn in model.fleet.change { $0.startsAtOnce = isOn } }),
                identifier: "project-control.settings.fleet-at-once")
            VStack(alignment: .leading, spacing: 8) {
                Text("How it is carried out").fontWeight(.medium)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { FleetToolChip(fleet: model.fleet); FleetChoices(fleet: model.fleet) }
                    VStack(alignment: .leading, spacing: 6) { FleetToolChip(fleet: model.fleet); FleetChoices(fleet: model.fleet).padding(.leading, -8) }
                }
            }
            LabeledContent {
                Picker("The Manager thinks with", selection: Binding(get: { model.fleet.settings.manager }, set: { tool in model.fleet.change { $0.manager = tool } })) {
                    Text("The tool for new sessions").tag(AgentProvider?.none)
                    ForEach(AgentProvider.allCases.reversed()) { Text($0.displayName).tag(AgentProvider?.some($0)) }
                }.labelsHidden().fixedSize().accessibilityIdentifier("project-control.settings.manager-tool")
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("The Manager thinks with").fontWeight(.medium)
                    Text("If that one cannot work, the Manager uses the other one.").font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Which model the Manager uses").fontWeight(.medium)
                ViewThatFits(in: .horizontal) { HStack(spacing: 18) { managerModels }; VStack(alignment: .leading, spacing: 6) { managerModels } }
            }
        }
    }

    private var managerModels: some View {
        ForEach(AgentProvider.allCases.reversed()) { tool in
            HStack(spacing: 4) {
                ToolTag(provider: tool)
                // How long it thinks is chosen beside its own line.
                ModelMenu(context: ComposerContext(provider: tool, settings: SessionSettings(model: model.fleet.settings.managerModels[tool.rawValue], effort: nil, level: .plan),
                    models: center.models(tool).map { var model = $0; model.efforts = []; return model }, placeholder: "",
                    change: { next in model.fleet.change { $0.managerModels[tool.rawValue] = next.model } }, send: { _ in }))
            }.accessibilityElement(children: .contain).accessibilityIdentifier("project-control.settings.manager-model-\(tool.rawValue)")
        }
    }

    private var inTheCloud: some View {
        PanelSection("Sessions in the cloud", footer: "Nothing runs there unless you choose “In the cloud” for a prompt or for a command to all projects.") {
            ForEach(AgentProvider.allCases) { tool in
                SettingToggle(title: "Allow the cloud of \(tool.maker)",
                    detail: "\(tool.displayName) can then work on its maker's computers, on a branch of its own, and your plan pays for it. Before you allow it you read what leaves this Mac. When you switch it off, what runs there goes on to the end of its turn, and nothing more goes there.",
                    isOn: Binding(get: { model.cloud.hasAgreed(to: tool) }, set: { isOn in
                        if isOn { model.cloud.allow([tool]) {} } else { model.cloud.withdraw(from: [tool]) }
                    }),
                    identifier: "project-control.settings.cloud-\(tool.rawValue)")
            }
            .disabled(!workspace.isReady || model.cloud.question != nil)
            Button("What leaves this Mac…") { model.cloud.explain(AgentProvider.allCases) }.accessibilityIdentifier("project-control.settings.cloud-explain")
        }
    }

    private var folders: some View {
        PanelSection("Project folders", footer: "Removing a folder takes its projects off the lists. Their plans and history are kept.") {
            ForEach(model.approvedRoots, id: \.path) { root in
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(SortSessionsView.shortPath(root.path)).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(root.path)
                    Spacer()
                    Button("Remove…") { pendingRootRemoval = root }.disabled(model.isManagingPersistence)
                        .accessibilityLabel("Remove \(root.lastPathComponent)").accessibilityIdentifier("project-control.settings.remove-root")
                }
            }
            ForEach(workspace.state.trackedFolders ?? [], id: \.self) { folder in
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(SortSessionsView.shortPath(folder)).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(folder)
                    Text("without Git").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove") { Task { await model.setTrackedFolder(folder, tracked: false) } }.disabled(model.isManagingPersistence)
                }
            }
            HStack {
                Button("Add folders…") { FolderPanel.addProjectFolders(to: model) }
                Button("Add one folder without Git…") { FolderPanel.addPlainFolder(to: model) }
            }.disabled(!model.isPersistenceReady || model.isManagingPersistence)
        }
    }

    // MARK: The tools

    private func saved(_ provider: AgentProvider) -> String {
        provider == .codex ? workspace.state.preferences.codexExecutable : workspace.state.preferences.claudeExecutable
    }
    private var hasEdits: Bool { AgentProvider.allCases.contains { (drafts[$0] ?? "") != saved($0) } }

    private var tools: some View {
        PanelSection("Codex and Claude Code", footer: "You sign in on the page of each tool's maker, in your browser. The tool keeps the sign-in, so it counts in your terminal too. Project Control sees no password and stores none.") {
            ForEach(AgentProvider.allCases) { provider in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        Image(systemName: ToolTag.symbol(provider)).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(provider.displayName).fontWeight(.medium)
                        Spacer()
                        Link("Help", destination: URL(string: provider == .codex
                            ? "https://learn.chatgpt.com/docs/app-server" : "https://code.claude.com/docs/en/authentication")!).font(.callout)
                            .accessibilityLabel("Help with \(provider.displayName)")
                    }
                    HStack {
                        TextField("Path of the executable", text: Binding(get: { drafts[provider] ?? "" }, set: { drafts[provider] = $0 }))
                            .textFieldStyle(.roundedBorder).font(.system(size: 11.5, design: .monospaced))
                            .accessibilityLabel("\(provider.displayName) executable")
                        Button("Choose…") { chooseExecutable(provider) }.accessibilityLabel("Choose the \(provider.displayName) executable")
                    }
                    if let status = workspace.readiness[provider] {
                        let problem = workspace.signInProblem(provider), isReady = status.authenticated && problem == nil
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(isReady ? Palette.done : Palette.needsYou).accessibilityHidden(true)
                            Text([problem ?? status.detail, status.version, status.accountDescription].compactMap { $0 }.joined(separator: " ")).textSelection(.enabled)
                            Spacer(minLength: 8)
                            if status.installed {
                                Button(problem == nil ? "Sign in again…" : "Sign in…") { center.openSignIn(provider) }
                                    .disabled(!center.isOn)
                                    .help("Opens the sign-in page of \(provider.displayName) in your browser, for example to use another account. Until you finish there, nothing changes.")
                                    .accessibilityLabel("Sign in to \(provider.displayName)").accessibilityIdentifier("project-control.settings.sign-in")
                            }
                        }.font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                let save = Button(workspace.engineAccessEnabled ? "Save and check" : "Save") {
                    Task {
                        await workspace.setEnginePaths(codex: drafts[.codex] ?? "", claude: drafts[.claude] ?? "")
                        await sessions.refresh(askedByOwner: true)
                    }
                }
                .disabled(workspace.isCheckingEngines || (!hasEdits && !workspace.engineAccessEnabled))
                .accessibilityIdentifier("project-control.settings.check-engines")
                if hasEdits { save.buttonStyle(.borderedProminent) } else { save.buttonStyle(.bordered) }
                if workspace.isCheckingEngines { ProgressView().controlSize(.small); Text("Checking both tools…").foregroundStyle(.secondary) }
            }
        }
        .disabled(!workspace.engineAccessEnabled && !sessions.isEnabled)
    }

    // MARK: Records

    private var records: some View {
        PanelSection("Records", footer: "A change applies to later scans and imports. Records already stored are never deleted silently.") {
            LabeledContent("A repository reading counts as current for") {
                HStack(spacing: 6) { TextField("Minutes", value: $gitMinutes, format: .number).multilineTextAlignment(.trailing).frame(width: 70); Text("minutes") }
            }
            LabeledContent("An imported tool export counts as current for") {
                HStack(spacing: 6) { TextField("Minutes", value: $providerMinutes, format: .number).multilineTextAlignment(.trailing).frame(width: 70); Text("minutes") }
            }
            LabeledContent("Keep evidence for") { Stepper(evidenceDays.of("day"), value: $evidenceDays, in: 1...3_650) }
            LabeledContent("Keep tool events for") { Stepper(eventDays.of("day"), value: $eventDays, in: 1...3_650) }
            Button("Save") {
                model.updateSettings(gitMinutes: gitMinutes, providerMinutes: providerMinutes, evidenceDays: evidenceDays, eventDays: eventDays)
            }
            .disabled(!model.isPersistenceReady || model.isManagingPersistence
                || !gitMinutes.isFinite || !providerMinutes.isFinite || gitMinutes < 1 || providerMinutes < 1)
            .accessibilityLabel("Save the record settings")
        }
        .textFieldStyle(.roundedBorder)
    }

    private var connections: some View {
        PanelSection("Imported connections", footer: "Disconnecting keeps the evidence and marks its source as unavailable.") {
            ForEach(model.passiveSourceConnections) { connection in
                HStack {
                    Text(connection.provider.title)
                    Spacer()
                    Button("Disconnect…") { pendingDisconnect = connection }.disabled(model.isManagingPersistence)
                        .accessibilityIdentifier("project-control.settings.disconnect")
                }
            }
        }
    }

    private var decisions: some View {
        let entries = Array((workspace.state.auditLog ?? []).suffix(20).reversed())
        return PanelSection("Your recent decisions", count: entries.isEmpty ? nil : entries.count) {
            if entries.isEmpty { Text("Turning a feature on or off, assigning usage, and answering a request are recorded here.").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.action)
                        if !entry.target.isEmpty {
                            Text(ApplicationVisibleText.shown(entry.target)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                .lineLimit(2).truncationMode(.middle).help(entry.target).textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(TimeText.ago(entry.recordedAt)).font(.callout).foregroundStyle(.secondary).help(entry.recordedAt.formatted(date: .abbreviated, time: .standard))
                }
            }
        }
    }

    private func chooseExecutable(_ provider: AgentProvider) {
        let panel = NSOpenPanel()
        panel.title = "Choose the \(provider.displayName) Executable"
        panel.message = "Choose the official \(provider.displayName) executable."
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        drafts[provider] = url.path
    }
}
