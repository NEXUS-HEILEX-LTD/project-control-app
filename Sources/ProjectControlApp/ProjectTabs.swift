import AppKit
import ProjectControlCore
import SwiftUI

/// A session that is at hand in its project: something goes on in it, or the
/// owner opened it here.
struct SessionTab: Identifiable, Equatable {
    /// Stays the same when the tool gives a new session its own ID.
    let id: String
    var title: String
    var provider: AgentProvider
    /// `past` as long as nothing goes on in it.
    var activity = AgentSessionActivity.past
    var startedAt: Date?
    /// It is open here, so it can be put away.
    var closes = false
    /// As the lists have it. Nil for a session that nothing was sent in yet.
    var record: AgentSessionRecord?

    /// In the order they began: a tab keeps its place whatever happens in it,
    /// and a new one comes last.
    static func isBefore(_ left: SessionTab, _ right: SessionTab) -> Bool {
        let dates = (left.startedAt ?? .distantFuture, right.startedAt ?? .distantFuture)
        return dates.0 != dates.1 ? dates.0 < dates.1 : left.id < right.id
    }
}

extension PortfolioModel {
    /// Where the owner is. A session counts as its project.
    var place: SidebarItem {
        if let session = openSession { return place(of: session) }
        if let session = openCloudSession { return place(of: session) }
        return selection == .projects ? openProjectID.map(SidebarItem.project) ?? .page(.projects) : .page(selection)
    }

    func place(of session: LiveSession) -> SidebarItem {
        sessions.project(in: session.folder, id: session.recordID).map { .project($0.id) } ?? .folder(session.folder)
    }

    /// The sessions at hand in a project, or in a folder outside every project.
    func tabs(in place: SidebarItem) -> [SessionTab] {
        let listed: [AgentSessionRecord], goingOn: [AgentSessionRecord]
        switch place {
        case .page: return []
        case let .project(id):
            let item = sessions.today.projects.first { $0.id == id }
            listed = item?.sessions ?? []; goingOn = item?.goingOn ?? []
        case let .folder(folder):
            listed = sessions.today.unplaced.filter { $0.folder == folder }
            goingOn = AgentSessionRecord.goingOn(listed, unseen: listed.filter(sessions.state.isNews))
        }
        var tabs = goingOn.map { record in
            let live = center.session(record.id)
            return SessionTab(id: live?.id ?? record.id, title: live?.title ?? record.title, provider: record.provider, activity: record.activity,
                startedAt: live?.madeAt ?? record.startedAt ?? live?.startedAt, closes: live != nil, record: record)
        }
        for session in center.sessions where self.place(of: session) == place && !tabs.contains(where: { $0.id == session.id }) {
            // One that only gets ready while the owner writes elsewhere is no
            // session yet.
            guard !session.isBlank || session.id == openSessionID || !session.draft.isEmpty else { continue }
            let record = listed.first { $0.id == session.recordID }
            tabs.append(SessionTab(id: session.id, title: session.title, provider: session.provider, startedAt: session.madeAt ?? record?.startedAt ?? session.startedAt, closes: true, record: record))
        }
        if let tab = openCloudTab(in: place, beside: tabs) { tabs.append(tab) }
        return tabs.sorted(by: SessionTab.isBefore)
    }

    func open(_ tab: SessionTab) {
        if let record = tab.record { sessions.open(record) } else if let session = center.session(tab.id) { show(session) }
    }

    /// Goes to the tab beside the one that is open, and around at the ends. The
    /// project's own page is the first.
    func moveTab(by step: Int) {
        let place = place, tabs = tabs(in: place)
        var stops: [() -> Void] = tabs.map { tab in { self.open(tab) } }
        var index = tabs.firstIndex { $0.id == openSessionID }
        if case let .project(id) = place {
            var pages = [{ self.show(id) }]
            if hasManager(id) { pages.append { self.showManager(about: id) } }
            stops = pages + stops
            index = index.map { $0 + pages.count } ?? (openSessionID == nil && projectPart == .manager && pages.count > 1 ? 1 : 0)
        }
        guard let index, stops.count > 1 else { return }
        stops[(index + step + stops.count) % stops.count]()
    }

    /// Whether a project shows the page of its Manager: where it can be asked, or
    /// was before.
    func hasManager(_ project: ProjectID) -> Bool { center.isOn || !fleet.managers.earlier(about: project).isEmpty }
}

/// The pages of one project in a line above them: what it is, its sessions, and
/// the records behind it. The same line stands above each of them, so going
/// from one to the next moves nothing.
struct ProjectTabs: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let place: SidebarItem

    static let height: CGFloat = 38

    init(model: PortfolioModel, place: SidebarItem) { self.model = model; sessions = model.sessions; self.place = place }

    private var project: ProjectID? { if case let .project(id) = place { id } else { nil } }
    private var folder: String? {
        switch place {
        case .page: nil
        case let .folder(folder): folder
        case let .project(id): sessions.today.projects.first { $0.id == id }.flatMap { ProjectFolders.main($0, model) }
        }
    }

    var body: some View {
        let tabs = model.tabs(in: place), openID = model.openSession?.id ?? model.openCloudSession?.recordID
        HStack(spacing: 4) {
            if let project {
                PageTab(title: "Overview", isOpen: openID == nil && model.projectPart == .overview) { model.show(project) }
                    .help("The project: its sessions, its files, its tasks").accessibilityIdentifier("project-control.tab.overview")
                if model.hasManager(project) {
                    PageTab(title: "Manager", isOpen: openID == nil && model.projectPart == .manager) { model.showManager(about: project) }
                        .help("Knows this project, looks into its files, and gives the work to its sessions").accessibilityIdentifier("project-control.tab.manager")
                }
                if !tabs.isEmpty { Divider().frame(height: 16).padding(.horizontal, 2) }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) { ForEach(tabs) { tab in SessionTabView(tab: tab, isOpen: tab.id == openID, model: model).id(tab.id) } }
                        .frame(height: Self.height)
                }
                .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: tabs.reduce(0) { $0 + SessionTabView.width($1.title) + 4 })
                .task(id: openID) { if let openID { proxy.scrollTo(openID) } }
            }
            if let folder { NewTabButton(model: model, folder: folder) }
            Spacer(minLength: 8)
            if let project {
                PageTab(title: "Setup", isOpen: openID == nil && model.projectPart == .setup, news: model.center.context(of: project).proposed.count) { model.show(project, .setup) }
                    .help("What its sessions are told and start with, and what goes on by itself").accessibilityIdentifier("project-control.tab.setup")
                PageTab(title: "Evidence", isOpen: openID == nil && model.projectPart == .evidence) { model.show(project, .evidence) }
                    .help("The records behind a release decision: reported states, your decisions, and where they come from")
                    .accessibilityIdentifier("project-control.tab.evidence")
            }
        }
        .padding(.horizontal, Metrics.pageMargin - 10).frame(height: Self.height).frame(maxWidth: .infinity)
        .background(Palette.canvas)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain).accessibilityLabel("Pages of this project").accessibilityIdentifier("project-control.tabs")
    }
}

/// How a tab looks: raised while it is open, and lit up under the pointer.
private struct TabLook: ViewModifier {
    let isOpen: Bool
    @Binding var isHovered: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        content.frame(height: 27)
            .background(isOpen ? Palette.panel : (isHovered ? Palette.hover : .clear), in: shape)
            .overlay { if isOpen { shape.strokeBorder(Color.primary.opacity(0.12)) } }
            .contentShape(shape).onHover { isHovered = $0 }
    }
}

private struct PageTab: View {
    let title: String
    let isOpen: Bool
    /// So much waits there for the owner's word.
    var news = 0
    let open: () -> Void
    @State private var isHovered = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Text(title).font(.callout.weight(isOpen ? .medium : .regular)).foregroundStyle(isOpen ? .primary : .secondary)
                if news > 0 { Text("\(news)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.needsYou).accessibilityLabel("\(news) waiting for you") }
            }.fixedSize().padding(.horizontal, 10).modifier(TabLook(isOpen: isOpen, isHovered: $isHovered))
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

private struct SessionTabView: View {
    let tab: SessionTab
    let isOpen: Bool
    let model: PortfolioModel
    @State private var isHovered = false

    /// As wide as its title, within limits. A tab in a line that scrolls has to
    /// know it by itself.
    static func width(_ title: String) -> CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)]).width
        return min(224, max(78, text.rounded(.up) + 48))
    }

    var body: some View {
        Button { model.open(tab) } label: {
            HStack(spacing: 7) {
                sign.frame(width: 14)
                Text(tab.title).font(.callout.weight(isOpen ? .medium : .regular)).foregroundStyle(isOpen ? .primary : .secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(width: Self.width(tab.title)).modifier(TabLook(isOpen: isOpen, isHovered: $isHovered))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if isHovered, tab.closes, tab.activity == .past {
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 18, height: 18)
                        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 7).help("Close it here. It stays in the list.").accessibilityHidden(true)
            }
        }
        .help(help)
        .contextMenu { menu }
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityAction(named: "Close") { if tab.closes { close() } }
        .accessibilityIdentifier("project-control.tab.session.\(tab.id)")
    }

    private var spoken: String { tab.title + ", " + (tab.record.map(SessionText.state) ?? "not begun") }
    private var help: String {
        let state = tab.record.map(SessionText.status)
        return tab.title + "\n" + tab.provider.displayName + (state.map { ", " + $0 } ?? "")
    }

    @ViewBuilder private var sign: some View {
        // The sign makes room for the button that closes the tab.
        if isHovered, tab.closes, tab.activity == .past { Color.clear }
        else if tab.activity == .past { Image(systemName: tab.record?.isInCloud == true ? "cloud" : ToolTag.symbol(tab.provider)).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }
        else { SessionSign(activity: tab.activity, size: 11) }
    }

    private func close() { if let session = model.center.session(tab.id) { model.close(session) } }

    @ViewBuilder private var menu: some View {
        if let record = tab.record { SessionMenu(session: record, model: model, sessions: model.sessions) }
        if tab.closes {
            Divider()
            Button("Close here") { close() }
            Button("Close the others that are idle") {
                for other in model.tabs(in: model.place) where other.id != tab.id && other.closes && other.activity == .past {
                    if let session = model.center.session(other.id) { model.close(session) }
                }
            }
        }
    }
}

/// Starts a session beside the others, with the tool used last in this place.
private struct NewTabButton: View {
    let model: PortfolioModel
    let folder: String
    @State private var isHovered = false
    var body: some View {
        Button { model.newSession(in: folder) } label: {
            Image(systemName: "plus").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 27).modifier(TabLook(isOpen: false, isHovered: $isHovered))
        }
        .buttonStyle(.plain).help("New session here (Command-N)").accessibilityLabel("New session here")
        .contextMenu { ForEach(AgentProvider.allCases.reversed()) { tool in Button("New session with \(tool.displayName)") { model.newSession(tool, in: folder) } } }
        .accessibilityIdentifier("project-control.tab.new")
    }
}
