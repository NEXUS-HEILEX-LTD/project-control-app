import AppKit
import Combine
import Foundation
import ProjectControlCore

@MainActor
final class PortfolioModel: ObservableObject {
    let workspace: WorkspaceModel
    let sessions: SessionCenter
    /// Every session worked on here.
    let center: CommandCenter
    /// Commands to all projects.
    private(set) var fleet: FleetCenter!
    /// Sessions that run in the cloud.
    private(set) var cloud: CloudCenter!
    /// Sessions on this Mac that have a branch of their own.
    private(set) var copies: CopyCenter!
    /// Their pull requests on GitHub.
    private(set) var pulls: PullCenter!
    /// Prompts at their time, and sessions that wait for a plan to open.
    private(set) var routines: RoutineCenter!
    /// What sessions remember, and ask other projects.
    private(set) var talks: TalkCenter!
    /// Choosing a page leaves the session that is open.
    @Published var selection: PortfolioSection = .home { didSet { if openSessionID != nil { openSessionID = nil } } }
    /// The session whose page is open on top of the selected one, if any.
    @Published private(set) var openSessionID: String?
    /// The session that was open last in each project.
    private var places: [ProjectID: String] = [:]
    /// Which page of the project is open.
    @Published private(set) var projectPart = ProjectPart.overview
    /// On the Manager's page the plans for goals and tasks, and not the
    /// conversation.
    @Published var showsPlans = false
    /// A session that still works and is to be closed: the owner is asked.
    @Published var closing: LiveSession?
    /// The project whose goal is being written down.
    @Published var writtenGoal: ProjectID?
    @Published var showsSwitcher = false
    /// Goes up when the search field of the page should take the keyboard.
    @Published private(set) var searchCount = 0
    /// The project whose new name is being asked for.
    @Published var renaming: ProjectID?
    /// The task being written down in a window over any page.
    @Published var writtenTask: PlanningTask?
    /// The project whose page is open in Projects, if any.
    @Published var openProjectID: ProjectID?
    /// When every approved repository was last read, stored or not.
    @Published private(set) var repositoriesReadAt: Date?
    @Published private(set) var isReadingRepositories = false
    /// Why the last read missed something, in plain words, for Home.
    @Published private(set) var repositoryProblem: String?
    @Published var projects: [ProjectSnapshot] = []
    @Published var attentionItems: [AttentionItem] = []
    @Published var sources: [SourceStatus] = [
        SourceStatus(
            id: PortfolioModel.localGitSourceID,
            name: "Local Git",
            detail: "Choose one or more folders to grant read-only discovery access.",
            health: .unknown,
            coverage: .notScanned,
            observedAt: .distantPast
        )
    ]
    @Published var searchText = ""
    @Published var approvedRoots: [URL] = []
    @Published var scanError: String?
    @Published var lastScanAt: Date?
    @Published private(set) var persistenceError: String?
    @Published private(set) var isPersistenceLoading = true
    @Published private(set) var isPersistenceReady = false
    @Published private(set) var persistenceActivityMessage: String?
    @Published private(set) var recoveryCode: String?
    @Published private var operationGate =
        ExclusiveOperationGate<PortfolioExclusiveOperation>()

    private let scanner: RepositoryScanner
    private let repositoryInspector: RepositoryInspectionCoordinator
    private let projectionEngine: ProjectionEngine
    private let refreshPlanner: LocalGitRefreshPlanner
    private let providerIngestionPlanner: ProviderIngestionPlanner
    private let agentLoopIngestionPlanner: AgentLoopIngestionPlanner
    private let continuityEngine: ContinuitySuggestionEngine
    private let handoffBuilder: HandoffPackageBuilder
    private let snapshotBuilder: AgentSnapshotBuilder
    private let snapshotWriter: any SnapshotWriting
    /// Records that wait belong to the storage they were made for.
    private var stateStore: ProjectControlStore? { didSet { pendingRuns.removeAll() } }
    private var persistedIdentities: [PersistedProjectIdentity] = []
    private(set) var workspaceIdentities: [PersistedWorkspaceIdentity] = []
    private(set) var identityIssues: [IdentityIssue] = []
    private(set) var identityAliases: [ProjectCanonicalAlias] = []
    private(set) var passiveSourceConnections: [PassiveSourceConnection] = []
    private(set) var agentLoopTrustRegistry = AgentLoopTrustRegistry()
    private(set) var agentLoopReceiptLedger = AgentLoopReceiptLedger()
    private var sourceCursors: [String: String] = [:]
    private(set) var retentionSettings = RetentionSettings()
    private(set) var freshnessSettings = FreshnessSettings()
    private var didAttemptPersistenceBootstrap = false
    private var pendingRuns: [ProjectObservation] = []
    /// A write takes in what comes within this time after the one before it.
    private static let runPause = Duration.seconds(2)
    private var runsStoredAt: ContinuousClock.Instant?
    private var runsTask: Task<Void, Never>?
    /// What the last stored scan saw, to tell whether a later read changed anything.
    private var storedRepositoryState: (signature: Set<String>, storedAt: Date)?
    private var refreshLoops: [Task<Void, Never>] = []
    @Published private(set) var lastSessionImportSummary: ProviderSessionMetadataExporter.Summary?

    init(
        scanner: RepositoryScanner = RepositoryScanner(),
        gitClient: any GitRepositoryInspecting = GitClient(),
        maximumConcurrentRepositoryInspections: Int =
            RepositoryInspectionCoordinator.defaultMaximumConcurrentInspections,
        projectionEngine: ProjectionEngine = ProjectionEngine(),
        snapshotBuilder: AgentSnapshotBuilder = AgentSnapshotBuilder(),
        snapshotWriter: (any SnapshotWriting)? = nil
    ) {
        let workspace = WorkspaceModel()
        self.workspace = workspace
        let center = CommandCenter(workspace: workspace)
        self.center = center
        self.sessions = SessionCenter(workspace: workspace, center: center)
        self.scanner = scanner
        self.repositoryInspector = RepositoryInspectionCoordinator(
            inspector: gitClient,
            maximumConcurrentInspections: maximumConcurrentRepositoryInspections
        )
        self.projectionEngine = projectionEngine
        self.refreshPlanner = LocalGitRefreshPlanner(
            projectionEngine: projectionEngine
        )
        self.providerIngestionPlanner = ProviderIngestionPlanner(
            projectionEngine: projectionEngine
        )
        self.agentLoopIngestionPlanner = AgentLoopIngestionPlanner(
            projectionEngine: projectionEngine
        )
        self.continuityEngine = ContinuitySuggestionEngine()
        self.handoffBuilder = HandoffPackageBuilder()
        self.snapshotBuilder = snapshotBuilder
        self.snapshotWriter = snapshotWriter ?? Self.snapshotWriterForLaunch()
        // Installed unconditionally: storage can become available later via a
        // restore or recovery from the locked screen, not only via bootstrap.
        // The closure resolves the live store on each call and fails closed
        // while none is open.
        center.onRun = { [weak self] session, run in self?.record(session, as: run) }
        fleet = FleetCenter(model: self)
        cloud = CloudCenter(model: self)
        cloud.onChange = { [weak self] in self?.fleet.changed($0) }
        cloud.onForget = { [weak self] in self?.fleet.forgotten($0) }
        copies = CopyCenter(model: self)
        pulls = PullCenter(model: self)
        routines = RoutineCenter(model: self)
        talks = TalkCenter(model: self)
        sessions.present = { [weak self] record in
            guard let self else { return }
            if let session = cloud[record.id] { show(session) } else { show(self.center.open(record)) }
        }
        workspace.persist = { [weak self] planning, personal in
            guard let self, let store = self.stateStore else { return false }
            var candidate = self.currentApplicationState()
            candidate.planningState = planning; candidate.workspaceState = personal
            do { try store.saveApplicationState(candidate); return true }
            catch { self.workspace.error = error.localizedDescription; return false }
        }
    }

    /// Display name for a project ID, or a neutral label once the project is
    /// no longer in the portfolio.
    func projectName(_ projectID: ProjectID) -> String {
        projects.contains { $0.id == projectID } ? workspace.title(for: projectID) : "an unavailable project"
    }

    var isScanning: Bool {
        operationGate.activeOperation == .scan
            || operationGate.activeOperation == .identityUpdate
    }

    var isImporting: Bool {
        switch operationGate.activeOperation {
        case .explicitExportImport,
             .agentLoopKeyTrust,
             .agentLoopKeyRevocation,
             .agentLoopReceiptImport:
            true
        default:
            false
        }
    }

    /// Every operation that reads or mutates the active database or its key
    /// lifecycle shares this state, including scans and imports. UI checks are
    /// advisory; the lease remains the authoritative fail-closed boundary.
    var isManagingPersistence: Bool {
        operationGate.isOccupied
    }

    var sourceSummary: String {
        if let persistenceError {
            return persistenceError
        }
        if isScanning {
            return "Reading approved folders…"
        }
        guard !sources.isEmpty else {
            return "No sources configured"
        }
        // Report the weakest source and stale projects, never only the first
        // source: a failed provider must not hide behind a healthy Local Git.
        let incomplete = sources.filter { $0.coverage != .complete || !$0.health.isUsable }
        let staleProjects = projects.filter(\.isStale).count
        var summary = incomplete.isEmpty
            ? "All \(sources.count) source\(sources.count == 1 ? "" : "s") complete"
            : "\(sources.count - incomplete.count) of \(sources.count) sources complete; "
                + "\(ApplicationVisibleText.shown(incomplete[0].name)): \(incomplete[0].coverage.title.lowercased())"
        if staleProjects > 0 {
            summary += "; \(staleProjects) stale project\(staleProjects == 1 ? "" : "s")"
        }
        return summary
    }

    var persistedIdentityCount: Int {
        persistedIdentities.count
    }

    var retentionSummary: String {
        "Retention is set to \(retentionSettings.evidenceDays.of("day")) for evidence and \(retentionSettings.providerEventDays.of("day")) for tool events. Nothing is deleted automatically."
    }

    func cursorPresent(for sourceID: SourceID) -> Bool {
        sourceCursors[sourceID.rawValue] != nil
    }

    func retentionScope(for sourceID: SourceID) -> String {
        if passiveSourceConnections.contains(where: { $0.id == sourceID }) {
            return "\(retentionSettings.providerEventDays.of("day")), its evidence \(retentionSettings.evidenceDays.of("day"))"
        }
        return retentionSettings.evidenceDays.of("day")
    }

    var agentLoopTrustedKeys: [AgentLoopTrustedKey] {
        agentLoopTrustRegistry.keys
    }

    var continuitySuggestions: [ContinuitySuggestion] {
        continuityEngine.suggest(
            from: projects.map {
                ContinuityProjectContext(
                    snapshot: $0,
                    repositoryState: repositoryState(for: $0)
                )
            },
            generatedAt: lastScanAt ?? projects.map(\.asOf).max() ?? .distantPast
        ).suggestions
    }

    func scan(approvedRoots newRoots: [URL]) async {
        let normalizedRoots = Array(
            Set(newRoots.map(\.standardizedFileURL))
        ).sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        guard !normalizedRoots.isEmpty else { return }

        guard let lease = beginExclusiveOperation(.scan) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        await performScan(approvedRoots: normalizedRoots)
    }

    func rescan() async {
        guard !approvedRoots.isEmpty else { return }

        guard let lease = beginExclusiveOperation(.scan) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        await performScan(approvedRoots: approvedRoots)
    }

    func preparePersistence() async {
        guard let lease = beginExclusiveOperation(.persistenceBootstrap) else {
            return
        }
        defer { finishExclusiveOperation(lease) }
        await bootstrapPersistence()
    }

    /// `askingOwner` lets macOS show its own question about the key, once.
    func retryPersistence(askingOwner: Bool = false) async {
        guard !isPersistenceLoading else {
            return
        }
        guard let lease = beginExclusiveOperation(.persistenceRetry) else {
            rejectBusyPersistenceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        didAttemptPersistenceBootstrap = false
        isPersistenceLoading = true
        persistenceError = nil
        await bootstrapPersistence(askingOwner: askingOwner)
    }

    func confirmIdentity(
        issueID: IdentityIssueID,
        targetProjectID: ProjectID
    ) async {
        guard let lease = beginExclusiveOperation(.identityUpdate) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        var registry = currentIdentityRegistry()
        guard registry.confirm(
            issueID: issueID,
            targetProjectID: targetProjectID,
            aliasID: IdentityAliasID(UUID().uuidString),
            at: Date()
        ) != nil else {
            scanError = "This question is no longer open."
            return
        }
        guard persistIdentityRegistry(registry, at: Date()) else {
            return
        }
        if !approvedRoots.isEmpty {
            await performScan(approvedRoots: approvedRoots)
        }
    }

    func revokeIdentityAlias(_ aliasID: IdentityAliasID) async {
        guard let lease = beginExclusiveOperation(.identityUpdate) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        var registry = currentIdentityRegistry()
        guard registry.revokeAlias(aliasID, at: Date()) != nil else {
            scanError = "This confirmation was already undone."
            return
        }
        guard persistIdentityRegistry(registry, at: Date()) else {
            return
        }
        if !approvedRoots.isEmpty {
            await performScan(approvedRoots: approvedRoots)
        }
    }

    func resolveAttention(_ itemID: AttentionItemID) async {
        guard let lease = beginExclusiveOperation(.attentionResolution) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }
        guard let item = attentionItems.first(where: { $0.id == itemID }),
              let project = projects.first(where: { $0.id == item.projectID })
        else {
            scanError = "This item is no longer current."
            return
        }

        let resolvedAt = Date()
        let resolution = ProjectObservation(
            id: ObservationID(UUID().uuidString),
            projectID: project.id,
            sourceID: Self.manualSourceID,
            trust: .manualAssertion,
            payload: .attentionResolution(item.id),
            observedAt: resolvedAt,
            effectiveAt: resolvedAt
        )
        commitObservations(
            [resolution],
            in: stateStore,
            successMessage: "Resolved. The evidence stays in the history."
        )
    }

    /// Records an owner gate, blocker, or relationship decision (DESIGN §2
    /// Yellow, §5) as an immutable manual observation on the project.
    func recordOwnerDecision(_ decision: OwnerDecision, for projectID: ProjectID) async {
        guard let lease = beginExclusiveOperation(.ownerDecision) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }
        guard let project = projects.first(where: { $0.id == projectID }) else {
            scanError = "The project is no longer current."
            return
        }
        do {
            try decision.validate(
                projectID: projectID,
                knownProjectIDs: Set(projects.map(\.id))
            )
        } catch {
            scanError = Self.ownerDecisionMessage(for: error)
            return
        }
        commitObservations(
            [decision.observation(projectID: project.id, recordedAt: Date())],
            in: stateStore,
            successMessage: "Your decision is recorded. Earlier ones stay in the history."
        )
    }

    /// Reprojects each affected project with its appended observations and
    /// commits the observations and checkpoint in one transaction.
    /// Observations for projects that are no longer current are dropped.
    private func commitObservations(
        _ observations: [ProjectObservation],
        in stateStore: ProjectControlStore,
        successMessage: String?
    ) {
        guard let recordedAt = observations.map(\.observedAt).max() else { return }
        do {
            var nextProjects = projects
            var committedProjects: [ApplicationCommitProject] = []
            let byProject = Dictionary(grouping: observations, by: \.projectID)
            for projectID in byProject.keys.sorted() {
                guard let index = nextProjects.firstIndex(where: { $0.id == projectID }),
                      let added = byProject[projectID] else { continue }
                let project = nextProjects[index]
                var histories: [ProjectID: ProjectHistory] = [:]
                let relatedIDs = [project.id] + identityAliases
                    .filter { $0.isActive && $0.toProjectID == project.id }
                    .map(\.fromProjectID)
                for id in relatedIDs {
                    guard let stored = try stateStore.project(id: id) else { continue }
                    histories[id] = ProjectHistory(
                        project: stored,
                        observations: try stateStore.observations(projectID: id),
                        evidence: try stateStore.evidence(projectID: id)
                    )
                }
                let history = ProjectHistory.combining(
                    projectID: project.id,
                    aliases: identityAliases,
                    histories: histories
                )
                nextProjects[index] = projectionEngine.project(
                    ProjectionInput(
                        projectID: project.id,
                        displayName: project.displayName,
                        observations: (history?.observations ?? []) + added,
                        evidence: history?.evidence ?? [],
                        sourceStatuses: project.sourceStatuses,
                        repositoryState: repositoryState(for: project),
                        asOf: recordedAt
                    )
                )
                // Projects carried over from an earlier checkpoint may have no
                // projects-table row yet; an observation requires its parent,
                // so the project is committed in the same transaction.
                committedProjects.append(
                    ApplicationCommitProject(id: project.id, displayName: project.displayName)
                )
            }
            let committedIDs = Set(committedProjects.map(\.id))
            let committed = observations.filter { committedIDs.contains($0.projectID) }
            guard !committed.isEmpty else { return }
            let state = currentApplicationState(projects: nextProjects)
            try stateStore.commitApplicationState(
                state,
                projects: committedProjects,
                observations: committed,
                evidence: [],
                updatedAt: recordedAt
            )
            apply(state)
            if let successMessage {
                persistenceActivityMessage = successMessage
                scanError = nil
            }
            publishAgentSnapshot(generatedAt: recordedAt)
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
        }
    }

    /// Sets down on its project that a session works here, or how that ended.
    /// Records wait while another storage operation holds the gate.
    private func record(_ session: LiveSession, as run: SessionLifecycle) {
        guard isPersistenceReady,
              let projectID = sessions.project(in: session.folder, id: session.recordID)?.id,
              projects.contains(where: { $0.id == projectID }) else { return }
        let folder = SessionListingState.canonicalFolder(session.folder)
        let workspaceID = workspaceIdentities.first { $0.currentPath == folder || $0.confirmedPaths.contains(folder) }?.id
        pendingRuns.append(SessionRunObservation.observation(sessionID: SessionRunObservation.sessionID(recordID: session.recordID),
            projectID: projectID, workspaceID: workspaceID, lifecycle: run, at: Date()))
        storeRunsSoon()
    }

    /// The first one is stored at once. A command to all projects starts many
    /// sessions together, and those share the next write.
    private func storeRunsSoon() {
        guard runsTask == nil else { return }
        guard let last = runsStoredAt, last.advanced(by: Self.runPause) > .now else { return storeRuns() }
        runsTask = Task { [weak self] in
            try? await Task.sleep(until: last.advanced(by: Self.runPause), clock: .continuous)
            self?.runsTask = nil
            self?.storeRuns()
        }
    }

    /// Nothing runs as the app opens. A session recorded as working then was
    /// cut off with the app, and nobody saw how it ended.
    private func settleRuns() {
        let now = Date()
        for project in projects {
            for session in project.sessions where session.sourceID == SessionRunObservation.sourceID && session.lifecycle == .running {
                pendingRuns.append(SessionRunObservation.observation(sessionID: session.id, projectID: project.id, workspaceID: nil, lifecycle: .unknown, at: now))
            }
        }
        storeRuns()
    }

    /// Stores what waits. Nothing comes after the end of the last session.
    func storeRuns() {
        // Tried again when the current storage operation finishes.
        guard !pendingRuns.isEmpty, let stateStore, isPersistenceReady, let lease = beginExclusiveOperation(.sessionRun) else { return }
        defer { finishExclusiveOperation(lease) }
        runsStoredAt = .now
        let observations = pendingRuns
        pendingRuns.removeAll()
        commitObservations(observations, in: stateStore, successMessage: nil)
    }

    /// Ends what runs in both tools before the storage behind it is replaced.
    /// The sessions stay with their tools.
    func endRunningWork() async {
        await center.shutdown()
        storeRuns()
        await sessions.stop()
        await workspace.shutdown()
    }

    func refreshFreshness() {
        guard isPersistenceReady else { return }
        let now = Date()
        projects = projects.map { projectionEngine.revalidate($0, asOf: now, freshness: freshnessSettings) }
        sources = projectionEngine.revalidateSources(sources.map { $0.withDefaultFreshness(seconds: $0.id == Self.localGitSourceID ? freshnessSettings.localGitSeconds : freshnessSettings.providerSeconds) }, asOf: now)
        attentionItems = sortedAttentionItems(from: projects)
        workspace.reportedProjects = projects
        publishAgentSnapshot(generatedAt: now)
    }

    func updateSettings(gitMinutes: Double, providerMinutes: Double, evidenceDays: Int, eventDays: Int) {
        // Settings writes share the persistence lease so an in-flight scan,
        // import, or restore cannot overwrite or archive them.
        guard let lease = beginExclusiveOperation(.settingsUpdate) else {
            rejectBusySettingsOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }
        var candidate = currentApplicationState()
        candidate.freshnessSettings = FreshnessSettings(localGitSeconds: gitMinutes * 60, providerSeconds: providerMinutes * 60)
        candidate.retentionSettings = RetentionSettings(evidenceDays: max(1, evidenceDays), providerEventDays: max(1, eventDays))
        candidate.workspaceState.recordAudit("Freshness and retention settings changed",
            target: "Git \(Int(gitMinutes)) min; providers \(Int(providerMinutes)) min; evidence \(max(1, evidenceDays)) days; provider events \(max(1, eventDays)) days")
        do { try stateStore.saveApplicationState(candidate); apply(candidate, revalidateAt: Date()) }
        catch { workspace.error = error.localizedDescription }
    }

    func removeDiscoveryRoot(_ root: URL) {
        // A scan captures its roots up front and commits them when it
        // finishes; holding the lease keeps that commit from re-granting a
        // folder the user just removed.
        guard let lease = beginExclusiveOperation(.discoveryRootRemoval) else {
            rejectBusySettingsOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }
        var candidate = currentApplicationState()
        candidate.approvedRootPaths.removeAll { $0 == root.path }
        candidate.workspaceState.recordAudit("Discovery folder removed", target: root.path)
        do {
            try stateStore.saveApplicationState(candidate)
            apply(candidate, revalidateAt: Date())
            // It may have been about this folder; the next read tells again.
            repositoryProblem = nil
        } catch { workspace.error = error.localizedDescription }
    }

    func disconnectSource(_ id: SourceID) {
        guard let lease = beginExclusiveOperation(.sourceDisconnect) else {
            rejectBusySettingsOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }
        let now = Date()
        var candidate = currentApplicationState()
        candidate.passiveSourceConnections.removeAll { $0.id == id }
        candidate.workspaceState.recordAudit("Source disconnected", target: id.rawValue)
        candidate.sourceCursors.removeValue(forKey: id.rawValue)
        candidate.sources = candidate.sources.map { source in
            guard source.id == id else { return source }
            return SourceStatus(id: source.id, name: source.name, detail: "Disconnected; prior evidence retained.",
                health: .unknown, coverage: .notScanned, observedAt: now)
        }
        let replacements = candidate.sources.filter { $0.id == id }
        // Only projects that already carry this source are affected; adding
        // its status to every project would mark unrelated projects stale.
        candidate.projects = candidate.projects.map { project in
            guard project.sourceStatuses.contains(where: { $0.id == id }) else { return project }
            return projectionEngine.retainLastKnown(project, replacingSourceStatuses: replacements, asOf: now)
        }
        do { try stateStore.saveApplicationState(candidate); apply(candidate); publishAgentSnapshot(generatedAt: now) }
        catch { workspace.error = error.localizedDescription }
    }

    func createBackup(at destinationURL: URL) {
        guard let lease = beginExclusiveOperation(.backupCreation) else {
            rejectBusyPersistenceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else {
            persistenceActivityMessage = "Encrypted storage is not available."
            return
        }

        do {
            try stateStore.createBackup(at: destinationURL)
            persistenceActivityMessage = "Encrypted backup created successfully."
        } catch {
            persistenceActivityMessage = "Backup failed: \(Self.persistenceMessage(for: error))"
        }
    }

    func createRecoveryKit(at destinationURL: URL) async {
        guard let lease = beginExclusiveOperation(.recoveryKitCreation) else {
            rejectBusyPersistenceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard let stateStore, isPersistenceReady else {
            persistenceActivityMessage =
                "Encrypted storage must be unlocked and idle before creating a recovery kit."
            return
        }

        recoveryCode = nil
        // The save panel lets the user confirm "Replace", but kits are never
        // overwritten. Fail before the backup and key work instead of after.
        // The writer's own no-overwrite check remains authoritative.
        var existingDestination = stat()
        if lstat(destinationURL.path, &existingDestination) == 0 {
            persistenceActivityMessage =
                "Recovery-kit creation failed: Project Control never replaces an existing recovery kit. Choose a new file name."
            return
        }
        persistenceActivityMessage = "Creating the recovery kit…"

        do {
            let configuration = try Self.persistenceLaunchConfiguration()
            let keyStore = configuration.keychainService.map {
                KeychainEncryptionKeyStore(service: $0)
            } ?? KeychainEncryptionKeyStore()
            let key = try ApplicationEncryptionKeyManager(storage: keyStore)
                .loadOrCreateKey(databaseExists: true)
            let temporaryBackupURL = configuration.databaseURL
                .deletingLastPathComponent()
                .appendingPathComponent(
                    ".project-control-recovery-source-\(UUID().uuidString).sqlite"
                )

            let code = try await Task.detached(priority: .userInitiated) {
                defer {
                    try? FileManager.default.removeItem(at: temporaryBackupURL)
                    try? FileManager.default.removeItem(
                        at: URL(fileURLWithPath: temporaryBackupURL.path + "-wal")
                    )
                    try? FileManager.default.removeItem(
                        at: URL(fileURLWithPath: temporaryBackupURL.path + "-shm")
                    )
                }
                try stateStore.createBackup(at: temporaryBackupURL)
                return try RecoveryKitWriter().write(
                    databaseURL: temporaryBackupURL,
                    applicationKey: key,
                    to: destinationURL
                )
            }.value

            recoveryCode = code.encoded
            persistenceActivityMessage =
                "Recovery kit created. Store its one-time recovery code separately."
        } catch {
            persistenceActivityMessage =
                "Recovery-kit creation failed: \(Self.persistenceMessage(for: error))"
        }
    }

    func clearRecoveryCode() {
        recoveryCode = nil
    }

    func restoreRecoveryKit(
        from artifactURL: URL,
        recoveryCode encodedRecoveryCode: String
    ) async {
        guard let lease = beginExclusiveOperation(.recoveryKitRestore) else {
            rejectBusyPersistenceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        // Revocations made since the kit was written must survive it.
        let stateBeforeRestore = isPersistenceReady ? currentApplicationState() : nil

        // Running work is stopped only after the kit authenticates and
        // validates, so a rejected kit or wrong code leaves it untouched.
        var didShutDownWorkspace = false
        defer { if didShutDownWorkspace { Task { await workspace.activate() } } }
        persistenceActivityMessage = "Checking the recovery kit…"

        do {
            let configuration = try Self.persistenceLaunchConfiguration()
            let databaseURL = configuration.databaseURL
            let parentURL = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let nonce = UUID().uuidString
            let recoveredRawURL = parentURL.appendingPathComponent(
                ".project-control-recovery-raw-\(nonce).sqlite"
            )
            let stagedURL = parentURL.appendingPathComponent(
                ".project-control-recovery-validated-\(nonce).sqlite"
            )
            let code = try RecoveryCode(encoded: encodedRecoveryCode)

            let prepared = try await Task.detached(priority: .userInitiated) {
                defer {
                    try? FileManager.default.removeItem(at: recoveredRawURL)
                    try? FileManager.default.removeItem(
                        at: URL(fileURLWithPath: recoveredRawURL.path + "-wal")
                    )
                    try? FileManager.default.removeItem(
                        at: URL(fileURLWithPath: recoveredRawURL.path + "-shm")
                    )
                }
                let recovered = try RecoveryKitReader().recover(
                    from: artifactURL,
                    using: code
                )
                try recovered.stageDatabase(at: recoveredRawURL)
                let cipher = try AESGCMCipher(keyData: recovered.applicationKey)
                let stagedStore = try ProjectControlStore.restoreBackup(
                    from: recoveredRawURL,
                    to: stagedURL,
                    cipher: cipher
                )
                try stagedStore.validateIntegrity()
                guard try stagedStore.applicationState() != nil else {
                    throw PortfolioPersistenceBootstrapError
                        .backupHasNoApplicationState
                }
                return PreparedRecoveryKit(
                    stagedURL: stagedURL,
                    applicationKey: recovered.applicationKey
                )
            }.value

            await endRunningWork()
            didShutDownWorkspace = true
            let keyStore = configuration.keychainService.map {
                KeychainEncryptionKeyStore(service: $0)
            } ?? KeychainEncryptionKeyStore()
            let activator = RecoveryDatabaseActivator()
            let transactionID = RecoveryDatabaseActivationID()
            let plan = try activator.makePlan(
                stagedDatabaseURL: prepared.stagedURL,
                replacing: databaseURL,
                transactionID: transactionID
            )
            let pendingKey = try keyStore.preserveKeyForRecovery(
                prepared.applicationKey,
                role: .pendingActivation,
                identifier: transactionID.encoded
            )
            if let predecessorKey = try keyStore.loadKey(),
               predecessorKey.count == ApplicationEncryptionKeyManager.keyByteCount {
                _ = try keyStore.preserveKeyForRecovery(
                    predecessorKey,
                    role: .archivedPredecessor,
                    identifier: transactionID.encoded
                )
            }

            stateStore = nil
            let activation = try activator.activate(plan)
            let cipher = try AESGCMCipher(keyData: prepared.applicationKey)
            let reopened = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: cipher
            )
            try reopened.validateIntegrity()
            guard let activatedState = try reopened.applicationState() else {
                throw PortfolioPersistenceBootstrapError.backupHasNoApplicationState
            }

            try keyStore.replaceKeyForRecovery(prepared.applicationKey)
            try? keyStore.deleteRecoveryKey(pendingKey)

            // Keep current revocations and start with everything that runs
            // the two tools off: restoring never starts anything.
            let preparedState = activatedState.preparedForRestore(replacing: stateBeforeRestore)
            try reopened.commitApplicationState(
                preparedState, projects: [], observations: [], evidence: [], updatedAt: Date()
            )
            stateStore = reopened
            apply(preparedState, revalidateAt: Date())
            sessions.forget()
            settleRuns()
            isPersistenceReady = true
            persistenceError = nil
            didAttemptPersistenceBootstrap = true
            persistenceActivityMessage =
                "Recovery kit restored. The database it replaced and that database's key are kept (transaction \(activation.transactionID.encoded)). \(RestoreText.whatIsOff)"
            publishAgentSnapshot(generatedAt: Date())
        } catch {
            recoverPersistenceAfterStorageFailure()
            persistenceActivityMessage =
                "Recovery-kit restore failed: \(Self.persistenceMessage(for: error))"
        }
    }

    func restoreBackup(from backupURL: URL) async {
        guard let lease = beginExclusiveOperation(.backupRestore) else {
            rejectBusyPersistenceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        // Revocations made since the backup was taken must survive it.
        let stateBeforeRestore = isPersistenceReady ? currentApplicationState() : nil

        // Running work is stopped only after the backup validates, so a
        // rejected or foreign backup leaves it untouched.
        var didShutDownWorkspace = false
        defer { if didShutDownWorkspace { Task { await workspace.activate() } } }
        persistenceActivityMessage = "Checking the backup…"
        do {
            let configuration = try Self.persistenceLaunchConfiguration()
            let databaseURL = configuration.databaseURL
            let keyStore = configuration.keychainService.map {
                KeychainEncryptionKeyStore(service: $0)
            } ?? KeychainEncryptionKeyStore()
            let key = try ApplicationEncryptionKeyManager(storage: keyStore)
                .loadOrCreateKey(databaseExists: true)
            let cipher = try AESGCMCipher(keyData: key)
            let stagedURL = databaseURL.deletingLastPathComponent()
                .appendingPathComponent(
                    ".project-control-restore-\(UUID().uuidString).sqlite"
                )
            var restoredState: DurableApplicationState?
            do {
                let stagedStore = try ProjectControlStore.restoreBackup(
                    from: backupURL,
                    to: stagedURL,
                    cipher: cipher
                )
                try stagedStore.validateIntegrity()
                restoredState = try stagedStore.applicationState()
            }
            guard let restoredState else {
                throw PortfolioPersistenceBootstrapError.backupHasNoApplicationState
            }

            await endRunningWork()
            didShutDownWorkspace = true
            let activator = RecoveryDatabaseActivator()
            let plan = try activator.makePlan(
                stagedDatabaseURL: stagedURL,
                replacing: databaseURL
            )
            stateStore = nil
            let activation = try activator.activate(plan)

            let reopened = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: cipher
            )
            try reopened.validateIntegrity()
            // Keep current revocations and start with everything that runs
            // the two tools off: restoring never starts anything.
            let preparedState = restoredState.preparedForRestore(replacing: stateBeforeRestore)
            try reopened.commitApplicationState(
                preparedState, projects: [], observations: [], evidence: [], updatedAt: Date()
            )
            stateStore = reopened
            apply(preparedState, revalidateAt: Date())
            sessions.forget()
            settleRuns()
            isPersistenceReady = true
            persistenceError = nil
            persistenceActivityMessage =
                "Backup restored. The database it replaced is kept as \(activation.predecessorArchiveURL.lastPathComponent). \(RestoreText.whatIsOff)"
            publishAgentSnapshot(generatedAt: Date())
        } catch {
            persistenceActivityMessage = "Restore failed: \(Self.persistenceMessage(for: error))"
            recoverPersistenceAfterStorageFailure()
        }
    }

    func importExplicitExport(
        from fileURL: URL,
        provider: ExplicitExportProvider
    ) async {
        await importProviderExport(provider: provider) {
            try BoundedExportArtifactReader().read(from: fileURL)
        }
    }

    /// Builds a session-metadata export from a Codex or Claude Code folder the
    /// owner selected and imports it through the same bounded adapter. Only
    /// sessions inside approved workspaces are exported, and the source
    /// folder is never modified.
    func importLocalSessions(
        from folderURL: URL,
        provider: ExplicitExportProvider
    ) async {
        // Only workspaces inside folders the owner currently approves: a
        // removed folder, or an identity an import once recorded elsewhere,
        // never widens which sessions are read.
        let approvedRootPaths = approvedRoots.map { $0.standardizedFileURL.path }
        let workspaces = workspaceIdentities.filter { workspace in
            approvedRootPaths.contains { root in
                workspace.currentPath == root || workspace.currentPath.hasPrefix(root == "/" ? "/" : root + "/")
            }
        }
        let summaryBox = SessionImportSummaryBox()
        await importProviderExport(provider: provider) {
            let export = try ProviderSessionMetadataExporter(provider: provider).export(
                root: folderURL,
                workspaces: workspaces,
                exportedAt: Date()
            )
            summaryBox.summary = export.summary
            return export.data
        }
        if let summary = summaryBox.summary {
            lastSessionImportSummary = summary
            persistenceActivityMessage = Self.sessionImportMessage(summary, provider: provider)
        }
    }

    private func importProviderExport(
        provider: ExplicitExportProvider,
        loadData: @escaping @Sendable () throws -> Data
    ) async {
        guard let lease = beginExclusiveOperation(.explicitExportImport) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }

        let importedAt = Date()
        let sourceID = SourceID("\(provider.rawValue)-explicit-export")
        let scanID = ScanID(UUID().uuidString)
        do {
            let envelope = try await Task.detached(priority: .userInitiated) {
                let data = try loadData()
                switch provider {
                case .codex:
                    return CodexExplicitExportAdapter().scan(
                        data,
                        sourceID: sourceID,
                        scanID: scanID,
                        importedAt: importedAt,
                        limits: .default
                    )
                case .claude:
                    return ClaudeExplicitExportAdapter().scan(
                        data,
                        sourceID: sourceID,
                        scanID: scanID,
                        importedAt: importedAt,
                        limits: .default
                    )
                }
            }.value
            let plan = providerIngestionPlanner.plan(
                envelope: envelope,
                priorState: currentApplicationState(),
                histories: try loadHistories(from: stateStore)
            )
            commit(plan)
        } catch {
            commit(
                providerIngestionPlanner.failedPlan(
                    provider: provider,
                    sourceID: sourceID,
                    scanID: scanID,
                    attemptedAt: importedAt,
                    priorState: currentApplicationState(),
                    warningCode: Self.providerImportFailureCode(for: error)
                )
            )
            scanError = "Provider import failed: \(Self.importMessage(for: error))"
        }
    }

    static func sessionImportMessage(
        _ summary: ProviderSessionMetadataExporter.Summary,
        provider: ExplicitExportProvider
    ) -> String {
        var parts = ["\(summary.exportedSessions) \(provider.title) session\(summary.exportedSessions == 1 ? "" : "s") in approved folders imported"]
        if summary.outsideApprovedWorkspaces > 0 {
            parts.append("\(summary.outsideApprovedWorkspaces) outside approved folders skipped")
        }
        if summary.subagentSessionsSkipped > 0 {
            parts.append("\(summary.subagentSessionsSkipped) subagent sessions skipped")
        }
        if summary.unreadableFiles > 0 {
            parts.append("\(summary.unreadableFiles) unreadable files")
        }
        if summary.truncated {
            parts.append("only the newest files were read")
        }
        return parts.joined(separator: "; ") + ". Only session IDs, approved workspace identity, and last activity time were read."
    }

    /// Fingerprint of a selected public-key file, shown before trust is
    /// confirmed. Nil when the file is not a valid bounded key artifact.
    /// One read of a chosen agent loop public key: the exact bytes the owner
    /// will trust, the fingerprint shown for comparison, and the key ID typed
    /// when the file was chosen. Trusting uses these bytes, never a second
    /// read of a file that could have changed while the dialog was open.
    struct PendingAgentLoopKey: Equatable {
        let keyID: String
        let publicKey: Data
        let fingerprint: String
    }

    func readAgentLoopKey(keyID: String, at fileURL: URL) -> PendingAgentLoopKey? {
        do {
            let key = try AgentLoopKeyArtifactReader().read(from: fileURL)
            return PendingAgentLoopKey(
                keyID: keyID.trimmingCharacters(in: .whitespacesAndNewlines),
                publicKey: key,
                fingerprint: AgentLoopTrustedKey.fingerprint(of: key)
            )
        } catch {
            scanError = "Agent loop key was not read: \(Self.agentLoopMessage(for: error))"
            return nil
        }
    }

    func confirmAgentLoopKey(_ pending: PendingAgentLoopKey) async {
        guard let lease = beginExclusiveOperation(.agentLoopKeyTrust) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        do {
            let key = pending.publicKey
            let keyID = pending.keyID
            var registry = agentLoopTrustRegistry
            let change = try registry.confirm(
                keyID: keyID,
                publicKey: key,
                at: Date()
            )
            guard persistAgentLoopSecurity(registry: registry) else { return }
            persistenceActivityMessage = change == .alreadyConfirmed
                ? "That agent loop public key was already trusted."
                : "Agent loop public key trusted after explicit confirmation."
        } catch {
            scanError = "Agent loop key was not trusted: \(Self.agentLoopMessage(for: error))"
        }
    }

    func revokeAgentLoopKey(_ keyID: String) {
        guard let lease = beginExclusiveOperation(.agentLoopKeyRevocation) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady else { return }

        var registry = agentLoopTrustRegistry
        do {
            let change = try registry.revoke(keyID: keyID, at: Date())
            guard persistAgentLoopSecurity(registry: registry) else { return }
            persistenceActivityMessage = change == .alreadyRevoked
                ? "That agent loop public key was already revoked."
                : "Key revoked. Receipts signed by it are refused."
        } catch {
            scanError = "Agent loop key could not be revoked: \(Self.agentLoopMessage(for: error))"
        }
    }

    /// Imports a signed receipt for the project the owner chose. The receipt
    /// must name that same project: a trusted key cannot write to a project
    /// the owner did not pick for it.
    func importAgentLoopReceipt(from fileURL: URL, for chosenProjectID: ProjectID?) async {
        guard let lease = beginExclusiveOperation(.agentLoopReceiptImport) else {
            rejectBusySourceOperation()
            return
        }
        defer { finishExclusiveOperation(lease) }
        guard isPersistenceReady, let stateStore else { return }

        let attemptedAt = Date()
        let attemptID = ScanID(UUID().uuidString)
        do {
            let limits = AgentLoopReceiptLimits.default
            let data = try await Task.detached(priority: .userInitiated) {
                try BoundedExportArtifactReader().read(
                    from: fileURL,
                    limits: ExplicitExportLimits(
                        maximumBytes: limits.maximumEnvelopeBytes,
                        maximumNestingDepth: 64,
                        maximumRecords: limits.maximumClaims,
                        maximumEvidenceItems: limits.maximumClaims,
                        maximumIdentifierBytes: limits.maximumIdentifierBytes,
                        maximumPathBytes: limits.maximumIdentifierBytes,
                        maximumSummaryBytes: limits.maximumSummaryBytes,
                        maximumWarnings: limits.maximumClaims
                    )
                )
            }.value
            let envelope = try AgentLoopReceiptParser(limits: limits).parse(data)
            guard let chosenProjectID else {
                throw AgentLoopReceiptVerificationError.projectMismatch
            }
            guard
                let snapshot = projects.first(where: { $0.id == chosenProjectID }),
                let repository = repositoryState(for: snapshot)
            else {
                throw PortfolioContinuityError.currentRepositoryEvidenceMissing
            }
            let verified = try AgentLoopReceiptVerifier().verify(
                envelope,
                trustRegistry: agentLoopTrustRegistry,
                expectedProjectID: chosenProjectID,
                repositoryState: repository,
                verifiedAt: attemptedAt
            )
            let plan = try agentLoopIngestionPlanner.plan(
                verifiedReceipt: verified,
                attemptID: attemptID,
                completedAt: attemptedAt,
                repositoryState: repository,
                priorState: currentApplicationState(),
                histories: try loadHistories(from: stateStore)
            )
            commit(plan)
        } catch {
            commit(
                agentLoopIngestionPlanner.failedPlan(
                    attemptID: attemptID,
                    attemptedAt: attemptedAt,
                    priorState: currentApplicationState(),
                    warningCode: Self.agentLoopFailureCode(for: error)
                )
            )
            scanError = "Agent loop receipt rejected: \(Self.agentLoopMessage(for: error))"
        }
    }

    func handoffPreview(for projectID: ProjectID) throws
        -> HandoffPackagePreview
    {
        guard let snapshot = projects.first(where: { $0.id == projectID }) else {
            throw PortfolioContinuityError.projectNotFound
        }
        let context = ContinuityProjectContext(
            snapshot: snapshot,
            repositoryState: repositoryState(for: snapshot)
        )
        guard let suggestion = continuitySuggestions.first(where: {
            $0.projectID == projectID
        }) else {
            throw PortfolioContinuityError.suggestionNotFound
        }
        return try handoffBuilder.build(
            context: context,
            suggestion: suggestion,
            generatedAt: Date()
        )
    }

    private func performScan(approvedRoots scanRoots: [URL]) async {
        scanError = nil
        let observedAt = Date()
        let scanID = ScanID(UUID().uuidString)

        do {
            let discovery = try await scanner.discoverAvailable(in: scanRoots)
            let results = await repositoryInspector.inspect(
                discovery.repositories,
                approvedRoots: discovery.available(scanRoots)
            )
            guard let stateStore else {
                throw PortfolioPersistenceBootstrapError.storeUnavailable
            }
            show(results, of: discovery, readAt: observedAt)
            let plan = refreshPlanner.plan(
                approvedRoots: scanRoots,
                results: results,
                gaps: discovery.gaps,
                scanID: scanID,
                observedAt: observedAt,
                priorState: currentApplicationState(),
                histories: try loadHistories(from: stateStore)
            )
            commit(plan, overridingWarning: repositoryProblem)
            storedRepositoryState = (repositorySignature(results, of: discovery), observedAt)
        } catch {
            repositoryProblem = Self.userFacingMessage(for: error)
            let plan = refreshPlanner.failedPlan(
                approvedRoots: scanRoots,
                scanID: scanID,
                observedAt: observedAt,
                priorState: currentApplicationState(),
                warningCode: Self.discoveryFailureCode(for: error)
            )
            commit(plan, overridingWarning: Self.userFacingMessage(for: error))
        }
    }

    // MARK: - Keeping current without a click

    /// How often the sessions are listed while the app is in front, and behind.
    static let sessionInterval = (active: Duration.seconds(10), background: Duration.seconds(30))
    static let repositoryInterval: TimeInterval = 300

    /// Starts the refreshes that keep every page current. They run while the
    /// app runs, with or without a window, so the menu bar stays right too.
    func startAutomaticRefresh() {
        let arguments = ProcessInfo.processInfo.arguments
        guard refreshLoops.isEmpty, !UIAuditLaunchConfiguration.isRequested,
              !arguments.contains("--ui-smoke-output") else { return }
        refreshLoops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.sessions.refresh()
                    let interval = NSApp?.isActive == true ? Self.sessionInterval.active : Self.sessionInterval.background
                    try? await Task.sleep(for: interval)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refreshRepositories()
                    try? await Task.sleep(for: .seconds(Self.repositoryInterval))
                }
            },
        ]
    }

    /// Called when the owner comes back to the app: the two loops may be in
    /// the middle of a pause.
    func refreshAfterReturning(now: Date = Date()) async {
        guard !refreshLoops.isEmpty else { return }
        async let sessions: Void = sessions.refresh()
        async let signIns: Void = center.lookForSignIns()
        if now.timeIntervalSince(repositoriesReadAt ?? .distantPast) > 60 { await refreshRepositories() }
        await sessions; await signIns
    }

    func stopAutomaticRefresh() async {
        for loop in refreshLoops { loop.cancel() }
        refreshLoops.removeAll()
        await sessions.stop()
    }

    /// Reads every approved repository again. Evidence is stored only when
    /// something changed or the stored evidence is half way to expiring, so
    /// leaving the app open does not grow the database.
    func refreshRepositories() async {
        let roots = approvedRoots
        let hasFolders = !(workspace.state.trackedFolders ?? []).isEmpty
        guard isPersistenceReady, !isReadingRepositories, !isScanning, !roots.isEmpty || hasFolders else { return }
        isReadingRepositories = true
        defer { isReadingRepositories = false }
        let observedAt = Date()
        let discovery: RepositoryDiscovery
        do { discovery = try await scanner.discoverAvailable(in: roots) }
        catch {
            // The pages keep the last known values and say why.
            repositoryProblem = Self.userFacingMessage(for: error)
            return
        }
        let results = await repositoryInspector.inspect(discovery.repositories, approvedRoots: discovery.available(roots))
        // The owner may have removed a folder while its repositories were read.
        guard isPersistenceReady, approvedRoots == roots else { return }
        show(results, of: discovery, readAt: observedAt)
        let signature = repositorySignature(results, of: discovery)
        if let stored = storedRepositoryState, stored.signature == signature,
           observedAt.timeIntervalSince(stored.storedAt) < freshnessSettings.localGitSeconds / 2 { return }
        // Another storage operation is running: the next read tries again.
        guard let lease = beginExclusiveOperation(.scan) else { return }
        defer { finishExclusiveOperation(lease) }
        guard let stateStore, let histories = try? loadHistories(from: stateStore) else { return }
        commit(refreshPlanner.plan(approvedRoots: roots, results: results, gaps: discovery.gaps, scanID: ScanID(UUID().uuidString),
            observedAt: observedAt, priorState: currentApplicationState(), histories: histories))
        storedRepositoryState = (signature, observedAt)
    }

    /// Updates what the pages show. A repository that could not be read keeps
    /// its last values, marked with the reason; one in a folder that could not
    /// be read keeps them as they were.
    private func show(_ results: [RepositoryInspectionResult], of discovery: RepositoryDiscovery, readAt: Date) {
        let unread = discovery.missingRoots.map(\.path) + discovery.unreadableFolders
        var statuses = sessions.repositories.filter { path, _ in unread.contains { SessionProjectMatcher.contains(path, in: $0) } }
        for result in results {
            let path = result.repository.workspaceURL.standardizedFileURL.path
            if let metadata = result.metadata {
                statuses[path] = RepositoryStatus(metadata, path: path, readAt: readAt)
            } else {
                var last = sessions.repositories[path] ?? RepositoryStatus(path: path, readAt: readAt)
                last.failure = result.failure ?? .unknown
                statuses[path] = last
            }
        }
        sessions.repositories = statuses
        repositoriesReadAt = readAt
        repositoryProblem = Self.message(for: discovery)
    }

    /// What Home says when a folder could not be read.
    static func message(for discovery: RepositoryDiscovery) -> String? {
        func names(_ paths: [String]) -> String {
            paths.prefix(3).map { "“\(AgentSessionRecord.folderName($0))”" }.joined(separator: ", ") + (paths.count > 3 ? " and \(paths.count - 3) more" : "")
        }
        let missing = discovery.missingRoots.map(\.path)
        if !missing.isEmpty {
            return "\(names(missing)) could not be found, so the projects inside show what was last known. Connect the disk, or remove the folder in Settings."
        }
        guard !discovery.unreadableFolders.isEmpty else { return nil }
        return "\(names(discovery.unreadableFolders)) could not be opened, so projects inside may be missing here. Allow access in System Settings under Privacy & Security, Files and Folders, or check the folder's permissions in Finder."
    }

    private func repositorySignature(_ results: [RepositoryInspectionResult], of discovery: RepositoryDiscovery) -> Set<String> {
        Set(results.map { result in
            let path = result.repository.workspaceURL.standardizedFileURL.path
            return [path, result.metadata?.head ?? "", result.metadata?.dirtyFingerprint ?? "",
                result.failure?.rawValue ?? ""].joined(separator: "\u{0}")
        }).union((workspace.state.trackedFolders ?? []).map { "folder\u{0}" + $0 })
            .union((discovery.missingRoots.map(\.path) + discovery.unreadableFolders).map { "unread\u{0}" + $0 })
    }

    /// Test seam: opens the model on a given store instead of the app's own
    /// database and Keychain key. The app never calls it, and it starts no
    /// automatic refresh.
    func open(_ store: ProjectControlStore) async throws {
        // A window shown for this model must not open the app's real storage.
        didAttemptPersistenceBootstrap = true
        if let state = try store.applicationState() { apply(state, revalidateAt: Date()) }
        stateStore = store
        isPersistenceLoading = false; isPersistenceReady = true
        await workspace.activate()
        sessions.rebuild()
        settleRuns()
    }

    /// The pages this build has.
    var pages: [PortfolioSection] { PortfolioSection.allCases.filter { $0 != .usage || workspace.hasTokenCounter } }

    /// Opens a page. Projects opens on the list, not on the last project.
    func open(_ section: PortfolioSection) {
        if section == .projects { openProjectID = nil }
        if section == .manager, showsPlans { showsPlans = false }
        selection = section
    }

    /// The conversation with the Manager whose page is open.
    var openManager: LiveSession? {
        guard openSessionID == nil else { return nil }
        if selection == .manager, !showsPlans { return fleet.managers.current(about: nil) }
        guard selection == .projects, projectPart == .manager, let project = openProjectID else { return nil }
        return fleet.managers.current(about: project)
    }

    /// Opens the conversation with the Manager of all projects or of one: the
    /// last one, or the one that is named.
    func showManager(about project: ProjectID? = nil, _ conversation: String? = nil) {
        if let conversation = conversation.flatMap({ fleet.managers[$0] }) { fleet.managers.open(conversation) }
        if let project { show(project, .manager) } else { open(.manager) }
    }

    /// What a click on a notification leads to: the session it is about, the
    /// conversation with the Manager, or Home.
    func open(notified id: String?) {
        if let session = id.flatMap(sessions.current) { return sessions.open(session) }
        if id == ManagerCenter.key(nil) { return showManager() }
        if let project = sessions.today.projects.first(where: { ManagerCenter.key($0.id) == id }) { return showManager(about: project.id) }
        open(.home)
    }

    /// Opens a project's page from anywhere in the app.
    func show(_ projectID: ProjectID) {
        places[projectID] = nil
        if projectPart != .overview { projectPart = .overview }
        openProjectID = projectID
        selection = .projects
    }

    /// Opens another page of a project: how it is set up, or the records behind
    /// it.
    func show(_ projectID: ProjectID, _ page: ProjectPart) { show(projectID); projectPart = page }

    /// Goes to a project, to where the owner left it: the session they had open
    /// there last, or its page.
    func go(to projectID: ProjectID) {
        if let session = center.session(places[projectID]) { show(session) } else if let session = cloud[places[projectID]] { show(session) } else { show(projectID) }
    }

    /// Goes to a row of the sidebar: to what goes on there, or else to where
    /// the owner left it.
    func go(to item: SidebarItem, in list: ProjectList) {
        if case let .page(section) = item { return open(section) }
        if let task = list.row(item)?.tasks.first { sessions.open(task) } else if case let .project(id) = item { go(to: id) }
    }

    /// The row the owner is in already, once more: to the task it names, or
    /// where nothing goes on to the project's page.
    func goAgain(to item: SidebarItem, in list: ProjectList) {
        if let task = list.row(item)?.tasks.first { if openRecordID != task.id { sessions.open(task) } }
        else if case let .project(id) = item { show(id) }
    }

    /// The name a project has everywhere here. Without one it is called by its
    /// folder again.
    func rename(_ projectID: ProjectID, to name: String) {
        let own = projects.first { $0.id == projectID }?.displayName
        center.update { $0.rename(projectID, to: name.trimmingCharacters(in: .whitespacesAndNewlines) == own ? "" : name) }
        sessions.rebuild()
    }

    /// Reads both tools and every repository again, because the owner asks.
    func checkNow() {
        Task {
            async let list: Void = sessions.refresh(askedByOwner: true)
            await refreshRepositories()
            await list
        }
    }

    /// A task for the project the owner is in, or else for the one worked on
    /// last.
    func writeTask() {
        if case let .project(id) = place { writeTask(in: id) } else if let id = sessions.today.projects.first?.id { writeTask(in: id) }
    }

    func writeTask(in projectID: ProjectID) {
        guard workspace.isReady else { return }
        writtenTask = PlanningTask(projectID: projectID, title: "", status: .todo)
    }

    var openSession: LiveSession? { center.session(openSessionID) }

    /// Leaves a session's page for the one behind it.
    func leavePage() { if openSessionID != nil { openSessionID = nil } }

    /// Opens a session's page from anywhere in the app.
    func show(_ session: LiveSession) {
        openSessionID = session.id
        if case let .project(project) = place { places[project] = session.id }
    }

    /// The same for one that runs in the cloud.
    func show(_ session: CloudSession) {
        openSessionID = session.recordID
        if case let .project(project) = place { places[project] = session.recordID }
    }

    /// Opens a copy that ends right before a prompt, with the prompt to change.
    func tryAgain(_ promptID: String, of session: LiveSession) {
        Task {
            do { show(try await center.tryAgain(promptID, of: session)) }
            catch { session.problem = error.localizedDescription }
        }
    }

    /// Starts where the owner is: beside the open session, in the open project,
    /// or on Home, where a project is chosen. On the Manager's page it is another
    /// conversation.
    func newSession() {
        if let session = openSession { return newSession(session.provider, in: session.folder) }
        if let manager = openManager, !manager.isBlank { fleet.managers.begin(about: manager.manages?.project); return }
        if selection == .projects, let item = sessions.today.projects.first(where: { $0.id == openProjectID }), let folder = ProjectFolders.main(item, self) {
            return newSession(in: folder)
        }
        open(.home)
        center.desk.focus()
    }

    /// Home, where the next words go to all projects. A command that is there
    /// already goes to the Manager at once. Returns why not.
    @discardableResult
    func commandAll(_ command: String = "") -> String? {
        guard center.isOn else { return "Allow Project Control to run Codex and Claude Code first." }
        guard !sessions.today.projects.isEmpty else { return "There are no projects yet. Add your project folders first." }
        if command.isEmpty { center.desk.chooseAll(); center.desk.focus() } else if let reason = fleet.give(command) { return reason }
        open(.home)
        return nil
    }

    /// Starts a session in a project's folder. It exists once something is sent.
    func newSession(_ provider: AgentProvider? = nil, in folder: String) {
        // One that nothing was sent in yet is used again.
        let folder = SessionListingState.canonicalFolder(folder), provider = provider ?? center.preferredTool(in: folder)
        show(center.sessions.first { $0.isBlank && $0.folder == folder && $0.provider == provider && !center.isKeptReady($0) } ?? center.new(provider, in: folder))
    }

    /// Gives what is written in a session that has not begun to the other tool.
    func replace(_ session: LiveSession, with provider: AgentProvider) {
        guard session.isUntold else { return }
        let next = center.new(provider, in: session.folder)
        session.shell.move(session.folder, to: next.shell, as: next.folder)
        next.draft.text = session.draft.text; next.draft.pictures = session.draft.pictures
        session.draft.text = ""; session.draft.pictures = []
        show(next)
        center.discard(session)
    }

    /// Starts the same prompt in other projects, while the owner stays where
    /// they are.
    func dispatch(_ text: String, _ pictures: [Draft.Picture], to projects: [ProjectID], with tool: AgentProvider, _ settings: SessionSettings) -> [LiveSession] {
        guard !text.isEmpty || !pictures.isEmpty else { projects.first.map { show($0) }; return [] }
        return projects.compactMap { id in
            guard let folder = sessions.today.projects.first(where: { $0.id == id }).flatMap({ ProjectFolders.main($0, self) }) else { return nil }
            if copies.usualPlace(in: folder) == .copy { copies.begin(text, pictures, in: folder, with: tool, center.copied(settings)); return nil }
            let session = center.new(tool, in: folder, settings: center.copied(settings))
            session.send(text: text, pictures: pictures)
            return session
        }
    }

    /// What comes next in a project: the most urgent task that nothing stands in
    /// the way of, and that no session here has already.
    func nextTask(in projectID: ProjectID) -> PlanningTask? {
        let id = workspace.canonicalProjectID(projectID), taken = Set(center.sessions.compactMap { center.task(of: $0)?.id })
        return workspace.planning.tasks.filter { task in
            workspace.canonicalProjectID(task.projectID) == id && task.status == .todo && !taken.contains(task.id) && workspace.planning.blockingReasons(for: task).isEmpty
        }.min(by: TaskOrder.isBefore)
    }

    /// Returns why it did not work, if it did not.
    @discardableResult
    func finish(_ task: PlanningTask) -> String? {
        var done = task; done.status = .done
        workspace.change([.upsertTask(done)])
        return workspace.error
    }

    /// Command-F: in a session its conversation, on a page that has a search
    /// field that one, and elsewhere everything.
    func find() {
        if let session = openSession ?? openManager, !session.rows.isEmpty { session.search.open() }
        else if openSession == nil, selection == .work || selection == .projects && openProjectID == nil { searchCount += 1 }
        else { showsSwitcher = true }
    }

    /// Goes back to the page a session was opened from, and from a project to
    /// the list of all.
    func goBack() {
        if openSessionID != nil { openSessionID = nil } else if selection == .projects { openProjectID = nil } else if selection == .manager { showsPlans = false }
    }
    var canGoBack: Bool { openSessionID != nil || selection == .projects && openProjectID != nil || selection == .manager && showsPlans }

    /// Puts a session away here. It stays in its tool. If it still works, the
    /// owner is asked first, because its turn would end.
    func close(_ session: LiveSession) {
        guard !session.isBusy else { closing = session; return }
        closeNow(session)
    }

    func closeNow(_ session: LiveSession) {
        if openSessionID == session.id {
            if case let .project(id) = place(of: session) { show(id) } else { openSessionID = nil }
        }
        if session.part != nil { fleet.stopped(session) }
        routines.forget(session)
        center.discard(session)
    }

    /// Adds folders to the ones already approved and reads them.
    func addApprovedRoots(_ roots: [URL]) async { await scan(approvedRoots: approvedRoots + roots) }

    /// Makes a folder without a Git repository a project, or stops doing so.
    func setTrackedFolder(_ folder: String, tracked: Bool) async {
        guard workspace.setTrackedFolder(folder, tracked: tracked) else { return }
        await refreshRepositories()
    }

    /// Makes the folder a session ran in a project: its Git repository when it
    /// lies in one, otherwise the folder itself.
    func makeProject(of folder: String) async {
        if let repository = Self.repositoryRoot(of: folder) {
            await addApprovedRoots([URL(fileURLWithPath: repository, isDirectory: true)])
        } else { await setTrackedFolder(folder, tracked: true) }
    }

    /// The nearest folder at or above `folder`, below the home folder, that
    /// holds a Git repository.
    nonisolated static func repositoryRoot(of folder: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var current = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        while current.path != "/", current.path != home {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) { return current.path }
            current.deleteLastPathComponent()
        }
        return nil
    }

    /// Attention items that wait for the owner. Items about how current
    /// Project Control's own data is are listed apart from them.
    var ownerAttentionItems: [AttentionItem] { attentionItems.filter { !$0.kind.isAboutOwnData } }
    var ownDataItems: [AttentionItem] { attentionItems.filter(\.kind.isAboutOwnData) }
}

private extension PortfolioModel {
    static let localGitSourceID = SourceID("local-git")
    static let manualSourceID = SourceID("manual")

    func beginExclusiveOperation(
        _ operation: PortfolioExclusiveOperation
    ) -> ExclusiveOperationLease<PortfolioExclusiveOperation>? {
        operationGate.acquire(operation)
    }

    func finishExclusiveOperation(
        _ lease: ExclusiveOperationLease<PortfolioExclusiveOperation>
    ) {
        guard operationGate.release(lease) else {
            // A mismatched release means the ownership invariant was violated.
            // Keep the gate occupied and drop the live store instead of
            // permitting potentially overlapping persistence access.
            stateStore = nil
            isPersistenceReady = false
            persistenceError =
                "Storage operation ownership could not be verified. Project Control locked encrypted storage to prevent overlapping writes."
            persistenceActivityMessage = persistenceError
            return
        }
        if !pendingRuns.isEmpty {
            Task { @MainActor [weak self] in self?.storeRuns() }
        }
    }

    func rejectBusyPersistenceOperation() {
        persistenceActivityMessage =
            "Another storage operation is already in progress. The new request was not started."
    }

    func rejectBusySourceOperation() {
        scanError =
            "Another storage operation is already in progress. The new source request was not started."
    }

    func rejectBusySettingsOperation() {
        workspace.error =
            "Another storage operation is already in progress. The change was not saved."
    }

    static func userFacingMessage(for error: Error) -> String {
        return switch error {
        case RepositoryScannerError.rootDoesNotExist:
            "An approved folder no longer exists. No project state was removed."
        case RepositoryScannerError.rootIsNotDirectory:
            "An approved item is not a folder. No project state was removed."
        case RepositoryScannerError.rootIsSymbolicLink:
            "Symbolic-link roots are not scanned. Choose the real folder instead."
        case RepositoryScannerError.directoryLimitExceeded,
             RepositoryScannerError.entryLimitExceeded,
             RepositoryScannerError.repositoryLimitExceeded:
            "The approved area exceeded the safe discovery limit. Choose a narrower folder."
        default:
            "The read-only scan failed. Existing project state was preserved."
        }
    }

    static func discoveryFailureCode(for error: Error) -> String {
        switch error {
        case RepositoryScannerError.rootDoesNotExist:
            "root_missing"
        case RepositoryScannerError.rootIsNotDirectory:
            "root_not_directory"
        case RepositoryScannerError.rootIsSymbolicLink:
            "root_symbolic_link"
        case RepositoryScannerError.directoryLimitExceeded:
            "directory_limit"
        case RepositoryScannerError.entryLimitExceeded:
            "entry_limit"
        case RepositoryScannerError.repositoryLimitExceeded:
            "repository_limit"
        default:
            "discovery_failed"
        }
    }


    func sortedAttentionItems(
        from snapshots: [ProjectSnapshot]
    ) -> [AttentionItem] {
        snapshots
            .flatMap(\.attentionItems)
            .sorted {
                if $0.priority != $1.priority {
                    return $0.priority < $1.priority
                }
                return $0.observedAt > $1.observedAt
            }
    }

    func loadHistories(
        from store: ProjectControlStore
    ) throws -> [ProjectID: ProjectHistory] {
        var result: [ProjectID: ProjectHistory] = [:]
        for project in try store.projects() {
            result[project.id] = ProjectHistory(
                project: project,
                observations: try store.observations(projectID: project.id),
                evidence: try store.evidence(projectID: project.id)
            )
        }
        return result
    }

    func currentIdentityRegistry() -> IdentityRegistry {
        IdentityRegistry(
            projects: persistedIdentities,
            workspaces: workspaceIdentities,
            issues: identityIssues,
            aliases: identityAliases
        )
    }

    @discardableResult
    func persistAgentLoopSecurity(
        registry: AgentLoopTrustRegistry
    ) -> Bool {
        guard let stateStore else {
            persistenceError = Self.persistenceUnavailableMessage
            isPersistenceReady = false
            return false
        }
        let state = currentApplicationState(
            agentLoopTrustRegistry: registry
        )
        do {
            try stateStore.commitApplicationState(
                state,
                projects: [],
                observations: [],
                evidence: [],
                updatedAt: Date()
            )
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
            return false
        }
        apply(state)
        publishAgentSnapshot(generatedAt: Date())
        return true
    }

    @discardableResult
    func persistIdentityRegistry(
        _ registry: IdentityRegistry,
        at updatedAt: Date
    ) -> Bool {
        guard let stateStore else {
            persistenceError = Self.persistenceUnavailableMessage
            isPersistenceReady = false
            return false
        }
        let state = DurableApplicationState(
            approvedRootPaths: approvedRoots.map(\.path),
            projects: projects,
            sources: sources,
            lastScanAt: lastScanAt,
            identities: registry.projects,
            workspaceIdentities: registry.workspaces,
            identityIssues: registry.issues,
            identityAliases: registry.aliases,
            passiveSourceConnections: passiveSourceConnections,
            agentLoopTrustRegistry: agentLoopTrustRegistry,
            agentLoopReceiptLedger: agentLoopReceiptLedger,
            sourceCursors: sourceCursors,
            retentionSettings: retentionSettings,
            freshnessSettings: freshnessSettings,
            planningState: workspace.planning,
            workspaceState: workspace.state
        )
        do {
            try stateStore.commitApplicationState(
                state,
                projects: [],
                observations: [],
                evidence: [],
                updatedAt: updatedAt
            )
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
            return false
        }
        apply(state)
        publishAgentSnapshot(generatedAt: updatedAt)
        return true
    }

    func commit(
        _ plan: LocalGitRefreshPlan,
        overridingWarning: String? = nil
    ) {
        guard let stateStore else {
            persistenceError = Self.persistenceUnavailableMessage
            isPersistenceReady = false
            return
        }
        var nextState = plan.state
        nextState.planningState = workspace.planning
        nextState.workspaceState = workspace.state
        do {
            try stateStore.commitApplicationState(
                nextState,
                projects: plan.projects,
                observations: plan.observations,
                evidence: plan.evidence,
                sourceScans: [plan.sourceScan],
                updatedAt: plan.state.lastScanAt ?? Date()
            )
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
            return
        }

        apply(nextState)
        scanError = overridingWarning ?? plan.warning
        publishAgentSnapshot(generatedAt: plan.state.lastScanAt ?? Date())
    }

    func commit(_ plan: ProviderIngestionPlan) {
        guard let stateStore else {
            persistenceError = Self.persistenceUnavailableMessage
            isPersistenceReady = false
            return
        }
        let updatedAt = Date()
        var nextState = plan.state
        nextState.planningState = workspace.planning
        nextState.workspaceState = workspace.state
        do {
            try stateStore.commitApplicationState(
                nextState,
                projects: plan.projects,
                observations: plan.observations,
                evidence: plan.evidence,
                sourceScans: [plan.sourceScan],
                updatedAt: updatedAt
            )
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
            return
        }
        apply(nextState)
        scanError = plan.warning
        publishAgentSnapshot(generatedAt: updatedAt)
    }

    func commit(_ plan: AgentLoopIngestionPlan) {
        guard let stateStore else {
            persistenceError = Self.persistenceUnavailableMessage
            isPersistenceReady = false
            return
        }
        let updatedAt = plan.sourceScan.completedAt
        var nextState = plan.state
        nextState.planningState = workspace.planning
        nextState.workspaceState = workspace.state
        do {
            try stateStore.commitApplicationState(
                nextState,
                projects: plan.projects,
                observations: plan.observations,
                evidence: plan.evidence,
                sourceScans: [plan.sourceScan],
                updatedAt: updatedAt
            )
        } catch {
            persistenceError = Self.persistenceMessage(for: error)
            isPersistenceReady = false
            return
        }
        apply(nextState)
        scanError = plan.warning
        publishAgentSnapshot(generatedAt: updatedAt)
    }

    func apply(_ state: DurableApplicationState, revalidateAt: Date? = nil) {
        approvedRoots = state.approvedRootPaths.map {
            URL(fileURLWithPath: $0).standardizedFileURL
        }
        let effectiveProjects: [ProjectSnapshot]
        if let revalidateAt {
            effectiveProjects = state.projects.map {
                projectionEngine.revalidate($0, asOf: revalidateAt, freshness: state.freshnessSettings)
            }
        } else {
            effectiveProjects = state.projects
        }
        projects = effectiveProjects
        attentionItems = sortedAttentionItems(from: effectiveProjects)
        sources = projectionEngine.revalidateSources((state.sources.isEmpty ? Self.initialSources : state.sources).map { $0.withDefaultFreshness(seconds: $0.id == Self.localGitSourceID ? state.freshnessSettings.localGitSeconds : state.freshnessSettings.providerSeconds) }, asOf: revalidateAt ?? Date())
        lastScanAt = state.lastScanAt
        persistedIdentities = state.identities
        workspaceIdentities = state.workspaceIdentities
        identityIssues = state.identityIssues
        identityAliases = state.identityAliases
        passiveSourceConnections = state.passiveSourceConnections
        agentLoopTrustRegistry = state.agentLoopTrustRegistry
        agentLoopReceiptLedger = state.agentLoopReceiptLedger
        sourceCursors = state.sourceCursors
        retentionSettings = state.retentionSettings
        freshnessSettings = state.freshnessSettings
        workspace.reportedProjects = effectiveProjects
        workspace.workspaces = state.workspaceIdentities
        workspace.projectIdentities = state.identities
        workspace.identityAliases = state.identityAliases
        workspace.hydrate(planning: state.planningState, state: state.workspaceState)
        sessions.approvedFolders = approvedRoots.map(\.path)
        sessions.rebuild()
    }

    func publishAgentSnapshot(generatedAt: Date) {
        do {
            try snapshotWriter.write(
                snapshotBuilder.build(
                    projects: projects,
                    sources: sources,
                    generatedAt: generatedAt
                )
            )
        } catch {
            let publicationWarning = "Agent snapshot publication failed; the app view remains current."
            // Publication retries on every freshness tick; append the warning
            // once instead of growing the message on each failed attempt.
            if let scanError {
                if !scanError.contains(publicationWarning) {
                    self.scanError = "\(scanError) \(publicationWarning)"
                }
            } else {
                scanError = publicationWarning
            }
        }
    }

    func bootstrapPersistence(askingOwner: Bool = false) async {
        guard !didAttemptPersistenceBootstrap else {
            return
        }
        didAttemptPersistenceBootstrap = true
        defer {
            isPersistenceLoading = false
        }

        do {
            let bootstrap = try await Task.detached(priority: .userInitiated) {
                try Self.loadPersistence(askingOwner: askingOwner)
            }.value
            let store = bootstrap.store

            if let state = bootstrap.state {
                apply(state, revalidateAt: Date())
            } else {
                try store.saveApplicationState(currentApplicationState())
            }

            stateStore = store
            isPersistenceReady = true
            await workspace.activate()
            persistenceError = nil
            sessions.rebuild()
            settleRuns()
            startAutomaticRefresh()
            if let backup = bootstrap.upgradeBackupURL {
                persistenceActivityMessage = Self.upgradeBackupMessage(backup)
            }
            publishAgentSnapshot(generatedAt: Date())
        } catch {
            stateStore = nil
            isPersistenceReady = false
            persistenceError = Self.persistenceMessage(for: error)
        }
    }

    /// Reopens whichever complete database/key pair survived a failed or
    /// interrupted activation. `loadPersistence` first resumes any durable
    /// activation journal and then tries the primary/pending/predecessor keys.
    func recoverPersistenceAfterStorageFailure() {
        if stateStore != nil {
            isPersistenceReady = true
            persistenceError = nil
            return
        }

        do {
            let bootstrap = try Self.loadPersistence()
            stateStore = bootstrap.store
            if let state = bootstrap.state {
                apply(state, revalidateAt: Date())
            }
            isPersistenceReady = true
            persistenceError = nil
            settleRuns()
            if let backup = bootstrap.upgradeBackupURL {
                persistenceActivityMessage = Self.upgradeBackupMessage(backup)
            }
            didAttemptPersistenceBootstrap = true
            publishAgentSnapshot(generatedAt: Date())
        } catch {
            stateStore = nil
            isPersistenceReady = false
            persistenceError = Self.persistenceMessage(for: error)
        }
    }

    nonisolated static func loadPersistence(askingOwner: Bool = false) throws -> PersistenceBootstrapResult {
        let launchConfiguration = try persistenceLaunchConfiguration()
        let databaseURL = launchConfiguration.databaseURL
        let fileManager = FileManager.default
        let parentURL = databaseURL.deletingLastPathComponent()
        if fileManager.fileExists(atPath: parentURL.path) {
            _ = try RecoveryDatabaseActivator()
                .recoverInterruptedActivation(replacing: databaseURL)
        }
        let databaseExists = FileManager.default.fileExists(
            atPath: databaseURL.path
        )
        var keyStore = launchConfiguration.keychainService.map {
            KeychainEncryptionKeyStore(service: $0)
        } ?? KeychainEncryptionKeyStore()
        keyStore.mayAskOwner = askingOwner

        if !databaseExists {
            let key = try ApplicationEncryptionKeyManager(storage: keyStore)
                .loadOrCreateKey(databaseExists: false)
            let store = try ProjectControlStore(
                fileURL: databaseURL,
                cipher: AESGCMCipher(keyData: key)
            )
            return PersistenceBootstrapResult(
                store: store,
                state: try store.applicationState()
            )
        }

        let recoveryKeys = try keyStore.recoveryKeys()
        let candidates = try ApplicationEncryptionKeyCandidateResolver.resolve(
            primaryKey: keyStore.loadKey(),
            recoveryKeys: recoveryKeys
        )

        var lastStoreError: Error?
        for candidate in candidates {
            let store: ProjectControlStore
            let state: DurableApplicationState?
            do {
                store = try ProjectControlStore(
                    fileURL: databaseURL,
                    cipher: AESGCMCipher(keyData: candidate.key)
                )
                try store.validateIntegrity()
                state = try store.applicationState()
            } catch {
                lastStoreError = error
                continue
            }

            if case .recovery = candidate.source {
                try keyStore.replaceKeyForRecovery(candidate.key)
            }
            for recoveryKey in recoveryKeys
                where recoveryKey.role == .pendingActivation {
                try? keyStore.deleteRecoveryKey(recoveryKey)
            }
            // The next checkpoint write upgrades an older schema one way, so
            // keep a backup first; without one, storage stays locked.
            let upgradeBackupURL: URL?
            do {
                upgradeBackupURL = try store.backupBeforeCheckpointUpgrade(
                    backupDirectory: databaseURL.deletingLastPathComponent()
                        .appendingPathComponent("Backups", isDirectory: true)
                )
            } catch {
                throw PortfolioPersistenceBootstrapError.upgradeBackupFailed
            }
            return PersistenceBootstrapResult(
                store: store,
                state: state,
                upgradeBackupURL: upgradeBackupURL
            )
        }
        throw lastStoreError
            ?? ApplicationEncryptionKeyError.missingKeyForExistingDatabase
    }

    func currentApplicationState(
        approvedRoots: [URL]? = nil,
        projects: [ProjectSnapshot]? = nil,
        sources: [SourceStatus]? = nil,
        lastScanAt: Date? = nil,
        agentLoopTrustRegistry: AgentLoopTrustRegistry? = nil,
        agentLoopReceiptLedger: AgentLoopReceiptLedger? = nil
    ) -> DurableApplicationState {
        DurableApplicationState(
            approvedRootPaths: (approvedRoots ?? self.approvedRoots).map(\.path),
            projects: projects ?? self.projects,
            sources: sources ?? self.sources,
            lastScanAt: lastScanAt ?? self.lastScanAt,
            identities: persistedIdentities,
            workspaceIdentities: workspaceIdentities,
            identityIssues: identityIssues,
            identityAliases: identityAliases,
            passiveSourceConnections: passiveSourceConnections,
            agentLoopTrustRegistry: agentLoopTrustRegistry
                ?? self.agentLoopTrustRegistry,
            agentLoopReceiptLedger: agentLoopReceiptLedger
                ?? self.agentLoopReceiptLedger,
            sourceCursors: sourceCursors,
            retentionSettings: retentionSettings,
            freshnessSettings: freshnessSettings,
            planningState: workspace.planning,
            workspaceState: workspace.state
        )
    }

    static var initialSources: [SourceStatus] {
        [
            SourceStatus(
                id: localGitSourceID,
                name: "Local Git",
                detail: "Choose one or more folders to grant read-only discovery access.",
                health: .unknown,
                coverage: .notScanned,
                observedAt: .distantPast
            )
        ]
    }

    static let persistenceUnavailableMessage =
        "Encrypted local storage is unavailable. New scans are disabled so existing state cannot be replaced."

    nonisolated static func applicationDatabaseURL() throws -> URL {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw PortfolioPersistenceBootstrapError.applicationSupportUnavailable
        }
        return applicationSupport
            .appendingPathComponent("ProjectControl", isDirectory: true)
            .appendingPathComponent("project-control.sqlite")
    }

    nonisolated static func persistenceLaunchConfiguration() throws
        -> PersistenceLaunchConfiguration
    {
        let arguments = ProcessInfo.processInfo.arguments
        let smokeOutput = argumentValue(
            after: "--ui-smoke-output",
            in: arguments
        )
        let smokeDatabase = argumentValue(
            after: "--ui-smoke-database",
            in: arguments
        )
        let smokeKeychainService = argumentValue(
            after: "--ui-smoke-keychain-service",
            in: arguments
        )

        if smokeDatabase == nil, smokeKeychainService == nil {
            return PersistenceLaunchConfiguration(
                databaseURL: try applicationDatabaseURL(),
                keychainService: nil
            )
        }

        guard
            smokeOutput != nil,
            let smokeDatabase,
            let smokeKeychainService,
            smokeKeychainService.hasPrefix("app.projectcontrol.local.ui-smoke.")
        else {
            throw PortfolioPersistenceBootstrapError.invalidUISmokeConfiguration
        }

        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let databaseURL = URL(fileURLWithPath: smokeDatabase)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard databaseURL.path.hasPrefix(temporaryRoot.path + "/") else {
            throw PortfolioPersistenceBootstrapError.invalidUISmokeConfiguration
        }

        return PersistenceLaunchConfiguration(
            databaseURL: databaseURL,
            keychainService: smokeKeychainService
        )
    }

    /// UI smoke and Accessibility runs must not replace the user's normal MCP
    /// snapshot while exercising an isolated database. Reuse the already
    /// validated temporary database boundary instead of adding another
    /// independently parsed launch path.
    nonisolated static func snapshotWriterForLaunch() -> any SnapshotWriting {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-smoke-database"),
           let configuration = try? persistenceLaunchConfiguration(),
           configuration.keychainService != nil {
            return FileSnapshotProvider(
                directoryURL: configuration.databaseURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(
                        "Agent Access",
                        isDirectory: true
                    )
            )
        }
        return FileSnapshotProvider.defaultProvider
    }

    nonisolated static func argumentValue(
        after flag: String,
        in arguments: [String]
    ) -> String? {
        guard
            let flagIndex = arguments.firstIndex(of: flag),
            arguments.indices.contains(flagIndex + 1)
        else {
            return nil
        }
        return arguments[flagIndex + 1]
    }

    static func persistenceMessage(for error: Error) -> String {
        switch error {
        case ApplicationEncryptionKeyError.missingKeyForExistingDatabase:
            "The encryption key is missing while an existing Project Control database remains. Storage is locked; restore the Keychain item or restore a matching backup."
        case ApplicationEncryptionKeyError.keychainInteractionNotAllowed:
            keyWithheldMessage
        case ApplicationEncryptionKeyError.invalidStoredKeyLength:
            "The stored encryption key is invalid. Storage is locked; restore a valid Keychain item or a matching backup."
        case ProjectControlStoreError.corruptRecord:
            "Stored application state could not be authenticated. Storage is locked; restore a known-good encrypted backup."
        case ProjectControlStoreError.unsupportedApplicationStateVersion:
            "This application-state version is not supported. Storage is locked to avoid rewriting it."
        case PortfolioPersistenceBootstrapError.backupHasNoApplicationState:
            "The selected backup has no application checkpoint."
        case PortfolioPersistenceBootstrapError.upgradeBackupFailed:
            "Project Control could not back up your data before upgrading it to the current storage format, so storage stays locked and nothing was changed. Free disk space or check the data folder's permissions, then choose Try again."
        default:
            if let localized = error as? LocalizedError,
               let description = localized.errorDescription {
                description
            } else {
                persistenceUnavailableMessage
            }
        }
    }

    static func upgradeBackupMessage(_ backup: URL) -> String {
        "Before upgrading stored data to the current format, Project Control saved an encrypted backup at \(backup.path). It opens only with this Mac's Project Control Keychain key. Keep it until you no longer need to return to an earlier version."
    }

    static func ownerDecisionMessage(for error: Error) -> String {
        switch error {
        case OwnerDecisionError.unknownProject:
            "The project is no longer current."
        case OwnerDecisionError.selfRelationship:
            "A project cannot be related to itself."
        case OwnerDecisionError.unknownRelationshipTarget:
            "The other project is no longer current."
        case OwnerDecisionError.unknownBlocker:
            "Choose a definite blocker state."
        default:
            "The owner decision could not be recorded."
        }
    }

    static func importMessage(for error: Error) -> String {
        switch error {
        case ProviderSessionMetadataExporter.ExportError.rootUnavailable:
            return "The selected session folder could not be read."
        case ProviderSessionMetadataExporter.ExportError.rootIsSymbolicLink:
            return "Choose the session folder itself rather than a symbolic link to it."
        default:
            break
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return "The file is not an export this version can read."
    }

    static func providerImportFailureCode(
        for error: Error
    ) -> ExplicitExportWarningCode {
        switch error {
        case BoundedExportArtifactError.inputTooLarge:
            .inputTooLarge
        case BoundedExportArtifactError.nestingTooDeep:
            .nestingLimitExceeded
        default:
            .malformedEnvelope
        }
    }

    static func agentLoopFailureCode(for error: Error) -> String {
        switch error {
        case AgentLoopReceiptVerificationError.unknownKey:
            "unknown_key"
        case AgentLoopReceiptVerificationError.revokedKey:
            "revoked_key"
        case AgentLoopReceiptVerificationError.invalidSignature:
            "invalid_signature"
        case AgentLoopReceiptNormalizationError.staleRepositoryBinding:
            "stale_repository_binding"
        case PortfolioContinuityError.currentRepositoryEvidenceMissing:
            "repository_evidence_missing"
        default:
            "receipt_rejected"
        }
    }

    static func agentLoopMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let message = localized.errorDescription {
            return message
        }
        return switch error {
        case AgentLoopReceiptVerificationError.unknownKey:
            "The signing key has not been explicitly trusted."
        case AgentLoopReceiptVerificationError.revokedKey:
            "The signing key is revoked."
        case AgentLoopReceiptVerificationError.invalidSignature:
            "The receipt signature is invalid."
        case AgentLoopReceiptVerificationError.projectMismatch:
            "The receipt names a different project."
        case AgentLoopReceiptNormalizationError.staleRepositoryBinding:
            "The receipt does not match the current revision and working-tree state."
        case PortfolioContinuityError.currentRepositoryEvidenceMissing:
            "Read the repository again first. A receipt counts only for the files as they are now."
        default:
            "The selected artifact did not satisfy the bounded agent loop contract."
        }
    }

    func repositoryState(for snapshot: ProjectSnapshot) -> RepositoryState? {
        // Only Local Git's own observation of the checkout defines the
        // current revision a receipt or handoff binds to.
        guard let item = snapshot.evidence.first(where: {
            $0.item.kind == .gitState && $0.freshness == .current
                && $0.item.sourceID == LocalGitRefreshPlanner.sourceID
                && $0.item.trust == .localObservation
        })?.item else {
            return nil
        }
        return RepositoryState(
            revision: item.revision,
            dirtyFingerprint: item.dirtyFingerprint,
            observedAt: item.observedAt
        )
    }
}

private struct PersistenceBootstrapResult: Sendable {
    let store: ProjectControlStore
    let state: DurableApplicationState?
    var upgradeBackupURL: URL? = nil
}

private struct PersistenceLaunchConfiguration: Sendable {
    let databaseURL: URL
    let keychainService: String?
}

private struct PreparedRecoveryKit: Sendable {
    let stagedURL: URL
    let applicationKey: Data
}

private enum PortfolioExclusiveOperation: Equatable, Sendable {
    case persistenceBootstrap
    case persistenceRetry
    case scan
    case identityUpdate
    case attentionResolution
    case ownerDecision
    case sessionRun
    case backupCreation
    case backupRestore
    case recoveryKitCreation
    case recoveryKitRestore
    case explicitExportImport
    case agentLoopKeyTrust
    case agentLoopKeyRevocation
    case agentLoopReceiptImport
    case settingsUpdate
    case discoveryRootRemoval
    case sourceDisconnect
}

private enum PortfolioPersistenceBootstrapError: Error {
    case applicationSupportUnavailable
    case invalidUISmokeConfiguration
    case storeUnavailable
    case backupHasNoApplicationState
    case upgradeBackupFailed
}

private enum PortfolioContinuityError: Error {
    case projectNotFound
    case suggestionNotFound
    case currentRepositoryEvidenceMissing
}

/// Carries the exporter summary out of the detached import task.
private final class SessionImportSummaryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ProviderSessionMetadataExporter.Summary?

    var summary: ProviderSessionMetadataExporter.Summary? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

extension PortfolioModel {
    /// The key is in the Keychain, and macOS keeps it from this copy of the app.
    nonisolated static let keyWithheldMessage = "macOS gives the key to your records only to the copy of Project Control that made it, and this is another copy. That is normal after you built the app again: choose “Let macOS ask…”, enter the password it asks for, and click Always Allow. If you installed a signed release and did not expect this, do not allow it, because the app may have been changed. Get it again from where you had it."

    /// Where a UI smoke run may write its receipt: only beside the validated
    /// temporary smoke database, never at an arbitrary path the launcher names.
    nonisolated static func smokeReceiptURL() -> URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let output = Self.argumentValue(after: "--ui-smoke-output", in: arguments),
              let configuration = try? Self.persistenceLaunchConfiguration(),
              configuration.keychainService != nil else {
            return nil
        }
        let receipt = URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath()
        guard receipt.deletingLastPathComponent() == configuration.databaseURL.deletingLastPathComponent() else {
            return nil
        }
        return receipt
    }

}
