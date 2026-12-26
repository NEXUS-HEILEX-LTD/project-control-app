import AppKit
import Observation
import ProjectControlCore
import SwiftUI

/// The command line of Home or of a project: what it says, which projects it
/// goes to, and who works on it. One prompt can go to several projects, and to
/// both tools at once.
@MainActor @Observable
final class StartDesk {
    let draft = Draft()
    /// What the owner runs from this line. It goes along when a session starts.
    let shell: OwnerShell
    /// The folders it goes to. The first one decides which files and commands
    /// are offered.
    private(set) var folders: [String] = []
    private(set) var tools: [AgentProvider] = []
    private var chosen: [AgentProvider: SessionSettings] = [:]
    /// How the choice of all of them is called.
    static func all(_ count: Int) -> String { count == 1 ? "1 project" : "All \(count) projects" }
    /// Gets ready while the owner writes: it knows the commands, and the first
    /// answer comes sooner.
    private(set) var warm: LiveSession?
    /// Goes up when the prompt should take the keyboard.
    private(set) var focusCount = 0
    /// The next prompt runs in the cloud. Then nothing gets ready on this Mac.
    var isForCloud = false { didSet { keepWarm() } }
    @ObservationIgnored private unowned let center: CommandCenter
    /// Where the text is kept that was not sent.
    @ObservationIgnored private let key: String
    @ObservationIgnored private var didChooseTool = false
    @ObservationIgnored private var didChooseFolder = false
    @ObservationIgnored private var didRecall = false

    init(center: CommandCenter, key: String = CommandState.startPage) { self.center = center; self.key = key; shell = OwnerShell(center: center) }

    var tool: AgentProvider { tools.first ?? center.preferredTool(in: folders.first) }
    var shownTools: [AgentProvider] { tools.isEmpty ? [tool] : tools }
    var count: Int { folders.count * shownTools.count }
    func settings(_ tool: AgentProvider) -> SessionSettings { chosen[tool] ?? center.choices.startSettings(tool) }

    /// Home's line speaks to all projects, unless the owner chose some. A
    /// command for the shell needs a folder and never goes to all.
    var isForAll: Bool { isHome && !draft.isShell && center.fleet?.speaksToAll == true }
    private var isHome: Bool { key == CommandState.startPage }

    func focus() { focusCount += 1 }

    /// What was typed here and not sent is there again after a restart.
    func recall() {
        guard !didRecall else { return }
        didRecall = true
        if draft.isEmpty { draft.text = center.choices.drafts[key] ?? "" }
    }

    func keep() {
        guard didRecall, center.choices.drafts[key] ?? "" != draft.text else { return }
        center.update { $0.keepDraft(draft.text, for: key) }
    }

    func choose(folders: [String]) {
        didChooseFolder = !folders.isEmpty
        if isHome, didChooseFolder, !draft.isShell { center.fleet?.ask(all: false) }
        place(folders)
    }

    func chooseAll() { center.fleet?.ask(all: true); keepWarm() }

    /// Where it goes as long as the owner chose nothing. What is being written
    /// already never goes elsewhere.
    func offer(_ folders: [String]) {
        guard !didChooseFolder, !folders.isEmpty, folders != self.folders, self.folders.isEmpty || draft.isEmpty else { return }
        place(folders)
    }

    private func place(_ folders: [String]) {
        self.folders = folders
        // The tool last used in a folder comes with it, until one is chosen.
        if !didChooseTool { tools = [] }
        keepWarm()
    }

    func toggle(folder: String) {
        choose(folders: folders.contains(folder) ? folders.filter { $0 != folder } : folders + [folder])
    }

    func choose(tools: [AgentProvider]) { self.tools = tools; didChooseTool = true; keepWarm() }

    func change(_ settings: SessionSettings) {
        for tool in shownTools {
            var next = settings
            // Each tool has models of its own.
            if tool != self.tool { next.model = self.settings(tool).model; next.effort = self.settings(tool).effort }
            chosen[tool] = next
        }
        warm?.change(self.settings(tool))
    }

    /// Called when the owner begins to write, and when the target changes. The
    /// one that is kept ready is no session of the owner's yet: no other page
    /// shows it, so it can go when another one is needed.
    func keepWarm() {
        if let warm, isForAll || isForCloud || prepared(tool, in: folders.first) == nil { self.warm = nil; center.discard(warm) }
        guard warm == nil, draft.hasPrompt, !draft.isShell, !isForAll, !isForCloud, center.isOn, let folder = folders.first else { return }
        let session = center.new(tool, in: folder, settings: settings(tool))
        warm = session
        session.prepare()
    }

    private func prepared(_ tool: AgentProvider, in folder: String?) -> LiveSession? {
        guard let warm, let folder, warm.isBlank, warm.provider == tool, warm.folder == SessionListingState.canonicalFolder(folder) else { return nil }
        return warm
    }

    func run(_ command: String, in folders: [String]) {
        center.ran(command)
        if OwnerShell.clears(command) { shell.clear() } else { for folder in folders { shell.run(command, in: folder) } }
    }
    /// Once more, and where it ran.
    func runAgain(_ run: ShellRun) {
        center.ran(run.command)
        shell.again(run, in: run.root)
    }

    /// Another project than the line stands for: named in the prompt, and not
    /// chosen. Full access was not given to that one.
    func go(to folders: [String]) {
        for tool in shownTools { chosen[tool] = center.copied(settings(tool)) }
        choose(folders: folders)
    }

    /// Gives the command to the Manager, who divides it among all projects.
    private func give() {
        guard center.isOn, draft.hasWords, let fleet = center.fleet else { return }
        let text = draft.text, pictures = draft.pictures
        // The cloud is chosen for one command, and not for the next one.
        if SignIn.isCommand(text) { fleet.signIn() } else { fleet.give(text, pictures, inCloud: isForCloud); draft.pictures = []; isForCloud = false }
        draft.text = ""
        keep()
    }

    /// Starts a session for every project and tool, each with the same prompt.
    /// A command runs once in every project.
    func send() -> [LiveSession] {
        if isForAll { give(); return [] }
        guard draft.isReady, !draft.isShell || !folders.isEmpty else { return [] }
        if let command = draft.takeCommand() {
            run(command, in: folders)
            return []
        }
        guard center.isOn else { return [] }
        if draft.pictures.isEmpty, SignIn.isCommand(draft.text) {
            draft.text = ""; keep()
            for tool in shownTools { center.openSignIn(tool) }
            return []
        }
        guard !folders.isEmpty else { return [] }
        let text = draft.text, pictures = draft.pictures
        draft.text = ""; draft.pictures = []
        keep()
        var started: [LiveSession] = []
        for folder in folders {
            let made = shownTools.map { prepared($0, in: folder) ?? center.new($0, in: folder, settings: settings($0)) }
            // What still runs goes to the last one, and the others wait for it too.
            for session in made { shell.move(folder, to: session.shell, as: session.folder, isCopy: session !== made.last) }
            for session in made { session.send(text: text, pictures: pictures, beside: session === made.last ? nil : made.last) }
            started += made
        }
        if let warm, !started.contains(where: { $0 === warm }) { center.discard(warm) }
        warm = nil; chosen = [:]; tools = []; didChooseTool = false; didChooseFolder = true
        if folders.count > 1 { folders = Array(folders.prefix(1)) }
        return started
    }
}

/// The command line at the foot of Home and of every project. What is written
/// here starts a session, and the line says where and with which tool.
struct PromptLine: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let center: CommandCenter
    let desk: StartDesk
    /// Nil on Home, where the line itself chooses the project.
    let project: ProjectID?
    @State private var handle = PromptEditor.Handle()
    @State private var isChoosing = false

    init(model: PortfolioModel, project: ProjectID? = nil) {
        self.model = model; self.project = project
        sessions = model.sessions; center = model.center; desk = model.center.desk(for: project)
    }

    /// Where it goes as long as the owner chose nothing.
    private var offered: [String] {
        guard let project else { return ProjectFolders.start(model) }
        return sessions.today.projects.first { $0.id == project }.flatMap { ProjectFolders.main($0, model) }.map { [$0] } ?? []
    }

    var body: some View {
        VStack(spacing: 10) {
            if !desk.shell.runs.isEmpty {
                ShellConsole(shell: desk.shell, name: name) { desk.runAgain($0) }
            }
            CloudNote(cloud: model.cloud, desk: desk)
            Composer(draft: desk.draft, center: center, handle: handle, chips: AnyView(chips)) { desk.isForAll ? allContext : model.cloud.context(context, for: desk) }
        }
            .modifier(Docked())
            .task {
                desk.recall()
                desk.offer(offered)
                handle.focus()
                for tool in desk.shownTools { await center.readModels(tool) }
            }
            .onDisappear { desk.keep() }
            .onChange(of: desk.focusCount) { handle.focus() }
            .onChange(of: sessions.today) { desk.offer(offered) }
    }

    /// On Home the runs of all projects stand together.
    private func name(_ folder: String) -> String? {
        project != nil ? nil : sessions.project(in: folder).map { model.projectName($0.id) } ?? AgentSessionRecord.folderName(folder)
    }

    private var context: ComposerContext {
        let tool = desk.tool
        return ComposerContext(provider: tool, folder: desk.folders.first, settings: desk.settings(tool), commands: (desk.warm?.commands ?? []) + [SignIn.command],
            appCommands: { commands }, models: center.models(tool), toolModel: desk.warm?.toolModel, toolEffort: desk.warm?.toolEffort, placeholder: placeholder,
            history: { written }, recent: { center.typedPrompts.map(\.text) },
            showsModel: desk.shownTools.count == 1, allowsFullAccess: center.allowsFullAccess,
            blocked: desk.folders.isEmpty ? (project == nil ? "Choose a project first." : "This project has no folder on this Mac.")
                : (center.isOn ? nil : "Allow Project Control to run Codex and Claude Code first."),
            shell: desk.folders.first.map { .init(root: $0, folder: desk.shell.folder(from: $0), count: desk.folders.count, history: center.ranCommands) },
            runs: desk.shell.untold.filter { desk.folders.contains($0.root) }, share: { desk.shell.share($0, $1) },
            projects: { ProjectTag.all(model) }, dispatch: { dispatch($0, $1) }, staysHere: project != nil, show: { model.show($0) },
            change: { desk.change($0) }, send: { _ in start() }, began: { desk.keepWarm() },
            interrupt: { desk.shell.interrupt() }, background: { desk.shell.background() })
    }

    /// While the line speaks to all projects, it goes to the Manager and not to
    /// a session. "!" still runs in the project that was chosen last.
    private var allContext: ComposerContext {
        let fleet = model.fleet!, hasWords = desk.draft.hasWords || desk.draft.pictures.isEmpty, canGo = !desk.isForCloud || desk.draft.pictures.isEmpty
        return ComposerContext(provider: fleet.settings.tool ?? fleet.thinker, settings: SessionSettings(level: fleet.settings.level), commands: [SignIn.command],
            appCommands: { AppCommand.place(nil, model, folder: nil, project: nil, tool: fleet.thinker) + [AppCommand.tool(fleet), AppCommand.cloud(model.cloud, desk)] },
            placeholder: "Say what should be done in all your projects, or ask about them", history: { center.typedPrompts.map(\.text) }, recent: { center.typedPrompts.map(\.text) },
            showsModel: false, isForAll: true,
            blocked: !center.isOn ? "Allow Project Control to run Codex and Claude Code first." : !canGo ? "Pictures cannot go to the cloud from here. Take them out first." : hasWords ? nil : "Say what should be done with it.",
            shell: desk.folders.first.map { .init(root: $0, folder: desk.shell.folder(from: $0), count: desk.folders.count, history: center.ranCommands) },
            projects: { ProjectTag.all(model) }, dispatch: { dispatch($0, $1) }, staysHere: false, show: { model.show($0) },
            change: { settings in fleet.change { $0.level = settings.level } }, send: { _ in start() },
            interrupt: { desk.shell.interrupt() }, background: { desk.shell.background() })
    }

    /// What the app itself does from here when it is typed.
    private var commands: [AppCommand] {
        let folder = desk.folders.first
        return AppCommand.place(project.map(SidebarItem.project), model, folder: folder, project: project ?? folder.flatMap { sessions.project(in: $0)?.id }, tool: desk.tool) + AppCommand.desk(desk) + [AppCommand.cloud(model.cloud, desk)]
    }

    /// What was sent before, from Home anywhere, from a project there.
    private var written: [String] {
        guard let project else { return center.typedPrompts.map(\.text) }
        return center.typedPrompts.filter { sessions.project(in: $0.folder)?.id == project }.map(\.text)
    }

    /// A prompt that names projects. On Home that is the same as choosing them;
    /// from a project it goes there, and the owner stays.
    private func dispatch(_ projects: [ProjectTag], _ text: String) -> [LiveSession] {
        if project != nil, model.cloud.send(desk, to: projects.compactMap(\.folder), text) { return [] }
        guard project == nil else { return desk.shownTools.flatMap { model.dispatch(text, desk.draft.pictures, to: projects.map(\.id), with: $0, desk.settings($0)) } }
        desk.draft.text = text
        if desk.draft.isEmpty { projects.first.map { model.show($0.id) } } else { desk.go(to: projects.compactMap(\.folder)); start() }
        return []
    }

    private var placeholder: String {
        if desk.count > 1 { return "Say what should be done. \(desk.count) sessions start with it." }
        return "Say what should be done\(project.map { " in " + model.projectName($0) } ?? ""). / commands, @ files, ! shell"
    }

    private func start() {
        if model.cloud.send(desk) { return }
        let started = desk.send()
        // One session is watched; several are followed from here.
        if started.count == 1, let session = started.first { model.show(session) }
    }

    // MARK: Where it goes, and to whom

    @ViewBuilder private var chips: some View {
        if let project {
            let folders = model.workspace.paths(for: project)
            if folders.count > 1 { checkouts(folders) }
        } else { projects }
        if desk.isForAll { FleetToolChip(fleet: model.fleet); CloudChip(fleet: model.fleet, desk: desk) } else if !desk.draft.isShell { tools; CloudChip(cloud: model.cloud, desk: desk) }
    }

    private var projects: some View {
        Button { isChoosing.toggle() } label: {
            HStack(spacing: 6) {
                if desk.isForAll {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    place(StartDesk.all(sessions.today.projects.count))
                } else if let folder = desk.folders.first, let project = sessions.project(in: folder) {
                    Beacon(name: project.displayName, seed: project.id.rawValue, size: 16)
                    place(model.projectName(project.id))
                } else {
                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                    place(desk.folders.first.map(AgentSessionRecord.folderName) ?? "Choose a project")
                }
                if desk.folders.count > 1, !desk.isForAll { Text("+ \(desk.folders.count - 1)").foregroundStyle(.secondary).fixedSize() }
                Chevrons()
            }
        }
        .buttonStyle(ChipStyle())
        .popover(isPresented: $isChoosing, arrowEdge: .top) { ProjectPicker(model: model, desk: desk) { isChoosing = false; handle.focus() } }
        .help(desk.isForAll ? "The Manager finds out which projects it is meant for, and starts a session in each." : "The project it goes to. Several can be checked.")
        .accessibilityLabel("Projects: " + (desk.isForAll ? "all" : desk.folders.map { sessions.project(in: $0).map { model.projectName($0.id) } ?? $0 }.joined(separator: ", ")))
        .accessibilityIdentifier("project-control.home.choose-project")
        // Where it goes says more than the rest: the other chips give way first.
        .layoutPriority(2)
    }

    private func place(_ words: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(words).lineLimit(1).frame(maxWidth: 150, alignment: .leading).fixedSize()
            Text(words).lineLimit(1)
        }.fontWeight(.medium)
    }

    /// A project with several checkouts: which one it works in.
    private func checkouts(_ folders: [String]) -> some View {
        Menu {
            ForEach(folders, id: \.self) { folder in
                Button { desk.choose(folders: [folder]) } label: {
                    if desk.folders.first == folder { Label(SortSessionsView.shortPath(folder), systemImage: "checkmark") } else { Text(SortSessionsView.shortPath(folder)) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                place(desk.folders.first.map(AgentSessionRecord.folderName) ?? "Folder")
                Chevrons()
            }
        }
        .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).layoutPriority(2)
        .help("The checkout it works in").accessibilityLabel("Checkout: " + (desk.folders.first ?? "none"))
    }

    private var tools: some View {
        ToolChip(tools: desk.shownTools, choices: [[.claude], [.codex], [.claude, .codex]]) { desk.choose(tools: $0) }
    }
}

/// The tool that does what the line says, and the way to another one.
struct ToolChip: View {
    let tools: [AgentProvider]
    let choices: [[AgentProvider]]
    let choose: ([AgentProvider]) -> Void

    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { choice in
                Button { choose(choice) } label: {
                    let name = choice.count > 1 ? "Both, to compare" : choice[0].displayName
                    if tools == choice { Label(name, systemImage: "checkmark") } else { Text(name) }
                    if choice.count > 1 { Text("Two sessions in the same folder. Choose “Plan first” so that they do not change the same files.") }
                }
            }
        } label: {
            ChipLabel(words: tools.count > 1 ? "Both" : tools.first.map(ToolTag.shortName) ?? "") {
                ForEach(tools) { Image(systemName: ToolTag.symbol($0)).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            }
        }
        .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).help("The tool that does it")
        .accessibilityLabel("Tool: " + tools.map(\.displayName).joined(separator: " and ")).accessibilityIdentifier("project-control.home.tool").layoutPriority(1)
    }
}

/// The place at the foot of a page, the same on every page, so that the command
/// line never moves.
struct Docked: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxWidth: Transcript.width).padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .bottom).padding(.trailing, Metrics.scrollBar)
            // What scrolls away behind it fades out instead of being cut.
            .background(alignment: .top) {
                LinearGradient(colors: [Palette.canvas.opacity(0), Palette.canvas], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18).offset(y: -18).padding(.trailing, Metrics.scrollBar).allowsHitTesting(false)
            }
    }
}

/// What a chip says: its sign and its words, or the sign alone where the page is
/// too narrow for all of them.
struct ChipLabel<Sign: View>: View {
    let words: String
    @ViewBuilder let sign: Sign

    var body: some View { ViewThatFits(in: .horizontal) { label(words); label(nil) } }

    private func label(_ words: String?) -> some View {
        HStack(spacing: 5) { sign; if let words { Text(words).fontWeight(.medium).fixedSize() }; Chevrons() }
    }
}

struct Chevrons: View {
    var body: some View { Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.tertiary) }
}

/// A choice in the command line that says where a prompt goes.
struct ChipStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5)).padding(.horizontal, 8).frame(height: 24)
            .background(Color.primary.opacity(isHovered || configuration.isPressed ? 0.11 : 0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle()).onHover { isHovered = $0 }
    }
}

/// Where a project's sessions run.
@MainActor
enum ProjectFolders {
    /// The folder the newest session of a project ran in, if it is one of the
    /// project's own, or else its first.
    static func main(_ item: ProjectToday, _ model: PortfolioModel) -> String? {
        let folders = model.workspace.paths(for: item.id)
        let recent = item.sessions.lazy.map(\.folder).first { folder in folders.contains(folder) && FileManager.default.fileExists(atPath: folder) }
        return recent ?? folders.first
    }

    /// What Home offers first: the project worked on last, or as long as there
    /// are none the repository the last session ran in.
    static func start(_ model: PortfolioModel) -> [String] {
        if let project = model.sessions.today.projects.first.flatMap({ main($0, model) }) { return [project] }
        return loose(model, limit: 40).first { PortfolioModel.repositoryRoot(of: $0) != nil }.map { [$0] } ?? []
    }

    /// Folders outside every project that sessions ran in, the last one first.
    static func loose(_ model: PortfolioModel, limit: Int = 6) -> [String] {
        var folders: [String] = []
        for session in model.sessions.today.unplaced where !folders.contains(session.folder) && FileManager.default.fileExists(atPath: session.folder) {
            folders.append(session.folder)
            if folders.count == limit { break }
        }
        return folders
    }
}

/// Chooses one project with a click, or several with their check marks.
private struct ProjectPicker: View {
    let model: PortfolioModel
    let desk: StartDesk
    let done: () -> Void
    @State private var search = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        let items = ProjectSearch.matches(search, in: model.sessions.today.projects, name: model.projectName)
        let loose = ProjectFolders.loose(model).filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        VStack(spacing: 0) {
            TextField("Search projects", text: $search).textFieldStyle(.plain).padding(.horizontal, 14).padding(.vertical, 11).focused($isSearching)
                .onSubmit { if let first = items.first { choose(first) } else if let folder = loose.first { choose(folder) } }
            Divider()
            ScrollView {
                VStack(spacing: 1) {
                    if search.isEmpty, items.count > 1, !desk.draft.isShell { everything(items.count) }
                    ForEach(items) { item in row(item) }
                    if !loose.isEmpty {
                        Text("Other folders you worked in").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, items.isEmpty ? 4 : 10).padding(.bottom, 3)
                        ForEach(loose, id: \.self) { folder in
                            Button { choose(folder) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 26, height: 26)
                                    Text(SortSessionsView.shortPath(folder)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }.padding(.horizontal, 8).padding(.vertical, 4)
                            }.buttonStyle(RowButtonStyle())
                        }
                    }
                    if items.isEmpty, loose.isEmpty { Text(search.isEmpty ? "No projects yet." : "No project matches.").foregroundStyle(.secondary).padding(20) }
                }.padding(6)
            }.frame(height: 340)
            Divider()
            HStack {
                Button("Another folder…") { chooseFolder() }.buttonStyle(.link)
                Spacer()
                if desk.folders.count > 1 { Button("Done", action: done).controlSize(.small) }
                else { Text("Check several to start in each").font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 340)
        .onAppear { isSearching = true }
    }

    private func everything(_ count: Int) -> some View {
        Button { desk.chooseAll(); done() } label: {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary).frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(StartDesk.all(count))
                    Text("The Manager finds out which ones you mean").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if desk.isForAll { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor).padding(4) }
            }.padding(.horizontal, 8).padding(.vertical, 5)
        }.buttonStyle(RowButtonStyle()).accessibilityAddTraits(desk.isForAll ? .isSelected : []).accessibilityIdentifier("project-control.home.all-projects")
    }

    @ViewBuilder private func row(_ item: ProjectToday) -> some View {
        let folder = ProjectFolders.main(item, model), folders = model.workspace.paths(for: item.id)
        let isOn = !desk.isForAll && folders.contains { desk.folders.contains($0) }
        HStack(spacing: 9) {
            Button { choose(item) } label: {
                HStack(spacing: 9) {
                    Beacon(item, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.projectName(item.id)).lineLimit(1)
                        if let date = item.lastActivityAt { Text(TimeText.ago(date)).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                if isOn { desk.choose(folders: desk.folders.filter { !folders.contains($0) }) }
                else if let folder { if desk.isForAll { desk.choose(folders: [folder]) } else { desk.toggle(folder: folder) } }
            } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 16))
                    .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)).padding(4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(isOn ? "Do not start in \(item.project.displayName)" : "Also start in \(item.project.displayName)")
        }
        .padding(.horizontal, 8).padding(.vertical, 5).modifier(HoverRow()).disabled(folder == nil)
    }

    private func choose(_ item: ProjectToday) {
        guard let folder = ProjectFolders.main(item, model) else { return }
        desk.choose(folders: [folder]); done()
    }

    private func choose(_ folder: String) { desk.choose(folders: [folder]); done() }

    private func chooseFolder() {
        done()
        let panel = NSOpenPanel()
        panel.message = "Choose the folder to work in."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        desk.choose(folders: [url.path])
    }
}
