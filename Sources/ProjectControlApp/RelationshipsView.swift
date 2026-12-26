import ProjectControlCore
import SwiftUI

/// Which folders belong to which project, and the cases only the owner can
/// decide.
struct RelationshipsView: View {
    @ObservedObject var model: PortfolioModel
    @State private var pendingIssueIDs: Set<IdentityIssueID> = []
    @State private var pendingAliasIDs: Set<IdentityAliasID> = []
    @State private var pendingIdentityConfirmation: PendingIdentityConfirmation?
    @State private var pendingAliasRevocationID: IdentityAliasID?

    private var relationshipProjectIDs: [ProjectID] {
        Set(model.workspaceIdentities.map(\.projectID))
            .union(model.projects.map(\.id))
            .sorted { projectLabel($0).localizedStandardCompare(projectLabel($1)) == .orderedAscending }
    }

    var body: some View {
        Page(maximumWidth: 880) { _ in
            FactStrip(facts: [
                .init(title: "Projects", value: model.persistedIdentityCount.formatted(), detail: "known by their Git history or folder", id: "project-control.identity.projects"),
                .init(title: "Folders", value: model.workspaceIdentities.count.formatted(), detail: "that belong to them", id: "project-control.identity.folders"),
                .init(title: "Open questions", value: model.identityIssues.count.formatted(), detail: "only you can answer", id: "project-control.identity.questions"),
            ])
            questions
            if !model.identityAliases.isEmpty { aliases }
            projects
            PanelSection("How a folder finds its project") {
                Label("The same folder, or the same Git repository, is the same project", systemImage: "checkmark.circle")
                Label("A folder's name alone proves nothing", systemImage: "folder.badge.questionmark")
                Label("A repository that only looks alike is never merged without you", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationTitle("Relationships")
        .accessibilityIdentifier("project-control.view.relationships")
        .confirmationDialog(
            "Is this the same project?",
            isPresented: Binding(
                get: { pendingIdentityConfirmation != nil },
                set: { isPresented in
                    if !isPresented { pendingIdentityConfirmation = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingIdentityConfirmation
        ) { decision in
            Button("Yes, the same project") {
                guard let issue = model.identityIssues.first(where: {
                          $0.id == decision.issueID
                      }) else {
                    pendingIdentityConfirmation = nil
                    return
                }
                pendingIdentityConfirmation = nil
                confirm(
                    issue: issue,
                    targetProjectID: decision.targetProjectID
                )
            }
            .accessibilityIdentifier(
                "project-control.identity-confirm-decision"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingIdentityConfirmation = nil
            }
            .accessibilityIdentifier(
                "project-control.identity-confirm-cancel"
            )
        } message: { decision in
            if let issue = model.identityIssues.first(where: { $0.id == decision.issueID }) {
                Text("The folder \(SortSessionsView.shortPath(issue.workspacePath)) counts as \(projectLabel(issue.provisionalProjectID)) now. It will belong to \(projectLabel(decision.targetProjectID)), with its sessions, tasks, and records. You can undo this on this page.")
            }
        }
        .confirmationDialog(
            "Undo this confirmation?",
            isPresented: Binding(
                get: { pendingAliasRevocationID != nil },
                set: { isPresented in
                    if !isPresented { pendingAliasRevocationID = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingAliasRevocationID
        ) { aliasID in
            Button("Undo", role: .destructive) {
                guard let alias = model.identityAliases.first(where: {
                          $0.id == aliasID
                      }) else {
                    pendingAliasRevocationID = nil
                    return
                }
                pendingAliasRevocationID = nil
                revoke(alias: alias)
            }
            .accessibilityIdentifier(
                "project-control.identity-revoke-confirm"
            )
            .disabled(model.isManagingPersistence)
            Button("Cancel", role: .cancel) {
                pendingAliasRevocationID = nil
            }
            .accessibilityIdentifier(
                "project-control.identity-revoke-cancel"
            )
        } message: { aliasID in
            if let alias = model.identityAliases.first(where: { $0.id == aliasID }) {
                Text("The folder \(SortSessionsView.shortPath(alias.workspacePath)) belongs to \(projectLabel(alias.toProjectID)) because you confirmed it. It will count as \(projectLabel(alias.fromProjectID)) again. The history keeps both decisions.")
            }
        }
    }

    private var questions: some View {
        PanelSection("Is this the same project?", count: model.identityIssues.isEmpty ? nil : model.identityIssues.count) {
            if model.identityIssues.isEmpty { Text("Nothing to confirm.").foregroundStyle(.secondary) }
            ForEach(model.identityIssues) { issue in
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(issue.kind.title).fontWeight(.medium).accessibilityIdentifier("project-control.identity-issue.\(issue.id.rawValue)")
                        Text(SortSessionsView.shortPath(issue.workspacePath)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Text("\(ApplicationVisibleText.shown(issue.basis)) Seen \(TimeText.ago(issue.observedAt)).").font(.callout).foregroundStyle(.secondary)
                    }
                    if issue.candidateProjectIDs.isEmpty {
                        Label { Text("There is no project this could safely be joined with.") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou) }.font(.callout)
                    }
                    HStack(spacing: 10) {
                        ForEach(issue.candidateProjectIDs, id: \.self) { candidateID in
                            Button("Yes, it is \(projectLabel(candidateID))") {
                                pendingIdentityConfirmation = PendingIdentityConfirmation(issueID: issue.id, targetProjectID: candidateID)
                            }
                            .help("Project ID \(candidateID.rawValue)")
                            .disabled(pendingIssueIDs.contains(issue.id) || model.isManagingPersistence)
                            .accessibilityIdentifier("project-control.identity-confirm.\(issue.id.rawValue).\(candidateID.rawValue)")
                        }
                        if pendingIssueIDs.contains(issue.id) { ProgressView().controlSize(.small) }
                    }
                }
            }
        }
    }

    private var aliases: some View {
        PanelSection("Confirmed by you", count: model.identityAliases.count) {
            ForEach(model.identityAliases.sorted { $0.confirmedAt > $1.confirmedAt }) { alias in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(AgentSessionRecord.folderName(alias.workspacePath)).fontWeight(.medium).help(ApplicationVisibleText.shown(alias.workspacePath))
                            .accessibilityIdentifier("project-control.identity-alias.\(alias.id.rawValue)")
                        Text("Belongs to \(projectLabel(alias.toProjectID)). Before, it was \(projectLabel(alias.fromProjectID)).").foregroundStyle(.secondary)
                        Text("Confirmed \(alias.confirmedAt.formatted(date: .abbreviated, time: .shortened))").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let revokedAt = alias.revokedAt {
                        Text("Undone \(revokedAt.formatted(date: .abbreviated, time: .shortened))").font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("project-control.identity-alias-revoked.\(alias.id.rawValue)")
                    } else {
                        Button("Undo…", role: .destructive) { pendingAliasRevocationID = alias.id }
                            .disabled(pendingAliasIDs.contains(alias.id) || model.isManagingPersistence)
                            .accessibilityLabel("Undo the confirmation for \(AgentSessionRecord.folderName(alias.workspacePath))")
                            .accessibilityIdentifier("project-control.identity-revoke.\(alias.id.rawValue)")
                    }
                }
            }
        }
    }

    private var projects: some View {
        PanelSection("Projects and their folders", count: relationshipProjectIDs.isEmpty ? nil : relationshipProjectIDs.count) {
            if relationshipProjectIDs.isEmpty { Text("No project has been found yet.").foregroundStyle(.secondary) }
            ForEach(relationshipProjectIDs, id: \.self) { projectID in
                let project = model.projects.first { $0.id == projectID }
                let folders = model.workspaceIdentities.filter { $0.projectID == projectID }.sorted { $0.currentPath < $1.currentPath }
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(project?.relationships ?? []) { relationship in
                            Label("\(relationship.kind.title) \(projectLabel(relationship.targetProjectID)) (\(relationship.trust.title.lowercased()))", systemImage: "link")
                                .accessibilityIdentifier("project-control.relationship-link.\(projectID.rawValue).\(relationship.id)")
                        }
                        if folders.isEmpty { Text("No folder is recorded.").foregroundStyle(.secondary) }
                        ForEach(folders) { WorkspaceIdentityRow(workspace: $0).accessibilityIdentifier("project-control.relationship-workspace.\($0.id.rawValue)") }
                        ForEach(Array((project?.sessions ?? []).enumerated()), id: \.element.id) { index, session in
                            HStack {
                                Text("Session \(index + 1) from \(sourceName(session.sourceID, projectID: projectID))")
                                Spacer()
                                StateBadge(text: session.lifecycle.title, color: session.lifecycle.color)
                            }.accessibilityIdentifier("project-control.relationship-session.\(session.id.rawValue)")
                        }
                        Button("Open the project") { model.show(projectID) }.buttonStyle(.link)
                            .accessibilityIdentifier("project-control.relationship-open-project.\(projectID.rawValue)")
                    }.padding(.top, 8).padding(.leading, 35)
                } label: {
                    HStack(spacing: 11) {
                        Beacon(name: projectLabel(projectID), seed: projectID.rawValue, size: 24)
                        Text(projectLabel(projectID)).fontWeight(.medium)
                        Spacer()
                        Text(Self.summary(folders: folders.count, sessions: project?.sessions.count ?? 0)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("project-control.relationship-project.\(projectID.rawValue)")
            }
        }
    }

    static func summary(folders: Int, sessions: Int) -> String {
        "\(folders) folder\(folders == 1 ? "" : "s")" + (sessions == 0 ? "" : ", \(sessions) recorded session\(sessions == 1 ? "" : "s")")
    }

    private func projectLabel(_ projectID: ProjectID) -> String {
        if model.projects.contains(where: { $0.id == projectID }) { return model.projectName(projectID) }
        return "Project \(projectID.rawValue.prefix(8))"
    }

    private func sourceName(
        _ sourceID: SourceID,
        projectID: ProjectID
    ) -> String {
        ApplicationVisibleText.shown(model.projects.first(where: { $0.id == projectID })?
            .sourceStatuses.first(where: { $0.id == sourceID })?.name
            ?? (sourceID == SessionRunObservation.sourceID ? "Project Control" : nil)
            ?? sourceID.rawValue)
    }

    private func confirm(issue: IdentityIssue, targetProjectID: ProjectID) {
        pendingIssueIDs.insert(issue.id)
        Task { @MainActor in
            await model.confirmIdentity(
                issueID: issue.id,
                targetProjectID: targetProjectID
            )
            pendingIssueIDs.remove(issue.id)
        }
    }

    private func revoke(alias: ProjectCanonicalAlias) {
        pendingAliasIDs.insert(alias.id)
        Task { @MainActor in
            await model.revokeIdentityAlias(alias.id)
            pendingAliasIDs.remove(alias.id)
        }
    }
}

private struct PendingIdentityConfirmation: Equatable {
    let issueID: IdentityIssueID
    let targetProjectID: ProjectID
}
