import ProjectControlCore
import SwiftUI

/// The frame of every sheet: what it is about, its content, and its buttons at
/// the trailing edge, the one that finishes it last.
struct SheetFrame<Content: View, Actions: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 10)
            content.scrollContentBackground(.hidden).frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) { actions }.padding(.horizontal, 20).padding(.vertical, 14)
        }
    }
}

/// Problems of the workspace that the owner can do something about.
struct WorkspaceBanner: View {
    @ObservedObject var workspace: WorkspaceModel
    /// Plans and tasks work without the two tools, so their pages leave this out.
    var showsEngineState = true
    var openSettings: (() -> Void)?

    var body: some View {
        if showsEngineState, !workspace.engineAccessEnabled {
            Notice(text: "The Manager runs with Codex or Claude Code. Allow Project Control to work with them in Settings.", kind: .information) {
                if let openSettings { Button("Open Settings", action: openSettings) }
            }.accessibilityIdentifier("project-control.workspace.engines-off")
        }
        if let error = workspace.error {
            Notice(text: error) { Button("Dismiss") { workspace.error = nil } }
                .accessibilityIdentifier("project-control.workspace.error")
        }
    }
}

struct TaskEditor: View {
    let model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var sessions: SessionCenter
    @Environment(\.dismiss) private var dismiss
    @State var task: PlanningTask
    @State private var hasDue = false
    @State private var due = Date()
    @State private var estimates = ""
    @State private var criteria = ""
    @State private var blockers = ""
    @State private var showsMore = false

    init(model: PortfolioModel, task: PlanningTask) {
        self.model = model; workspace = model.workspace; sessions = model.sessions; _task = State(initialValue: task)
    }

    private var isNew: Bool { !workspace.planning.tasks.contains { $0.id == task.id } }
    private var siblings: [PlanningTask] { workspace.planning.tasks.filter { $0.projectID == task.projectID && $0.id != task.id } }
    /// The sessions that were started for it.
    private var linked: [AgentSessionRecord] {
        let ids = Set(workspace.state.command.tasks.filter { $0.value == task.id }.keys)
        guard !ids.isEmpty else { return [] }
        return (sessions.today.projects.flatMap(\.sessions) + sessions.today.unplaced).filter { ids.contains($0.id) }
    }

    var body: some View {
        SheetFrame(title: isNew ? "New task" : "Edit task", subtitle: isNew ? "Start it in Claude Code or Codex with one click." : workspace.title(for: task.projectID)) {
            Form {
                if workspace.error != nil { Section { WorkspaceBanner(workspace: workspace, showsEngineState: false) } }
                Section {
                    TextField("Title", text: $task.title, prompt: Text("What should happen?"), axis: .vertical).font(.title3.weight(.medium)).lineLimit(1...3)
                    TextField("Details", text: $task.details, prompt: Text("Details the tool needs to know"), axis: .vertical).lineLimit(3...8)
                }.labelsHidden()
                Section("Done when") {
                    TextField("Done when", text: $criteria, prompt: Text("One condition per line"), axis: .vertical).lineLimit(2...8).labelsHidden()
                }
                Section {
                    Picker("Project", selection: $task.projectID) {
                        ForEach(workspace.projects) { Text(workspace.title(for: $0.id)).tag($0.id) }
                    }.disabled(!isNew)
                    Picker("Status", selection: $task.status) { ForEach(PlanningTaskStatus.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                    Picker("Priority", selection: $task.priority) { ForEach(PlanningPriority.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue { DatePicker("Due", selection: $due, displayedComponents: .date) }
                }
                Section("More", isExpanded: $showsMore) {
                    TextField("Blockers", text: $blockers, prompt: Text("One per line"), axis: .vertical).lineLimit(1...5)
                    TextField("Estimated hours", text: $estimates)
                    Picker("Part of", selection: $task.parentTaskID) {
                        Text("None").tag(Optional<String>.none)
                        ForEach(siblings) { Text($0.title).tag(Optional($0.id)) }
                    }
                    Picker("Milestone", selection: $task.milestoneID) {
                        Text("None").tag(Optional<String>.none)
                        ForEach(workspace.planning.milestones.filter { $0.projectID == task.projectID }) { Text($0.title).tag(Optional($0.id)) }
                    }
                    ForEach(siblings) { dependency in
                        Toggle("Waits for “\(dependency.title)”", isOn: Binding(get: { task.dependencyTaskIDs.contains(dependency.id) }, set: { selected in
                            task.dependencyTaskIDs.removeAll { $0 == dependency.id }
                            if selected { task.dependencyTaskIDs.append(dependency.id) }
                        }))
                    }
                }
                if !linked.isEmpty { work }
            }
            .formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { save() }.buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction).disabled(task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("project-control.work.save-task")
        }
        .frame(width: 560, height: 640)
        .onAppear {
            hasDue = task.dueAt != nil; due = task.dueAt ?? Date(); estimates = task.estimateHours.map { String($0) } ?? ""
            criteria = task.acceptanceCriteria.joined(separator: "\n"); blockers = task.blockers.joined(separator: "\n")
            showsMore = !task.blockers.isEmpty || task.parentTaskID != nil || task.milestoneID != nil || !task.dependencyTaskIDs.isEmpty || task.estimateHours != nil
        }
    }

    private var work: some View {
        Section("Sessions") {
            ForEach(linked) { session in
                HStack(spacing: 9) {
                    SessionSign(activity: session.activity).frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Button(session.title) { dismiss(); sessions.open(session) }.buttonStyle(.link).lineLimit(1)
                        HStack(spacing: 8) {
                            ToolTag(provider: session.provider)
                            Text(SessionText.status(session))
                            if let usage = workspace.usageSnapshot?.entities.first(where: { $0.provider == session.provider.rawValue && [$0.sessionID, $0.threadID].contains(session.nativeID) }) {
                                Text("\(TokenText.short(usage.counters.totalTokens)) tokens")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func save() {
        if !estimates.isEmpty && (Double(estimates) == nil || Double(estimates)! < 0) { workspace.error = "Enter the hours as a number, such as 1.5."; return }
        task.dueAt = hasDue ? due : nil; task.estimateHours = Double(estimates)
        task.acceptanceCriteria = lines(criteria); task.blockers = lines(blockers)
        workspace.error = nil; workspace.change([.upsertTask(task)])
        if workspace.error == nil { dismiss() }
    }
    private func lines(_ text: String) -> [String] { text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
}

struct ProjectPlanEditor: View {
    @ObservedObject var workspace: WorkspaceModel
    let initialProjectID: ProjectID?
    @Environment(\.dismiss) private var dismiss
    @State private var projectID = ProjectID("")
    @State private var goal = ""
    @State private var priority = PlanningPriority.normal
    @State private var hasDue = false
    @State private var due = Date()
    @State private var milestoneTitle = ""
    @State private var milestoneDue = Date()
    @State private var milestoneEditor: PlanningMilestone?
    @State private var pendingMilestoneDeletion: PlanningMilestone?

    var body: some View {
        SheetFrame(title: "Project plan", subtitle: "What this project is for, and the dates that matter.") {
            Form {
                if workspace.error != nil { Section { WorkspaceBanner(workspace: workspace, showsEngineState: false) } }
                Section {
                    Picker("Project", selection: $projectID) { ForEach(workspace.projects) { Text(workspace.title(for: $0.id)).tag($0.id) } }
                    TextField("Goal", text: $goal, prompt: Text("One sentence"), axis: .vertical).lineLimit(2...6)
                    Picker("Priority", selection: $priority) { ForEach(PlanningPriority.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                    Toggle("Target date", isOn: $hasDue)
                    if hasDue { DatePicker("Target", selection: $due, displayedComponents: .date) }
                }
                Section("Milestones") {
                    ForEach(workspace.planning.milestones.filter { $0.projectID == projectID }) { milestone in
                        HStack {
                            Toggle(ApplicationVisibleText.shown(milestone.title), isOn: Binding(get: { milestone.completed }, set: { done in
                                var changed = milestone; changed.completed = done; workspace.change([.upsertMilestone(changed)])
                            })).toggleStyle(.checkbox)
                            Spacer()
                            Text(milestone.dueAt?.formatted(date: .abbreviated, time: .omitted) ?? "No date").foregroundStyle(.secondary)
                            Button("Edit…") { milestoneEditor = milestone }
                            Button("Delete…", role: .destructive) { pendingMilestoneDeletion = milestone }
                        }
                    }
                    HStack {
                        TextField("New milestone", text: $milestoneTitle, prompt: Text("Name"))
                        DatePicker("Target", selection: $milestoneDue, displayedComponents: .date).labelsHidden()
                        Button("Add") {
                            workspace.change([.upsertMilestone(PlanningMilestone(projectID: projectID, title: milestoneTitle, dueAt: milestoneDue))])
                            if workspace.error == nil { milestoneTitle = "" }
                        }.disabled(milestoneTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") {
                workspace.error = nil
                workspace.change([.upsertPlan(ProjectPlan(id: projectID, goal: goal, priority: priority, dueAt: hasDue ? due : nil))])
                if workspace.error == nil { dismiss() }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(width: 580, height: 560)
        .onAppear { projectID = initialProjectID ?? workspace.projects.first?.id ?? ProjectID(""); load() }
        .confirmationDialog("Delete this milestone?", isPresented: Binding(
            get: { pendingMilestoneDeletion != nil }, set: { if !$0 { pendingMilestoneDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingMilestoneDeletion) { milestone in
            Button("Delete “\(ApplicationVisibleText.shown(milestone.title))”", role: .destructive) {
                pendingMilestoneDeletion = nil; workspace.change([.deleteMilestone(milestone.id)])
            }.accessibilityIdentifier("project-control.work.delete-milestone-confirm")
            Button("Cancel", role: .cancel) { pendingMilestoneDeletion = nil }
        } message: { milestone in
            Text("It is removed from this project's plan. That works only while no task is assigned to it. The history keeps the change.")
        }
        .onChange(of: projectID) { load() }
        .sheet(item: $milestoneEditor) { milestone in MilestoneEditor(workspace: workspace, milestone: milestone) }
    }

    private func load() {
        let plan = workspace.planning.plans.first { $0.id == projectID }
        goal = plan?.goal ?? ""; priority = plan?.priority ?? .normal; hasDue = plan?.dueAt != nil; due = plan?.dueAt ?? Date()
    }
}

private struct MilestoneEditor: View {
    @ObservedObject var workspace: WorkspaceModel
    @State var milestone: PlanningMilestone
    @State private var hasDue = false
    @State private var due = Date()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: "Edit milestone") {
            Form {
                if workspace.error != nil { WorkspaceBanner(workspace: workspace, showsEngineState: false) }
                TextField("Title", text: $milestone.title)
                TextField("Details", text: $milestone.details, axis: .vertical).lineLimit(3...8)
                Toggle("Due date", isOn: $hasDue)
                if hasDue { DatePicker("Due", selection: $due, displayedComponents: .date) }
                Toggle("Completed", isOn: $milestone.completed)
            }.formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") {
                milestone.dueAt = hasDue ? due : nil; workspace.error = nil
                workspace.change([.upsertMilestone(milestone)])
                if workspace.error == nil { dismiss() }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(milestone.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(width: 520, height: 400).onAppear { hasDue = milestone.dueAt != nil; due = milestone.dueAt ?? Date() }
    }
}
