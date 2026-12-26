import AppKit
import Combine
import Foundation
import Darwin
import ProjectControlCore

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var planning = PlanningState()
    @Published var state = PersonalWorkspaceState() {
        didSet { if state.command.projectNames != oldValue.command.projectNames { nameProjects() } }
    }
    /// The projects as their sources name them.
    var reportedProjects: [ProjectSnapshot] = [] { didSet { nameProjects() } }
    /// The projects with the names the owner gave them.
    @Published private(set) var projects: [ProjectSnapshot] = []
    @Published var workspaces: [PersistedWorkspaceIdentity] = [] { didSet { updateNames() } }
    @Published var projectIdentities: [PersistedProjectIdentity] = []
    @Published var identityAliases: [ProjectCanonicalAlias] = [] { didSet { updateNames() } }
    /// What each project is called on screen.
    private var names: [ProjectID: String] = [:]
    @Published var error: String?
    @Published var selectedConversationID: String?
    @Published var readiness: [AgentProvider: AgentReadiness] = [:]
    @Published var models: [AgentProvider: [AgentModel]] = [:]
    @Published var isCheckingEngines = false
    /// Tools that did not take the sign-in they have. That shows only when
    /// they are used: they count themselves as signed in.
    @Published private(set) var refusedSignIns: Set<AgentProvider> = []
    /// A question to the Manager needs the owner to sign in first. Set by the
    /// command center.
    var needsSignIn: (AgentProvider) -> Void = { _ in }
    /// A question that nobody took for want of a sign-in. Its page puts it back
    /// where it was written.
    struct ReturnedQuestion: Equatable { var conversationID: String; var text: String }
    @Published var returnedQuestion: ReturnedQuestion?
    @Published var isRefreshingUsage = false
    @Published var isReady = false
    var persist: ((PlanningState, PersonalWorkspaceState) -> Bool)?
    /// Test seam: replaces the engine configuration so unit tests run fixture
    /// engines with a hermetic environment. Never set by the app.
    var runtimeConfigurationOverride: ((AgentProvider) -> AgentRuntimeConfiguration)?
    private var runtimes: [String: NativeAgentRuntime] = [:]
    private var readers: [String: Task<Void, Never>] = [:]
    /// Plans are answered one after another.
    private var busyRunID: String?
    /// The question that a tool has now.
    private var asked: (conversationID: String, runID: String, prompt: String, model: String?)?
    /// Conversations whose tool still has an earlier sign-in, and works.
    private var outdatedPlanners: Set<String> = []
    private var queue: [(conversationID: String, runID: String, prompt: String, model: String?)] = []
    /// Without the token companion nothing here counts, and the app has no page
    /// for it. Set by tests.
    var hasTokenCounter = TokenCompanionService.Configuration.isBundled()
    private var monitor: TokenCompanionService?
    private var didHydrate = false
    private var isShuttingDown = false
    private var lifecycleRevision = 0
    private var managerContexts: [String: WorkspaceManagerContext] = [:]
    /// The last thing a tool said beside its answers, by conversation.
    private var diagnostics: [String: String] = [:]
    private var startingRunIDs: Set<String> = []
    private var canceledStartIDs: Set<String> = []
    private var streamCheckpoint: Task<Void, Never>?
    private var usageDueAt = Date.distantPast

    var runtime: RuntimeState { state.runtime }
    private var catalog: WorkspaceProjectCatalog {
        WorkspaceProjectCatalog(projects: projects, identities: projectIdentities,
            workspaces: workspaces, aliases: identityAliases)
    }
    var projectIDs: Set<ProjectID> { catalog.allowedProjectIDs }
    var planningProjects: [ProjectSnapshot] { catalog.planningProjects(for: planning) }
    func canonicalProjectID(_ id: ProjectID) -> ProjectID { catalog.canonicalProjectID(id) }
    var tokenBindings: [TokenWorkspaceBinding] {
        let overrides = Set(state.tokenMappings.map(\.canonicalWorkspacePath))
        return workspaces.filter { !overrides.contains($0.currentPath) }.map {
            TokenWorkspaceBinding(projectID: canonicalProjectID($0.projectID), canonicalWorkspacePath: $0.currentPath)
        } + state.tokenMappings.map {
            TokenWorkspaceBinding(projectID: canonicalProjectID($0.projectID), canonicalWorkspacePath: $0.canonicalWorkspacePath)
        }
    }
    var assignedUsage: [AssignedTokenUsage] {
        guard var snapshot = usageSnapshot else { return [] }
        let overheadIDs = Set(runtime.bindings.filter { $0.mode == .planning }.map { $0.provider.rawValue + ":" + $0.nativeSessionID })
        snapshot.entities.removeAll { overheadIDs.contains($0.provider + ":" + ($0.sessionID ?? $0.threadID ?? "")) }
        return snapshot.assignedProjects(bindings: tokenBindings)
    }
    var usageSnapshot: TokenUsageSnapshot? {
        guard hasTokenCounter, state.tokens.snapshot != nil || !runtime.provisionalUsage.isEmpty else { return nil }
        var snapshot = state.tokens.snapshot ?? TokenUsageSnapshot(scanID: 0,
            capturedAt: runtime.provisionalUsage.map(\.observedAt).max() ?? Date(),
            health: TokenUsageHealth(status: "runtime_only", isPartial: true))
        if Date().timeIntervalSince(snapshot.capturedAt) > Self.usageInterval.normal * 2 { snapshot.health.isStale = true }
        let usage = runtime.provisionalUsage.map { value in
            let binding = runtime.bindings.first { $0.provider == value.provider && $0.nativeSessionID == value.nativeSessionID }
            return NativeTokenUsage(provider: value.provider.rawValue, sessionID: value.nativeSessionID,
                workspacePath: binding?.mode == .planning ? nil : binding?.workspacePath,
                counters: TokenCounters(inputTokens: value.inputTokens.map(Int64.init),
                    cachedInputTokens: value.cachedInputTokens.map(Int64.init), outputTokens: value.outputTokens.map(Int64.init),
                    totalTokens: value.totalTokens.map(Int64.init)), observedAt: value.observedAt)
        }
        return snapshot.reconciling(nativeUsage: usage)
    }
    /// The name to show for a project. Projects that share a name come with the
    /// folder around each of them.
    func title(for projectID: ProjectID?) -> String {
        guard let projectID else { return "Portfolio" }
        return names[projectID] ?? names[canonicalProjectID(projectID)] ?? plainTitle(for: projectID)
    }
    /// The name alone, for what is sent to a tool.
    private func plainTitle(for projectID: ProjectID) -> String {
        ApplicationVisibleText.shown(catalog.title(for: projectID))
    }
    private func nameProjects() {
        let given = state.command.projectNames
        projects = given.isEmpty ? reportedProjects : reportedProjects.map { project in given[project.id.rawValue].map(project.named) ?? project }
        updateNames()
    }
    private func updateNames() {
        let registry = IdentityRegistry(aliases: identityAliases)
        folders = Dictionary(grouping: workspaces) { registry.canonicalProjectID($0.projectID) }.mapValues { Set($0.map(\.currentPath)).sorted() }
        names = ProjectNames.shown(projects, folders: folders)
    }
    /// The folders of a project, and of those confirmed to be the same one.
    func paths(for projectID: ProjectID) -> [String] { folders[projectID] ?? folders[canonicalProjectID(projectID)] ?? [] }
    private var folders: [ProjectID: [String]] = [:]
    func hydrate(planning: PlanningState, state: PersonalWorkspaceState) {
        self.planning = planning
        self.state = state
        // Nothing runs yet, so a run stored as going on was cut off.
        if !didHydrate || (runtimes.isEmpty && queue.isEmpty && busyRunID == nil) { self.state.runtime.recoverInterruptedRuns() }
        didHydrate = true
    }
    /// Runs when the storage is there, at the start and after another one took
    /// its place.
    var activated: () -> Void = {}
    func activate() async {
        isReady = true
        isShuttingDown = false
        activated()
        _ = save(planning: planning, state: state)
        if !UIAuditLaunchConfiguration.isRequested && !ProcessInfo.processInfo.arguments.contains("--ui-smoke-output") {
            if engineAccessEnabled { await checkEngines() }
            if state.tokens.isEnabled { await refreshUsage() }
        }
    }
    @discardableResult
    func save(planning: PlanningState, state: PersonalWorkspaceState, allowDuringShutdown: Bool = false) -> Bool {
        streamCheckpoint?.cancel(); streamCheckpoint = nil
        var state = state
        // Bound retained history before every checkpoint (RuntimeHistoryLimits).
        state.runtime.applyHistoryLimits()
        guard isReady, (!isShuttingDown || allowDuringShutdown), let persist, persist(planning, state) else {
            error = "The change could not be saved to encrypted storage."
            return false
        }
        self.planning = planning; self.state = state
        return true
    }
    /// Whether the owner lets Project Control work in Codex and Claude Code.
    /// While it is off, neither is checked or given anything to do.
    var engineAccessEnabled: Bool { state.preferences.engineAccessEnabled }
    private func requireEngineAccess() -> Bool {
        guard engineAccessEnabled else {
            error = "Project Control may not run Codex or Claude Code yet. Turn it on in Settings."
            return false
        }
        return true
    }
    /// Lets Project Control work in both tools, or stops that. Turning it on
    /// finds the tools and checks them; turning it off is refused while the
    /// Manager works on an answer.
    func setEngineAccess(_ enabled: Bool) async {
        guard requireEditableWorkspace(), enabled != engineAccessEnabled else { return }
        var candidate = state
        if enabled {
            candidate.preferences.engineAccessEnabled = true
            if candidate.preferences.codexExecutable.isEmpty { candidate.preferences.codexExecutable = Self.findEngine(.codex) }
            if candidate.preferences.claudeExecutable.isEmpty { candidate.preferences.claudeExecutable = Self.findEngine(.claude) }
            candidate.recordAudit("Working in Codex and Claude Code turned on",
                target: "Codex: \(candidate.preferences.codexExecutable); Claude: \(candidate.preferences.claudeExecutable)")
            guard save(planning: planning, state: candidate) else { return }
            error = nil
            await checkEngines()
            return
        }
        let active = !queue.isEmpty || !startingRunIDs.isEmpty
            || runtime.runs.contains { RuntimeState.activeRunStatuses.contains($0.status) }
        guard !active else {
            error = "The Manager is working on an answer. Stop it, or wait for it, before turning this off."
            return
        }
        candidate.preferences.engineAccessEnabled = false
        candidate.recordAudit("Working in Codex and Claude Code turned off")
        guard save(planning: planning, state: candidate) else { return }
        for engine in Array(runtimes.values) { await engine.shutdown() }
        for reader in readers.values { reader.cancel() }
        readers.removeAll(); runtimes.removeAll(); busyRunID = nil
        readiness = [:]; models = [:]; refusedSignIns = []
        error = nil
    }
    /// Turns the list of Codex and Claude Code sessions on or off. Listing
    /// alone starts no work and sends no prompt. Returns whether the choice was
    /// saved.
    @discardableResult
    func setSessionListing(_ enabled: Bool, now: Date = Date()) -> Bool {
        guard requireEditableWorkspace(), enabled != state.sessions.isEnabled else { return false }
        var candidate = state
        if enabled {
            if candidate.preferences.codexExecutable.isEmpty { candidate.preferences.codexExecutable = Self.findEngine(.codex) }
            if candidate.preferences.claudeExecutable.isEmpty { candidate.preferences.claudeExecutable = Self.findEngine(.claude) }
            // The first list shows what happened in the last day as new, not
            // months of finished sessions.
            if candidate.sessions.seenBefore == .distantPast { candidate.sessions.seenBefore = now.addingTimeInterval(-86_400) }
        }
        candidate.sessions.isEnabled = enabled
        candidate.recordAudit(enabled ? "Session list turned on" : "Session list turned off",
            target: enabled ? "Codex: \(candidate.preferences.codexExecutable); Claude: \(candidate.preferences.claudeExecutable)" : "", at: now)
        guard save(planning: planning, state: candidate) else { return false }
        error = nil
        return true
    }
    /// Saves a change to the owner's choices about listed sessions.
    @discardableResult
    func updateSessions(_ change: (inout SessionListingState) -> Void) -> Bool {
        guard requireEditableWorkspace() else { return false }
        var candidate = state
        change(&candidate.sessions)
        guard candidate != state else { return true }
        return save(planning: planning, state: candidate)
    }
    /// Saves a change to the owner's choices for working with both tools here.
    /// `audits`: what goes into the record of decisions with it.
    @discardableResult
    func updateCommand(audits: [(action: String, target: String)] = [], _ change: (inout CommandState) -> Void) -> Bool {
        guard isReady, !isShuttingDown else { return false }
        var candidate = state
        change(&candidate.command)
        for audit in audits { candidate.recordAudit(audit.action, target: audit.target) }
        guard candidate != state else { return true }
        return save(planning: planning, state: candidate)
    }
    /// Adds a folder without a Git repository as a project, or removes it.
    @discardableResult
    func setTrackedFolder(_ folder: String, tracked: Bool) -> Bool {
        guard requireEditableWorkspace() else { return false }
        let folder = SessionListingState.canonicalFolder(folder)
        var candidate = state
        var folders = Set(candidate.trackedFolders ?? [])
        guard tracked ? folders.insert(folder).inserted : folders.remove(folder) != nil else { return true }
        candidate.trackedFolders = folders.sorted()
        candidate.recordAudit(tracked ? "Folder added as a project" : "Folder removed as a project", target: folder)
        return save(planning: planning, state: candidate)
    }
    private func requireEditableWorkspace() -> Bool {
        guard isReady, !isShuttingDown else {
            error = "The workspace is paused while encrypted storage is being opened or restored. Try again when it is ready."
            return false
        }
        return true
    }
    func change(_ changes: [PlanningChange], expectedRevision: Int? = nil, actor: PlanningActor = .user) {
        guard requireEditableWorkspace() else { return }
        do {
            let candidate = try ProjectPlanRepository().applying(changes, to: planning,
                expectedRevision: expectedRevision, allowedProjectIDs: projectIDs, actor: actor)
            if save(planning: candidate, state: state) { error = nil }
        } catch { self.error = error.localizedDescription }
    }
    func applyProposal(_ proposal: ManagerProposal, selectedIDs: Set<String>) {
        guard requireEditableWorkspace() else { return }
        do {
            let candidate = try ProjectPlanRepository().applying(proposal: proposal,
                selectedChangeIDs: selectedIDs, to: planning, allowedProjectIDs: projectIDs)
            if save(planning: candidate, state: state) { error = nil }
        } catch { self.error = error.localizedDescription }
    }
    /// Removes a proposal without applying any of its changes.
    func dismissProposal(_ proposal: ManagerProposal) {
        guard requireEditableWorkspace() else { return }
        var candidate = planning
        candidate.proposals.removeAll { $0.id == proposal.id }
        var nextState = state
        nextState.recordAudit("Planning proposal dismissed", target: String(proposal.summary.prefix(200)))
        if save(planning: candidate, state: nextState) { error = nil }
    }
    /// Removes a manual usage assignment; the workspace falls back to the
    /// project its discovered identity maps to, or to Unassigned.
    func unmapUsage(path: String) {
        guard requireEditableWorkspace() else { return }
        var candidate = state
        let canonicalPath = TokenUsageSnapshot.canonicalPath(path)
        candidate.tokenMappings.removeAll { TokenUsageSnapshot.canonicalPath($0.canonicalWorkspacePath) == canonicalPath }
        candidate.recordAudit("Usage assignment removed", target: canonicalPath)
        _ = save(planning: planning, state: candidate)
    }
    /// The Terminal command that resumes a Claude Code session in its folder.
    /// Nil unless the ID is a UUID and the folder exists, so nothing else can
    /// reach the shell.
    nonisolated static func claudeResumeCommand(_ sessionID: String, in folder: String, executable: String) -> String? {
        // A folder or executable path with control, format, or bidirectional
        // characters could hide what runs, or inject keystrokes; such a
        // command is never built.
        guard UUID(uuidString: sessionID) != nil, folder.hasPrefix("/"), !executable.isEmpty,
              !ApprovalDisplay.visible(folder).hadHidden, !ApprovalDisplay.visible(executable).hadHidden,
              FileManager.default.fileExists(atPath: folder) else { return nil }
        func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "cd \(quoted(folder)) && \(quoted(executable)) --resume \(quoted(sessionID.lowercased()))"
    }
    /// The Terminal command that opens a Claude Code background session.
    nonisolated static func claudeAttachCommand(_ backgroundID: String, executable: String) -> String? {
        guard ClaudeSessionListing.isBackgroundID(backgroundID), executable.hasPrefix("/"),
              !ApprovalDisplay.visible(executable).hadHidden else { return nil }
        return "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "' attach '" + backgroundID + "'"
    }
    /// Runs a command built by one of the two functions above in a new
    /// Terminal window.
    func openInTerminal(command: String) -> Bool {
        guard let directory = makeScriptFolder([(Self.openScriptName, "#!/bin/sh\n\(command)\n")]) else { return false }
        guard NSWorkspace.shared.open(directory.appendingPathComponent(Self.openScriptName)) else {
            Self.removeOpenScriptDirectory(directory)
            return false
        }
        return true
    }
    /// Puts the files of a script into a new folder of their own, the first one
    /// ready to run, and takes the folder away a while later.
    func makeScriptFolder(_ files: [(name: String, text: String)]) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.openScriptDirectoryPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            for (index, file) in files.enumerated() {
                let url = directory.appendingPathComponent(file.name)
                try Data(file.text.utf8).write(to: url, options: [.withoutOverwriting])
                try FileManager.default.setAttributes([.posixPermissions: index == 0 ? 0o700 : 0o600], ofItemAtPath: url.path)
            }
            // Terminal reads a script as it opens it; a shell that is still
            // running keeps its open file, so the folder can go shortly after.
            Task {
                try? await Task.sleep(for: Self.openScriptRemovalDelay)
                Self.removeOpenScriptDirectory(directory)
            }
            return directory
        } catch {
            Self.removeOpenScriptDirectory(directory)
            return nil
        }
    }
    /// Project Control's own empty folder for Manager conversations. Tests and
    /// checks give it another place.
    var planningFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Project Control/Planning", isDirectory: true)
    /// Its path, once it exists.
    func madePlanningFolder() throws -> String {
        try FileManager.default.createDirectory(at: planningFolder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        return planningFolder.path
    }
    nonisolated static let openScriptDirectoryPrefix = "project-control-open-"
    nonisolated static let openScriptName = "resume-claude-session.command"
    /// Every file that such a folder may hold.
    nonisolated static let openScriptNames: Set = [openScriptName, TerminalTabs.commandName, TerminalTabs.scriptName, TerminalTabs.answerName]
    nonisolated static let openScriptRemovalDelay: Duration = .seconds(60)
    /// Removes one folder made by `makeScriptFolder`: only a real directory
    /// named with the prefix and a UUID that holds nothing but script files.
    @discardableResult
    nonisolated static func removeOpenScriptDirectory(_ directory: URL) -> Bool {
        let name = directory.lastPathComponent
        guard name.hasPrefix(openScriptDirectoryPrefix),
              UUID(uuidString: String(name.dropFirst(openScriptDirectoryPrefix.count))) != nil,
              let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              contents.allSatisfy(openScriptNames.contains) else { return false }
        for file in contents.map(directory.appendingPathComponent) {
            guard let fileValues = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  fileValues.isRegularFile == true, fileValues.isSymbolicLink != true,
                  unlink(file.path) == 0 else { return false }
        }
        return rmdir(directory.path) == 0
    }
    /// Run once at launch: removes folders an earlier session left behind, for
    /// example when the app quit before the delayed removal. Only folders older
    /// than `age` go, so another running instance's fresh script is kept.
    nonisolated static func removeStaleOpenScripts(
        in parent: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval = 600,
        now: Date = Date()
    ) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(openScriptDirectoryPrefix) {
            guard let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > age else { continue }
            removeOpenScriptDirectory(entry)
        }
    }
    func mapUsage(path: String, to projectID: ProjectID) {
        guard requireEditableWorkspace() else { return }
        var candidate = state
        let canonicalPath = TokenUsageSnapshot.canonicalPath(path)
        candidate.tokenMappings.removeAll { TokenUsageSnapshot.canonicalPath($0.canonicalWorkspacePath) == canonicalPath }
        candidate.tokenMappings.append(TokenWorkspaceBinding(projectID: projectID, canonicalWorkspacePath: canonicalPath))
        candidate.recordAudit("Usage assigned", target: "\(canonicalPath) → \(title(for: projectID))")
        _ = save(planning: planning, state: candidate)
    }
    func configuration(_ provider: AgentProvider) -> AgentRuntimeConfiguration {
        if let runtimeConfigurationOverride { return runtimeConfigurationOverride(provider) }
        var environment = ProcessInfo.processInfo.environment
        if AppDistribution.allowsFixtureEngines,
            let repository = UIAuditLaunchConfiguration.existingArtifact(.repository) {
            let fixtures = repository.deletingLastPathComponent()
            environment = ["PATH": "/usr/bin:/bin", "FIXTURE_PROVIDER": provider.rawValue,
                "FIXTURE_WORKSPACE": repository.resolvingSymlinksInPath().path,
                "CODEX_HOME": fixtures.appendingPathComponent("codex").path,
                "CLAUDE_CONFIG_DIR": fixtures.appendingPathComponent("claude").path]
        }
        return AgentRuntimeConfiguration(provider: provider,
            executablePath: provider == .codex ? state.preferences.codexExecutable : state.preferences.claudeExecutable, environment: environment)
    }
    /// Saves edited engine paths, then checks the engines. A path must be
    /// absolute (or empty) and free of control and invisible characters.
    func setEnginePaths(codex: String, claude: String) async {
        guard requireEditableWorkspace() else { return }
        let codex = codex.trimmingCharacters(in: .whitespacesAndNewlines)
        let claude = claude.trimmingCharacters(in: .whitespacesAndNewlines)
        for path in [codex, claude] where !path.isEmpty {
            guard path.hasPrefix("/"), !ApprovalDisplay.visible(path).hadHidden else {
                error = "The path of a tool must be a full path, without characters that do not show."; return
            }
        }
        var candidate = state
        candidate.preferences.codexExecutable = codex
        candidate.preferences.claudeExecutable = claude
        candidate.recordAudit("Paths of the tools saved", target: "Codex: \(codex); Claude: \(claude)")
        guard save(planning: planning, state: candidate) else { return }
        error = nil
        if engineAccessEnabled { await checkEngines() }
    }
    func checkEngines(_ providers: [AgentProvider] = AgentProvider.allCases) async {
        guard !isCheckingEngines, requireEngineAccess() else { return }
        isCheckingEngines = true
        defer { isCheckingEngines = false }
        _ = save(planning: planning, state: state)
        await withTaskGroup(of: (AgentProvider, AgentReadiness, [AgentModel]).self) { group in
            for provider in providers {
                let configuration = configuration(provider)
                group.addTask { await Self.check(configuration) }
            }
            for await (provider, status, list) in group {
                readiness[provider] = status
                if status.authenticated { models[provider] = list }
            }
        }
    }
    private nonisolated static func check(_ configuration: AgentRuntimeConfiguration) async -> (AgentProvider, AgentReadiness, [AgentModel]) {
        let runtime = NativeAgentRuntime(configuration: configuration)
        var status: AgentReadiness, models: [AgentModel] = []
        do {
            status = try await runtime.readiness()
            if status.authenticated { models = try await runtime.models() }
        } catch {
            status = AgentReadiness(installed: FileManager.default.isExecutableFile(atPath: configuration.executablePath),
                authenticated: false, detail: error.localizedDescription)
        }
        await runtime.shutdown()
        return (configuration.provider, status, models)
    }

    // MARK: Who is signed in

    /// Why the owner has to sign in to a tool, or nil when that is not what is
    /// missing.
    func signInProblem(_ provider: AgentProvider) -> String? {
        if refusedSignIns.contains(provider) { return "\(provider.displayName) does not take your sign-in any more." }
        return readiness[provider].flatMap { $0.needsSignIn ? $0.detail : nil }
    }
    func signInWasRefused(by provider: AgentProvider) { refusedSignIns.insert(provider) }
    /// It just worked, so the sign-in is good.
    func signInWasTaken(by provider: AgentProvider) { if refusedSignIns.contains(provider) { refusedSignIns.remove(provider) } }
    /// A session found out that nobody is signed in.
    func foundSignedOut(_ provider: AgentProvider) {
        guard readiness[provider]?.needsSignIn != true else { return }
        readiness[provider] = AgentReadiness(installed: true, authenticated: false, needsSignIn: true, version: readiness[provider]?.version,
            detail: AgentRuntimeError.signedOut(provider).localizedDescription)
    }
    private func askForSignIn(_ provider: AgentProvider) {
        if let asked { returnedQuestion = ReturnedQuestion(conversationID: asked.conversationID, text: asked.prompt) }
        needsSignIn(provider)
    }
    /// The next question of every conversation uses the new sign-in: a tool
    /// that runs keeps the one it started with.
    func renewPlanners(_ provider: AgentProvider) async {
        for conversation in runtime.conversations where conversation.provider == provider && runtimes[conversation.id] != nil {
            if asked?.conversationID == conversation.id, busyRunID != nil { outdatedPlanners.insert(conversation.id); continue }
            readers.removeValue(forKey: conversation.id)?.cancel()
            await runtimes.removeValue(forKey: conversation.id)?.shutdown()
        }
    }
    /// Asks a tool who is signed in, now that this has changed or may not be so
    /// any more. `isNew`: the owner has just signed in.
    func checkSignIn(_ provider: AgentProvider, isNew: Bool = true) async {
        // The answer of a check that runs already may be from before.
        while isCheckingEngines { try? await Task.sleep(for: .milliseconds(30)) }
        if isNew { signInWasTaken(by: provider) }
        await checkEngines([provider])
    }
    /// Starts a planning conversation, for one project or for all of them. It
    /// runs in Project Control's own empty folder and gets its context sent, so
    /// no repository's files or instructions reach it.
    func newPlan(projectID: ProjectID?, provider: AgentProvider) {
        guard requireEditableWorkspace(), requireEngineAccess() else { return }
        do {
            let conversation = RuntimeConversation(title: "Planning conversation", provider: provider, projectID: projectID,
                workspacePath: try madePlanningFolder(), mode: .planning)
            var candidate = state
            candidate.runtime.conversations.append(conversation)
            if save(planning: planning, state: candidate) { selectedConversationID = conversation.id }
        } catch { self.error = error.localizedDescription }
    }
    /// Puts a question to the Manager.
    @discardableResult
    func send(_ text: String, conversationID: String, model: String?) async -> Bool {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard requireEditableWorkspace(), requireEngineAccess(), !prompt.isEmpty,
              let index = runtime.conversations.firstIndex(where: { $0.id == conversationID && $0.mode == .planning }) else { return false }
        guard !runtime.runs.contains(where: { $0.conversationID == conversationID && RuntimeState.activeRunStatuses.contains($0.status) }) else {
            error = "The Manager is still working on your last question. Stop it, or wait for the answer."; return false
        }
        var candidate = state
        // The first question names the conversation.
        if !candidate.runtime.runs.contains(where: { $0.conversationID == conversationID }) {
            candidate.runtime.conversations[index].title = AgentSessionRecord.displayTitle(prompt, fallback: candidate.runtime.conversations[index].title)
        }
        let run = RuntimeRun(conversationID: conversationID)
        candidate.runtime.runs.append(run)
        candidate.runtime.messages.append(RuntimeMessage(conversationID: conversationID, runID: run.id, role: "user", text: prompt))
        guard save(planning: planning, state: candidate) else { return false }
        queue.append((conversationID, run.id, prompt, model))
        runNext()
        return true
    }
    private func runNext() {
        guard !isShuttingDown, busyRunID == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        guard let conversation = runtime.conversations.first(where: { $0.id == next.conversationID }) else { return runNext() }
        busyRunID = next.runID
        startingRunIDs.insert(next.runID)
        Task { await self.execute(next, conversation: conversation) }
    }
    private func execute(_ pending: (conversationID: String, runID: String, prompt: String, model: String?), conversation: RuntimeConversation) async {
        var startedEngine: NativeAgentRuntime?
        asked = pending
        do {
            let engine: NativeAgentRuntime
            if let existing = runtimes[conversation.id] { engine = existing; startedEngine = existing }
            else {
                let binding = runtime.bindings.first { $0.conversationID == conversation.id }
                guard binding?.isAppOwned != false else { throw AgentRuntimeError.unsupportedSession }
                engine = NativeAgentRuntime(configuration: configuration(conversation.provider))
                runtimes[conversation.id] = engine
                startedEngine = engine
                let stream = await engine.events()
                readers[conversation.id] = Task { for await event in stream { await self.receive(event, conversationID: conversation.id) } }
                _ = try await engine.start(AgentSessionRequest(conversationID: conversation.id, projectID: conversation.projectID,
                    workspacePath: conversation.workspacePath, nativeSessionID: binding?.nativeSessionID, model: pending.model,
                    outputSchema: try JSONDecoder().decode(RuntimeJSON.self, from: Data(ManagerProposalService.outputSchemaJSON.utf8)),
                    previousUsage: binding.flatMap { previousUsage(for: $0) }, nativeSessionConfirmed: binding?.nativeSessionConfirmed ?? true))
            }
            if canceledStartIDs.contains(pending.runID) || isShuttingDown {
                await cancelStartingRun(pending.runID, conversationID: conversation.id, engine: engine)
                return
            }
            let context = managerContext(for: conversation)
            managerContexts[pending.runID] = context
            let prompt = try ManagerProposalService().prompt(question: pending.prompt, state: context.state, projects: context.projects, tokenSummary: context.tokenSummary)
            _ = try await engine.send(AgentTurnRequest(prompt: prompt, runID: pending.runID, model: pending.model))
            if canceledStartIDs.contains(pending.runID) || isShuttingDown {
                await cancelStartingRun(pending.runID, conversationID: conversation.id, engine: engine)
            } else { startingRunIDs.remove(pending.runID) }
        } catch {
            let canceled = canceledStartIDs.remove(pending.runID) != nil || isShuttingDown
            startingRunIDs.remove(pending.runID)
            let uncertain = runtime.runs.first { $0.id == pending.runID }?.status == .unknown
            finish(runID: pending.runID, status: uncertain ? .unknown : (canceled ? .interrupted : .failed),
                result: canceled ? "Stopped before it began." : error.localizedDescription, structuredOutput: nil)
            if !canceled {
                if case AgentRuntimeError.signedOut = error { foundSignedOut(conversation.provider); askForSignIn(conversation.provider) }
                else { self.error = error.localizedDescription }
            }
            // A failed send also yields `.completed`, whose handler can start
            // the next question (possibly with a new engine for this
            // conversation) while this catch is suspended. Release only what
            // this run still owns.
            if let startedEngine, runtimes[conversation.id] === startedEngine {
                runtimes.removeValue(forKey: conversation.id)
                await startedEngine.shutdown()
                readers.removeValue(forKey: conversation.id)?.cancel()
            }
            release(pending.runID)
        }
    }
    /// Lets the next question begin, once per run.
    private func release(_ runID: String) {
        if busyRunID == runID { busyRunID = nil }
        runNext()
    }
    private func cancelStartingRun(_ runID: String, conversationID: String, engine: NativeAgentRuntime) async {
        try? await engine.interrupt()
        await engine.shutdown()
        startingRunIDs.remove(runID); canceledStartIDs.remove(runID)
        let uncertain = runtime.runs.first { $0.id == runID }?.status == .unknown
        finish(runID: runID, status: uncertain ? .unknown : .interrupted, result: uncertain ? "It did not confirm that it stopped." : "Stopped before it began.", structuredOutput: nil)
        // The interrupted turn's `.completed` may already have started the
        // next question while this was suspended.
        if runtimes[conversationID] === engine {
            runtimes.removeValue(forKey: conversationID)
            readers.removeValue(forKey: conversationID)?.cancel()
        }
        release(runID)
    }
    private func previousUsage(for binding: AgentSessionBinding) -> RuntimeTokenUsage? {
        let provisional = runtime.provisionalUsage.first { $0.provider == binding.provider && $0.nativeSessionID == binding.nativeSessionID }
        if let entity = state.tokens.snapshot?.entities.first(where: { $0.provider == binding.provider.rawValue && ($0.sessionID == binding.nativeSessionID || $0.threadID == binding.nativeSessionID) }) {
            func latestCounter(_ observed: Int64?, _ pending: Int?) -> Int? {
                let values = [observed.flatMap(Int.init(exactly:)), pending].compactMap { $0 }.filter { $0 >= 0 }
                return values.max()
            }
            return RuntimeTokenUsage(provider: binding.provider, nativeSessionID: binding.nativeSessionID,
                inputTokens: latestCounter(entity.counters.inputTokens, provisional?.inputTokens), cachedInputTokens: latestCounter(entity.counters.cachedInputTokens, provisional?.cachedInputTokens),
                outputTokens: latestCounter(entity.counters.outputTokens, provisional?.outputTokens), totalTokens: latestCounter(entity.counters.totalTokens, provisional?.totalTokens),
                observedAt: max(entity.observedAt ?? .distantPast, provisional?.observedAt ?? .distantPast))
        }
        return provisional
    }

    private func tokenContext(for projectID: ProjectID?) -> String {
        let scope = projectID.map(canonicalProjectID)
        return assignedUsage.filter { scope == nil || $0.projectID == scope }
            .map { "\($0.projectID.map(plainTitle) ?? "Portfolio"): \($0.counters.totalTokens.map(String.init) ?? "unknown") recorded tokens; partial=\($0.isPartial)" }
            .joined(separator: "\n")
    }
    /// What a Manager conversation sends: only its project's plan, tasks,
    /// milestones, evidence, and usage, or the whole portfolio for an explicit
    /// Portfolio conversation.
    func managerContext(for conversation: RuntimeConversation) -> WorkspaceManagerContext {
        let scoped = ManagerProposalService.scoped(state: planning, projects: planningProjects,
            to: conversation.projectID.map(canonicalProjectID))
        return WorkspaceManagerContext(state: scoped.state, projects: scoped.projects,
            tokenSummary: tokenContext(for: conversation.projectID))
    }
    /// A plain summary and the exact context document the next Manager turn
    /// would send, shown before sending.
    func managerContextPreview(for conversation: RuntimeConversation) -> (summary: String, json: String) {
        let context = managerContext(for: conversation)
        let service = ManagerProposalService()
        let evidence = service.references(state: context.state, projects: context.projects, tokenSummary: "")
            .filter { $0.id.hasPrefix("evidence:") }.count
        let names = context.projects.map(\.displayName).sorted()
        func count(_ value: Int, _ noun: String, _ plural: String? = nil) -> String {
            "\(value) \(value == 1 ? noun : plural ?? noun + "s")"
        }
        var parts = [
            conversation.projectID == nil ? "Portfolio: \(count(names.count, "project"))" : "Project: \(names.first ?? title(for: conversation.projectID))",
            count(context.state.plans.count, "plan"), count(context.state.tasks.count, "task"),
            count(context.state.milestones.count, "milestone"),
            count(evidence, "evidence summary", "evidence summaries"),
        ]
        if !context.tokenSummary.isEmpty { parts.append("recorded token totals") }
        let json = (try? service.contextJSON(question: "<your instruction>", state: context.state,
            projects: context.projects, tokenSummary: context.tokenSummary)) ?? ""
        return (parts.joined(separator: ", "), json)
    }
    /// Every save re-encrypts the whole checkpoint, so frequent stream events
    /// update memory at once and share one checkpoint at most this often.
    /// Bindings, run starts, completions, and user actions still save at once.
    static let streamCheckpointDelay: Duration = .seconds(1)
    private func scheduleStreamCheckpoint() {
        guard streamCheckpoint == nil else { return }
        streamCheckpoint = Task {
            try? await Task.sleep(for: Self.streamCheckpointDelay)
            guard !Task.isCancelled else { return }
            _ = self.save(planning: self.planning, state: self.state, allowDuringShutdown: true)
        }
    }
    private func receive(_ event: AgentRuntimeEvent, conversationID: String) async {
        var candidate = state
        var coalesce = false
        switch event {
        case let .binding(binding):
            candidate.runtime.bindings.removeAll { $0.conversationID == binding.conversationID }
            candidate.runtime.bindings.append(binding)
        case let .runStarted(runID):
            diagnostics[conversationID] = nil
            if let index = candidate.runtime.runs.firstIndex(where: { $0.id == runID }) { candidate.runtime.runs[index].status = .running }
        case let .textDelta(runID, text):
            appendAssistant(text, runID: runID, conversationID: conversationID, replace: false, state: &candidate)
            coalesce = true
        case let .textCompleted(runID, text):
            appendAssistant(text, runID: runID, conversationID: conversationID, replace: true, state: &candidate)
            coalesce = true
        case let .usage(usage):
            candidate.runtime.provisionalUsage.removeAll { $0.provider == usage.provider && $0.nativeSessionID == usage.nativeSessionID }
            candidate.runtime.provisionalUsage.append(usage)
            coalesce = true
        case let .completed(runID, status, result, structuredOutput):
            // What the tool said beside its answers matters only when it failed.
            let said = status == .failed || status == .unknown ? diagnostics[conversationID].map(TerminalText.plain) : nil
            if status == .succeeded, let provider = runtime.conversations.first(where: { $0.id == conversationID })?.provider { signInWasTaken(by: provider) }
            finish(runID: runID, status: status, result: [result, said].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n"), structuredOutput: structuredOutput)
            if status != .succeeded || outdatedPlanners.contains(conversationID) {
                outdatedPlanners.remove(conversationID)
                // Taken out before the pause, so the next question of this
                // conversation never finds a runtime that is closing.
                let failed = runtimes.removeValue(forKey: conversationID)
                let reader = readers.removeValue(forKey: conversationID)
                await failed?.shutdown()
                reader?.cancel()
            }
            release(runID)
            // On its own: this may be the task of a reader that just ended.
            Task { await refreshUsage() }
            return
        case let .diagnostic(message): diagnostics[conversationID] = String(message.suffix(2_000)); return
        case .signedOut:
            guard let provider = runtime.conversations.first(where: { $0.id == conversationID })?.provider else { return }
            signInWasRefused(by: provider); askForSignIn(provider)
            return
        }
        if coalesce {
            state = candidate
            scheduleStreamCheckpoint()
        } else {
            _ = save(planning: planning, state: candidate, allowDuringShutdown: true)
        }
    }
    private func appendAssistant(_ text: String, runID: String, conversationID: String, replace: Bool, state: inout PersonalWorkspaceState) {
        if let index = state.runtime.messages.firstIndex(where: { $0.runID == runID && $0.role == "assistant" }) {
            if replace { state.runtime.messages[index].text = text } else { state.runtime.messages[index].text += text }
        } else { state.runtime.messages.append(RuntimeMessage(conversationID: conversationID, runID: runID, role: "assistant", text: text)) }
    }
    private func finish(runID: String, status: AgentRunStatus, result: String?, structuredOutput: RuntimeJSON?) {
        // One that is stopped right as it begins is over before its tool has
        // ended, and holds nothing up from then on.
        startingRunIDs.remove(runID)
        let context = managerContexts.removeValue(forKey: runID)
        var candidate = state
        guard let index = candidate.runtime.runs.firstIndex(where: { $0.id == runID }) else { return }
        candidate.runtime.runs[index].status = status; candidate.runtime.runs[index].completedAt = Date()
        candidate.runtime.runs[index].result = result; candidate.runtime.runs[index].structuredOutput = structuredOutput
        var nextPlanning = planning
        if status == .succeeded, let context {
            do {
                let body = try structuredOutput?.encodedString() ?? result
                    ?? candidate.runtime.messages.first { $0.runID == runID && $0.role == "assistant" }?.text ?? ""
                var proposal = try ManagerProposalService().decode(response: body, state: context.state, projects: context.projects, tokenSummary: context.tokenSummary)
                // Always Project Control's own link, whatever the response contained.
                proposal.conversationID = candidate.runtime.runs[index].conversationID
                nextPlanning.proposals.append(proposal)
            } catch { self.error = "The Manager answered in a form that cannot be applied, so nothing changed: \(error.localizedDescription)" }
        }
        _ = save(planning: nextPlanning, state: candidate, allowDuringShutdown: true)
    }
    /// The Manager's own turns are no work on a project, so no project gets
    /// their tokens.
    func keep(_ binding: AgentSessionBinding) {
        guard isReady, !isShuttingDown else { return }
        state.runtime.bindings.removeAll { $0.conversationID == binding.conversationID }
        state.runtime.bindings.append(binding)
        scheduleStreamCheckpoint()
    }
    /// Records an owner decision that changes no other workspace state.
    func recordAudit(_ action: String, target: String = "") {
        guard isReady else { return }
        var candidate = state
        candidate.recordAudit(action, target: target)
        _ = save(planning: planning, state: candidate, allowDuringShutdown: true)
    }
    func interrupt(conversationID: String) async {
        if let queued = queue.first(where: { $0.conversationID == conversationID }) {
            queue.removeAll { $0.conversationID == conversationID }
            finish(runID: queued.runID, status: .interrupted, result: "Stopped before it began.", structuredOutput: nil)
        } else if let run = runtime.runs.last(where: { $0.conversationID == conversationID && startingRunIDs.contains($0.id) }) {
            canceledStartIDs.insert(run.id)
        } else {
            do { try await runtimes[conversationID]?.interrupt() } catch { self.error = error.localizedDescription }
        }
    }
    func setTracking(_ enabled: Bool) async {
        guard requireEditableWorkspace() else { return }
        var candidate = state; candidate.tokens.isEnabled = enabled
        candidate.recordAudit(enabled ? "Token monitoring turned on" : "Token monitoring turned off")
        guard save(planning: planning, state: candidate) else { return }
        if enabled { await refreshUsage() } else { await monitor?.stop(); monitor = nil }
    }
    func refreshUsage() async {
        guard isReady, hasTokenCounter, state.tokens.isEnabled, !isRefreshingUsage, !isShuttingDown else { return }
        let revision = lifecycleRevision
        isRefreshingUsage = true
        defer { isRefreshingUsage = false }
        do {
            if monitor == nil {
                var configuration = try TokenCompanionService.Configuration.bundled()
                if AppDistribution.allowsFixtureEngines,
                    let repository = UIAuditLaunchConfiguration.existingArtifact(.repository) {
                    let fixtures = repository.deletingLastPathComponent()
                    configuration = TokenCompanionService.Configuration(pythonExecutable: configuration.pythonExecutable,
                        metricsScript: configuration.metricsScript, stateDirectory: fixtures.appendingPathComponent("token-state"),
                        environmentOverrides: ["CODEX_HOME": fixtures.appendingPathComponent("codex").path,
                            "CLAUDE_CONFIG_DIR": fixtures.appendingPathComponent("claude").path])
                }
                monitor = TokenCompanionService(configuration: configuration)
            }
            guard let monitor else { return }
            let endpoint = try await monitor.start(enabled: true)
            guard lifecycleRevision == revision, isReady, !isShuttingDown, state.tokens.isEnabled else {
                await monitor.stop(); return
            }
            let client = try TokenUsageProvider(endpoint: endpoint.url,
                transport: TokenURLSessionTransport(bearerToken: endpoint.accessToken))
            let snapshot = try await client.refresh(previous: state.tokens.snapshot)
            guard lifecycleRevision == revision, isReady, !isShuttingDown, state.tokens.isEnabled else { return }
            var candidate = state; candidate.tokens.snapshot = snapshot; candidate.tokens.lastErrorCode = snapshot.health.errorCode
            usageDueAt = Date().addingTimeInterval(snapshot.health.isStale ? Self.usageInterval.retry : Self.usageInterval.normal)
            _ = save(planning: planning, state: candidate)
        } catch {
            guard lifecycleRevision == revision, isReady, !isShuttingDown else { return }
            usageDueAt = Date().addingTimeInterval(Self.usageInterval.retry)
            var candidate = state; candidate.tokens.lastErrorCode = error.localizedDescription
            if candidate.tokens.snapshot != nil { candidate.tokens.snapshot?.health.isStale = true }
            // The same failure again changes nothing worth storing.
            if candidate != state { _ = save(planning: planning, state: candidate) }
        }
    }
    /// Every refresh stores the counters of every session, so a quiet app
    /// reads them seldom. A read that failed, or found the first scan still
    /// running, is tried again soon.
    static let usageInterval = (normal: TimeInterval(300), retry: TimeInterval(15))
    func tick(now: Date = Date()) async { if isReady, now >= usageDueAt { await refreshUsage() } }
    func shutdown() async {
        lifecycleRevision += 1
        isShuttingDown = true
        queue.removeAll()
        canceledStartIDs.formUnion(startingRunIDs)
        for engine in Array(runtimes.values) { try? await engine.interrupt(); await engine.shutdown() }
        for reader in readers.values { reader.cancel() }
        readers.removeAll(); runtimes.removeAll(); busyRunID = nil
        await monitor?.stop(); monitor = nil
        var candidate = state; candidate.runtime.recoverInterruptedRuns()
        _ = save(planning: planning, state: candidate, allowDuringShutdown: true)
        isReady = false
    }
    /// The program that runs for this tool: the owner's choice, or the one
    /// found on this Mac. Empty when there is none.
    func executable(_ provider: AgentProvider) -> String {
        let chosen = provider == .codex ? state.preferences.codexExecutable : state.preferences.claudeExecutable
        return chosen.isEmpty ? Self.findEngine(provider) : chosen
    }
    private static func findEngine(_ provider: AgentProvider) -> String {
        let executable = provider == .codex ? "codex" : "claude"
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
        let candidates = paths.map { URL(fileURLWithPath: $0).appendingPathComponent(executable).path }
            + (provider == .codex ? ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"] : [])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? ""
    }
}

struct WorkspaceManagerContext {
    let state: PlanningState
    let projects: [ProjectSnapshot]
    let tokenSummary: String
}
