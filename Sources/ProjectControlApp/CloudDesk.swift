import AppKit
import ProjectControlCore
import SwiftUI

/// The window that says what leaves this Mac, and to whom.
struct CloudQuestion: Identifiable {
    let id = UUID()
    let tools: [AgentProvider]
    /// Nil when the owner only wants to read it once more.
    var agreed: (() -> Void)?
}

/// The command lines of Home and of the projects: the owner chooses there
/// where the next prompt runs. The cloud is never chosen by itself, and only
/// for one prompt.
extension CloudCenter {
    func isChosen(for desk: StartDesk) -> Bool { desk.isForCloud && !desk.draft.isShell && !desk.isForAll }

    func choose(_ isInCloud: Bool, for desk: StartDesk) {
        refusals[ObjectIdentifier(desk)] = nil
        guard isInCloud else { desk.isForCloud = false; return }
        let unknown = desk.shownTools.filter { !hasAgreed(to: $0) }
        guard unknown.isEmpty else { ask(unknown) { [weak self, weak desk] in if let desk { self?.choose(true, for: desk) } }; return }
        desk.isForCloud = true
        desk.focus()
    }

    /// The same choice in a new session that was told nothing yet. What is
    /// written there goes on in the command line of its project.
    func move(_ session: LiveSession) {
        guard session.isUntold, !session.draft.isShell else { return }
        let project = model.sessions.project(in: session.folder), desk = center.desk(for: project?.id)
        if let project { model.show(project.id) } else { model.open(.home) }
        if project.map({ model.workspace.paths(for: $0.id).contains(session.folder) }) ?? true { desk.choose(folders: [session.folder]) }
        desk.choose(tools: [session.provider])
        desk.recall()
        // What stands there already is not lost.
        desk.draft.text = [desk.draft.text, session.draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        desk.draft.pictures += session.draft.pictures
        desk.keep()
        session.draft.text = ""; session.draft.pictures = []
        session.shell.move(session.folder, to: desk.shell, as: session.folder)
        center.discard(session)
        choose(true, for: desk)
    }

    func explain(_ tools: [AgentProvider]) { question = CloudQuestion(tools: tools) }

    private func ask(_ tools: [AgentProvider], then go: @escaping () -> Void) {
        question = CloudQuestion(tools: tools) { [weak self] in
            self?.agree(to: tools)
            go()
        }
    }

    /// Does it at once where the owner has allowed these clouds, and otherwise
    /// after they have read what leaves this Mac.
    func allow(_ tools: [AgentProvider], then go: @escaping () -> Void) {
        let unknown = tools.filter { !hasAgreed(to: $0) }
        if unknown.isEmpty { go() } else { ask(unknown, then: go) }
    }

    /// Sends what the owner says to one that is there. Until it has gone out it
    /// stands on its page, also where they are asked about the cloud first and
    /// say no. `isWritten`: these are their own words, and not a button's.
    func reply(_ text: String, to id: String, isWritten: Bool = true) {
        guard let session = self[id] else { return }
        let before = talk(id).draft, kept = !isWritten || before == text ? before : [before, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        talk(id) { $0.draft = kept }
        // To stop may always be said.
        allow(text == CloudBrief.stop ? [] : [session.provider]) { [weak self] in
            Task {
                guard let self else { return }
                let problem = await self.answer(text, to: id)
                self.talk(id) { talk in
                    talk.problem = problem
                    if problem == nil, isWritten, talk.draft == kept { talk.draft = before == text ? "" : before }
                }
            }
        }
    }

    // MARK: What stands in the way

    static func place(_ folder: String, _ tool: AgentProvider) -> String { SessionListingState.canonicalFolder(folder) + "\n" + tool.rawValue }
    func check(of folder: String, _ tool: AgentProvider) -> CloudCheck? { checks[Self.place(folder, tool)] }

    func renewChecks(for desk: StartDesk) async {
        for folder in desk.folders {
            for tool in desk.shownTools {
                let found = await check(folder, with: tool)
                // Broken off, it knows nothing.
                if Task.isCancelled { return }
                checks[Self.place(folder, tool)] = found
            }
        }
    }

    /// Something can go out as long as one of its projects can run there.
    private func obstacle(for desk: StartDesk) -> String? {
        let known = desk.folders.flatMap { folder in desk.shownTools.map { check(of: folder, $0) } }
        return known.allSatisfy { $0?.canRun == false } ? known.first??.obstacle : nil
    }

    /// The command line as it is while the cloud is chosen. How much it asks
    /// and which model it uses is up to the cloud.
    func context(_ context: ComposerContext, for desk: StartDesk) -> ComposerContext {
        guard isChosen(for: desk) else { return context }
        var next = context
        next.isInCloud = true
        next.commands = [SignIn.command]; next.runs = []; next.began = {}
        next.placeholder = desk.count > 1 ? "Say what should be done. \(desk.count) sessions start with it in the cloud." : "Say what should be done in the cloud"
        if next.blocked == nil { next.blocked = desk.draft.pictures.isEmpty ? obstacle(for: desk) : "Pictures cannot go to the cloud from here. Take them out first." }
        return next
    }

    // MARK: Sending

    /// Takes what is written in a command line if the owner chose the cloud
    /// there. What cannot go out comes back.
    func send(_ desk: StartDesk, to folders: [String]? = nil, _ text: String? = nil) -> Bool {
        let id = ObjectIdentifier(desk), text = text ?? desk.draft.text, isNamed = folders != nil, folders = folders ?? desk.folders, tools = desk.shownTools
        guard isChosen(for: desk), !SignIn.isCommand(text) else { return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, desk.draft.pictures.isEmpty, !folders.isEmpty, center.isOn else { return true }
        // The tool may have been changed since.
        let unknown = tools.filter { !hasAgreed(to: $0) }
        guard unknown.isEmpty else { ask(unknown) { desk.focus() }; return true }
        let written = desk.draft.text
        desk.draft.text = ""; desk.keep()
        refusals[id] = nil
        Task {
            var begun: [CloudSession] = [], reasons: [String] = []
            for folder in folders {
                for tool in tools {
                    do { begun.append(try await start(text, in: folder, with: tool)) }
                    catch {
                        let name = model.sessions.project(in: folder).map { model.projectName($0.id) } ?? AgentSessionRecord.folderName(folder)
                        reasons.append(folders.count > 1 ? "\(name): \(error.localizedDescription)" : error.localizedDescription)
                    }
                }
            }
            if !reasons.isEmpty { refusals[id] = reasons.joined(separator: "\n") }
            guard !begun.isEmpty else {
                desk.draft.text = desk.draft.text.isEmpty ? written : written + "\n\n" + desk.draft.text
                desk.keep()
                return
            }
            // The next prompt runs on this Mac again, until the owner says so.
            desk.isForCloud = false
            if !isNamed, desk.folders.count > 1 { desk.choose(folders: Array(desk.folders.prefix(1))) }
            // One is watched; several are followed from here.
            if begun.count == 1, reasons.isEmpty, desk.draft.isEmpty { model.show(begun[0]) }
        }
        return true
    }
}

/// Where the next prompt runs.
struct CloudChip: View {
    let isInCloud: Bool
    let choose: (Bool) -> Void
    let explain: () -> Void
    /// What else there is to know about the cloud.
    var rest = ""

    init(cloud: CloudCenter, desk: StartDesk) {
        isInCloud = cloud.isChosen(for: desk)
        choose = { cloud.choose($0, for: desk) }
        explain = { cloud.explain(desk.shownTools) }
    }
    /// In a new session that was told nothing yet.
    init(cloud: CloudCenter, session: LiveSession) {
        isInCloud = false
        choose = { if $0 { cloud.move(session) } }
        explain = { cloud.explain([session.provider]) }
    }

    var body: some View {
        Menu {
            Button { choose(false) } label: {
                if isInCloud { Text("This Mac") } else { Label("This Mac", systemImage: "checkmark") }
                Text("It works with the files as they are here, and stops when Project Control quits.")
            }
            Button { choose(true) } label: {
                if isInCloud { Label("In the cloud", systemImage: "checkmark") } else { Text("In the cloud") }
                Text("It works with what is on GitHub, and goes on while this Mac sleeps or is off." + rest)
            }
            Divider()
            Button("What leaves this Mac…", action: explain)
        } label: {
            ChipLabel(words: isInCloud ? "In the cloud" : "This Mac") {
                Image(systemName: isInCloud ? "cloud.fill" : "desktopcomputer").font(.system(size: 10, weight: .semibold)).foregroundStyle(isInCloud ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
        }
        .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).help("Where it runs")
        .accessibilityLabel("Runs " + (isInCloud ? "in the cloud" : "on this Mac")).accessibilityIdentifier("project-control.home.runs-in")
        // Keeps its words longer than the tool does.
        .layoutPriority(1.5)
    }
}

/// Above the command line: what stands in the way of the cloud, what it does
/// not get, and why the last prompt did not go out.
struct CloudNote: View {
    let cloud: CloudCenter
    let desk: StartDesk

    var body: some View {
        let id = ObjectIdentifier(desk)
        if let refusal = cloud.refusals[id] {
            Notice(text: refusal) { Button("Dismiss") { cloud.refusals[id] = nil } }.accessibilityIdentifier("project-control.cloud.refusal")
        }
        if cloud.isChosen(for: desk) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(desk.folders, id: \.self) { folder in
                    ForEach(desk.shownTools) { tool in line(folder, tool) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Trust, a sign-in, or a push may have come since.
            .task(id: desk.folders.joined(separator: "\n") + desk.shownTools.map(\.rawValue).joined()) {
                while !Task.isCancelled { await cloud.renewChecks(for: desk); try? await Task.sleep(for: .seconds(4)) }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.note")
        }
    }

    @ViewBuilder private func line(_ folder: String, _ tool: AgentProvider) -> some View {
        let check = cloud.check(of: folder, tool), name = desk.folders.count > 1 ? cloud.model.sessions.project(in: folder).map { cloud.model.projectName($0.id) + ": " } ?? "" : ""
        if let check, let obstacle = check.obstacle {
            Notice(text: name + obstacle) { fix(check.fix, folder, tool) }
        } else if let check, tool == desk.shownTools.first {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "cloud").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(name + (check.place.missing ?? "It begins with the branch “\(CloudBrief.line(check.place.branch ?? "", 60))” of \(check.place.repository?.shown ?? "the repository") on GitHub."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.callout).padding(.horizontal, 10)
        }
    }

    @ViewBuilder private func fix(_ fix: CloudCheck.Fix?, _ folder: String, _ tool: AgentProvider) -> some View {
        switch fix {
        case .signIn: Button("Sign in…") { cloud.center.openSignIn(tool) }
        case .trust: Button("Trust it") { cloud.center.decideTrust(folder, true); renew() }
        case .openTool: Button("Open in Terminal") { if !cloud.openTool(in: folder) { cloud.refusals[ObjectIdentifier(desk)] = "Terminal could not be opened." } }
        case .settings: Button("Settings…") { cloud.model.open(.settings) }
        case nil: EmptyView()
        }
    }

    private func renew() { Task { await cloud.renewChecks(for: desk) } }
}

/// Says in plain words what leaves this Mac, to whom, and who pays, before the
/// first session runs in a cloud. It can be read again from the command line.
struct CloudSheet: View {
    let question: CloudQuestion
    let cloud: CloudCenter

    private var makers: String { question.tools.map(\.maker).joined(separator: " and ") }
    private var names: String { question.tools.map(\.displayName).joined(separator: " and ") }

    /// One fact with its sign.
    struct Fact: Identifiable {
        let symbol: String, title: String, text: String
        var id: String { title }
    }

    static func facts(_ tools: [AgentProvider], maySendRepository: Bool = false) -> [Fact] {
        let makers = tools.map(\.maker).joined(separator: " and ")
        return [
            Fact(symbol: "text.bubble", title: "What you write goes to \(makers)",
                text: "Together with a few lines from Project Control: which branch it uses, and how it says how far it is."),
            Fact(symbol: "arrow.triangle.branch", title: "The project's files come from GitHub",
                text: "The cloud reads the whole repository there. What is only on this Mac stays here, and is missing there."
                    + (maySendRepository && tools.contains(.claude) ? " Claude Code may send more, because you allow it below." : "")),
            Fact(symbol: "cloud", title: "It works on computers of \(makers)",
                text: "It goes on while this Mac sleeps or is off. What it may do there without asking follows the rules of that cloud, and not the choice in the command line."),
            Fact(symbol: "person.crop.circle", title: "Your plan pays for it",
                text: "It uses the same limits as your other sessions, and several at once use them up faster." + (tools.contains(.codex) ? " Work in the cloud of Codex may use more of them than work on this Mac." : "")),
            Fact(symbol: "eye", title: "Its work comes back through GitHub",
                text: "It pushes a branch of its own. Everyone who can read the repository can read its commits and what it writes in them. Project Control looks at that branch about once a minute, with your own Git, and merges nothing."),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(question.agreed == nil ? "What leaves this Mac" : "Before \(names) works in the cloud").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("A session on this Mac sends what the tool reads. In the cloud, the whole project is there.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 13) {
                ForEach(Self.facts(question.tools, maySendRepository: cloud.maySendRepository)) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: fact.symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.live).frame(width: 22).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.title).fontWeight(.medium)
                            Text(fact.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
            if question.tools.contains(.claude) {
                Toggle(isOn: Binding { cloud.maySendRepository } set: { cloud.maySendRepository = $0 }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Code may send the repository from this Mac").fontWeight(.medium)
                        Text("Only where Anthropic cannot read it on GitHub. Then every branch goes along with its history, and changes to files that Git knows, also those that are not committed. Such changes stay here in files that are named like keys or passwords.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).panel(radius: 12).accessibilityIdentifier("project-control.cloud.may-send")
            }
            HStack(spacing: 14) {
                ForEach(question.tools) { tool in Button("Connect GitHub to \(tool.maker)…") { cloud.center.openPage(CloudAddress.setUp(tool)) }.buttonStyle(.link).help("Opens \(CloudAddress.setUp(tool).absoluteString). It is needed once.") }
            }
            HStack {
                let allowed = question.tools.filter(cloud.hasAgreed)
                if question.agreed == nil, !allowed.isEmpty {
                    Button("Do not use the cloud any more") { cloud.question = nil; cloud.withdraw(from: allowed) }.help("What runs there goes on to the end of its turn. Nothing more goes there before you are asked again.")
                }
                Spacer()
                if let agreed = question.agreed {
                    Button("Not now") { cloud.question = nil }.keyboardShortcut(.cancelAction)
                    Button("Use the cloud") { cloud.question = nil; agreed() }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.cloud.agree")
                } else { Button("Done") { cloud.question = nil }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(24).frame(width: 540)
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.sheet")
    }
}

/// The window of the cloud over any page. It also sees the owner come back.
struct CloudWindow: ViewModifier {
    @Bindable var cloud: CloudCenter
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.sheet(item: $cloud.question) { CloudSheet(question: $0, cloud: cloud) }
            .onChange(of: scenePhase) { if scenePhase == .active { cloud.cameBack() } }
    }
}
