import ProjectControlCore
import SwiftUI

/// Which owner decision a sheet records.
enum OwnerDecisionKind: String, Identifiable {
    case gate
    case blocker
    case relationship

    var id: String { rawValue }
}

/// Owner gate, blocker, and relationship decisions for one project
/// (DESIGN §2 Yellow, §5). Every decision shows its exact target and effect
/// and is appended as a manual observation.
struct OwnerDecisionSections: View {
    @ObservedObject var model: PortfolioModel
    let project: ProjectSnapshot
    @State private var presentedKind: OwnerDecisionKind?
    @State private var pendingRemoval: ProjectRelationship?

    private var canRecord: Bool {
        model.isPersistenceReady && !model.isManagingPersistence
    }

    private var incoming: [(ProjectSnapshot, ProjectRelationship)] {
        model.projects
            .filter { $0.id != project.id }
            .flatMap { other in
                other.relationships
                    .filter { $0.targetProjectID == project.id }
                    .map { (other, $0) }
            }
    }

    var body: some View {
        PanelSection("Your decisions", footer: "A claim from a tool cannot override your no-go or your blocker. Earlier decisions stay in the history.") {
            HStack(spacing: 10) {
                Button("Decide the release gate…") { presentedKind = .gate }
                    .accessibilityIdentifier("project-control.owner-decision.gate")
                Button("Name a blocker…") { presentedKind = .blocker }
                    .accessibilityIdentifier("project-control.owner-decision.blocker")
            }
            .disabled(!canRecord)
        }

        PanelSection("Related projects") {
            if project.relationships.isEmpty && incoming.isEmpty {
                Text("No other project is linked to this one.")
                    .foregroundStyle(.secondary)
            }
            ForEach(project.relationships) { relationship in
                HStack {
                    Label(
                        "\(relationship.kind.title) \(model.projectName(relationship.targetProjectID))",
                        systemImage: "link"
                    )
                    Spacer()
                    Text(relationship.trust.title)
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Remove…") { pendingRemoval = relationship }
                        .disabled(!canRecord)
                        .accessibilityIdentifier(
                            "project-control.relationship-remove.\(relationship.id)"
                        )
                }
                .accessibilityIdentifier("project-control.relationship.\(relationship.id)")
            }
            ForEach(incoming, id: \.1.id) { other, relationship in
                Label(
                    "\(model.projectName(other.id)) \(relationship.kind.phrase) this project",
                    systemImage: "arrow.turn.down.right"
                )
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(
                    "project-control.relationship-incoming.\(other.id.rawValue).\(relationship.kind.rawValue)"
                )
            }
            Button("Link another project…") { presentedKind = .relationship }
                .disabled(!canRecord || model.projects.count < 2)
                .accessibilityIdentifier("project-control.relationship-add")
        }
        .sheet(item: $presentedKind) { kind in
            OwnerDecisionSheet(model: model, project: project, kind: kind) {
                presentedKind = nil
            }
        }
        .confirmationDialog(
            "Remove this relationship?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { relationship in
            Button("Remove", role: .destructive) {
                pendingRemoval = nil
                let decision = OwnerDecision.relationship(
                    ProjectRelationshipAssertion(
                        kind: relationship.kind,
                        targetProjectID: relationship.targetProjectID,
                        holds: false
                    )
                )
                Task { await model.recordOwnerDecision(decision, for: project.id) }
            }
            .accessibilityIdentifier("project-control.relationship-remove-confirm")
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
                .accessibilityIdentifier("project-control.relationship-remove-cancel")
        } message: { relationship in
            Text("\(model.projectName(project.id)) will no longer \(relationship.kind.infinitive) \(model.projectName(relationship.targetProjectID)). The earlier decision stays in the history.")
        }
    }
}

private struct OwnerDecisionSheet: View {
    @ObservedObject var model: PortfolioModel
    let project: ProjectSnapshot
    let kind: OwnerDecisionKind
    let dismiss: () -> Void

    @State private var gateDecision: OwnerGateDecision?
    @State private var blocker: BlockerKind?
    @State private var relationshipKind: ProjectRelationshipKind = .dependsOn
    @State private var targetProjectID: ProjectID?

    private static let blockerChoices: [BlockerKind] =
        [.none, .owner, .technical, .external, .security, .release]

    private var otherProjects: [ProjectSnapshot] {
        model.projects
            .filter { $0.id != project.id }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var title: String {
        switch kind {
        case .gate: "Decide the release gate"
        case .blocker: "Name a blocker"
        case .relationship: "Link another project"
        }
    }

    private var decision: OwnerDecision? {
        switch kind {
        case .gate:
            gateDecision.map(OwnerDecision.gate)
        case .blocker:
            blocker.map(OwnerDecision.blocker)
        case .relationship:
            targetProjectID.map {
                .relationship(
                    ProjectRelationshipAssertion(
                        kind: relationshipKind,
                        targetProjectID: $0,
                        holds: true
                    )
                )
            }
        }
    }

    private var effect: String? {
        switch kind {
        case .gate:
            return gateDecision?.effect
        case .blocker:
            guard let blocker else { return nil }
            let sticky: Set<BlockerKind> = [.owner, .security, .external, .release]
            return "The blocker becomes \(blocker.title)."
                + (sticky.contains(blocker)
                    ? " Provider claims cannot replace it until you record a newer decision."
                    : " A later provider claim can replace it.")
        case .relationship:
            guard let targetProjectID else { return nil }
            return "\(model.projectName(project.id)) \(relationshipKind.phrase) \(model.projectName(targetProjectID)). Automatic proposals cannot override your decision."
        }
    }

    var body: some View {
        SheetFrame(title: title, subtitle: "For \(model.projectName(project.id)). It is added to the history, and a newer decision replaces it.") {
            Form {
                switch kind {
                case .gate:
                    LabeledContent("Now", value: project.gateStatus.title)
                    Picker("Your decision", selection: $gateDecision) {
                        Text("Choose…").tag(OwnerGateDecision?.none)
                        ForEach(OwnerGateDecision.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("project-control.owner-decision-picker")
                case .blocker:
                    LabeledContent("Now", value: project.blocker.title)
                    Picker("Blocked by", selection: $blocker) {
                        Text("Choose…").tag(BlockerKind?.none)
                        ForEach(Self.blockerChoices, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("project-control.owner-decision-picker")
                case .relationship:
                    Picker("This project", selection: $relationshipKind) {
                        ForEach(ProjectRelationshipKind.allCases, id: \.self) { Text($0.phrase).tag($0) }
                    }
                    .accessibilityIdentifier("project-control.owner-decision-picker")
                    Picker("Other project", selection: $targetProjectID) {
                        Text("Choose…").tag(ProjectID?.none)
                        ForEach(otherProjects) { Text(model.projectName($0.id)).tag(Optional($0.id)) }
                    }
                    .accessibilityIdentifier("project-control.owner-decision-target")
                }
                Section("What changes") {
                    Text(effect ?? "Choose first, then this says exactly what changes.")
                        .foregroundStyle(effect == nil ? .secondary : .primary)
                        .accessibilityIdentifier("project-control.owner-decision-effect")
                }
            }.formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("project-control.owner-decision-cancel")
            Button("Record decision") {
                guard let decision else { return }
                dismiss()
                Task { await model.recordOwnerDecision(decision, for: project.id) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(decision == nil || model.isManagingPersistence || !model.isPersistenceReady)
            .accessibilityIdentifier("project-control.owner-decision-confirm")
        }
        .frame(width: 520, height: 400)
        .accessibilityIdentifier("project-control.owner-decision-sheet")
    }
}
