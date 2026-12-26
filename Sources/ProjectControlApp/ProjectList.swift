import Foundation
import ProjectControlCore

/// The projects of the sidebar, each once: those that wait for the owner,
/// those that work, and the others. What is said below a name is what goes on
/// there, and so is what a click opens.
struct ProjectList: Equatable {
    struct Row: Identifiable, Equatable {
        /// Nil for a folder outside every project.
        var item: ProjectToday?
        var folder = ""
        /// What goes on in it, the most urgent first.
        var tasks: [AgentSessionRecord] = []
        var id: SidebarItem { item.map { .project($0.id) } ?? .folder(folder) }
        var name: String { item?.project.displayName ?? SessionText.place(folder) }
        var needsOwner: Bool { tasks.first.map { $0.activity != .working } ?? false }
    }
    enum Order: String, CaseIterable { case activity, name }
    /// Where the window keeps how the projects are listed.
    static let orderKey = "sidebarProjectOrder", showsAllKey = "sidebarShowsAllProjects"

    private(set) var waiting: [Row] = []
    private(set) var working: [Row] = []
    private(set) var quiet: [Row] = []
    /// How many are left out: nothing happened in them lately.
    private(set) var olderCount = 0

    /// A project is listed while something happened in it this recently.
    static let recentDays = 14
    /// Shown even when nothing happened anywhere for weeks.
    static let fewest = 10

    /// `open` is what the owner looks at, which is always listed.
    init(_ today: PortfolioToday, choices: CommandState = CommandState(), open: SidebarItem? = nil, showsAll: Bool = false,
         order: Order = .activity, now: Date = Date()) {
        let loose = Dictionary(grouping: AgentSessionRecord.goingOn(today.unplaced, unseen: today.news.filter { today.projectBySession[$0.id] == nil }), by: \.folder)
        let rows = today.projects.map { Row(item: $0, tasks: $0.goingOn) } + loose.map { Row(folder: $0.key, tasks: $0.value) }
        waiting = rows.filter(\.needsOwner).sorted(by: Self.isMoreUrgent)
        // Sessions write all the time. By name, no row changes its place for it.
        working = rows.filter { !$0.tasks.isEmpty && !$0.needsOwner }.sorted(by: Self.isBefore)

        let since = now.addingTimeInterval(-Double(Self.recentDays) * 86_400), pinned = choices.pinnedProjects
        func isPinned(_ row: Row) -> Bool { row.item.map { pinned.contains($0.id.rawValue) } ?? false }
        let idle = rows.filter { $0.tasks.isEmpty && ($0.id == open || !choices.hiddenProjects.contains($0.item?.id.rawValue ?? "")) }
        var listed = showsAll ? idle : idle.filter { row in
            row.id == open || isPinned(row) || (row.item?.lastActivityAt ?? .distantPast) > since || row.item?.openTasks.isEmpty == false
        }
        if listed.isEmpty { listed = Array(idle.prefix(Self.fewest)) }
        olderCount = idle.count - listed.count
        // The projects come with the one worked on last at the top.
        if order == .name { listed.sort(by: Self.isBefore) }
        quiet = pinned.compactMap { id in listed.first { $0.item?.id.rawValue == id } } + listed.filter { !isPinned($0) }
        if case let .folder(folder)? = open, loose[folder] == nil { quiet.append(Row(folder: folder)) }
    }

    var rows: [Row] { waiting + working + quiet }
    func row(_ id: SidebarItem) -> Row? { rows.first { $0.id == id } }

    /// The row so many places below, around at the ends. From a page that is no
    /// project it begins at the top or at the bottom.
    func next(to id: SidebarItem, by step: Int) -> SidebarItem? {
        let rows = rows
        guard !rows.isEmpty else { return nil }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return (step > 0 ? rows.first : rows.last)?.id }
        return rows[(index + step % rows.count + rows.count) % rows.count].id
    }

    private static func isBefore(_ left: Row, _ right: Row) -> Bool {
        let order = left.name.localizedStandardCompare(right.name)
        return order == .orderedSame ? left.key < right.key : order == .orderedAscending
    }

    private static func isMoreUrgent(_ left: Row, _ right: Row) -> Bool {
        func rank(_ row: Row) -> Int { switch row.tasks.first?.activity { case .needsAnswer: 0; case .failed: 1; default: 2 } }
        let ranks = (rank(left), rank(right))
        if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
        let dates = [left, right].map { $0.tasks.first.flatMap(SessionText.date) ?? .distantPast }
        return dates[0] != dates[1] ? dates[0] > dates[1] : isBefore(left, right)
    }
}

private extension ProjectList.Row {
    /// Tells rows with one name apart.
    var key: String { item?.id.rawValue ?? folder }
}

extension ProjectList.Row {
    /// "atlas, 1 waiting for you: Fix the tile seams", for VoiceOver.
    func spoken(as name: String) -> String {
        func part(_ tasks: [AgentSessionRecord], _ words: String) -> String? {
            tasks.isEmpty ? nil : "\(tasks.count) \(words): " + tasks.map(\.title).joined(separator: ", ")
        }
        return [name, part(tasks.filter { $0.activity == .needsAnswer }, "waiting for you"), part(tasks.filter { $0.activity == .failed }, "failed"),
                part(tasks.filter { $0.activity == .finished }, "finished"), part(tasks.filter { $0.activity == .working }, "working")]
            .compactMap { $0 }.joined(separator: "; ")
    }
}
