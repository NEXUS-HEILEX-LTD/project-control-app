import AppKit
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// The folders, backups, imports, and keys behind the records.
struct SourcesView: View {
    @ObservedObject var model: PortfolioModel
    @State private var isChoosingRoots = false
    @State private var importProvider: ExplicitExportProvider?
    @State private var isChoosingExport = false
    @State private var pendingRestoreURL: URL?
    @State private var isConfirmingRestore = false
    @State private var agentLoopKeyID = ""
    @State private var isChoosingAgentLoopKey = false
    @State private var pendingAgentLoopKey: PortfolioModel.PendingAgentLoopKey?
    @State private var isConfirmingAgentLoopKey = false
    @State private var isChoosingAgentLoopReceipt = false
    /// The project the owner says the next receipt is for; the receipt must
    /// name the same project to be accepted.
    @State private var agentLoopReceiptProjectID: ProjectID?
    @State private var pendingAgentLoopRevocationKeyID: String?

    private var isBusy: Bool { model.isManagingPersistence || !model.isPersistenceReady }

    var body: some View {
        Page(maximumWidth: 880) { _ in
            folders
            backups
            readSources
            imports
            agentLoop
            // Keep these statements aligned with Docs/PRIVACY.md.
            PanelSection("What Project Control never does") {
                Label("Imports leave out conversation text; conversations you run here stay encrypted on this Mac", systemImage: "text.badge.xmark")
                Label("It never writes to the files Codex or Claude Code keep", systemImage: "lock.shield")
                Label("No telemetry; what you send goes only through Codex, Claude Code, and, for pull requests, GitHub's own tool", systemImage: "network.slash")
                Label("A handoff is copied, or saved and opened, only when you choose; a session goes on without you only where you allowed it", systemImage: "doc.on.doc")
            }
        }
        .navigationTitle("Sources & Privacy")
        .accessibilityIdentifier("project-control.view.sources")
        .fileImporter(
            isPresented: $isChoosingRoots,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                Task { await model.addApprovedRoots(urls) }
            case .failure:
                model.scanError = "Folder access was not granted. Existing project state was preserved."
            }
        }
        .fileImporter(
            isPresented: $isChoosingExport,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            let provider = importProvider
            importProvider = nil
            switch result {
            case let .success(urls):
                guard let provider, let exportURL = urls.first else { return }
                Task {
                    await model.importExplicitExport(
                        from: exportURL,
                        provider: provider
                    )
                }
            case .failure:
                model.scanError = "Provider export access was not granted. Existing project state was preserved."
            }
        }
        .fileImporter(
            isPresented: $isChoosingAgentLoopKey,
            allowedContentTypes: [.data, .plainText],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let keyURL = urls.first else {
                model.scanError = "Agent loop key access was not granted."
                return
            }
            // Read once now: the fingerprint shown and the key trusted are
            // the same bytes.
            guard let pending = model.readAgentLoopKey(keyID: agentLoopKeyID, at: keyURL) else { return }
            pendingAgentLoopKey = pending
            isConfirmingAgentLoopKey = true
        }
        .fileImporter(
            isPresented: $isChoosingAgentLoopReceipt,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let receiptURL = urls.first else {
                model.scanError = "Agent loop receipt access was not granted."
                return
            }
            let chosen = agentLoopReceiptProjectID
            Task { await model.importAgentLoopReceipt(from: receiptURL, for: chosen) }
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
                "project-control.restore-backup-confirm"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingRestoreURL = nil
            }
            .accessibilityIdentifier(
                "project-control.restore-backup-cancel"
            )
        } message: {
            Text(RestoreText.backup(pendingRestoreURL))
        }
        .alert(
            "Trust this agent loop key?",
            isPresented: $isConfirmingAgentLoopKey
        ) {
            Button("Trust key") {
                guard let pending = pendingAgentLoopKey else { return }
                pendingAgentLoopKey = nil
                Task { await model.confirmAgentLoopKey(pending) }
            }
            .accessibilityIdentifier(
                "project-control.agent-loop-trust-confirm"
            )
            .disabled(model.isManagingPersistence || pendingAgentLoopKey == nil)
            Button("Cancel", role: .cancel) {
                pendingAgentLoopKey = nil
            }
            .accessibilityIdentifier(
                "project-control.agent-loop-trust-cancel"
            )
        } message: {
            Text("Key ID: \(ApplicationVisibleText.shown(pendingAgentLoopKey?.keyID ?? ""))\nFingerprint: \(pendingAgentLoopKey?.fingerprint ?? "unavailable")\n\nCompare this fingerprint with the one the signing install printed. Only receipts signed by exactly this key, for the files as they are now, are accepted. You can revoke it later.")
        }
        .confirmationDialog(
            "Revoke this agent loop key?",
            isPresented: Binding(
                get: { pendingAgentLoopRevocationKeyID != nil },
                set: { isPresented in
                    if !isPresented { pendingAgentLoopRevocationKeyID = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke key", role: .destructive) {
                guard let keyID = pendingAgentLoopRevocationKeyID else { return }
                pendingAgentLoopRevocationKeyID = nil
                model.revokeAgentLoopKey(keyID)
            }
            .accessibilityIdentifier(
                "project-control.agent-loop-revoke-confirm"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingAgentLoopRevocationKeyID = nil
            }
            .accessibilityIdentifier(
                "project-control.agent-loop-revoke-cancel"
            )
        } message: {
            let key = model.agentLoopTrustedKeys.first { $0.keyID == pendingAgentLoopRevocationKeyID }
            Text("Key ID: \(ApplicationVisibleText.shown(pendingAgentLoopRevocationKeyID ?? ""))\nFingerprint: \(key.map(\.fingerprint) ?? "unavailable")\n\nThis cannot be undone and covers every ID of this public key. Receipts signed by it are refused, and it can never be trusted again. Evidence already imported with it is kept.")
        }
        .sheet(
            isPresented: Binding(
                get: { model.recoveryCode != nil },
                set: { isPresented in
                    if !isPresented {
                        model.clearRecoveryCode()
                    }
                }
            )
        ) {
            if let code = model.recoveryCode {
                RecoveryCodeSheet(code: code) {
                    model.clearRecoveryCode()
                }
            }
        }
    }

    // MARK: Folders

    private var folders: some View {
        PanelSection("Project folders") {
            ForEach(Array(model.approvedRoots.enumerated()), id: \.element) { index, root in
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(SortSessionsView.shortPath(root.path)).lineLimit(1).truncationMode(.middle).help(ApplicationVisibleText.shown(root.path))
                        .accessibilityIdentifier("project-control.approved-folder.\(index)")
                }
            }
            HStack(spacing: 10) {
                Button(model.approvedRoots.isEmpty ? "Choose folders…" : "Add folders…") {
                    if UIAuditLaunchConfiguration.isRequested {
                        guard let repository = UIAuditLaunchConfiguration.existingArtifact(.repository) else { return }
                        Task { await model.scan(approvedRoots: [repository]) }
                    } else { isChoosingRoots = true }
                }
                .disabled(isBusy).accessibilityIdentifier("project-control.choose-folders")
                if !model.approvedRoots.isEmpty {
                    Button("Read again") { Task { await model.rescan() } }.disabled(isBusy).accessibilityIdentifier("project-control.scan-again")
                    Button("Remove a folder in Settings") { model.open(.settings) }.buttonStyle(.link)
                }
                Spacer()
                if model.isScanning {
                    ProgressView("Reading…").controlSize(.small).accessibilityIdentifier("project-control.scan-progress")
                } else if let date = model.lastScanAt {
                    Text("Recorded \(TimeText.ago(date))").font(.callout).foregroundStyle(.secondary).help(date.formatted(date: .abbreviated, time: .standard))
                }
            }
            if let scanError = model.scanError {
                Label { Text(ApplicationVisibleText.shown(scanError)).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Source operation warning").accessibilityValue(scanError)
                    .accessibilityIdentifier("project-control.scan-warning")
            }
        }
    }

    // MARK: Backup

    private var backups: some View {
        PanelSection("Backup and recovery", footer: "Everything is stored encrypted, and its key is in this Mac's Keychain. A backup needs that key. A recovery kit carries it too, locked by a code you store somewhere else.") {
            HStack(spacing: 10) {
                Button("Create backup…") {
                    if UIAuditLaunchConfiguration.isRequested {
                        guard let destination = UIAuditLaunchConfiguration.destinationArtifact(.backup) else { return }
                        model.createBackup(at: destination)
                    } else { chooseBackupDestination() }
                }.disabled(isBusy).accessibilityIdentifier("project-control.create-backup")
                Button("Create recovery kit…") {
                    if UIAuditLaunchConfiguration.isRequested {
                        guard let destination = UIAuditLaunchConfiguration.destinationArtifact(.recoveryKit) else { return }
                        Task { await model.createRecoveryKit(at: destination) }
                    } else { chooseRecoveryKitDestination() }
                }.disabled(isBusy).accessibilityIdentifier("project-control.create-recovery-kit")
                Spacer()
                Button("Restore backup…") {
                    if UIAuditLaunchConfiguration.isRequested {
                        guard let backup = UIAuditLaunchConfiguration.existingArtifact(.backup) else { return }
                        pendingRestoreURL = backup
                        isConfirmingRestore = true
                    } else { chooseRestoreBackup() }
                }.disabled(model.isManagingPersistence).accessibilityIdentifier("project-control.restore-backup")
            }
            if let message = model.persistenceActivityMessage {
                Label { Text(ApplicationVisibleText.shown(message)).textSelection(.enabled) } icon: { Image(systemName: "info.circle.fill").foregroundStyle(Palette.live) }
                    .accessibilityElement(children: .combine).accessibilityIdentifier("project-control.persistence-activity")
            }
        }
    }

    // MARK: Sources

    private var readSources: some View {
        PanelSection("Where the records come from", count: model.sources.count, footer: model.retentionSummary) {
            if model.sources.isEmpty { Text("Nothing has been read yet.").foregroundStyle(.secondary) }
            ForEach(model.sources) { source in
                SourceDetailView(source: source, cursorPresent: model.cursorPresent(for: source.id), retentionScope: model.retentionScope(for: source.id))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.source-detail.\(source.id.rawValue)")
            }
        }
    }

    // MARK: Imports

    private var imports: some View {
        PanelSection("Import from the tools", footer: "The session list on Today works without an import. An import adds sessions to the evidence.") {
            VStack(alignment: .leading, spacing: 8) {
                Text("From a Project Control export file. It holds no conversation text and none of the tools' own IDs.").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(ExplicitExportProvider.allCases, id: \.self) { provider in
                        Button("Import \(provider.title) JSON…") {
                            let fixture: UIAuditLaunchConfiguration.Artifact = provider == .codex ? .codexExport : .claudeExport
                            if UIAuditLaunchConfiguration.isRequested {
                                guard let exportURL = UIAuditLaunchConfiguration.existingArtifact(fixture) else { return }
                                Task { await model.importExplicitExport(from: exportURL, provider: provider) }
                            } else {
                                importProvider = provider
                                isChoosingExport = true
                            }
                        }
                        .disabled(isBusy).accessibilityIdentifier("project-control.import-export.\(provider.rawValue)")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("From a Codex or Claude Code folder you choose. It reads session IDs, folders, and times, and keeps only sessions inside your project folders.").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(ExplicitExportProvider.allCases, id: \.self) { provider in
                        Button("Import local \(provider.title) sessions…") { chooseLocalSessionFolder(for: provider) }
                            .disabled(isBusy || UIAuditLaunchConfiguration.isRequested)
                            .accessibilityIdentifier("project-control.import-local-sessions.\(provider.rawValue)")
                    }
                }
            }
            if model.isImporting {
                ProgressView("Checking the export…").controlSize(.small).accessibilityIdentifier("project-control.import-progress")
            }
            if model.passiveSourceConnections.isEmpty {
                Text("Nothing has been imported.").foregroundStyle(.secondary).accessibilityIdentifier("project-control.provider-connections-empty")
            }
            ForEach(model.passiveSourceConnections) { connection in
                PassiveSourceConnectionRow(connection: connection, retentionScope: model.retentionScope(for: connection.id))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.provider-connection.\(connection.id.rawValue)")
            }
        }
    }

    // MARK: Agent loop

    private var agentLoop: some View {
        PanelSection("Agent loop receipts", footer: "A receipt counts only when a key you trust signed it, and only for the exact files it was made for.") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Trust the public key of an agent loop: a tool that runs coding agents in rounds and signs what came out.").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    TextField("Key ID", text: $agentLoopKeyID).textFieldStyle(.roundedBorder).accessibilityLabel("Producer key ID")
                        .accessibilityIdentifier("project-control.agent-loop-key-id")
                    Button("Trust public key…") {
                        if UIAuditLaunchConfiguration.isRequested {
                            guard let keyURL = UIAuditLaunchConfiguration.existingArtifact(.agentLoopKey),
                                  let pending = model.readAgentLoopKey(keyID: agentLoopKeyID, at: keyURL) else { return }
                            pendingAgentLoopKey = pending
                            isConfirmingAgentLoopKey = true
                        } else { isChoosingAgentLoopKey = true }
                    }
                    .disabled(agentLoopKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
                    .accessibilityIdentifier("project-control.agent-loop-trust-key")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Import a signed receipt for one project.").foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Picker("Receipt for", selection: $agentLoopReceiptProjectID) {
                        Text("Choose a project").tag(Optional<ProjectID>.none)
                        ForEach(model.projects) { Text(model.projectName($0.id)).tag(Optional($0.id)) }
                    }.labelsHidden().frame(maxWidth: 260).accessibilityIdentifier("project-control.agent-loop-receipt-project")
                    Button("Import signed receipt…") {
                        if UIAuditLaunchConfiguration.isRequested {
                            guard let receiptURL = UIAuditLaunchConfiguration.existingArtifact(.agentLoopReceipt) else { return }
                            let chosen = agentLoopReceiptProjectID ?? model.projects.first?.id
                            Task { await model.importAgentLoopReceipt(from: receiptURL, for: chosen) }
                        } else { isChoosingAgentLoopReceipt = true }
                    }
                    .disabled(model.agentLoopTrustedKeys.allSatisfy { $0.state != .confirmed } || isBusy
                        || (agentLoopReceiptProjectID == nil && !UIAuditLaunchConfiguration.isRequested))
                    .accessibilityIdentifier("project-control.agent-loop-import-receipt")
                }
            }
            if model.agentLoopTrustedKeys.isEmpty {
                Text("You have not trusted a key yet.").foregroundStyle(.secondary).accessibilityIdentifier("project-control.agent-loop-keys-empty")
            }
            ForEach(Array(model.agentLoopTrustedKeys.enumerated()), id: \.offset) { index, key in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ApplicationVisibleText.shown(key.keyID)).fontWeight(.medium)
                        Text(key.fingerprint).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            .accessibilityLabel("Fingerprint \(key.fingerprint)")
                        Text(key.state == .confirmed
                            ? "Confirmed \(key.confirmedAt.formatted(date: .abbreviated, time: .shortened))"
                            : "Revoked \(key.revokedAt?.formatted(date: .abbreviated, time: .shortened) ?? "")").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StateBadge(text: key.state == .confirmed ? "Trusted" : "Revoked", color: key.state == .confirmed ? .green : .red)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("project-control.agent-loop-key-state.\(index)")
                    if key.state == .confirmed {
                        Button("Revoke…", role: .destructive) { pendingAgentLoopRevocationKeyID = key.keyID }.disabled(model.isManagingPersistence)
                            .accessibilityIdentifier("project-control.agent-loop-revoke.\(index)")
                    }
                }
                .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.agent-loop-key.\(index)")
            }
        }
    }

    @MainActor
    private func chooseBackupDestination() {
        let panel = NSSavePanel()
        panel.title = "Create Encrypted Project Control Backup"
        // Backups are never overwritten, so suggest a non-colliding name.
        panel.nameFieldStringValue = "project-control-backup-\(Self.fileNameTimestamp()).sqlite"
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Back Up"
        if panel.runModal() == .OK, let destination = panel.url {
            model.createBackup(at: destination)
        }
    }

    /// Asks the owner to choose the provider folder; nothing is read before
    /// that explicit choice.
    @MainActor
    private func chooseLocalSessionFolder(for provider: ExplicitExportProvider) {
        let panel = NSOpenPanel()
        panel.title = "Choose \(provider.title) Session Folder"
        panel.message = provider == .codex
            ? "Choose your Codex home folder (usually ~/.codex) or its sessions folder."
            : "Choose your Claude Code folder (usually ~/.claude) or its projects folder."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Import Sessions"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let suggested = home.appendingPathComponent(provider == .codex ? ".codex" : ".claude", isDirectory: true)
        panel.directoryURL = FileManager.default.fileExists(atPath: suggested.path) ? suggested : home
        if panel.runModal() == .OK, let folder = panel.url {
            Task { await model.importLocalSessions(from: folder, provider: provider) }
        }
    }

    @MainActor
    private func chooseRestoreBackup() {
        let panel = NSOpenPanel()
        panel.title = "Choose Encrypted Project Control Backup"
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Backup"
        if panel.runModal() == .OK, let backup = panel.url {
            pendingRestoreURL = backup
            isConfirmingRestore = true
        }
    }

    @MainActor
    private func chooseRecoveryKitDestination() {
        let panel = NSSavePanel()
        panel.title = "Create Portable Project Control Recovery Kit"
        // Kits are never overwritten, so suggest a name that does not collide
        // with an earlier kit in the same folder.
        panel.nameFieldStringValue = "project-control-recovery-\(Self.fileNameTimestamp()).pcrk"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "pcrk") ?? .data
        ]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Create Recovery Kit"
        if panel.runModal() == .OK, let destination = panel.url {
            Task { await model.createRecoveryKit(at: destination) }
        }
    }

    private static func fileNameTimestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}

private struct RecoveryCodeSheet: View {
    let code: String
    let dismiss: () -> Void
    @State private var didCopy = false
    /// A kit without its code recovers nothing; the owner confirms storing it.
    @State private var storedSeparately = false

    var body: some View {
        SheetFrame(title: "Your recovery kit is ready", subtitle: "It opens only with this code. The code is shown once: store it somewhere other than the kit.") {
            VStack(alignment: .leading, spacing: 16) {
            Text(code)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Recovery code")
                .accessibilityValue(code)
                .accessibilityIdentifier("project-control.recovery-code-output")
                Button(didCopy ? "Copied (clears in 60 seconds)" : "Copy recovery code") {
                    // This Mac only (no Universal Clipboard to other devices),
                    // marked concealed and transient so clipboard managers skip
                    // it, and cleared after a minute if nothing replaced it.
                    let pasteboard = NSPasteboard.general
                    pasteboard.prepareForNewContents(with: .currentHostOnly)
                    pasteboard.setString(code, forType: .string)
                    pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                    let changeCount = pasteboard.changeCount
                    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                        if NSPasteboard.general.changeCount == changeCount {
                            NSPasteboard.general.clearContents()
                        }
                    }
                    didCopy = true
                }
                .accessibilityIdentifier("project-control.copy-recovery-code")
            Toggle("I stored this code somewhere separate from the .pcrk file", isOn: $storedSeparately)
                .accessibilityIdentifier("project-control.recovery-code-stored")
            Text("Other apps on this Mac can read the clipboard until it is cleared. Put the code in a password manager or on paper.")
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22).padding(.bottom, 18)
        } actions: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!storedSeparately)
                .accessibilityIdentifier("project-control.recovery-code-done")
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("project-control.recovery-code-sheet")
    }
}

/// One source: what it read, and how long that counts as current.
struct SourceDetailView: View {
    let source: SourceStatus
    let cursorPresent: Bool
    let retentionScope: String
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceRow(source: source)
            ForEach(Array(source.warnings.enumerated()), id: \.offset) { index, warning in
                Label { Text(ApplicationVisibleText.shown(warning.detail.isEmpty ? warning.code : warning.detail)) }
                    icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }
                    .font(.callout).help(warning.code)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("project-control.source-warning.\(source.id.rawValue).\(index)")
            }
            DisclosureGroup("Details", isExpanded: $showsDetails) {
                VStack(spacing: 6) {
                    LabeledContent("Last tried", value: Self.text(source.observedAt))
                    LabeledContent("Last read completely", value: source.lastSuccessfulScanAt.map(Self.text) ?? "Never")
                    LabeledContent("Counts as current until", value: source.freshUntil.map(Self.text) ?? "No limit")
                    LabeledContent("Continues where it stopped", value: cursorPresent ? "Yes" : "No")
                        .accessibilityIdentifier("project-control.source-cursor.\(source.id.rawValue)")
                    LabeledContent("Kept for", value: retentionScope)
                        .accessibilityIdentifier("project-control.source-retention.\(source.id.rawValue)")
                }.padding(.top, 6)
            }.font(.callout)
        }
    }

    static func text(_ date: Date) -> String { date == .distantPast ? "Never" : date.formatted(date: .abbreviated, time: .standard) }
}

struct PassiveSourceConnectionRow: View {
    let connection: PassiveSourceConnection
    let retentionScope: String
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: connection.provider.systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(connection.provider.title).fontWeight(.medium)
                Spacer()
                Text(connection.lastSuccessfulImportAt.map { "Imported \(TimeText.ago($0))" } ?? "Never imported").font(.callout).foregroundStyle(.secondary)
                StateBadge(text: connection.coverage.title, color: connection.coverage.color)
            }
            ForEach(connection.warningCodes, id: \.rawValue) { warning in
                Label { Text(warning.rawValue.replacingOccurrences(of: "_", with: " ").capitalizedFirst) }
                    icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }.font(.callout)
            }
            DisclosureGroup("Details", isExpanded: $showsDetails) {
                VStack(spacing: 6) {
                    LabeledContent("Access, as the export reports it", value: connection.authorizationState.title)
                    LabeledContent("Last tried", value: SourceDetailView.text(connection.lastAttemptAt))
                    LabeledContent("Format", value: connection.providerSchemaVersion ?? "Not reported")
                    LabeledContent("Continues where it stopped", value: connection.cursorPresent ? "Yes" : "No")
                        .accessibilityIdentifier("project-control.provider-cursor.\(connection.id.rawValue)")
                    LabeledContent("Kept for", value: retentionScope)
                        .accessibilityIdentifier("project-control.provider-retention.\(connection.id.rawValue)")
                    ForEach(Array(connection.capabilities.enumerated()), id: \.offset) { _, capability in
                        LabeledContent(capability.name.rawValue.replacingOccurrences(of: "_", with: " ").capitalizedFirst,
                            value: capability.access.rawValue.replacingOccurrences(of: "_", with: " "))
                    }
                }.padding(.top, 6)
            }.font(.callout)
        }
    }
}
