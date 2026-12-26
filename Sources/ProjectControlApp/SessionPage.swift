import AppKit
import ProjectControlCore
import SwiftUI

/// One session, worked on right here: the conversation, whatever it waits for,
/// and the place to write. The same page for both tools.
struct SessionPage: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let center: CommandCenter
    let session: LiveSession
    @AppStorage(SessionPage.showsInspectorKey) private var showsInspector = false
    @State private var inspected = InspectedPart.changes
    @State private var change: String?
    @State private var handle = PromptEditor.Handle()
    @State private var isRenaming = false
    @State private var name = ""
    @State private var isMovingOut = false
    @State private var width: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase

    init(model: PortfolioModel, session: LiveSession) {
        self.model = model; self.session = session
        sessions = model.sessions; center = model.center
    }

    /// The session as its tool lists it.
    private var listed: AgentSessionRecord? { sessions.catalog.sessions.first { $0.id == session.recordID } }
    private var isElsewhere: Bool { center.isElsewhere(session, listed, checkedAt: sessions.catalog.sources[session.provider]?.checkedAt) }
    private var project: ProjectSnapshot? { sessions.project(in: session.folder, id: session.recordID) }

    var body: some View {
        VStack(spacing: 0) {
            ProjectTabs(model: model, place: model.place(of: session))
            FootLayout {
                Group { if session.isBlank { blank } else { conversation } }
                foot
            }
        }
        .background(Palette.canvas)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // As in the sidebar: the project, and below it the task.
        .navigationTitle(fitting(project.map { model.projectName($0.id) } ?? SessionText.place(session.folder), NSFont.titleBarFont(ofSize: 13)))
        .navigationSubtitle(fitting(subtitle, NSFont.systemFont(ofSize: 11)))
        .toolbar { tools }
        .inspector(isPresented: $showsInspector) {
            SessionInspector(session: session, center: center, listed: listed, part: $inspected, chosen: $change, write: write)
                .inspectorColumnWidth(min: 300, ideal: 380, max: 760)
        }
        .task(id: session.id) { await appear() }
        .onChange(of: scenePhase) { if scenePhase == .active { session.seen() } }
        .onDisappear { session.isOnScreen = false; center.keepDraft(of: session) }
        .alert("Rename this session", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { session.rename(name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Stop its work and open it in \(SessionPage.host(session.provider))?", isPresented: $isMovingOut, titleVisibility: .visible) {
            Button("Stop and open") { moveOut() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Something still runs in it here. A session can only be open in one place at a time.") }
        .accessibilityIdentifier("project-control.view.session")
    }

    private var subtitle: String {
        [session.title, session.provider.displayName, listed?.branch.map(ApplicationVisibleText.shown)].compactMap { $0 }.joined(separator: "  ·  ")
    }

    /// The window's title takes no notice of the side panel and would run on
    /// over it.
    private func fitting(_ text: String, _ font: NSFont) -> String {
        let room = width - 40
        guard showsInspector, room > 80 else { return text }
        func isTooWide(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width > room }
        guard isTooWide(text) else { return text }
        var shown = text.prefix(200)
        while !shown.isEmpty, isTooWide(shown + "…") { shown.removeLast() }
        return shown.trimmingCharacters(in: .whitespaces) + "…"
    }

    static let showsInspectorKey = "sessionShowsInspector"

    static func host(_ provider: AgentProvider) -> String { provider == .codex ? "the Codex app" : "Terminal" }

    private func appear() async {
        session.isOnScreen = true
        await session.load()
        handle.focus()
        // Another app may write to the same session; this keeps up with it.
        while !Task.isCancelled {
            try? await Task.sleep(for: session.provider == .claude || isElsewhere ? .seconds(2) : .seconds(8))
            guard !Task.isCancelled else { return }
            if NSApp?.isActive == true || isElsewhere { await session.follow() }
        }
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
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            Transcript(session: session, showChange: { path in
                change = path; inspected = .changes; showsInspector = true
            }, tryAgain: { model.tryAgain($0, of: session) })
            .overlay(alignment: .topTrailing) {
                if session.search.isOpen { SearchBar(session: session) { session.search.close(); handle.focus() }.padding(.top, 10).padding(.trailing, 14 + Metrics.scrollBar) }
            }
        }
    }

    private var blank: some View {
        VStack(spacing: 12) {
            if let project { Beacon(name: project.displayName, seed: project.id.rawValue, size: 52, surface: Palette.canvas) } else { LooseMark(size: 52) }
            Text(project.map { "What should \(ToolTag.shortName(session.provider)) do in \(model.projectName($0.id))?" } ?? "What should \(ToolTag.shortName(session.provider)) do?")
                .font(.system(size: 22, weight: .semibold)).multilineTextAlignment(.center).lineLimit(3)
            Text(SortSessionsView.shortPath(session.folder)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.trailing, Metrics.scrollBar)
    }

    // MARK: What stays below it

    private var foot: some View {
        VStack(spacing: 10) {
            if let problem = session.problem {
                Notice(text: problem) { Button("Dismiss") { session.problem = nil } }.accessibilityIdentifier("project-control.session.problem")
            }
            SessionNotice(sessions: sessions)
            if !center.isOn { WorkspaceProblem(workspace: model.workspace); ConnectCard(sessions: sessions, workspace: model.workspace) }
            if !session.lacksSignIn { SignInNotice(workspace: model.workspace, center: center, provider: session.provider) }
            if session.hasRequest || session.openPlan != nil { asks.environment(\.asksFitWindow, true) }
            if !center.isOn { EmptyView() }
            else if isElsewhere, let listed { ElsewhereBar(session: session, record: listed, model: model, sessions: sessions, center: center) }
            else {
                if let step = planLine { step }
                let copy = model.copies.copy(in: session.folder)
                BesideSession(session: session, model: model)
                PartStrip(session: session, model: model)
                if !session.isWorking, !session.hasRequest { TaskStrip(session: session, model: model) }
                if let copy, copy.isThere { WorkBar(copy: copy, session: session, model: model) }
                if let copy, !copy.isThere { GoneBar(copy: copy, copies: model.copies) }
                else { Composer(draft: session.draft, center: center, handle: handle, chips: session.isUntold && !session.draft.isShell ? AnyView(Group { toolChip; PlaceChip(model: model, session: session) }) : nil) { context } }
            }
        }
        .modifier(Docked())
    }

    @ViewBuilder private var asks: some View {
        VStack(spacing: 8) {
            if session.asksTrust { TrustCard(session: session) }
            if session.lacksSignIn { SignInCard(session: session, center: center) }
            if let request = session.requests.first {
                RequestCard(session: session, request: request, showsPlan: !endsWithPlan).id(request.id)
                if session.requests.count > 1 {
                    Text("\(session.requests.count - 1) more after this one").font(.callout).foregroundStyle(.secondary)
                }
            } else if session.openPlan != nil {
                PlanCard(plan: nil, provider: session.provider, start: session.startPlan, keepPlanning: { session.send(text: $0) })
            }
        }
    }

    /// The plan can be read right above what asks about it.
    private var endsWithPlan: Bool { if case .proposal? = session.rows.last?.content { true } else { false } }

    private var planLine: (some View)? {
        let done = session.plan.count { $0.status == .done }
        guard session.isWorking, !session.plan.isEmpty, done < session.plan.count else { return AnyView?.none }
        let now = session.plan.first { $0.status == .active } ?? session.plan.first { $0.status == .open }
        return AnyView(Button { inspected = .plan; showsInspector = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "checklist").foregroundStyle(.secondary)
                Text("\(done) of \(session.plan.count)").monospacedDigit().foregroundStyle(.secondary)
                Text(ReadableText.shown(now?.text ?? "")).lineLimit(1)
                Spacer(minLength: 0)
            }.font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
        }.buttonStyle(RowButtonStyle()).help("Shows the whole list"))
    }

    /// Until something is sent, either tool can have it.
    private var toolChip: some View {
        ToolChip(tools: [session.provider], choices: [[.claude], [.codex]]) { choice in
            if let tool = choice.first, tool != session.provider { model.replace(session, with: tool) }
        }
    }

    private var context: ComposerContext {
        ComposerContext(provider: session.provider, folder: session.folder, settings: session.settings, commands: session.commands + [SignIn.command], appCommands: { commands },
            models: center.models(session.provider), toolModel: session.toolModel, toolEffort: session.toolEffort, context: session.context, use: session.use,
            isWorking: session.isWorking, placeholder: placeholder, history: { session.prompts }, recent: { center.typedPrompts.map(\.text) }, allowsFullAccess: center.allowsFullAccess,
            shell: .init(root: session.folder, folder: session.shell.folder(from: session.folder), history: center.ranCommands),
            runs: session.untold, share: { session.shell.share($0, $1) },
            projects: { ProjectTag.all(model) },
            dispatch: { model.dispatch($1, session.draft.pictures, to: $0.map(\.id), with: session.provider, session.settings) }, show: { model.show($0) },
            change: { session.change($0) }, send: { session.send($0) }, stop: { session.stop() },
            began: { session.prepare(); Task { await center.readModels(session.provider) } }, takeBack: { session.withdrawAll() },
            interrupt: { session.interrupt() }, background: { session.shell.background() })
    }

    /// What the app itself does with this session when it is typed.
    private var commands: [AppCommand] {
        AppCommand.place(model.place(of: session), model, folder: session.folder, project: project?.id, tool: session.provider, open: session)
            + AppCommand.session(session, model, showChanges: { inspected = .changes; showsInspector = true }, askName: { name = session.title; isRenaming = true })
    }

    private var placeholder: String {
        if !session.requests.isEmpty { return "Answer above, or write what comes next" }
        if session.canWithdraw { return "Add something, or press ↑ to change what waits" }
        if session.isWorking { return "Add something while it works" }
        return session.provider == .codex ? "Write to Codex. / commands, $ skills, @ files, ! shell" : "Write to Claude. / commands, @ files, ! shell"
    }

    private func write(_ text: String) {
        session.draft.show(text)
        handle.focus()
    }

    // MARK: The window's tools

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Rename…") { name = session.title; isRenaming = true }.disabled(session.isBlank)
                if project != nil {
                    let isPinned = center.choices.pinned.contains(session.recordID)
                    Button(isPinned ? "Unpin" : "Pin to the top") { center.update { $0.setPinned(session.recordID, !isPinned) } }.disabled(session.isBlank)
                }
                Divider()
                let other = session.provider.other
                Button("Continue in \(other.displayName)") { model.show(center.handOver(session)) }.disabled(session.rows.isEmpty)
                Button("Continue in a copy") { if let copy = center.copy(session) { model.show(copy) } }.disabled(session.nativeID == nil)
                Button("Change the last prompt…") { if let last = session.lastPromptID { model.tryAgain(last, of: session) } }.disabled(session.lastPromptID == nil)
                    .help("Opens a copy that ends right before it")
                if session.commands.contains(where: { $0.name == "compact" }) || session.provider == .claude {
                    Button("Make room in its memory") { session.send(text: "/compact") }.disabled(session.isBlank || session.isWorking)
                }
                Button("Save as Markdown…") { if case let .refused(reason) = SessionExport.save(session) { session.problem = reason } }.disabled(session.rows.isEmpty)
                Divider()
                if let project { Button("Show the project") { model.show(project.id) } }
                Button("Show the folder in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.folder) }
                Button("Copy the folder's path") { CopyButton.copy(session.folder) }
                if let native = session.nativeID { Button("Copy the session's ID") { CopyButton.copy(native) } }
                Button("Open in \(Self.host(session.provider))") { if session.isBusy { isMovingOut = true } else { moveOut() } }.disabled(session.nativeID == nil)
                Divider()
                Button("Close here") { model.close(session) }
            } label: { Label("More", systemImage: "ellipsis") }
                .menuIndicator(.hidden).help("What you can do with this session").accessibilityIdentifier("project-control.session.more")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showsInspector.toggle() } label: { Label("Changes and details", systemImage: "sidebar.trailing") }
                .help("Shows the changed files, its plan, and details (Option-Command-I)")
                .accessibilityIdentifier("project-control.session.inspector")
        }
    }

    /// Lets go of the session here first: two places would mix it up.
    private func moveOut() {
        guard let native = session.nativeID else { return }
        let record = SessionOpenAction.released(listed ?? AgentSessionRecord(provider: session.provider, nativeID: native, title: session.title, folder: session.folder, activity: .past))
        Task {
            await center.release(session)
            sessions.openInTool(record)
        }
    }
}

/// A session that was begun from a task, once it has worked on it: is that
/// done, and what comes next? One line, and no other session has it.
private struct TaskStrip: View {
    let session: LiveSession
    let model: PortfolioModel
    @ObservedObject private var workspace: WorkspaceModel

    init(session: LiveSession, model: PortfolioModel) { self.session = session; self.model = model; workspace = model.workspace }

    var body: some View {
        if let task = model.center.task(of: session) {
            if task.status == .review {
                line("Is “\(ApplicationVisibleText.shown(task.title))” done?", "checklist") {
                    Button("Mark as done") { model.finish(task) }.accessibilityIdentifier("project-control.session.task-done")
                }
            } else if task.status == .done, let next = model.nextTask(in: task.projectID) {
                line("Next: " + ApplicationVisibleText.shown(next.title), "arrow.turn.down.right") {
                    Button("Start") { model.show(model.center.begin(next, with: session.provider, in: session.folder)) }
                        .help("Opens a session with this task typed in. You send it.").accessibilityIdentifier("project-control.session.next-task")
                }
            }
        }
    }

    private func line(_ text: String, _ symbol: String, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).lineLimit(1)
            Spacer(minLength: 8)
            action().controlSize(.small)
        }.font(.callout).padding(.horizontal, 10)
    }
}

/// Something to read above, and below it what the owner can do. What is below
/// takes the height it needs, but leaves a part of the window to the rest. The
/// page asks for no height of its own: a long card must scroll and never push
/// the window's edges apart.
struct FootLayout: Layout {
    private static let leastAbove: CGFloat = 150

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 700, height: 500))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let above = min(Self.leastAbove, bounds.height * 0.25)
        let below = min(subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height, bounds.height - above)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height - below))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - below), proposal: ProposedViewSize(width: bounds.width, height: below))
    }
}

/// Shown in place of the composer while the session runs in another app.
private struct ElsewhereBar: View {
    let session: LiveSession
    let record: AgentSessionRecord
    let model: PortfolioModel
    let sessions: SessionCenter
    let center: CommandCenter
    @State private var isMoving = false
    @State private var isAsking = false
    /// The app that its window belongs to, or what stands between the two.
    @State private var host: String?

    private var place: String { record.isBackground ? "in the background" : "in " + (host ?? (session.provider == .codex ? "Codex" : "Terminal")) }
    private var state: String {
        switch record.activity {
        case .working: "It is working \(place)."
        case .needsAnswer: "It waits for your answer \(place)."
        default: "It is open \(place)."
        }
    }
    private var advice: String {
        if record.activity == .needsAnswer {
            return canMove ? "Answer it there, or move it here: it stops waiting, and you tell it how to go on." : "Answer it there. You can read along here."
        }
        return canMove ? "You can read along here. Move it here to go on in this window." : "You can read along here, and write once it is done there."
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "macwindow.on.rectangle").font(.system(size: 17)).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(state).fontWeight(.medium)
                Text(advice)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Show it") { sessions.openInTool(record) }.help(SessionOpenAction.help(for: record))
            Button("Continue in a copy") { if let copy = center.copy(session) { model.show(copy) } }
                .help("Starts a new session here with the same conversation. The one there stays as it is.")
            if canMove {
                Button { if record.activity == .working { isAsking = true } else { move() } } label: {
                    if isMoving { ProgressView().controlSize(.small).frame(width: 74) } else { Text("Move it here") }
                }
                .buttonStyle(.borderedProminent).disabled(isMoving).help("Ends it there, and goes on here where it stopped")
                .accessibilityIdentifier("project-control.session.move-here")
            }
        }
        .padding(14).panel(radius: 16)
        .task(id: record.processID) {
            let found = record.isBackground ? nil : record.processID.flatMap { SessionHost.of($0) }
            host = found?.app.map { ApplicationVisibleText.shown($0.name) } ?? found?.between?.rawValue
        }
        .confirmationDialog("Stop its work and move it here?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Stop and move") { move() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It is in the middle of a turn. What it has done so far stays, and you can tell it here to go on.") }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.session.elsewhere")
    }

    /// Only a Claude Code session in a terminal is a process of its own that
    /// can end without anything else ending with it.
    private var canMove: Bool { session.provider == .claude && record.processID != nil && !record.isBackground }

    private func move() {
        isMoving = true
        Task {
            await sessions.moveHere(record)
            await session.follow()
            isMoving = false
        }
    }
}
