import ProjectControlCore
import SwiftUI

enum SidebarItem: Hashable {
    case page(PortfolioSection)
    case project(ProjectID)
    /// A folder outside every project, while something goes on in it.
    case folder(String)
}

/// The projects, and below each one the task that runs in it or waits for the
/// owner. The other pages stand in one line at the foot.
struct Sidebar: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    @AppStorage(ProjectList.orderKey) private var order = ProjectList.Order.activity
    @AppStorage(ProjectList.showsAllKey) private var showsAll = false

    /// Which one in a row the click is that goes on. Only an event of the mouse
    /// may be asked for that. Tests send their clicks without the app, and count
    /// them themselves.
    static var clickCount = {
        guard let event = NSApp?.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) else { return 1 }
        return event.clickCount
    }

    init(model: PortfolioModel) {
        self.model = model; sessions = model.sessions; workspace = model.workspace; center = model.center
    }

    var body: some View {
        let current = model.place, list = ProjectList(sessions.today, choices: center.choices, open: current, showsAll: showsAll, order: order)
        VStack(spacing: 0) {
            top
            ScrollViewReader { proxy in
                rows(list, current)
                    // A project also opens from a menu or from another page.
                    // Then its row may have to scroll into view.
                    .task(id: current) {
                        // Rows that were never shown are guessed in height, so
                        // the first jump over many of them can fall short.
                        for wait in [80, 120] {
                            try? await Task.sleep(for: .milliseconds(wait))
                            guard !Task.isCancelled else { return }
                            proxy.scrollTo(current)
                        }
                    }
            }
            Divider()
            SidebarFoot(model: model, attention: model.ownerAttentionItems.count)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 268, max: 420)
    }

    private var top: some View {
        HStack(spacing: 6) {
            // In the project that is open, or on Home, where one is chosen.
            Button { model.newSession() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil").font(.system(size: 13, weight: .medium))
                    Text("New session").fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 0)
                    KeyHint("⌘N")
                }
                .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(SidebarButtonStyle())
            .help("Starts a session in the project that is open")
            .accessibilityIdentifier("project-control.nav.new-session")
            Button { model.showsSwitcher = true } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(SidebarButtonStyle())
            .help("Goes to any project, session, or page (Command-K)").accessibilityLabel("Go to anything")
            .accessibilityIdentifier("project-control.nav.search")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func rows(_ list: ProjectList, _ current: SidebarItem) -> some View {
        List(selection: Binding { Optional(current) } set: { item in if let item, item != current { model.go(to: item, in: list) } }) {
            Label { Text("Home") } icon: { Image(systemName: PortfolioSection.home.systemImage).foregroundStyle(.secondary) }
                .accessibilityIdentifier("project-control.nav.home")
                .tag(SidebarItem.page(.home)).id(SidebarItem.page(.home))
            ManagerRow(managers: model.fleet.managers)
                .accessibilityIdentifier("project-control.nav.manager")
                .tag(SidebarItem.page(.manager)).id(SidebarItem.page(.manager))
            if !list.waiting.isEmpty {
                Section { ForEach(list.waiting) { row($0, list, current) } } header: { Text("Needs you").foregroundStyle(.secondary) }
            }
            if !list.working.isEmpty {
                Section { ForEach(list.working) { row($0, list, current) } } header: { Text("Working").foregroundStyle(.secondary) }
            }
            Section {
                ForEach(list.quiet) { row($0, list, current) }
                if !sessions.today.projects.isEmpty { allProjects(list.olderCount) }
            } header: { header(list) }
        }
        .listStyle(.sidebar)
        .scrollIndicators(.never)
        .onKeyPress(.return) { model.goAgain(to: current, in: list); return .handled }
        .accessibilityIdentifier("project-control.sidebar")
    }

    private func row(_ row: ProjectList.Row, _ list: ProjectList, _ current: SidebarItem) -> some View {
        let name = row.item.map { workspace.title(for: $0.id) } ?? row.name
        let folder = row.item.map { ProjectFolders.main($0, model) } ?? row.folder
        return ProjectRow(row: row, name: name, isPinned: row.item.map { center.choices.pinnedProjects.contains($0.id.rawValue) } ?? false, isPaused: row.item.map { center.isPaused($0.id) } ?? false,
            openID: model.openRecordID, open: sessions.open, start: folder.map { folder in { model.newSession(in: folder) } },
            again: row.id == current ? { model.goAgain(to: row.id, in: list) } : nil)
            .tag(row.id).id(row.id)
            .contextMenu {
                if row.tasks.count > 1 {
                    ForEach(row.tasks) { task in Button("Open “\(task.title.prefix(60))”") { sessions.open(task) } }
                    Divider()
                }
                if let item = row.item { ProjectMenu(item: item, model: model) }
                else if let task = row.tasks.first { SessionMenu(session: task, model: model, sessions: sessions) }
            }
            .accessibilityIdentifier(row.item.map { "project-control.nav.project.\($0.id.rawValue)" } ?? "project-control.nav.folder.\(row.folder)")
    }

    private func header(_ list: ProjectList) -> some View {
        HStack(spacing: 4) {
            Text("Projects").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Menu {
                Picker("Order", selection: $order) {
                    Text("Last active first").tag(ProjectList.Order.activity)
                    Text("By name").tag(ProjectList.Order.name)
                }.pickerStyle(.inline).labelsHidden()
                Toggle("Also those without activity lately", isOn: $showsAll)
                let hidden = sessions.today.projects.filter { center.choices.hiddenProjects.contains($0.id.rawValue) }
                if !hidden.isEmpty {
                    Menu("Hidden projects") {
                        ForEach(hidden) { item in
                            Button("Show \(workspace.title(for: item.id)) again") { center.update { $0.setHidden(item.id, false) } }
                        }
                    }
                }
                Divider()
                Button("Add project folders…") { FolderPanel.addProjectFolders(to: model) }
                Button("Add a folder without Git…") { FolderPanel.addPlainFolder(to: model) }
            } label: { Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 22, height: 16, alignment: .trailing).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(.trailing, 5)
                .help("How the projects are listed, and how to add more").accessibilityLabel("Project list options")
                .accessibilityIdentifier("project-control.nav.project-options")
        }
    }

    /// The table with every project and what happened in it, day by day.
    private func allProjects(_ olderCount: Int) -> some View {
        Button { model.open(.projects) } label: {
            HStack(spacing: 9) {
                Image(systemName: PortfolioSection.projects.systemImage).font(.system(size: 12)).frame(width: ProjectRow.markWidth)
                Text(olderCount > 0 ? "All projects, \(olderCount) more" : "All projects").lineLimit(1)
                Spacer(minLength: 0)
            }.foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Every project, and what happened in it day by day (Command-2)")
        .accessibilityIdentifier("project-control.nav.projects")
    }
}

/// The Manager of all projects, and how it stands.
private struct ManagerRow: View {
    let managers: ManagerCenter
    var body: some View {
        let sign = managers.sign
        HStack(spacing: 6) {
            Label { Text("Manager") } icon: { Image(systemName: PortfolioSection.manager.systemImage).foregroundStyle(.secondary) }
            Spacer(minLength: 2)
            if let sign { SessionSign(activity: sign, size: 12).accessibilityHidden(true) }
        }
        .help("Looks into all of your projects, answers, and gives the work to sessions (Command-\(PortfolioSection.key(.manager)))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Manager" + (sign.map { ", " + Self.words($0) } ?? ""))
    }

    static func words(_ sign: AgentSessionActivity) -> String {
        switch sign {
        case .needsAnswer: "needs you"
        case .working: "works"
        case .failed: "a command failed"
        case .finished: "has answered"
        case .past: "quiet"
        }
    }
}

/// One project: its name, and below it the tasks that wait or run there.
private struct ProjectRow: View {
    let row: ProjectList.Row
    let name: String
    let isPinned: Bool
    let isPaused: Bool
    /// The session on screen, by the ID the lists use.
    let openID: String?
    let open: (AgentSessionRecord) -> Void
    /// Starts a session in it.
    let start: (() -> Void)?
    /// The list tells of a click only when it chooses another row. This is the
    /// one the owner is in, and what a click on it does.
    let again: (() -> Void)?
    @State private var isHovered = false

    /// More are one click away, on the project's page.
    static let taskLimit = 3
    /// All names begin at one line, whatever size the marks have.
    static let markWidth: CGFloat = 28

    var body: some View {
        HStack(alignment: row.tasks.isEmpty ? .center : .top, spacing: 9) {
            mark.frame(width: Self.markWidth).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name).fontWeight(row.tasks.isEmpty ? .regular : .semibold).lineLimit(1).allowsHitTesting(false)
                    if isPinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true) }
                    if isPaused { Image(systemName: "pause.circle").font(.system(size: 10)).foregroundStyle(.secondary).allowsHitTesting(false).help("You have paused this project").accessibilityHidden(true) }
                    Spacer(minLength: 2)
                    if isHovered, let start {
                        Button(action: start) { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 20, height: 16).contentShape(Rectangle()) }
                            .buttonStyle(.plain).help("New session in \(name)").accessibilityHidden(true)
                    } else { RowTime(row: row).allowsHitTesting(false) }
                }
                tasks
            }
        }
        .padding(.vertical, row.tasks.isEmpty ? 0 : 1)
        // Behind the row, so that what can be clicked in it counts first. A
        // gesture would hold the click back from the list, which then waits for
        // the next one. The second click of two belongs to the first.
        .background {
            if let again {
                Button { if Sidebar.clickCount() < 2 { again() } } label: { Color.clear.contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityElement(children: row.tasks.count > 1 ? .contain : .ignore)
        .accessibilityLabel(row.spoken(as: name) + (isPaused ? ", paused" : ""))
        .accessibilityAction { again?() }
        .accessibilityAction(named: "New session") { start?() }
    }

    @ViewBuilder private var mark: some View {
        let size = row.tasks.isEmpty ? 20 : Self.markWidth
        if let item = row.item { Beacon(item, size: size, surface: .clear) }
        else { LooseMark(size: size, isLive: row.tasks.contains { $0.activity == .working }, signal: Beacon.signal(row.tasks.first?.activity ?? .past)) }
    }

    /// One task is part of the row. Several are a line each, with a sign,
    /// because the mark can only tell about one.
    @ViewBuilder private var tasks: some View {
        if row.tasks.count == 1 {
            HStack(spacing: 4) {
                if row.tasks[0].isInCloud { CloudMark() }
                Text(row.tasks[0].title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.allowsHitTesting(false)
        }
        else {
            ForEach(row.tasks.prefix(Self.taskLimit)) { task in
                Button { open(task) } label: {
                    HStack(spacing: 5) {
                        SessionSign(activity: task.activity, size: 9).frame(width: 11)
                        if task.isInCloud { CloudMark() }
                        Text(task.title).font(.subheadline).foregroundStyle(task.id == openID ? .primary : .secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 17).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(task.title + "\n" + SessionText.status(task))
                .accessibilityLabel("\(task.title), \(SessionText.state(task))")
                .accessibilityIdentifier("project-control.nav.session.\(task.id)")
            }
            if row.tasks.count > Self.taskLimit {
                Text("and \(row.tasks.count - Self.taskLimit) more").font(.subheadline).foregroundStyle(.secondary).padding(.leading, 16).allowsHitTesting(false)
            }
        }
    }

    private var help: String {
        guard let task = row.tasks.first else { return name }
        return name + "\n" + task.title + "\n" + SessionText.status(task)
    }
}

/// How long a task has been running or waiting, or when something last
/// happened. It moves by itself, and nothing else on the page is drawn for it.
private struct RowTime: View {
    let row: ProjectList.Row

    private var date: Date? {
        guard let task = row.tasks.first else { return row.item?.lastActivityAt }
        // What the tools list does not say when the turn began.
        return task.activity == .working ? task.workingSince : SessionText.date(task)
    }

    var body: some View {
        if let date {
            TimelineView(.everyMinute) { context in
                Text(TimeText.short(date, now: max(context.date, Date()))).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }.fixedSize()
        }
    }
}

/// The pages that are not a project, in one line: as words where there is
/// room, and as signs in a narrow sidebar.
private struct SidebarFoot: View {
    @ObservedObject var model: PortfolioModel
    /// Records that wait for a decision.
    let attention: Int

    private var pages: [PortfolioSection] { model.pages.filter { [.work, .usage].contains($0) } }
    private var open: PortfolioSection? { model.openSessionID == nil ? model.selection : nil }

    var body: some View {
        ViewThatFits(in: .horizontal) { line(hasWords: true); line(hasWords: false) }
            .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity)
    }

    private func line(hasWords: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(pages) { page in
                Button { model.open(page) } label: { label(page.title, page.systemImage, hasWords: hasWords) }
                    .buttonStyle(FootButtonStyle(isOpen: open == page)).help("\(page.title) (Command-\(PortfolioSection.key(page)))")
                    .accessibilityLabel(page.title).accessibilityAddTraits(open == page ? .isSelected : [])
                    .accessibilityIdentifier("project-control.nav.\(page.rawValue)")
            }
            Spacer(minLength: 0)
            Menu {
                Section("Records") {
                    ForEach(PortfolioSection.records) { page in
                        Button { model.open(page) } label: {
                            Label(page == .attention && attention > 0 ? "\(page.title) (\(attention))" : page.title, systemImage: page.systemImage)
                        }
                    }
                }
            } label: { label("Records", "archivebox", hasWords: false) }
                .menuStyle(.button).buttonStyle(FootButtonStyle(isOpen: open.map(PortfolioSection.records.contains) ?? false)).menuIndicator(.hidden).fixedSize()
                .help("Records: the evidence behind each project, and where it comes from").accessibilityLabel("Records")
                .accessibilityIdentifier("project-control.nav.records")
            Button { model.open(.settings) } label: { label("Settings", PortfolioSection.settings.systemImage, hasWords: false) }
                .buttonStyle(FootButtonStyle(isOpen: open == .settings)).help("Settings (Command-Comma)")
                .accessibilityLabel("Settings").accessibilityAddTraits(open == .settings ? .isSelected : [])
                .accessibilityIdentifier("project-control.nav.settings")
        }
    }

    @ViewBuilder private func label(_ title: String, _ symbol: String, hasWords: Bool) -> some View {
        if hasWords { Text(title).font(.callout).fixedSize().padding(.horizontal, 6) }
        else { Image(systemName: symbol).font(.system(size: 13)).frame(width: 30) }
    }
}

private struct FootButtonStyle: ButtonStyle {
    let isOpen: Bool
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(height: 24)
            .foregroundStyle(isOpen ? .primary : .secondary)
            .background(Color.primary.opacity(isOpen ? 0.1 : (isHovered || configuration.isPressed ? 0.05 : 0)), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle()).onHover { isHovered = $0 }
    }
}

private struct SidebarButtonStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.1 : 0.06)), in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
            .onHover { isHovered = $0 }
    }
}

/// The key for what a button does, as menus show it.
struct KeyHint: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View { Text(keys).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize().accessibilityHidden(true) }
}

/// What a session does right now, in one line. A view of its own, so that only
/// this line is drawn again with every step.
struct LiveStatusText: View {
    let session: AgentSessionRecord
    /// Set while this app is connected to it.
    let live: LiveSession?

    static func text(_ session: AgentSessionRecord, _ live: LiveSession?) -> String {
        if session.activity == .working, let step = live?.currentStep { return StepText.now(step, folder: session.folder) }
        if session.activity == .working, let reason = live?.resting { return reason }
        return SessionText.state(session)
    }

    var body: some View { Text(Self.text(session, live)) }
}

/// A session's state as a small sign.
struct SessionSign: View {
    let activity: AgentSessionActivity
    var size: CGFloat = 11
    var body: some View {
        switch activity {
        case .working: LiveRing(width: size < 10 ? 1.6 : 2).frame(width: size, height: size)
        case .past: Circle().fill(Color.primary.opacity(0.18)).frame(width: 5, height: 5)
        default: Image(systemName: SessionText.symbol(activity)).font(.system(size: size)).foregroundStyle(SessionText.color(activity))
        }
    }
}
