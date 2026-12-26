import ProjectControlCore
import SwiftUI

/// How the records stand: what needs a decision, what is known, and whether
/// every source could be read.
struct OverviewView: View {
    @ObservedObject var model: PortfolioModel

    private var staleProjectCount: Int { model.projects.count { $0.isStale } }
    private var sourceIssueCount: Int {
        model.sources.count { !$0.health.isUsable || $0.coverage != .complete || !$0.warnings.isEmpty }
    }

    var body: some View {
        Page(maximumWidth: 880) { _ in
            banners
            FactStrip(facts: [
                .init(title: "Projects", value: model.projects.count.formatted(), detail: "in the folders you approved", id: "project-control.metric.projects"),
                .init(title: "Current evidence", value: "\(model.projects.count { $0.isEvidenceCurrent }) of \(model.projects.count)",
                    detail: "matches the files as they are now", id: "project-control.metric.evidence-current"),
                .init(title: "Waiting for you", value: model.ownerAttentionItems.count.formatted(), detail: "decisions only you can make", id: "project-control.metric.attention"),
                .init(title: "Source problems", value: sourceIssueCount.formatted(), detail: "never read as a project being gone", id: "project-control.metric.source-issues"),
            ])
            PanelSection("Waiting for your decision", count: model.ownerAttentionItems.isEmpty ? nil : model.ownerAttentionItems.count) {
                if model.ownerAttentionItems.isEmpty { Text("Nothing. A release gate that needs you appears here.").foregroundStyle(.secondary) }
                ForEach(model.ownerAttentionItems.prefix(5)) { item in
                    Button { model.show(item.projectID) } label: { AttentionRow(item: item, project: model.projectName(item.projectID)) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("project-control.overview.attention.\(item.id.rawValue)")
                }
            }
            states
            PanelSection("Sources", count: model.sources.count) { ForEach(model.sources) { SourceRow(source: $0) } }
        }
        .navigationTitle("Evidence")
        .accessibilityIdentifier("project-control.view.overview")
    }

    // MARK: States

    private struct Dimension: Identifiable {
        let id: String
        let values: [(title: String, count: Int, color: Color)]
    }

    /// Only what something on this Mac reported. "Unknown" says nothing, so a
    /// state nobody reports is named once below instead of being counted.
    private var dimensions: [Dimension] {
        func count<State: CaseIterable & Equatable>(_ id: String, _ value: KeyPath<ProjectSnapshot, State>, unknown: State,
                                                    _ look: (State) -> (String, Color)) -> Dimension {
            Dimension(id: id, values: State.allCases.filter { $0 != unknown }.compactMap { state in
                let number = model.projects.count { $0[keyPath: value] == state }
                return number == 0 ? nil : (look(state).0, number, look(state).1)
            })
        }
        return [
            count("Release gate", \.gateStatus, unknown: .unknown) { ($0.title, $0.color) },
            count("Delivery stage", \.deliveryStage, unknown: .unknown) { ($0.title, .secondary) },
            count("Activity", \.activity, unknown: .unknown) { ($0.title, $0.color) },
            count("Found on this Mac", \.presence, unknown: .unknown) { ($0.title, $0.color) },
        ]
    }

    @ViewBuilder private var states: some View {
        let known = dimensions.filter { !$0.values.isEmpty }, silent = dimensions.filter(\.values.isEmpty).map { $0.id.lowercased() }
        if !known.isEmpty {
            PanelSection("What is reported", footer: silent.isEmpty ? nil
                : "Nothing reports these yet: \(silent.joined(separator: ", ")). You can record a gate decision on a project's Evidence tab.") {
                ForEach(known) { dimension in
                    LabeledContent(dimension.id) {
                        HStack(spacing: 6) {
                            ForEach(dimension.values, id: \.title) { StateBadge(text: "\($0.count) \($0.title.lowercased())", color: $0.color) }
                        }
                    }
                }
            }
            .accessibilityIdentifier("project-control.overview.distribution")
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if sourceIssueCount > 0 {
            Notice(text: "\(sourceIssueCount) source\(sourceIssueCount == 1 ? "" : "s") could not be read completely, so some projects may be out of date here.") {
                Button("Show sources") { model.open(.sources) }
            }.accessibilityIdentifier("project-control.banner.source-coverage")
        }
        if staleProjectCount > 0 {
            Notice(text: "The records of \(staleProjectCount) project\(staleProjectCount == 1 ? " are" : "s are") no longer current.") {
                Button("Read again") { Task { await model.refreshRepositories() } }
            }.accessibilityIdentifier("project-control.banner.stale-projects")
        }
        if !model.identityIssues.isEmpty {
            Notice(text: "\(model.identityIssues.count) folder\(model.identityIssues.count == 1 ? "" : "s") may belong to a project you already have. Only you can confirm that.", kind: .information) {
                Button("Review") { model.open(.relationships) }
            }.accessibilityIdentifier("project-control.banner.identity-issues")
        }
        if let message = model.persistenceActivityMessage {
            Notice(message, kind: .information).accessibilityIdentifier("project-control.banner.persistence")
        }
    }
}

struct AttentionView: View {
    @ObservedObject var model: PortfolioModel
    @State private var pendingResolution: AttentionItem?

    private var populatedKinds: [AttentionKind] {
        // Decisions first, then how current Project Control's own data is.
        AttentionKind.allCases.filter { kind in model.attentionItems.contains { $0.kind == kind } }
            .sorted { !$0.isAboutOwnData && $1.isAboutOwnData }
    }

    var body: some View {
        Page(maximumWidth: 880) { _ in
            if model.attentionItems.isEmpty {
                ContentUnavailableView("Nothing needs a decision", systemImage: "checkmark.circle",
                    description: Text("Release gates that wait for you, and records that are out of date, appear here."))
                    .frame(maxWidth: .infinity, minHeight: 360)
            }
            ForEach(populatedKinds, id: \.self) { kind in
                let items = items(for: kind)
                PanelSection(kind.title, count: items.count) {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            Button { model.show(item.projectID) } label: {
                                AttentionRow(item: item, project: model.projectName(item.projectID)).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button("Resolve…") { pendingResolution = item }
                                .disabled(model.isManagingPersistence)
                                .accessibilityIdentifier("project-control.attention-resolve.\(item.id.rawValue)")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("project-control.attention.\(item.id.rawValue)")
                    }
                }
                .accessibilityIdentifier("project-control.attention-group.\(kind.rawValue)")
            }
        }
        .navigationTitle("Attention")
        .accessibilityIdentifier("project-control.view.attention")
        .confirmationDialog("Mark this as resolved?", isPresented: Binding(
            get: { pendingResolution != nil }, set: { if !$0 { pendingResolution = nil } }
        ), titleVisibility: .visible, presenting: pendingResolution) { item in
            Button("Resolve") {
                pendingResolution = nil
                Task { await model.resolveAttention(item.id) }
            }
            .disabled(model.isManagingPersistence)
            .accessibilityIdentifier("project-control.attention-resolve-confirm")
            Button("Cancel", role: .cancel) { pendingResolution = nil }
                .accessibilityIdentifier("project-control.attention-resolve-cancel")
        } message: { item in
            Text("“\(ApplicationVisibleText.shown(item.title))” in \(model.projectName(item.projectID)). This is recorded as your decision, and the evidence stays. If it happens again, it appears here again.")
        }
    }

    private func items(for kind: AttentionKind) -> [AttentionItem] {
        model.attentionItems.filter { $0.kind == kind }.sorted {
            $0.priority != $1.priority ? $0.priority < $1.priority : $0.observedAt > $1.observedAt
        }
    }
}

struct ReportsView: View {
    @ObservedObject var model: PortfolioModel
    @State private var expanded: Set<EvidenceTrust> = []

    static let rowLimit = 8

    private struct Entry: Identifiable {
        let project: ProjectSnapshot, evidence: ProjectedEvidence
        var id: EvidenceID { evidence.id }
    }
    private var entries: [Entry] {
        model.projects.flatMap { project in project.evidence.map { Entry(project: project, evidence: $0) } }
            .sorted { $0.evidence.item.observedAt > $1.evidence.item.observedAt }
    }

    var body: some View {
        let entries = entries, grouped = Dictionary(grouping: entries) { $0.evidence.item.trust }
        let silent = EvidenceTrust.allCases.filter { grouped[$0] == nil }.map { $0.title.lowercased() }
        let bare = model.projects.filter(\.evidence.isEmpty)
        Page(maximumWidth: 880) { _ in
            FactStrip(facts: [
                .init(title: "Evidence", value: entries.count.formatted(), detail: "records about \(model.projects.count.of("project"))", id: "project-control.report.evidence"),
                .init(title: "Sources", value: model.sources.count.formatted(), detail: "that these records come from", id: "project-control.report.sources"),
                .init(title: "Last reading", value: model.lastScanAt.map { TimeText.ago($0).capitalizedFirst } ?? "Never",
                    detail: model.lastScanAt?.formatted(date: .abbreviated, time: .shortened) ?? "Choose your project folders first", id: "project-control.report.last-scan"),
            ])
            ForEach(EvidenceTrust.allCases, id: \.self) { trust in
                if let rows = grouped[trust] {
                    PanelSection(title: trust.title, count: rows.count) {
                        if rows.count > Self.rowLimit {
                            Button(expanded.contains(trust) ? "Show fewer" : "Show all") {
                                if expanded.remove(trust) == nil { expanded.insert(trust) }
                            }.buttonStyle(.link)
                        }
                    } content: {
                        ForEach(expanded.contains(trust) ? rows : Array(rows.prefix(Self.rowLimit))) { row($0) }
                    }
                    .accessibilityIdentifier("project-control.report-trust.\(trust.rawValue)")
                }
            }
            if !silent.isEmpty, !entries.isEmpty {
                Text("Kinds without a record yet: \(silent.joined(separator: ", ")).").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 2)
            }
            if !bare.isEmpty {
                PanelSection("Projects without evidence", count: bare.count) {
                    ForEach(bare) { project in
                        Button { model.show(project.id) } label: {
                            HStack(spacing: 11) {
                                Beacon(name: project.displayName, seed: project.id.rawValue, size: 24)
                                Text(model.projectName(project.id))
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("project-control.report-no-evidence.\(project.id.rawValue)")
                    }
                }
            }
            PanelSection("What other agents can read", footer: "Codex and Claude Code can read this through the bundled read-only MCP helper. It is not connected to either of them until you add it there.") {
                Label("One size-limited snapshot of states, counts, and dates", systemImage: "doc.badge.gearshape")
                Label("No names, folder paths, or conversation text", systemImage: "eye.slash")
                Label("Read-only: an agent cannot change anything through it", systemImage: "lock")
            }
        }
        .navigationTitle("Reports")
        .accessibilityIdentifier("project-control.view.reports")
    }

    private func row(_ entry: Entry) -> some View {
        Button { model.show(entry.project.id) } label: {
            HStack(spacing: 11) {
                Beacon(name: entry.project.displayName, seed: entry.project.id.rawValue, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.projectName(entry.project.id)).fontWeight(.medium)
                    Text(ApplicationVisibleText.shown(entry.evidence.item.summary)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 12)
                Text(TimeText.ago(entry.evidence.item.observedAt)).font(.callout).foregroundStyle(.secondary)
                StateBadge(text: entry.evidence.freshness.title, color: entry.evidence.freshness.color)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("project-control.report-evidence.\(entry.id.rawValue)")
    }
}

// MARK: - One project

/// A project's page: what goes on now, and on a tab of its own the records
/// behind a release decision. The line at the foot starts a session in it.
struct ProjectDetailView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let projectID: ProjectID

    init(model: PortfolioModel, projectID: ProjectID) { self.model = model; sessions = model.sessions; self.projectID = projectID }

    var body: some View {
        if let project = model.projects.first(where: { $0.id == projectID }) {
            VStack(spacing: 0) {
                ProjectTabs(model: model, place: .project(projectID))
                // The Manager has a line of its own at the foot.
                if model.projectPart == .manager { ManagerPage(model: model, project: projectID) } else {
                    FootLayout {
                        Group {
                            switch model.projectPart {
                            case .overview, .manager: ProjectPage(model: model, project: project)
                            case .setup: ProjectSetup(model: model, project: projectID)
                            case .evidence: ProjectEvidence(model: model, project: project)
                            }
                        }
                        Group { if model.center.isOn { PromptLine(model: model, project: projectID) } else { Color.clear.frame(height: 0) } }
                    }
                }
            }
            .background(Palette.canvas)
            .toolbar {
                if model.projectPart != .manager { PageTools(model: model) { Button("New task…") { model.writeTask(in: projectID) }.disabled(!model.workspace.isReady) } }
                ToolbarItem(placement: .primaryAction) {
                    Menu { if let item = sessions.today.projects.first(where: { $0.id == projectID }) { ProjectMenu(item: item, model: model, isOpen: true) } } label: { Label("Project", systemImage: "ellipsis") }
                        .menuIndicator(.hidden).help("What you can do with this project").accessibilityIdentifier("project-control.project.more")
                }
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .navigationTitle(model.projectName(project.id))
            .navigationSubtitle(model.workspace.paths(for: projectID).first.map(SortSessionsView.shortPath) ?? "No folder on this Mac")
            .accessibilityIdentifier("project-control.project-detail.\(project.id.rawValue)")
        } else {
            ContentUnavailableView("This project is not listed any more", systemImage: "questionmark.folder",
                description: Text("Its folder was removed from Project Control, or could not be found."))
        }
    }
}

/// The records of one project: reported states, the owner's decisions, and the
/// evidence behind them.
private struct ProjectEvidence: View {
    @ObservedObject var model: PortfolioModel
    let project: ProjectSnapshot
    @State private var handoffPreview: HandoffPackagePreview?
    @State private var handoffError: String?

    private var workspaces: [PersistedWorkspaceIdentity] {
        model.workspaceIdentities.filter { $0.projectID == project.id }.sorted { $0.currentPath < $1.currentPath }
    }

    var body: some View {
        Page(maximumWidth: 880) { _ in
            Text("Records as of \(project.asOf.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
            if !project.attentionItems.isEmpty {
                PanelSection("Needs attention", count: project.attentionItems.count) {
                    ForEach(project.attentionItems) { AttentionRow(item: $0).accessibilityIdentifier("project-control.project-attention.\($0.id.rawValue)") }
                }
            }
            reported
            OwnerDecisionSections(model: model, project: project)
            continuity
            evidence
            recordedSessions
            folders
            PanelSection("Sources", count: project.sourceStatuses.count) {
                if project.sourceStatuses.isEmpty { Text("No source has reported on this project.").foregroundStyle(.secondary) }
                ForEach(project.sourceStatuses) { SourceRow(source: $0).accessibilityIdentifier("project-control.project-source.\($0.id.rawValue)") }
            }
        }
        .sheet(item: Binding(get: { handoffPreview.map(PresentedHandoff.init) }, set: { handoffPreview = $0?.preview })) { presented in
            HandoffPreviewSheet(preview: presented.preview) { action, target in model.workspace.recordAudit(action, target: target) }
        }
    }

    private struct PresentedHandoff: Identifiable {
        let preview: HandoffPackagePreview
        var id: String { preview.text }
    }

    private func state(_ title: String, _ text: String, _ color: Color = .secondary, isKnown: Bool = true) -> some View {
        LabeledContent(title) { if isKnown { StateBadge(text: text, color: color) } else { Text("Not reported") } }
    }

    private var reported: some View {
        PanelSection("Reported state") {
            state("Release gate", project.gateStatus.title, project.gateStatus.color, isKnown: project.gateStatus != .unknown)
            LabeledContent("Your decision on the gate", value: project.ownerGateOpen ? "Still open" : "Nothing open")
            state("Blocker", project.blocker.title, project.blocker.color, isKnown: project.blocker != .unknown)
            state("Delivery stage", project.deliveryStage.title, isKnown: project.deliveryStage != .unknown)
            if project.reportedDeliveryStage != project.deliveryStage {
                LabeledContent("Stage as reported", value: project.reportedDeliveryStage.title)
            }
            state("Activity", project.activity.title, project.activity.color, isKnown: project.activity != .unknown)
            state("Found on this Mac", project.presence.title, project.presence.color, isKnown: project.presence != .unknown)
            state("Everything read", project.coverage.title, project.coverage.color)
            state("Records", project.isStale ? "Out of date" : "Current", project.isStale ? .orange : .green)
            if let next = project.nextAction { LabeledContent("Next action", value: ApplicationVisibleText.shown(next)) }
        }
    }

    @ViewBuilder private var continuity: some View {
        if let suggestion = model.continuitySuggestions.first(where: { $0.projectID == project.id }) {
            PanelSection("Continue in another tool") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(suggestion.title).fontWeight(.medium).help(suggestion.ruleID)
                    // With gaps, the explanation only lists their codes.
                    Text(ApplicationVisibleText.shown(suggestion.contextGaps.isEmpty ? suggestion.explanation + " " + suggestion.recommendedAction : suggestion.recommendedAction)).foregroundStyle(.secondary)
                    ForEach(suggestion.contextGaps, id: \.rawValue) { gap in
                        Label { Text(gap.title) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }.font(.callout).help(gap.ruleID)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                ForEach(Array(suggestion.continuity.events.enumerated()), id: \.offset) { index, event in
                    HStack {
                        Text("Session event \(index + 1)")
                        Spacer()
                        Text(event.observedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        StateBadge(text: event.lifecycle.title, color: event.lifecycle.color)
                    }
                }
                HStack(spacing: 12) {
                    Button("Preview the handoff…") {
                        do { handoffPreview = try model.handoffPreview(for: project.id); handoffError = nil }
                        catch { handoffError = "A handoff needs records that are complete and match the files as they are now." }
                    }
                    .disabled(!suggestion.isContextComplete)
                    .accessibilityIdentifier("project-control.handoff-preview")
                    Text(handoffError ?? "A short, redacted summary you can copy or save. Nothing is sent.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var evidence: some View {
        PanelSection("Evidence", count: project.evidence.isEmpty ? nil : project.evidence.count) {
            if project.evidence.isEmpty { Text("No evidence is recorded for the current files.").foregroundStyle(.secondary) }
            ForEach(project.evidence) { evidence in
                EvidenceDetailRow(evidence: evidence, sourceName: sourceName(evidence.item.sourceID))
                    .accessibilityIdentifier("project-control.project-evidence.\(evidence.id.rawValue)")
            }
        }
    }

    @ViewBuilder private var recordedSessions: some View {
        if !project.sessions.isEmpty {
            PanelSection("Recorded sessions", count: project.sessions.count, footer: "Kept as evidence, without titles. The Overview tab lists the sessions themselves.") {
                ForEach(Array(project.sessions.enumerated()), id: \.element.id) { index, session in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Session \(index + 1)")
                            Text(sourceName(session.sourceID)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(TimeText.ago(session.observedAt)).font(.callout).foregroundStyle(.secondary)
                        StateBadge(text: session.lifecycle.title, color: session.lifecycle.color)
                    }.accessibilityIdentifier("project-control.project-session.\(session.id.rawValue)")
                }
            }
        }
    }

    private var folders: some View {
        PanelSection("Folders", count: workspaces.isEmpty ? nil : workspaces.count) {
            if workspaces.isEmpty { Text("No folder is recorded for this project.").foregroundStyle(.secondary) }
            ForEach(workspaces) { WorkspaceIdentityRow(workspace: $0).accessibilityIdentifier("project-control.project-workspace.\($0.id.rawValue)") }
        }
    }

    private func sourceName(_ sourceID: SourceID) -> String {
        ApplicationVisibleText.shown(project.sourceStatuses.first { $0.id == sourceID }?.name
            ?? model.sources.first { $0.id == sourceID }?.name
            ?? (sourceID == SessionRunObservation.sourceID ? "Project Control" : "Another source"))
    }
}

// MARK: - Rows

/// A state in words, with its colour as a dot beside them.
struct StateBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout).foregroundStyle(.primary).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .fixedSize()
    }
}

struct AttentionRow: View {
    let item: AttentionItem
    /// Left out on the project's own page.
    var project: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: item.priority.systemImage).foregroundStyle(item.priority.color).accessibilityLabel("Priority \(item.priority.rawValue)")
            VStack(alignment: .leading, spacing: 3) {
                Text(ApplicationVisibleText.shown(item.title)).fontWeight(.medium)
                Text(ApplicationVisibleText.shown(item.explanation)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let project { Text(ApplicationVisibleText.shown(project)) }
                    Text(TimeText.ago(item.observedAt))
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .help("Rule \(item.ruleID)")
    }
}

struct SourceRow: View {
    let source: SourceStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: source.health.systemImage).foregroundStyle(source.health.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ApplicationVisibleText.shown(source.name)).fontWeight(.medium)
                Text(ApplicationVisibleText.shown(source.detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !source.warnings.isEmpty {
                    Text("\(source.warnings.count) warning\(source.warnings.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Text(source.coverage == .complete ? source.health.title : "\(source.health.title), \(source.coverage.title.lowercased())")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct EvidenceDetailRow: View {
    let evidence: ProjectedEvidence
    let sourceName: String
    @State private var showsIdentifiers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ApplicationVisibleText.shown(evidence.item.summary)).fontWeight(.medium)
                    Text("\(evidence.item.kind.title) from \(sourceName), \(evidence.item.observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                StateBadge(text: evidence.freshness.title, color: evidence.freshness.color)
            }
            DisclosureGroup("What it is bound to", isExpanded: $showsIdentifiers) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Kind of record: \(evidence.item.trust.title.lowercased())")
                    Text("Revision: \(ApplicationVisibleText.shown(evidence.item.revision))")
                    Text("Working tree: \(ApplicationVisibleText.shown(evidence.item.dirtyFingerprint))")
                    Text("Source: \(ApplicationVisibleText.shown(evidence.item.sourceID.rawValue))")
                    if let reference = evidence.item.reference { Text("Reference: \(ApplicationVisibleText.shown(reference))") }
                }
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }.font(.callout)
        }
    }
}

struct WorkspaceIdentityRow: View {
    let workspace: PersistedWorkspaceIdentity

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SortSessionsView.shortPath(workspace.currentPath)).lineLimit(1).truncationMode(.middle).help(ApplicationVisibleText.shown(workspace.currentPath)).textSelection(.enabled)
                Text(workspace.confirmedPaths.isEmpty ? "Found by Project Control" : "Confirmed by you").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text("Seen \(TimeText.ago(workspace.lastSeenAt))").font(.callout).foregroundStyle(.secondary)
        }
    }
}
