import ProjectControlCore
import SwiftUI

/// Command-K: goes to any session, project, or page by a few letters of its
/// name.
struct QuickSwitcher: View {
    let model: PortfolioModel
    let close: () -> Void
    @State private var search = ""
    @State private var chosen = 0
    @FocusState private var isFocused: Bool

    struct Item: Identifiable {
        enum Mark { case none, session(AgentSessionRecord, ProjectSnapshot?), project(ProjectToday), symbol(String) }
        let id: String, title: String, detail: String, mark: Mark
        /// What the letters are looked for in.
        let text: String
        /// It is what counts now.
        var isOn = false
        let open: @MainActor () -> Void
        var hasMark: Bool { if case .none = mark { false } else { true } }
        /// In small letters and with single spaces.
        func isCalled(_ name: String) -> Bool { title.lowercased() == name || id.lowercased() == name }
    }

    static let limit = 40

    /// What needs the owner first, then what is running, then the newest.
    static func items(_ model: PortfolioModel) -> [Item] {
        [Item(id: "new", title: "New session", detail: "", mark: .symbol("square.and.pencil"), text: "new session start prompt", open: { model.newSession() }),
         Item(id: "all", title: "Command all projects", detail: "", mark: .symbol("square.stack.3d.up"), text: "command all projects manager everywhere", open: { model.commandAll() })]
            + sessions(model) + projects(model) + model.pages.map { page in
                Item(id: "page/" + page.rawValue, title: page.title, detail: "Page", mark: .symbol(page.systemImage), text: page.title + " page", open: { model.open(page) })
            }
    }

    /// Of everywhere, or of one place, where its name need not be said. A pinned
    /// one stands before others that are over, too.
    static func sessions(_ model: PortfolioModel, in place: SidebarItem? = nil) -> [Item] {
        let sessions = model.sessions, today = sessions.today, pinned = Set(model.center.choices.pinned)
        let listed = switch place {
        case let .project(id): today.projects.first { $0.id == id }?.sessions ?? []
        case let .folder(folder): today.unplaced.filter { $0.folder == folder }
        case .page, nil: today.projects.flatMap(\.sessions) + today.unplaced
        }
        let ordered = listed.sorted { left, right in
            let ranks = (rank(left.activity), rank(right.activity)), pins = (pinned.contains(left.id), pinned.contains(right.id))
            if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
            return pins.0 != pins.1 ? pins.0 : (SessionText.date(left) ?? .distantPast) > (SessionText.date(right) ?? .distantPast)
        }
        let projects = Dictionary(today.projects.map { ($0.id, $0.project) }, uniquingKeysWith: { first, _ in first })
        return ordered.map { session in
            let project = sessions.project(for: session).flatMap { projects[$0] }, name = place == nil ? project.map { model.projectName($0.id) } : nil
            return Item(id: session.id, title: session.title, detail: [name, ToolTag.shortName(session.provider), SessionText.status(session)].compactMap { $0 }.joined(separator: " · "),
                mark: .session(session, project), text: [session.title, name, session.provider.displayName, session.branch].compactMap { $0 }.joined(separator: " "), open: { sessions.open(session) })
        }
    }

    static func projects(_ model: PortfolioModel) -> [Item] {
        model.sessions.today.projects.map { project in
            Item(id: "project/" + project.id.rawValue, title: model.projectName(project.id), detail: "Project", mark: .project(project), text: model.projectName(project.id) + " project", open: { model.show(project.id) })
        }
    }

    private static func rank(_ activity: AgentSessionActivity) -> Int { switch activity { case .needsAnswer: 0; case .working: 1; default: 2 } }

    /// Every word must be in it. The one that is called just that comes first,
    /// then those whose names begin with the first word.
    static func matches(_ search: String, in items: [Item]) -> [Item] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init), whole = words.joined(separator: " ")
        guard let first = words.first else { return Array(items.prefix(limit)) }
        let found = items.filter { item in let text = item.text.lowercased(); return words.allSatisfy(text.contains) }
        func rank(_ item: Item) -> Int { item.isCalled(whole) ? 0 : item.title.lowercased().hasPrefix(first) ? 1 : 2 }
        return Array((0...2).flatMap { number in found.filter { rank($0) == number } }.prefix(limit))
    }

    /// The one that is meant beyond doubt: it alone is called just that, or it
    /// alone matches.
    static func meant(_ search: String, in items: [Item]) -> Item? {
        let found = matches(search, in: items), whole = search.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !whole.isEmpty else { return nil }
        let named = found.filter { $0.isCalled(whole) }
        return named.count == 1 ? named[0] : found.count == 1 ? found[0] : nil
    }

    var body: some View {
        let shown = Self.matches(search, in: Self.items(model)), selected = min(chosen, max(0, shown.count - 1))
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Go to a session, project, or page", text: $search).textFieldStyle(.plain).font(.system(size: 17)).focused($isFocused)
                    .onSubmit { open(shown, selected) }
                    .onKeyPress(.downArrow) { chosen = min(selected + 1, shown.count - 1); return .handled }
                    .onKeyPress(.upArrow) { chosen = max(selected - 1, 0); return .handled }
                    .onKeyPress(.escape) { close(); return .handled }
                    .accessibilityIdentifier("project-control.switcher.search")
            }.padding(.horizontal, 16).frame(height: 52)
            Divider()
            if shown.isEmpty { Text("Nothing matches.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(28) }
            else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                                row(item, isOn: index == selected).id(item.id).onTapGesture { open(shown, index) }
                                    .accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
                            }
                        }.padding(6)
                    }
                    .onChange(of: selected) { if shown.indices.contains(selected) { proxy.scrollTo(shown[selected].id) } }
                }.frame(height: min(430, CGFloat(shown.count) * 45 + 12))
            }
        }
        .frame(width: 620).background(Palette.panel, in: shape).clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.14)) }.shadow(color: .black.opacity(0.28), radius: 40, y: 16)
        .onAppear { isFocused = true }
        .onChange(of: search) { chosen = 0 }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.switcher")
    }

    private func open(_ items: [Item], _ index: Int) {
        guard items.indices.contains(index) else { return }
        close(); items[index].open()
    }

    private func row(_ item: Item, isOn: Bool) -> some View {
        HStack(spacing: 11) {
            switch item.mark {
            case .none: EmptyView()
            case let .session(session, project):
                if let project { Beacon(session, in: project, size: 26) } else { LooseMark(size: 26, isLive: session.activity == .working, signal: Beacon.signal(session.activity)) }
            case let .project(project): Beacon(project, size: 26)
            case let .symbol(name): Image(systemName: name).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 26, height: 26)
            }
            Text(item.title).lineLimit(1)
            Spacer(minLength: 12)
            Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10).frame(height: 44)
        .background(isOn ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
