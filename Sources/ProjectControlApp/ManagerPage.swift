import ProjectControlCore
import SwiftUI

/// The Manager: one conversation about all projects, or one about a single
/// project. It is a session like any other and is shown like one, but it only
/// looks into the projects. What it wants to have done waits below as a plan.
struct ManagerPage: View {
    let model: PortfolioModel
    /// Nil: it is about all of them.
    var project: ProjectID?

    var body: some View {
        let managers = model.fleet.managers!
        Group {
            if let session = managers.current(about: project) { ManagerTalk(model: model, session: session).id(session.id) } else { Palette.canvas }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Drawing a page begins nothing: when the app ends the conversations are
        // let go, and no tool may start again.
        .onAppear { managers.show(about: project) }
        .onChange(of: project) { managers.show(about: project) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.view.manager")
    }
}

/// One conversation with the Manager, and the place to write.
private struct ManagerTalk: View {
    let model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    let session: LiveSession
    @State private var handle = PromptEditor.Handle()
    @State private var isRenaming = false
    @State private var name = ""
    @State private var showsTold = false
    @Environment(\.scenePhase) private var scenePhase

    init(model: PortfolioModel, session: LiveSession) {
        self.model = model; self.session = session
        sessions = model.sessions; workspace = model.workspace; center = model.center
    }

    private var fleet: FleetCenter { model.fleet }
    private var managers: ManagerCenter { model.fleet.managers }
    private var project: ProjectID? { session.manages?.project }

    var body: some View {
        FootLayout {
            Group {
                if session.isBlank { ManagerStart(name: project.map(model.projectName), isHeir: managers.isHeir(session), use: write) } else { conversation }
            }
            foot
        }
        .background(Palette.canvas)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .modifier(ManagerTitle(words: project == nil ? (session.isBlank ? "" : session.title + "  ·  ") + session.provider.displayName : nil))
        .toolbar { tools }
        .task(id: center.isOn) { await appear() }
        .onChange(of: scenePhase) { if scenePhase == .active { managers.seen(session) } }
        .onDisappear { session.isOnScreen = false; center.keepDraft(of: session) }
        .alert("Rename this conversation", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { session.rename(name) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showsTold) { ToldSheet(text: managers.whatWasTold(in: session) ?? "") }
    }

    private func appear() async {
        session.isOnScreen = true
        managers.seen(session)
        handle.focus()
        // Codex reads its conversations itself, and it does not run while work
        // is switched off.
        if center.isOn || session.provider == .claude { await session.load() }
        if center.isOn { await center.readModels(session.provider) }
    }

    /// Puts words into the line. The owner sends them.
    private func write(_ text: String) {
        session.draft.show(text)
        handle.show(text); handle.focus(); handle.toEnd()
    }

    // MARK: The conversation

    @ViewBuilder private var conversation: some View {
        switch session.history {
        case .loading where session.rows.isEmpty:
            ProgressView("Reading the conversation…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(reason) where session.rows.isEmpty:
            ContentUnavailableView {
                Label("The conversation could not be read", systemImage: "text.bubble")
            } description: { Text(reason) } actions: {
                Button("Try again") { Task { await session.load() } }
                Button("New conversation") { managers.begin(about: project, isHeir: true) }.help("It is told in short what was said here")
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            Transcript(session: session, tryAgain: { id in
                if case let .prompt(prompt)? = session.rows.first(where: { $0.id == id })?.content { write(prompt.text) }
            })
            .overlay(alignment: .topTrailing) {
                if session.search.isOpen { SearchBar(session: session) { session.search.close(); handle.focus() }.padding(.top, 10).padding(.trailing, 14 + Metrics.scrollBar) }
            }
        }
    }

    // MARK: What stays below it

    /// The plan of this conversation that waits for the owner.
    private var waiting: (order: FleetCenter.Order, plan: FleetPlan)? {
        fleet.orders.first { $0.conversation == session.manages?.conversation && $0.step == .planned && $0.plan?.isAnswer == false }.flatMap { order in order.plan.map { (order, $0) } }
    }
    /// What was asked on another page, came to nothing, and does not stand in
    /// the conversation.
    private var lost: [FleetCenter.Order] {
        fleet.orders.filter { order in
            guard order.project == project, case .failed = order.step, !order.waitsForSignIn else { return false }
            return !session.rows.contains { $0.id == order.message }
        }
    }

    private var foot: some View {
        VStack(spacing: 10) {
            let waiting = waiting, lost = lost
            if let problem = session.problem, !lost.contains(where: { $0.step == .failed(problem) }) {
                Notice(text: problem) { Button("Dismiss") { session.problem = nil } }.accessibilityIdentifier("project-control.session.problem")
            }
            SessionNotice(sessions: sessions)
            if center.isOn {
                obstacle
                if session.lacksSignIn { SignInCard(session: session, center: center) }
                ForEach(lost) { OrderCard(order: $0, model: model, hasKey: false, isInConversation: true) }
                if let waiting { PlanReview(order: waiting.order, plan: waiting.plan, model: model, hasKey: true, isInConversation: true).environment(\.asksFitWindow, true).id(waiting.order.id) }
            } else { WorkspaceProblem(workspace: workspace); ConnectCard(sessions: sessions, workspace: workspace) }
            Composer(draft: session.draft, center: center, handle: handle, chips: AnyView(toolChip)) { context }
        }
        .modifier(Docked())
    }

    /// Why no answer can come now, with the one thing to do about it.
    @ViewBuilder private var obstacle: some View {
        let tool = session.provider
        if sessions.today.projects.isEmpty {
            Notice(text: "The Manager knows no project yet. Add the folders that your projects lie in, and it finds them.", kind: .information) {
                Button("Add project folders…") { FolderPanel.addProjectFolders(to: model) }
            }.accessibilityIdentifier("project-control.manager.no-projects")
        } else if center.executable(of: tool).isEmpty {
            Notice(text: "\(tool.displayName) was not found on this Mac.") {
                other
                Button("Open Settings") { model.open(.settings) }
            }.accessibilityIdentifier("project-control.manager.no-tool")
        } else if workspace.signInProblem(tool) != nil {
            // The card right below asks for the same.
            if !session.lacksSignIn { SignInNotice(workspace: workspace, center: center, provider: tool) }
        } else if let date = center.closedUntil(tool) {
            Notice(text: "The plan of \(tool.displayName) is used up until \(TimeText.time(date)).") { other }.accessibilityIdentifier("project-control.manager.used-up")
        } else if let state = workspace.readiness[tool], !state.authenticated {
            Notice(text: "\(tool.displayName) cannot work here yet. " + ApplicationVisibleText.shown(state.detail)) {
                other
                Button("Check again") { Task { await workspace.checkEngines() } }.disabled(workspace.isCheckingEngines)
            }.accessibilityIdentifier("project-control.manager.not-ready")
        }
    }

    /// Goes on with the tool that can work. Which one the Manager thinks with as
    /// a rule stays as it is.
    @ViewBuilder private var other: some View {
        let tool = session.provider.other
        if fleet.isUsable(tool) { Button("Go on with \(ToolTag.shortName(tool))") { managers.begin(about: project, with: tool, isHeir: true) }.help("In a new conversation that is told in short what was said here") }
    }

    private var toolChip: some View {
        ToolChip(tools: [session.provider], choices: [[.claude], [.codex]]) { choice in
            if let tool = choice.first, tool != session.provider { managers.use(tool, about: project) }
        }
    }

    private var context: ComposerContext {
        ComposerContext(provider: session.provider, settings: session.settings, commands: session.commands + [SignIn.command],
            appCommands: { AppCommand.manager(session, model) { name = session.title; isRenaming = true } },
            models: center.models(session.provider), toolModel: session.toolModel, toolEffort: session.toolEffort, context: session.context, use: session.use,
            isWorking: session.isWorking, placeholder: placeholder, history: { session.prompts }, recent: { center.typedPrompts.map(\.text) }, isManager: true,
            blocked: !center.isOn ? "Allow Project Control to run Codex and Claude Code first." : sessions.today.projects.isEmpty ? "There are no projects yet. Add your project folders first." : nil,
            change: { next in
                session.change(next)
                // It stays the Manager's model until another one is chosen.
                fleet.change { $0.managerModels[session.provider.rawValue] = next.model }
            },
            send: { managers.send(session, $0) }, stop: { session.stop() },
            began: { session.prepare(); Task { await center.readModels(session.provider) } }, takeBack: { session.withdrawAll() }, interrupt: { session.interrupt() })
    }

    private var placeholder: String {
        if session.canWithdraw { return "Add something, or press ↑ to change what waits" }
        if session.isWorking { return "Add something while it works" }
        return project.map { "Ask about \(model.projectName($0)), or say what should be done there" } ?? "Ask about your projects, or say what should be done"
    }

    // MARK: The window's tools

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { managers.begin(about: project) } label: { Label("New conversation", systemImage: "square.and.pencil") }
                .disabled(session.isBlank).help("Begins another conversation. This one stays, and can be opened again").accessibilityIdentifier("project-control.manager.new")
        }
        ToolbarItem(placement: .primaryAction) {
            let earlier = managers.earlier(about: project)
            Menu {
                ForEach(earlier.prefix(30)) { conversation in
                    Button { managers.open(conversation) } label: {
                        let title = ApplicationVisibleText.shown(conversation.title)
                        if conversation.id == session.manages?.conversation { Label(title, systemImage: "checkmark") } else { Text(title) }
                        Text("\(ToolTag.shortName(conversation.provider)), \(TimeText.ago(conversation.usedAt))")
                    }
                }
            } label: { Label("Earlier conversations", systemImage: "clock.arrow.circlepath") }
                .menuIndicator(.hidden).disabled(earlier.isEmpty).help("Opens an earlier conversation").accessibilityIdentifier("project-control.manager.earlier")
        }
        if project == nil {
            ToolbarItem(placement: .primaryAction) {
                Button { model.showsPlans = true } label: { Label("Plans", systemImage: "map") }
                    .help("Plan goals and tasks, and read what you planned before").accessibilityIdentifier("project-control.manager.plans")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("What the Manager was told…") { showsTold = true }.disabled(managers.whatWasTold(in: session) == nil)
                Button("Rename…") { name = session.title; isRenaming = true }.disabled(session.isBlank)
                Button("Save as Markdown…") { if case let .refused(reason) = SessionExport.save(session) { session.problem = reason } }.disabled(session.rows.isEmpty)
            } label: { Label("This conversation", systemImage: project == nil ? "ellipsis" : "ellipsis.bubble") }
                .menuIndicator(.hidden).help("What you can do with this conversation").accessibilityIdentifier("project-control.manager.more")
        }
    }
}

/// A project's page has a title of its own.
private struct ManagerTitle: ViewModifier {
    let words: String?
    func body(content: Content) -> some View {
        if let words { content.navigationTitle("Manager").navigationSubtitle(ApplicationVisibleText.shown(words)) } else { content }
    }
}

/// Exactly what went along with the owner's last message.
private struct ToldSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SheetFrame(title: "What the Manager was told", subtitle: "This went along with your last message, beside your own words. It can also look into the folders that are named in it, and nowhere else.") {
            ScrollView {
                Text(ApplicationVisibleText.shown(text)).font(.system(size: 11.5, design: .monospaced)).lineSpacing(2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.bottom, 14)
            }
        } actions: {
            CopyButton(text: text, title: "Copy all of it")
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .frame(width: 680, height: 560)
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.manager.told")
    }
}

// MARK: - Before anything was said

/// What the Manager can do, in one sentence, and a few things to begin with.
/// They are put into the line, and the owner sends them.
struct ManagerStart: View {
    /// The one project it is about. Nil: all of them.
    let name: String?
    /// It is told in short what was said before.
    let isHeir: Bool
    let use: (String) -> Void

    struct Example { let symbol: String, words: String; var isOpen = false }
    static let forAll = [
        Example(symbol: "magnifyingglass", words: "Which of my projects have to do with", isOpen: true),
        Example(symbol: "hand.raised", words: "What needs me today?"),
        Example(symbol: "flag.checkered", words: "Finish all projects that have not reached a first release"),
        Example(symbol: "arrow.clockwise", words: "Go on with everything that failed or was stopped")
    ]
    static let forOne = [
        Example(symbol: "flag.checkered", words: "What is missing before its next release?"),
        Example(symbol: "clock", words: "What was done here last, and what is left to do?"),
        Example(symbol: "magnifyingglass", words: "Where in the code is", isOpen: true),
        Example(symbol: "ladybug", words: "Find what is broken here and repair it, with a test for each repair")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: PortfolioSection.manager.systemImage).font(.system(size: 34, weight: .medium)).foregroundStyle(Palette.live).accessibilityHidden(true)
                VStack(spacing: 7) {
                    Text(name.map { "What should happen in \($0)?" } ?? "What should happen in your projects?").font(.system(size: 22, weight: .semibold)).multilineTextAlignment(.center).lineLimit(3)
                    Text(name == nil ? "Ask, or say what you want to have done. The Manager looks into your projects, answers, and gives the work to sessions that it keeps track of."
                        : "Ask, or say what you want to have done. The Manager looks into the project, answers, and gives the work to sessions that it keeps track of.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if isHeir { Text("It is told in short what you said to it before.").font(.callout).foregroundStyle(.secondary) }
                }.frame(maxWidth: 480)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(name == nil ? Self.forAll : Self.forOne, id: \.words) { example in
                        Button { use(example.words + (example.isOpen ? " " : "")) } label: {
                            HStack(spacing: 11) {
                                Image(systemName: example.symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                                Text(example.words + (example.isOpen ? " …" : "")).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 11).padding(.vertical, 9)
                        }.buttonStyle(RowButtonStyle()).help("Puts this into the line. You send it.")
                    }
                }.panel(padding: 5, radius: 14).frame(maxWidth: 520).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.manager.examples")
            }
            .padding(24).frame(maxWidth: .infinity).padding(.trailing, Metrics.scrollBar)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}

// MARK: - In the conversation

/// What the app itself says in the conversation: that a plan was started, and
/// what becomes of it by the reports of the sessions. No model is asked. A
/// command has its panel here as long as it is on Home.
struct ManagerLine: View {
    let line: ManagerConversation.Line
    let model: PortfolioModel
    @Environment(\.searched) private var searched

    var body: some View {
        let fleet = model.fleet!, mission = line.mission.flatMap { fleet[mission: $0] }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                sign.font(.system(size: 11)).frame(width: 16).accessibilityHidden(true)
                Text(AttributedString(ReadableText.shown(line.text)).marking(searched)).foregroundStyle(line.kind == .needsOwner || line.kind == .failed ? .primary : .secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).modifier(FoundPlace(isHere: searched != nil))
                if let mission, let piece = line.piece { Button("Show it") { fleet.show(LiveSession.Part(mission: mission.id, piece: piece)) }.buttonStyle(.link).accessibilityIdentifier("project-control.manager.show-piece") }
            }.font(.callout)
            if let mission, !mission.isClosed, line.id == "mission-" + mission.id { MissionPanel(mission: mission, model: model) }
        }
    }

    @ViewBuilder private var sign: some View {
        switch line.kind {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.done)
        case .over: Image(systemName: "flag.checkered").foregroundStyle(.secondary)
        case .needsOwner: Image(systemName: "hand.raised.fill").foregroundStyle(Palette.needsYou)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Palette.failed)
        case .note, .owner: Image(systemName: line.mission == nil ? "info.circle" : "play.circle").foregroundStyle(.secondary)
        }
    }
}

/// The projects that an answer names, one click away.
struct NamedProjects: View {
    let text: String
    let model: PortfolioModel
    /// The page is about this one already.
    var except: ProjectID?
    private static let limit = 12

    var body: some View {
        let found = ManagerAnswer.projects(in: text, among: model.fleet.managers.names).filter { $0 != except }
        if !found.isEmpty {
            ActionRow {
                ForEach(found.prefix(Self.limit), id: \.self) { id in
                    let name = model.projectName(id)
                    Button { model.show(id) } label: {
                        HStack(spacing: 6) { Beacon(name: name, seed: id.rawValue, size: 16); Text(name).lineLimit(1) }
                    }.buttonStyle(ChipStyle()).help("Opens the project").accessibilityLabel("Open \(name)").accessibilityIdentifier("project-control.manager.project")
                }
                if found.count > Self.limit { Text("and \(found.count - Self.limit) more").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}

/// On a card: what the Manager does for one message right now. Its last steps,
/// the answer as it is written, or that it is not its turn yet.
struct ManagerProgress: View {
    let session: LiveSession
    let message: String
    private static let limit = 4

    /// What came after the message. Where the app itself asked once more, that
    /// is said as well.
    static func rows(_ session: LiveSession, after message: String) -> [TimelineRow] {
        guard let index = session.rows.firstIndex(where: { $0.id == message }) else { return [] }
        let isPrompt = if case .prompt = session.rows[index].content { true } else { false }
        return session.rows[(isPrompt ? index + 1 : index)...].filter { if case .turnEnd = $0.content { false } else { true } }.suffix(limit)
    }

    static func waits(_ session: LiveSession, _ message: String) -> Bool { session.isWorking && session.waiting.contains { $0.id == message } }

    var body: some View {
        if Self.waits(session, message) {
            HStack(spacing: 8) {
                Image(systemName: "hourglass").font(.system(size: 11)).frame(width: 16).accessibilityHidden(true)
                Text("Waits until the Manager has answered what you asked before")
            }.font(.callout).foregroundStyle(.secondary).accessibilityElement(children: .combine)
        } else {
            let rows = Self.rows(session, after: message)
            VStack(alignment: .leading, spacing: 13) {
                ForEach(rows) { row in TimelineRowView(row: row, folder: session.folder, isLast: row.id == rows.last?.id && session.isWorking, session: session).equatable() }
                if session.isWorking || session.isGettingPlan || rows.isEmpty { WorkingLine(session: session) }
            }
        }
    }
}
