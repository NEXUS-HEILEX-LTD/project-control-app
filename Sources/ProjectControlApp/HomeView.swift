import ProjectControlCore
import SwiftUI

/// The first page: who waits, what is running, and what changed in every
/// project. At its foot is the line to say what should be done.
struct HomeView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    @State private var isSorting = false
    @State private var showsAllProjects = false

    static let recentProjectLimit = 12
    /// Shown as long as there are no projects to show them in.
    static let recentSessionLimit = 8
    /// Requests shown in full, ready to be answered. More are one click away.
    static let openRequestLimit = 3

    init(model: PortfolioModel) {
        self.model = model
        sessions = model.sessions
        workspace = model.workspace
        center = model.center
    }

    private var today: PortfolioToday { sessions.today }
    private var hasFolders: Bool { !model.approvedRoots.isEmpty || !(workspace.state.trackedFolders ?? []).isEmpty }

    var body: some View {
        Group {
            if center.isOn || sessions.isEnabled || !today.projects.isEmpty {
                FootLayout {
                    // Relative times ("5 min ago") must keep moving on a quiet page.
                    TimelineView(.everyMinute) { _ in Page(news: model.fleet.orders.first?.id) { width in board(width) } }
                    Group { if center.isOn { PromptLine(model: model) } else { Color.clear.frame(height: 0) } }
                }
                .background(Palette.canvas)
            } else { WelcomeView(model: model) }
        }
        .navigationTitle("Home")
        .navigationSubtitle(subtitle)
        .toolbar { PageTools(model: model) { newTask } }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(isPresented: $isSorting) { SortSessionsView(model: model) }
        .accessibilityIdentifier("project-control.view.home")
    }

    private var newTask: some View {
        Button("New task…") { model.writeTask() }
            .disabled(today.projects.isEmpty || !workspace.isReady)
    }

    private var subtitle: String {
        guard sessions.isEnabled else { return "" }
        let waiting = sessions.waitingCount, working = today.working.count
        if waiting == 0, working == 0 { return "All quiet" }
        return [waiting == 0 ? nil : "\(waiting) waiting for you", working == 0 ? nil : "\(working) working"].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder private func board(_ width: CGFloat) -> some View {
        notices
        // The line at the foot works without projects.
        if center.isOn, !hasFolders { ProjectFoldersStep(model: model).panel() }
        if width >= Metrics.sideColumnFrom, hasSide {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { main(width - Metrics.sideColumn - 24) }
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { side }.frame(width: Metrics.sideColumn)
            }
        } else { main(width); side }
    }

    @ViewBuilder private var notices: some View {
        let problems = AgentProvider.allCases.compactMap { SessionText.problem(sessions.catalog.sources[$0], provider: $0) }
        WorkspaceProblem(workspace: workspace)
        if let greeting = sessions.greeting {
            Notice(text: greeting, kind: .done) { Button("OK") { sessions.greeting = nil } }.accessibilityIdentifier("project-control.home.greeting")
        }
        ForEach(signInsMissing) { provider in
            SignInNotice(workspace: workspace, center: center, provider: provider, cloud: model.cloud) { center.withoutSignIn.insert(provider) }
        }
        ForEach(unready) { provider in
            Notice(text: "\(provider.displayName) cannot work here yet. \(workspace.readiness[provider]?.detail ?? "")") {
                Button("Check again") { Task { await workspace.checkEngines() } }.disabled(workspace.isCheckingEngines)
            }
        }
        ForEach(model.routines.schedules.filter { $0.problem != nil }) { schedule in
            Notice(text: "\(model.routines.name(schedule)): “\(CloudBrief.line(schedule.prompt, 80))” did not run\(schedule.missedAt.map { " " + ScheduleText.missed($0) } ?? ""). \(schedule.problem ?? "")") {
                Button("Run it now") { Task { await model.routines.run(schedule.id, isOwners: true) } }
                Button("OK") { model.routines.forgetProblem(schedule.id) }
            }.accessibilityIdentifier("project-control.home.schedule-problem")
        }
        if !center.isOn { if hasFolders { ConnectCard(sessions: sessions, workspace: workspace) } else { SetupSteps(model: model) } }
        if sessions.isEnabled, !problems.isEmpty || sessions.notice != nil || model.repositoryProblem != nil {
            VStack(spacing: 8) {
                SessionNotice(sessions: sessions)
                ForEach(problems, id: \.self) { problem in
                    Notice(text: problem) { Button("Settings") { model.open(.settings) } }
                }
                if let problem = model.repositoryProblem {
                    Notice(text: problem) { Button("Settings") { model.open(.settings) } }
                        .accessibilityIdentifier("project-control.home.repository-problem")
                }
            }
        }
    }

    /// The tools that want a sign-in, unless a session below asks for it or
    /// the owner does without them for now.
    private var signInsMissing: [AgentProvider] {
        AgentProvider.allCases.reversed().filter { provider in
            model.fleet.lacksSignIn(provider, inCloud: true) && !center.withoutSignIn.contains(provider)
                && !center.sessions.contains { $0.provider == provider && $0.lacksSignIn }
        }
    }

    /// The tools that are there but could not work now for another reason.
    private var unready: [AgentProvider] {
        guard center.isOn else { return [] }
        return AgentProvider.allCases.filter { provider in
            guard let status = workspace.readiness[provider], !status.authenticated, !status.needsSignIn else { return false }
            return sessions.catalog.sources[provider]?.status != .notInstalled
        }
    }

    // MARK: Main column

    @ViewBuilder private func main(_ width: CGFloat) -> some View {
        let fleet = model.fleet!, missions = fleet.shown, plan = fleet.orders.first { $0.step == .planned && $0.plan?.isAnswer == false }?.id
        ForEach(fleet.orders) { OrderCard(order: $0, model: model, hasKey: $0.id == plan) }
        if sessions.isEnabled || !today.needsAnswer.isEmpty || !today.working.isEmpty {
            let rows = today.needsAnswer + today.news, talks = model.talks.waiting()
            if !rows.isEmpty || !talks.isEmpty {
                section {
                    GroupTitle(title: "Needs you", count: rows.count + talks.count) {
                        if !today.news.isEmpty {
                            Button("Mark results as seen") { sessions.markAllSeen() }.buttonStyle(.link)
                                .accessibilityIdentifier("project-control.home.mark-all-seen")
                        }
                    }
                    ForEach(talks) { TalkCard(talk: $0, model: model) }
                    waiting(rows, hasKey: plan == nil)
                }
            }
            ForEach(missions) { MissionPanel(mission: $0, model: model) }
            // Those of a command stand in its panel.
            let working = today.working.filter { !fleet.shows($0) }
            if !working.isEmpty || !missions.contains(where: { !$0.isOver }) { section {
                GroupTitle("Working now", count: working.isEmpty ? nil : working.count)
                if sessions.isEnabled, sessions.catalog.sources.isEmpty {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Reading your sessions from both tools…").foregroundStyle(.secondary) }
                        .padding(.horizontal, 14).padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).panel()
                } else if working.isEmpty {
                    QuietLine(text: rows.isEmpty && fleet.orders.isEmpty ? "No session is running, and nothing waits for you." : "No session is running.", symbol: "moon.zzz").panel()
                } else { WorkingTiles(running: working, model: model, sessions: sessions) }
            } }
        }
        if today.projects.isEmpty, !today.unplaced.isEmpty {
            section {
                GroupTitle("Recent sessions", count: today.unplaced.count)
                VStack(spacing: 2) { ForEach(today.unplaced.prefix(Self.recentSessionLimit)) { SessionRow(session: $0, model: model, sessions: sessions) } }.padding(6).panel()
            }
        }
        if !today.projects.isEmpty {
            section {
                GroupTitle(title: "Projects", count: today.projects.count) {
                    if today.projects.count > Self.recentProjectLimit {
                        Button(showsAllProjects ? "Show recent" : "Show all") { showsAllProjects.toggle() }.buttonStyle(.link)
                    }
                }
                ProjectTable(items: showsAllProjects ? today.projects : Array(today.projects.prefix(Self.recentProjectLimit)),
                    model: model, days: ProjectTable.days(in: width), rowIdentifier: "project-control.home.project")
            }
        }
    }

    /// What can be answered here is answered here; the rest opens with a click.
    @ViewBuilder private func waiting(_ rows: [AgentSessionRecord], hasKey: Bool) -> some View {
        let open = rows.compactMap { center.session($0.id) }.filter(\.needsOwner).prefix(Self.openRequestLimit)
        let away = rows.compactMap { model.cloud[$0.id] }.filter { $0.state == .needsOwner || $0.state == .paused }.prefix(Self.openRequestLimit - open.count)
        let others = rows.filter { row in !open.contains { $0.recordID == row.id } && !away.contains { $0.recordID == row.id } }
        ForEach(Array(open)) { session in
            OpenRequest(session: session, model: model, sessions: sessions, hasKey: hasKey && session.id == open.first?.id)
        }
        ForEach(Array(away)) { CloudRequest(session: $0, model: model, sessions: sessions) }
        if !others.isEmpty {
            VStack(spacing: 2) { ForEach(others) { SessionRow(session: $0, model: model, sessions: sessions) } }.padding(6).panel()
        }
    }

    private func section(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
    }

    // MARK: Side column

    private var nextTasks: [PlanningTask] {
        Array(today.projects.flatMap(\.openTasks).filter { $0.status != .backlog }.sorted(by: TaskOrder.isBefore).prefix(5))
    }
    private var hasSide: Bool { !limits.isEmpty || !nextTasks.isEmpty || hasLooseSessions }
    /// Sessions to be put in projects, once there are any.
    private var hasLooseSessions: Bool { !today.projects.isEmpty && !today.unplaced.isEmpty }

    /// Each tool's own numbers. Claude Code tells them while it works.
    private var limits: [(tool: AgentProvider, limits: [AgentPlanLimit])] {
        [(.claude, center.limits[.claude] ?? []), (.codex, center.limits[.codex] ?? sessions.catalog.codexLimits)].filter { !$0.1.isEmpty }
    }

    @ViewBuilder private var side: some View {
        if !nextTasks.isEmpty {
            section {
                GroupTitle(title: "Next tasks") { Button("All tasks") { model.open(.work) }.buttonStyle(.link) }
                VStack(spacing: 2) { ForEach(nextTasks) { TaskLine(task: $0, model: model, sessions: sessions, style: .compact) } }.padding(6).panel()
            }
        }
        ForEach(limits, id: \.tool) { item in
            section {
                GroupTitle("\(ToolTag.shortName(item.tool)) plan")
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(item.limits.enumerated()), id: \.offset) { _, limit in PlanMeter(limit: limit, tool: item.tool) }
                }
                .panel(padding: 14)
            }
        }
        if hasLooseSessions { unplaced }
    }

    private var unplaced: some View {
        section {
            GroupTitle("No project yet", count: today.unplaced.count)
            VStack(alignment: .leading, spacing: 12) {
                Text("These sessions ran outside every project folder. Put them where they belong once, and Project Control remembers it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Until the repositories are read, a folder that holds one looks empty.
                ForEach(model.repositoriesReadAt == nil ? [] : today.folderCandidates.filter {
                    SortSessionsView.canBecomeProject($0.path, roots: model.approvedRoots) && PortfolioModel.repositoryRoot(of: $0.path) == nil
                }.prefix(3)) { folder in
                    HStack(spacing: 9) {
                        Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(AgentSessionRecord.folderName(folder.path)).fontWeight(.medium).lineLimit(1)
                            Text("\(folder.sessionCount) session\(folder.sessionCount == 1 ? "" : "s"), no Git repository").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        Button("Add") { Task { await model.makeProject(of: folder.path) } }
                            .controlSize(.small).disabled(model.isReadingRepositories)
                            .help("Makes this folder a project")
                    }
                }
                Button("Put sessions in projects…") { isSorting = true }.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("project-control.home.sort-sessions")
            }
            .panel(padding: 14)
        }
    }
}

/// How much of a plan window is used, and when it starts again.
struct PlanMeter: View {
    let limit: AgentPlanLimit
    var tool = AgentProvider.codex

    static func title(_ minutes: Int?) -> String {
        switch minutes {
        case nil: "Used"
        case 10_080: "This week"
        case let minutes? where minutes % 1_440 == 0: "\(minutes / 1_440)-day window"
        case let minutes? where minutes >= 60: "\(minutes / 60)-hour window"
        case let minutes?: "\(minutes)-minute window"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.title(limit.windowMinutes)).font(.callout)
                Spacer()
                Text("\(Int(limit.usedPercent.rounded()))%").font(.callout.weight(.semibold)).monospacedDigit()
            }
            Meter(share: limit.usedPercent / 100)
            if let reset = limit.resetsAt, reset > Date() {
                Text("Resets \(TimeText.time(reset))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ToolTag.shortName(tool)) plan, \(Self.title(limit.windowMinutes)): \(Int(limit.usedPercent.rounded())) percent used")
    }
}

/// The window's tools, the same on every everyday page.
struct PageTools<Extra: View>: ToolbarContent {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let extra: Extra

    init(model: PortfolioModel, @ViewBuilder extra: () -> Extra) {
        self.model = model; sessions = model.sessions; self.extra = extra()
    }

    private var lastCheck: String {
        guard let date = sessions.catalog.sources.values.map(\.checkedAt).max() else { return "Checks both tools and every repository now." }
        return "Checked \(TimeText.ago(date)). Checks both tools and every repository now."
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { model.checkNow() } label: {
                if sessions.isChecking || model.isReadingRepositories { ProgressView().controlSize(.small) }
                else { Label("Check now", systemImage: "arrow.clockwise") }
            }
            .help(lastCheck + " (Command-R)")
            .disabled(!model.isPersistenceReady || sessions.isChecking)
            .accessibilityLabel("Check now")
            .accessibilityIdentifier("project-control.home.check-now")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                extra
                Divider()
                Button("Add project folders…") { FolderPanel.addProjectFolders(to: model) }
                Button("Add a folder without Git…") { FolderPanel.addPlainFolder(to: model) }
            } label: { Label("Add", systemImage: "plus") }
                .menuIndicator(.hidden)
                .disabled(!model.isPersistenceReady || model.isManagingPersistence)
        }
    }
}

enum TaskOrder {
    static func isBefore(_ left: PlanningTask, _ right: PlanningTask) -> Bool {
        if left.priority.rank != right.priority.rank { return left.priority.rank < right.priority.rank }
        let due = (left.dueAt ?? .distantFuture, right.dueAt ?? .distantFuture)
        return due.0 != due.1 ? due.0 < due.1 : left.title < right.title
    }
}
