import AppKit
import Charts
import ProjectControlCore
import SwiftUI

/// Every project, most recently active first.
struct ProjectsView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter

    @FocusState private var isSearching: Bool

    init(model: PortfolioModel) { self.model = model; sessions = model.sessions }

    private var rows: [ProjectToday] { ProjectSearch.matches(model.searchText, in: sessions.today.projects, name: model.projectName) }

    var body: some View {
        if let project = model.openProjectID { ProjectDetailView(model: model, projectID: project).id(project) } else { table }
    }

    private var table: some View {
        Page { width in
            if rows.isEmpty {
                ContentUnavailableView(
                    sessions.today.projects.isEmpty ? "No projects yet" : "No matching projects",
                    systemImage: "square.grid.2x2",
                    description: Text(sessions.today.projects.isEmpty
                        ? "Add the folders your projects live in with the + button."
                        : "The search looks at project names, branches, session titles, and open tasks.")
                ).frame(maxWidth: .infinity, minHeight: 360)
            } else { ProjectTable(items: rows, model: model, days: ProjectTable.days(in: width)) }
        }
        .searchable(text: $model.searchText, prompt: "Search projects, sessions, and tasks").searchFocused($isSearching)
        .onChange(of: model.searchCount) { isSearching = true }
        .navigationTitle("Projects")
        .navigationSubtitle(sessions.today.projects.isEmpty ? "" : sessions.today.projects.count.of("project"))
        .toolbar { PageTools(model: model) { EmptyView() } }
        .accessibilityIdentifier("project-control.view.projects")
    }
}

enum ProjectSearch {
    /// Every word must appear in the project's name as the pages show it, or
    /// in its branch, session titles, or open tasks.
    static func matches(_ text: String, in projects: [ProjectToday], name: (ProjectID) -> String) -> [ProjectToday] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return projects }
        return projects.filter { item in
            let text = ([name(item.id)] + item.repositories.compactMap(\.branch)
                + item.sessions.map(\.title) + item.openTasks.map(\.title)).joined(separator: "\n").lowercased()
            return words.allSatisfy(text.contains)
        }
    }
}

/// What goes on in one project: its sessions from both tools, its files, its
/// tasks, and its tokens.
struct ProjectPage: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel
    let project: ProjectSnapshot
    @State private var tool: AgentProvider?
    @State private var editor: PlanningTask?

    init(model: PortfolioModel, project: ProjectSnapshot) {
        self.model = model; self.project = project
        sessions = model.sessions; workspace = model.workspace
    }

    private var item: ProjectToday? { sessions.today.projects.first { $0.id == project.id } }
    private var folders: [String] { workspace.paths(for: project.id) }
    private var goal: String? {
        workspace.planning.plans.first { workspace.canonicalProjectID($0.id) == project.id }.map(\.goal).flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let orders = model.fleet.orders(about: project.id)
            Page(news: orders.first?.id) { width in
                if let goal { Text(ApplicationVisibleText.shown(goal)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).help("The goal of this project") }
                PauseNotice(model: model, project: project.id)
                SessionNotice(sessions: sessions)
                if let failure = item?.repositories.first?.failure { Notice("This repository could not be read: " + RepositoryText.reason(failure)) }
                ForEach(orders) { OrderCard(order: $0, model: model, hasKey: $0.id == orders.first?.id) }
                requests
                ForEach(model.fleet.shown(about: project.id)) { MissionPanel(mission: $0, model: model) }
                SuggestedSteps(project: project.id, model: model)
                facts
                if width >= Metrics.sideColumnFrom {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { sessionSection; activity; commits }
                        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { tasks; checkouts }.frame(width: Metrics.sideColumn)
                    }
                } else { sessionSection; tasks; activity; commits; checkouts }
            }
        }
        .sheet(item: $editor) { TaskEditor(model: model, task: $0) }
    }

    /// What its sessions ask is answered right here.
    @ViewBuilder private var requests: some View {
        let asking = (item?.goingOn ?? []).compactMap { model.center.session($0.id) }.filter(\.needsOwner), talks = model.talks.waiting(in: project.id)
        if !asking.isEmpty || !talks.isEmpty {
            section {
                GroupTitle("Needs you", count: asking.count + talks.count)
                ForEach(talks) { TalkCard(talk: $0, model: model) }
                ForEach(asking) { OpenRequest(session: $0, model: model, sessions: sessions, hasKey: $0.id == asking.first?.id, showsProject: false) }
            }
        }
    }

    // MARK: Facts

    private var facts: some View {
        let repository = item?.repositories.first
        return HStack(alignment: .top, spacing: 0) {
            if let repository {
                fact("Branch", repository.branch.map(ApplicationVisibleText.shown) ?? "None checked out", Self.distance(repository), monospaced: true)
                Divider().padding(.vertical, 12)
                fact("Uncommitted", RepositoryText.uncommitted(item!), Self.changes(item!))
                Divider().padding(.vertical, 12)
                fact("Last commit", repository.activity.lastCommit?.subject ?? "None yet", repository.activity.lastCommit.map { TimeText.ago($0.committedAt) })
            } else {
                fact("Repository", item.flatMap(RepositoryText.problem) ?? "No Git repository", "Sessions and tasks work without one.")
            }
            if workspace.hasTokenCounter {
                Divider().padding(.vertical, 12)
                tokenFact
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .panel()
    }

    private func fact(_ title: String, _ value: String, _ detail: String?, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(monospaced ? .system(size: 13, weight: .medium, design: .monospaced) : .body.weight(.medium))
                .lineLimit(1).truncationMode(monospaced ? .middle : .tail).help(value).textSelection(.enabled)
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    static func distance(_ repository: RepositoryStatus) -> String? {
        guard repository.branch != nil else { return nil }
        guard let upstream = repository.activity.upstream else { return "Not on a remote" }
        let ahead = repository.activity.ahead ?? 0, behind = repository.activity.behind ?? 0
        if ahead == 0, behind == 0 { return "Same as \(upstream)" }
        return [ahead > 0 ? "\(ahead) not pushed" : nil, behind > 0 ? "\(behind) to pull" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    static func changes(_ item: ProjectToday) -> String {
        let changed = item.repositories.reduce(0) { $0 + $1.activity.changedFiles }, new = item.repositories.reduce(0) { $0 + $1.activity.untrackedFiles }
        return changed + new == 0 ? "Everything is committed" : [changed > 0 ? "\(changed) changed" : nil, new > 0 ? "\(new) new" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder private var tokenFact: some View {
        if let usage = workspace.assignedUsage.first(where: { $0.projectID == project.id }) {
            let split = TokenText.split(usage.entities)
            VStack(alignment: .leading, spacing: 4) {
                Text("Tokens").font(.caption).foregroundStyle(.secondary)
                Text(TokenText.short(usage.counters.totalTokens)).fontWeight(.medium)
                ToolSplitBar(amounts: split, height: 6).padding(.top, 5)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .help(split.map { "\($0.provider.displayName): \(TokenText.short(Int64($0.amount)))" }.joined(separator: "\n") + (usage.isPartial ? "\nSome sessions did not report their tokens." : ""))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tokens: \(TokenText.short(usage.counters.totalTokens))")
        } else {
            fact("Tokens", workspace.state.tokens.isEnabled ? "None recorded" : "Not counted", workspace.state.tokens.isEnabled ? nil : "Turn counting on in Tokens.")
        }
    }

    // MARK: Main column

    private func section(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
    }

    @ViewBuilder private var activity: some View {
        if let days = item?.days, days.contains(where: { $0.total > 0 }), item?.repositories.isEmpty == false {
            section {
                GroupTitle("Last 30 days")
                CommitChart(days: days).panel(padding: 14)
            }
        }
    }

    @ViewBuilder private var sessionSection: some View {
        let choices = model.center.choices, all = choices.pinnedFirst(item?.sessions ?? []), rows = all.filter { tool == nil || $0.provider == tool }
        section {
            GroupTitle(title: "Sessions", count: all.isEmpty ? nil : all.count) {
                if Set(all.map(\.provider)).count > 1 {
                    Picker("Tool", selection: $tool) {
                        Text("All").tag(Optional<AgentProvider>.none)
                        ForEach(AgentProvider.allCases) { Text(ToolTag.shortName($0)).tag(Optional($0)) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            VStack(spacing: 2) {
                if !sessions.isEnabled {
                    HStack {
                        Text("Codex and Claude Code are not connected yet.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Connect them") { Task { await sessions.connect() } }.disabled(!workspace.isReady)
                    }.padding(10)
                } else if rows.isEmpty {
                    HStack(spacing: 12) {
                        QuietLine(text: "No session has run here yet. One can look at the project and propose what to do next.", symbol: "text.bubble")
                        Button("Suggest what to do next") { model.talks.suggest(in: project.id) }.disabled(!model.center.isOn || model.talks.looker(at: project.id) != nil).padding(.trailing, 10)
                    }
                }
                WorkOverview(records: rows, model: model, sessions: sessions)
            }
            .padding(6).panel()
        }
    }

    @ViewBuilder private var commits: some View {
        // Without the session list nobody has marked anything as seen, and no
        // commit is newer than another.
        let since = sessions.state.seenBefore, hasLooked = since > .distantPast
        let new = item?.repositories.first?.activity.commits(since: since) ?? []
        if !new.isEmpty {
            section {
                GroupTitle(title: hasLooked ? "New commits" : "Latest commits", count: hasLooked ? new.count : nil) {
                    if hasLooked { Text("since \(since.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(new.prefix(8).enumerated()), id: \.offset) { _, commit in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(commit.subject).lineLimit(1).help(commit.subject)
                            Spacer(minLength: 8)
                            Text(TimeText.ago(commit.committedAt)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if hasLooked, new.count > 8 { Text("and \(new.count - 8) more").font(.callout).foregroundStyle(.secondary) }
                }
                .panel(padding: 14)
            }
        }
    }

    // MARK: Side column

    private var tasks: some View {
        section {
            let open = item?.openTasks ?? []
            GroupTitle(title: "Tasks", count: open.isEmpty ? nil : open.count) {
                Button { model.talks.suggest(in: project.id) } label: { Image(systemName: "lightbulb") }
                    .buttonStyle(.borderless).disabled(!model.center.isOn || model.talks.looker(at: project.id) != nil).help("Suggest what to do next: a session looks at the project and changes nothing").accessibilityLabel("Suggest what to do next")
                    .accessibilityIdentifier("project-control.project.suggest")
                Button { editor = PlanningTask(projectID: project.id, title: "", status: .todo) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).disabled(!workspace.isReady).help("New task").accessibilityLabel("New task")
                    .accessibilityIdentifier("project-control.project.new-task")
            }
            VStack(spacing: 2) {
                if open.isEmpty { QuietLine(text: "No open tasks.", symbol: "checklist") }
                ForEach(open.prefix(12)) { TaskLine(task: $0, model: model, sessions: sessions, style: .compact, showsProject: false) }
            }
            .padding(6).panel()
        }
    }

    @ViewBuilder private var checkouts: some View {
        // Those that sessions work in on branches of their own stand with their
        // sessions.
        let repositories = (item?.repositories ?? []).filter { model.copies.copy(in: $0.path) == nil }
        let own = model.copies.state.copies.count { copy in copy.removedAt == nil && repositories.contains { SessionProjectMatcher.contains(copy.origin, in: $0.path) } }
        let outside = repositories.reduce(0) { $0 + max(0, $1.outsideWorktreeCount - own) }
        if repositories.count > 1 || outside > 0 {
            section {
                GroupTitle("Checkouts", count: repositories.count)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(repositories) { repository in
                        VStack(alignment: .leading, spacing: 3) {
                            BranchText(repository.branch ?? "no branch")
                            Text(SortSessionsView.shortPath(repository.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .help(ApplicationVisibleText.shown(repository.path)).textSelection(.enabled)
                        }
                    }
                    if outside > 0 {
                        Text("\(outside) more outside your project folders \(outside == 1 ? "is" : "are") not read.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .panel(padding: 14)
            }
        }
    }
}

/// Commits per day, with the day under the pointer in words.
struct CommitChart: View {
    let days: [DayActivity]
    @State private var selected: Date?

    private var hovered: DayActivity? {
        selected.flatMap { date in days.last { $0.day <= date } }
    }

    var body: some View {
        let commits = days.reduce(0) { $0 + $1.commits }, active = days.count { $0.total > 0 }
        VStack(alignment: .leading, spacing: 10) {
            Text(hovered.map(ActivityStrip.describe) ?? "\(commits.of("commit")), active on \(active.of("day"))")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Chart(days) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Commits", day.commits), width: .ratio(0.62))
                    .cornerRadius(3)
                    .foregroundStyle(Palette.live.opacity(hovered == nil || hovered?.day == day.day ? 1 : 0.4))
            }
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated), centered: true)
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in AxisGridLine().foregroundStyle(Palette.line); AxisValueLabel() } }
            .frame(height: 96)
            .accessibilityLabel("Commits per day")
        }
    }
}

enum TokenText {
    /// 1.6B, 840M, 12K
    static func short(_ tokens: Int64?) -> String {
        tokens.map { $0.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) } ?? "Unknown"
    }

    /// What a session has used, for the pointer.
    static func words(_ use: SessionUse, of who: String = "It has") -> String {
        "\(who) used \(use.total.formatted()) tokens so far" + (use.cached > 0 ? ". \(use.cached.formatted()) of them were read again from the cache" : "") + (use.written > 0 ? ", and \(use.written.formatted()) were written." : ".")
    }

    static func split(_ entities: [TokenUsageEntity]) -> [(provider: AgentProvider, amount: Double)] {
        AgentProvider.allCases.map { provider in
            (provider, Double(TokenCounters.aggregate(entities.filter { $0.provider == provider.rawValue }.map(\.counters)).totalTokens ?? 0))
        }
    }
}

/// One task with what matters: finish it, start it in either tool, or open it.
struct TaskLine: View {
    enum Style { case compact, full }

    let task: PlanningTask
    @ObservedObject var model: PortfolioModel
    let sessions: SessionCenter
    var style = Style.full
    var showsProject = true
    var addSubtask: (() -> Void)?
    var delete: (() -> Void)?
    @State private var isEditing = false

    private var workspace: WorkspaceModel { model.workspace }
    private var blockers: [String] { workspace.planning.blockingReasons(for: task) }
    private var isLate: Bool { (task.dueAt.map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false) && !task.status.isFinished }

    var body: some View {
        HStack(alignment: style == .full ? .center : .top, spacing: 10) {
            Button { move(to: task.status.isFinished ? .todo : .done) } label: {
                Image(systemName: task.status.isFinished ? "checkmark.circle.fill" : "circle").font(.system(size: 15))
                    .foregroundStyle(task.status.isFinished ? AnyShapeStyle(Palette.done) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain).padding(.top, 1)
            .help(task.status.isFinished ? "Open it again" : "Mark as done")
            .accessibilityLabel(task.status.isFinished ? "Open \(task.title) again" : "Mark \(task.title) as done")
            VStack(alignment: .leading, spacing: 3) {
                Text(ApplicationVisibleText.shown(task.title)).lineLimit(2).strikethrough(task.status.isFinished)
                    .foregroundStyle(task.status.isFinished ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, style == .compact ? 34 : 0)
                let isUrgent = task.priority.rank < PlanningPriority.normal.rank, due = task.status.isFinished ? nil : task.dueAt
                // Without any of them the row is left out: its gap would push the title up.
                if isUrgent || showsProject || due != nil {
                    HStack(spacing: 8) {
                        if isUrgent { TaskPriorityMark(priority: task.priority, showsName: style == .full) }
                        if showsProject { Text(workspace.title(for: task.projectID)).truncationMode(.middle) }
                        if let due {
                            HStack(spacing: 3) {
                                if isLate { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Palette.failed) }
                                Text(TimeText.due(due))
                            }.fixedSize()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                ForEach(blockers.prefix(2), id: \.self) { blocker in
                    HStack(spacing: 4) { Image(systemName: "hand.raised.fill").foregroundStyle(Palette.needsYou); Text(ApplicationVisibleText.shown(blocker)).lineLimit(2) }.font(.caption)
                }
            }
            Spacer(minLength: 0)
            if style == .full {
                TaskStatusMenu(task: task, workspace: workspace)
                if !task.status.isFinished { StartTaskMenu(task: task, model: model, sessions: sessions) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        // In a narrow column the button floats, so the text keeps its width.
        .overlay(alignment: .topTrailing) {
            if style == .compact, !task.status.isFinished {
                StartTaskMenu(task: task, model: model, sessions: sessions, isCompact: true).padding(.top, 7).padding(.trailing, 6)
            }
        }
        .modifier(HoverRow())
        .onTapGesture { isEditing = true }
        .contextMenu {
            Button("Edit…") { isEditing = true }
            Menu("Move to") { TaskStatusMenu.choices(task, workspace) }
            if let addSubtask { Button("Add a subtask…", action: addSubtask) }
            if let delete { Divider(); Button("Delete…", role: .destructive, action: delete) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Edit") { isEditing = true }
        .sheet(isPresented: $isEditing) { TaskEditor(model: model, task: task) }
    }

    private func move(to status: PlanningTaskStatus) {
        var changed = task; changed.status = status
        workspace.change([.upsertTask(changed)])
    }
}

struct TaskPriorityMark: View {
    let priority: PlanningPriority
    var showsName = true
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "flag.fill").foregroundStyle(priority == .critical ? Palette.failed : Palette.needsYou)
            if showsName { Text(priority == .critical ? "Critical" : "High") }
        }
        .fixedSize().help("\(priority.rawValue.capitalized) priority")
        .accessibilityElement(children: .ignore).accessibilityLabel("\(priority.rawValue) priority")
    }
}

struct TaskStatusMenu: View {
    let task: PlanningTask
    let workspace: WorkspaceModel

    @ViewBuilder static func choices(_ task: PlanningTask, _ workspace: WorkspaceModel) -> some View {
        ForEach(PlanningTaskStatus.allCases, id: \.self) { next in
            Button { var changed = task; changed.status = next; workspace.change([.upsertTask(changed)]) } label: {
                if next == task.status { Label(next.displayName, systemImage: "checkmark") } else { Text(next.displayName) }
            }
        }
    }

    var body: some View {
        Menu(task.status.displayName) { Self.choices(task, workspace) }
            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
            .help("Moves the task").accessibilityLabel("Status of \(task.title): \(task.status.displayName)")
    }
}

/// Starts a task in either tool: a session opens in the project's folder with
/// the task typed in, and the owner sends it, or changes it first.
struct StartTaskMenu: View {
    let task: PlanningTask
    @ObservedObject var model: PortfolioModel
    let sessions: SessionCenter
    var isCompact = false

    private var workspace: WorkspaceModel { model.workspace }
    var body: some View {
        let folders = workspace.paths(for: task.projectID)
        let menu = Menu {
            ForEach(AgentProvider.allCases.reversed()) { provider in
                ForEach(folders, id: \.self) { folder in
                    Button("With \(provider.displayName)" + (folders.count > 1 ? ", in \(SortSessionsView.shortPath(folder))" : "")) {
                        model.show(model.center.begin(task, with: provider, in: folder))
                    }
                }
            }
        } label: {
            if isCompact { Image(systemName: "play.fill").font(.system(size: 11)).frame(width: 24, height: 20).contentShape(Rectangle()) }
            else { Text("Start") }
        }
        .menuStyle(.button).menuIndicator(isCompact ? .hidden : .automatic).fixedSize().disabled(folders.isEmpty)
        .help("Opens a session with this task typed in. You send it.")
        .accessibilityLabel("Start \(task.title)")
        .accessibilityIdentifier("project-control.task.start.\(task.id)")
        // Quieter than the task it belongs to.
        if isCompact { menu.buttonStyle(.borderless).opacity(0.6) } else { menu.buttonStyle(.bordered) }
    }
}
