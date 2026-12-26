import ProjectControlCore
import SwiftUI

/// Puts many sessions in projects at once. Sessions whose folder already says
/// which project they belong to never appear here.
struct SortSessionsView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @Environment(\.dismiss) private var dismiss
    /// The checked sessions. A search that hides a row leaves its check alone.
    @State private var selection = Set<String>()
    /// The row clicked last: a click with Shift checks everything from there.
    @State private var lastClicked: String?
    @State private var search = ""
    @State private var provider: AgentProvider?

    init(model: PortfolioModel) { self.model = model; sessions = model.sessions }

    private var rows: [AgentSessionRecord] {
        sessions.today.unplaced.filter { session in
            (provider == nil || session.provider == provider)
                && (search.isEmpty || (session.title + " " + session.folder).localizedCaseInsensitiveContains(search))
        }
    }
    private var selected: [AgentSessionRecord] { sessions.today.unplaced.filter { selection.contains($0.id) } }
    private var count: String {
        let hidden = selected.count - rows.count { selection.contains($0.id) }
        return "\(selected.count) checked" + (hidden == 0 ? "" : ", \(hidden) not shown here")
    }
    /// The one folder, or the Git repository around it, that the whole
    /// selection ran in, if it can become a project.
    private var folder: String? {
        let folders = Set(selected.map { PortfolioModel.repositoryRoot(of: $0.folder) ?? $0.folder })
        guard folders.count == 1, let folder = folders.first, Self.canBecomeProject(folder, roots: model.approvedRoots) else { return nil }
        return folder
    }

    /// The home folder and the folders that hold the projects are too broad to
    /// be one project.
    static func canBecomeProject(_ folder: String, roots: [URL]) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        return folder != "/" && !home.hasPrefix(folder) && !roots.contains { $0.path == folder || $0.path.hasPrefix(folder + "/") }
            && FileManager.default.fileExists(atPath: folder)
    }

    var body: some View {
        SheetFrame(title: "Put sessions in projects", subtitle: "These ran outside every project folder. Check some of them and choose their project. Project Control remembers it.") {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField("Search titles and folders", text: $search).textFieldStyle(.roundedBorder)
                    Picker("Tool", selection: $provider) {
                        Text("Both tools").tag(Optional<AgentProvider>.none)
                        ForEach(AgentProvider.allCases) { Text(ToolTag.shortName($0)).tag(Optional($0)) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }.padding(.horizontal, 22).padding(.vertical, 8)
                if rows.count > 1 { everyRow.padding(.horizontal, 10).padding(.bottom, 4); Divider() }
                // Not a List: it would keep a strip at both ends of a row to
                // itself, and a click there would drop the other checks.
                ScrollView {
                    LazyVStack(spacing: 2) { ForEach(rows) { row($0) } }.padding(10)
                }
                .overlay {
                    if rows.isEmpty {
                        ContentUnavailableView(sessions.today.unplaced.isEmpty ? "Every session has a project" : "No matching sessions",
                            systemImage: "checkmark.circle")
                    }
                }
            }
        } actions: {
            if !selected.isEmpty { Text(count).foregroundStyle(.secondary).monospacedDigit() }
            if !sessions.state.hidden.isEmpty {
                Button("Show \(sessions.state.hidden.count) hidden") { sessions.showHidden() }.buttonStyle(.link)
            }
            Spacer()
            Button("Hide") { sessions.hide(selected); selection = [] }.disabled(selected.isEmpty).help("Takes them off the lists. They stay in their tool.")
            if let folder {
                Button("Make “\(AgentSessionRecord.folderName(folder))” a project") {
                    selection = []
                    Task { await model.makeProject(of: folder) }
                }
            }
            Menu("Put in project") {
                ForEach(sessions.projectChoices) { project in
                    Button(model.projectName(project.id)) {
                        sessions.assign(selected, to: project.id)
                        selection = []
                    }
                }
            }.fixedSize().disabled(selected.isEmpty || sessions.today.projects.isEmpty)
                .accessibilityIdentifier("project-control.sort-sessions.assign")
            // Not the default button: Return in the search field would close the sheet.
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
        }
        .frame(width: 780, height: 600)
        .accessibilityIdentifier("project-control.sort-sessions")
    }

    /// Checks or unchecks everything that the search and the tool leave.
    private var everyRow: some View {
        let shown = Set(rows.map(\.id)), state = CheckMark.State(checked: selection.intersection(shown).count, of: shown.count)
        return Button { selection = state == .all ? selection.subtracting(shown) : selection.union(shown) } label: {
            HStack(spacing: 10) {
                CheckMark(state: state)
                Text(search.isEmpty && provider == nil ? (rows.count == 1 ? "1 session" : "All \(rows.count) sessions") : rows.count == 1 ? "The one shown here" : "All \(rows.count) shown here").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.padding(.vertical, 7).padding(.horizontal, 12)
        }
        .buttonStyle(RowButtonStyle()).accessibilityAddTraits(.isToggle).accessibilityValue(state.spoken)
        .accessibilityIdentifier("project-control.sort-sessions.all")
    }

    /// The whole row is the check box.
    private func row(_ session: AgentSessionRecord) -> some View {
        let state: CheckMark.State = selection.contains(session.id) ? .all : .none
        return HStack(spacing: 0) {
            Button {
                selection = Self.checked(selection, clicking: session.id, after: lastClicked, in: rows.map(\.id), withShift: NSEvent.modifierFlags.contains(.shift))
                lastClicked = session.id
            } label: {
                HStack(spacing: 10) {
                    CheckMark(state: state)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title).lineLimit(1).help(session.title)
                        HStack(spacing: 8) {
                            ToolTag(provider: session.provider)
                            Text(Self.shortPath(session.folder)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 12)
                    if let date = SessionText.date(session) { Text(TimeText.ago(date)).font(.callout).foregroundStyle(.secondary) }
                }.padding(.vertical, 7).padding(.horizontal, 12)
            }
            .buttonStyle(RowButtonStyle()).accessibilityAddTraits(.isToggle)
            .accessibilityLabel("\(session.title), \(ToolTag.shortName(session.provider)), \(Self.shortPath(session.folder))").accessibilityValue(state.spoken)
            if let suggestion = sessions.today.suggestions[session.id] {
                Button("Put in \(model.projectName(suggestion))") { sessions.assign([session], to: suggestion) }.controlSize(.small).padding(.trailing, 12)
            }
        }
        .background(state == .all ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
    }

    /// What is checked after a click on a row: the click turns that row around,
    /// and with Shift it checks every row from the one clicked before.
    static func checked(_ checked: Set<String>, clicking row: String, after last: String?, in order: [String], withShift: Bool) -> Set<String> {
        if withShift, let last, let start = order.firstIndex(of: last), let end = order.firstIndex(of: row) {
            return checked.union(order[min(start, end)...max(start, end)])
        }
        return checked.symmetricDifference([row])
    }

    static func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shown = ApplicationVisibleText.shown(path)
        return shown == home ? "Home folder" : (shown.hasPrefix(home + "/") ? "~" + shown.dropFirst(home.count) : shown)
    }
}

/// A round check box, like the one on a task.
struct CheckMark: View {
    enum State {
        case none, some, all
        init(checked: Int, of count: Int) { self = checked == 0 ? .none : checked < count ? .some : .all }
        var spoken: String { switch self { case .none: "Not checked"; case .some: "Partly checked"; case .all: "Checked" } }
    }

    let state: State

    var body: some View {
        Image(systemName: state == .all ? "checkmark.circle.fill" : state == .some ? "minus.circle.fill" : "circle").font(.system(size: 16))
            .foregroundStyle(state == .none ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
    }
}
