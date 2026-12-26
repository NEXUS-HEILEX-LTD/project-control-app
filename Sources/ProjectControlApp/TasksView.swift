import ProjectControlCore
import SwiftUI

/// Every task, by project or on a board. A task starts in either tool.
struct WorkView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var sessions: SessionCenter
    @AppStorage("tasksAsBoard") private var isBoard = false
    @State private var projectID: ProjectID?
    @State private var search = ""
    @FocusState private var isSearching: Bool
    @State private var showsFinished = false
    @State private var editor: PlanningTask?
    @State private var planProject: ProjectID?
    @State private var pendingDeletion: PlanningTask?

    init(model: PortfolioModel) { self.model = model; workspace = model.workspace; sessions = model.sessions }

    private var tasks: [PlanningTask] {
        workspace.planning.tasks.filter { task in
            (projectID == nil || workspace.canonicalProjectID(task.projectID) == projectID)
                && (isBoard || showsFinished || !task.status.isFinished)
                && (search.isEmpty || (task.title + " " + task.details + " " + workspace.title(for: task.projectID)).localizedCaseInsensitiveContains(search))
        }.sorted(by: TaskOrder.isBefore)
    }

    /// Projects in the order of their most urgent task.
    private var groups: [(project: ProjectID, tasks: [PlanningTask])] {
        let shown = tasks, byProject = Dictionary(grouping: shown) { workspace.canonicalProjectID($0.projectID) }
        var order: [ProjectID] = []
        for task in shown { let id = workspace.canonicalProjectID(task.projectID); if !order.contains(id) { order.append(id) } }
        return order.map { ($0, byProject[$0] ?? []) }
    }

    private var subtitle: String {
        let open = workspace.planning.tasks.filter { !$0.status.isFinished }
        guard !open.isEmpty else { return "" }
        let blocked = open.count { !workspace.planning.blockingReasons(for: $0).isEmpty }
        let late = open.count { task in task.dueAt.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false }
        return ["\(open.count) open", blocked == 0 ? nil : "\(blocked) blocked", late == 0 ? nil : "\(late) late"].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        Page(maximumWidth: isBoard ? 1_500 : 860) { width in
            WorkspaceBanner(workspace: workspace, showsEngineState: false)
            SessionNotice(sessions: sessions)
            if workspace.projects.isEmpty {
                empty("Add a project first", "Tasks belong to projects. Choose the folders your projects live in on the Home page.")
            } else if workspace.planning.tasks.isEmpty {
                empty("No tasks yet", "Write down what comes next. A task then starts in Claude Code or Codex with one click.")
            } else if tasks.isEmpty {
                empty("No matching tasks", "Change the search or the filter.")
            } else if isBoard { board(width) } else { list }
            if !isBoard, !workspace.projects.isEmpty, search.isEmpty { ScheduleSection(model: model, project: projectID) }
        }
        .searchable(text: $search, prompt: "Search tasks").searchFocused($isSearching)
        .onChange(of: model.searchCount) { isSearching = true }
        .navigationTitle("Tasks").navigationSubtitle(subtitle)
        .toolbar { tools }
        .accessibilityIdentifier("project-control.view.work")
        .confirmationDialog("Delete this task?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { task in
            Button("Delete “\(ApplicationVisibleText.shown(task.title))”", role: .destructive) {
                pendingDeletion = nil; workspace.change([.deleteTask(task.id)])
            }.accessibilityIdentifier("project-control.work.delete-task-confirm")
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { task in
            Text("It is removed from \(workspace.title(for: task.projectID)). That works only while no subtask or other task refers to it. The history keeps the change.")
        }
        .sheet(item: $editor) { TaskEditor(model: model, task: $0) }
        .sheet(item: $planProject) { ProjectPlanEditor(workspace: workspace, initialProjectID: $0) }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: $isBoard) {
                Label("By project", systemImage: "list.bullet").tag(false)
                Label("Board", systemImage: "rectangle.split.3x1").tag(true)
            }.pickerStyle(.segmented).help("By project, or as a board")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Project", selection: $projectID) {
                    Text("All projects").tag(Optional<ProjectID>.none)
                    ForEach(workspace.projects) { Text(workspace.title(for: $0.id)).tag(Optional($0.id)) }
                }
                if !isBoard { Toggle("Show finished tasks", isOn: $showsFinished) }
            } label: {
                Label("Filter", systemImage: projectID == nil && !showsFinished ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            }.menuIndicator(.hidden)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("New task", systemImage: "plus") { newTask(in: projectID) }
                .disabled(workspace.projects.isEmpty || !workspace.isReady).keyboardShortcut("n", modifiers: [.command, .shift])
                .accessibilityIdentifier("project-control.work.new-task")
        }
    }

    private func newTask(in project: ProjectID?, status: PlanningTaskStatus = .todo) {
        guard let id = project ?? sessions.today.projects.first?.id ?? workspace.projects.first?.id else { return }
        editor = PlanningTask(projectID: id, title: "", status: status)
    }

    private func empty(_ title: String, _ detail: String) -> some View {
        ContentUnavailableView(title, systemImage: "checklist", description: Text(detail)).frame(maxWidth: .infinity, minHeight: 360)
    }

    // MARK: By project

    private var list: some View {
        ForEach(groups, id: \.project) { group in
            let item = sessions.today.projects.first { $0.id == group.project }
            let goal = workspace.planning.plans.first { workspace.canonicalProjectID($0.id) == group.project }?.goal ?? ""
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    Button { model.show(group.project) } label: {
                        HStack(spacing: 11) {
                            if let item { Beacon(item, size: 30, surface: Palette.canvas) }
                            else { Beacon(name: workspace.title(for: group.project), seed: group.project.rawValue, size: 30, surface: Palette.canvas) }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(workspace.title(for: group.project)).font(.title3.weight(.semibold)).lineLimit(1)
                                if !goal.isEmpty { Text(ApplicationVisibleText.shown(goal)).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Opens the project")
                    Spacer()
                    Button("Plan") { planProject = group.project }.buttonStyle(.link).help("The goal, target date, and milestones")
                    Button { newTask(in: group.project) } label: { Image(systemName: "plus") }.buttonStyle(.borderless)
                        .help("New task").accessibilityLabel("New task in \(workspace.title(for: group.project))")
                }.padding(.horizontal, 2)
                VStack(spacing: 2) {
                    ForEach(group.tasks) { task in row(task) }
                }.padding(6).panel()
            }
        }
    }

    private func row(_ task: PlanningTask) -> some View {
        TaskLine(task: task, model: model, sessions: sessions, showsProject: false,
            addSubtask: { editor = PlanningTask(projectID: task.projectID, title: "", parentTaskID: task.id) }, delete: { pendingDeletion = task })
            .padding(.leading, task.parentTaskID == nil ? 0 : 26)
    }

    // MARK: Board

    private static let columns: [PlanningTaskStatus] = [.backlog, .todo, .inProgress, .review, .done]

    private func board(_ width: CGFloat) -> some View {
        let spacing: CGFloat = 12
        let column = max(180, (width - spacing * CGFloat(Self.columns.count - 1)) / CGFloat(Self.columns.count))
        return ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: spacing) {
                ForEach(Self.columns, id: \.self) { status in
                    BoardColumn(status: status, tasks: tasks.filter { $0.status == status }, workspace: workspace,
                        add: { newTask(in: projectID, status: status) }, open: { editor = $0 }, delete: { pendingDeletion = $0 })
                        .frame(width: column)
                }
            }
        }
        .scrollIndicators(.never).scrollClipDisabled()
    }
}

/// One state of the board. A card moves here by dropping it.
private struct BoardColumn: View {
    let status: PlanningTaskStatus
    let tasks: [PlanningTask]
    let workspace: WorkspaceModel
    let add: () -> Void
    let open: (PlanningTask) -> Void
    let delete: (PlanningTask) -> Void
    @State private var isTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(status.displayName).fontWeight(.semibold)
                Text(tasks.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(action: add) { Image(systemName: "plus") }.buttonStyle(.borderless).help("New task here")
                    .accessibilityLabel("New task in \(status.displayName)")
            }.padding(.horizontal, 6)
            ForEach(tasks) { task in card(task) }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 600, alignment: .topLeading)
        .background(isTarget ? Palette.live.opacity(0.12) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .dropDestination(for: String.self) { ids, _ in
            let moved = workspace.planning.tasks.filter { ids.contains($0.id) && $0.status != status }
            guard !moved.isEmpty else { return false }
            workspace.change(moved.map { var changed = $0; changed.status = status; return .upsertTask(changed) })
            return true
        } isTargeted: { isTarget = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(status.displayName)
    }

    private func card(_ task: PlanningTask) -> some View {
        let blockers = workspace.planning.blockingReasons(for: task)
        return VStack(alignment: .leading, spacing: 8) {
            Text(ApplicationVisibleText.shown(task.title)).fontWeight(.medium).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Beacon(name: workspace.title(for: task.projectID), seed: workspace.canonicalProjectID(task.projectID).rawValue, size: 18)
                Text(workspace.title(for: task.projectID)).lineLimit(1)
                Spacer(minLength: 0)
                if task.priority.rank < PlanningPriority.normal.rank { TaskPriorityMark(priority: task.priority, showsName: false) }
            }.font(.caption).foregroundStyle(.secondary)
            if !task.status.isFinished, task.dueAt != nil || !blockers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if let due = task.dueAt {
                        let isLate = due < Calendar.current.startOfDay(for: Date())
                        HStack(spacing: 4) {
                            Image(systemName: isLate ? "clock.badge.exclamationmark" : "calendar").foregroundStyle(isLate ? AnyShapeStyle(Palette.failed) : AnyShapeStyle(.secondary))
                            Text(TimeText.due(due).capitalizedFirst)
                        }
                    }
                    if let blocker = blockers.first {
                        HStack(spacing: 4) { Image(systemName: "hand.raised.fill").foregroundStyle(Palette.needsYou); Text(ApplicationVisibleText.shown(blocker)).lineLimit(2) }
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .panel(padding: 11, radius: 10)
        .contentShape(Rectangle())
        .onTapGesture { open(task) }
        .draggable(task.id)
        .contextMenu {
            Button("Edit…") { open(task) }
            Menu("Move to") { TaskStatusMenu.choices(task, workspace) }
            Divider()
            Button("Delete…", role: .destructive) { delete(task) }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { open(task) }
    }
}

extension String {
    /// "due Monday" at the start of a line.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
