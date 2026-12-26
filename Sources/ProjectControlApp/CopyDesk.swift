import ProjectControlCore
import SwiftUI

/// The command lines of Home and of the projects: whether the next session
/// works in the project's folder or on a branch of its own.
extension CopyCenter {
    /// How sessions of a project work here as a rule: as the owner chose it last
    /// or on the project's page. The cloud is never a rule.
    func usualPlace(in folder: String?) -> WorkPlace {
        folder.flatMap { model.sessions.project(in: $0)?.id }.flatMap { center.choices.contexts[$0.rawValue]?.place } ?? .folder
    }
    func remember(_ place: WorkPlace, in folders: [String]) {
        guard place != .cloud else { return }
        let projects = Set(folders.filter { usualPlace(in: $0) != place }.compactMap { model.sessions.project(in: $0)?.id })
        guard !projects.isEmpty else { return }
        center.update { state in for project in projects { state.change(project) { $0.place = place == .folder ? nil : place } } }
    }

    func isChosen(for desk: StartDesk) -> Bool { desk.place == .copy && !desk.draft.isShell && !desk.isForManager }

    /// The choice in a command line. The cloud asks first what may leave this Mac.
    func choose(_ place: WorkPlace, for desk: StartDesk) {
        refusals[ObjectIdentifier(desk)] = nil
        guard place != .cloud else { return model.cloud.choose(true, for: desk) }
        model.cloud.refusals[ObjectIdentifier(desk)] = nil
        desk.choose(place: place)
        desk.focus()
    }

    func renewChecks(for desk: StartDesk) async {
        for folder in desk.folders {
            let found = await check(folder)
            // Broken off, it knows nothing.
            if Task.isCancelled { return }
            if checks[folder] != found { checks[folder] = found }
        }
    }

    /// The command line as it is while a branch of its own is chosen.
    func context(_ context: ComposerContext, for desk: StartDesk) -> ComposerContext {
        guard isChosen(for: desk) else { return context }
        var next = context
        next.began = {}
        // Something can begin as long as one of its projects can have a branch.
        if next.blocked == nil, desk.folders.allSatisfy({ checks[$0]?.canRun == false }) { next.blocked = desk.folders.first.flatMap { checks[$0]?.obstacle } }
        return next
    }

    /// Takes what is written in a command line where a branch of its own is
    /// chosen. What cannot begin comes back.
    func send(_ desk: StartDesk) -> Bool {
        guard isChosen(for: desk), !desk.draft.isShell, !(desk.draft.pictures.isEmpty && SignIn.isCommand(desk.draft.text)) else { return false }
        guard desk.draft.hasPrompt, !desk.folders.isEmpty, center.isOn else { return true }
        let id = ObjectIdentifier(desk), folders = desk.folders, tools = desk.shownTools, text = desk.draft.text, pictures = desk.draft.pictures
        let settings = Dictionary(uniqueKeysWithValues: tools.map { ($0, desk.settings($0)) })
        // The checkpoint keeps the words until a session has them.
        desk.draft.text = ""; desk.draft.pictures = []
        refusals[id] = nil
        making[id, default: 0] += folders.count * tools.count
        Task {
            var begun: [LiveSession] = [], reasons: [String] = []
            for folder in folders {
                for tool in tools {
                    do {
                        let copy = try await make(in: folder, for: text, tool), session = center.new(tool, in: copy.folder, settings: settings[tool])
                        desk.shell.move(folder, to: session.shell, as: session.folder, isCopy: tool != tools.last)
                        session.send(text: text, pictures: pictures)
                        begun.append(session)
                    } catch {
                        let name = model.sessions.project(in: folder).map { model.projectName($0.id) } ?? AgentSessionRecord.folderName(folder)
                        reasons.append(folders.count > 1 ? "\(name): \(error.localizedDescription)" : error.localizedDescription)
                    }
                    making[id, default: 1] -= 1
                }
            }
            if making[id] == 0 { making[id] = nil }
            if !reasons.isEmpty { refusals[id] = Array(Set(reasons)).sorted().joined(separator: "\n") }
            if begun.isEmpty { desk.draft.putBack([SessionPrompt(text: text, pictures: pictures.map(\.prompt))]) }
            desk.keep()
            guard !begun.isEmpty else { return }
            remember(.copy, in: folders)
            desk.sent()
            // One is watched; several are followed from here.
            if begun.count == 1, reasons.isEmpty, desk.draft.isEmpty { model.show(begun[0]) }
        }
        return true
    }

    /// Starts a prompt in a project that the owner is not looking at. What
    /// cannot begin waits in the command line of that project.
    func begin(_ text: String, _ pictures: [Draft.Picture], in folder: String, with tool: AgentProvider, _ settings: SessionSettings) {
        Task {
            do { _ = try await start(text, pictures, in: folder, with: tool, settings) } catch {
                let project = model.sessions.project(in: folder)?.id, desk = center.desk(for: project)
                desk.recall()
                desk.draft.putBack([SessionPrompt(text: text, pictures: pictures.map(\.prompt))])
                desk.keep()
                refusals[ObjectIdentifier(desk)] = error.localizedDescription
                model.sessions.notice = "It did not begin in \(project.map(model.projectName) ?? AgentSessionRecord.folderName(folder)): \(error.localizedDescription) What you wrote stands in the command line there."
            }
        }
    }
}

extension PortfolioModel {
    /// Puts what is written in a session that was told nothing yet into the
    /// command line of its project, where more can be chosen for it.
    func moveToLine(_ session: LiveSession) -> StartDesk? {
        guard session.isUntold, !session.draft.isShell else { return nil }
        let folder = copies.origin(of: session.folder), project = sessions.project(in: folder), desk = center.desk(for: project?.id)
        if let project { show(project.id) } else { open(.home) }
        if project.map({ workspace.paths(for: $0.id).contains(folder) }) ?? true { desk.choose(folders: [folder]) }
        desk.choose(tools: [session.provider])
        desk.recall()
        // What stands there already is not lost.
        desk.draft.text = [desk.draft.text, session.draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        desk.draft.pictures += session.draft.pictures
        desk.keep()
        session.draft.text = ""; session.draft.pictures = []
        session.shell.move(session.folder, to: desk.shell, as: folder)
        center.discard(session)
        return desk
    }
}

/// Where the next prompt runs.
struct PlaceChip: View {
    let place: WorkPlace
    let choose: (WorkPlace) -> Void
    let explain: () -> Void
    /// One command goes to many projects.
    var isForAll = false

    init(model: PortfolioModel, desk: StartDesk) {
        place = desk.place
        choose = { model.copies.choose($0, for: desk) }
        explain = { model.cloud.explain(desk.shownTools) }
    }
    /// In a new session that was told nothing yet.
    init(model: PortfolioModel, session: LiveSession) {
        let now: WorkPlace = model.copies.copy(in: session.folder) == nil ? .folder : .copy
        place = now
        choose = { if $0 != now, let desk = model.moveToLine(session) { model.copies.choose($0, for: desk) } }
        explain = { model.cloud.explain([session.provider]) }
    }
    /// In a line that speaks to the Manager.
    init(fleet: FleetCenter, desk: StartDesk) {
        place = desk.place
        choose = { fleet.choose($0, for: desk) }
        explain = { fleet.cloud.explain(desk.isForAll ? fleet.tools : desk.shownTools) }
        isForAll = true
    }

    static func symbol(_ place: WorkPlace) -> String { switch place { case .folder: "desktopcomputer"; case .copy: "arrow.triangle.branch"; case .cloud: "cloud.fill" } }
    static func title(_ place: WorkPlace, forAll: Bool = false) -> String { switch place { case .folder: "This Mac"; case .copy: forAll ? "Own branches" : "Own branch"; case .cloud: "In the cloud" } }

    private func detail(_ place: WorkPlace) -> String {
        switch place {
        case .folder: "It works with the files as they are here, and stops when Project Control quits."
        case .copy: (isForAll ? "Each session gets a branch and a folder of its own on this Mac" : "It gets a branch and a folder of its own on this Mac") + ", so several can work at the same time. You take the work in when it is good."
            + (isForAll ? " A project without a Git repository works in its folder." : "")
        case .cloud: "It works with what is on GitHub, and goes on while this Mac sleeps or is off." + (isForAll ? " A project that cannot run there runs on this Mac, and the plan shows which." : "")
        }
    }

    var body: some View {
        Menu {
            ForEach(WorkPlace.allCases, id: \.self) { choice in
                Button { choose(choice) } label: {
                    if choice == place { Label(Self.title(choice, forAll: isForAll), systemImage: "checkmark") } else { Text(Self.title(choice, forAll: isForAll)) }
                    Text(detail(choice))
                }
            }
            Divider()
            Button("What leaves this Mac for the cloud…", action: explain)
        } label: {
            ChipLabel(words: Self.title(place, forAll: isForAll)) {
                Image(systemName: Self.symbol(place)).font(.system(size: 10, weight: .semibold)).foregroundStyle(place == .folder ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
            }
        }
        .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).help("Where it runs")
        .accessibilityLabel("Runs " + (place == .cloud ? "in the cloud" : place == .copy ? "on this Mac, on a branch of its own" : "on this Mac")).accessibilityIdentifier("project-control.home.runs-in")
        // Keeps its words longer than the tool does.
        .layoutPriority(1.5)
    }
}

/// Above the command line: what a branch of its own begins with and what it
/// lacks, what stands in its way, and why the last prompt did not go out. Where
/// two sessions would change the same files, it offers one.
struct CopyNote: View {
    let copies: CopyCenter
    let desk: StartDesk

    var body: some View {
        let id = ObjectIdentifier(desk)
        if let refusal = copies.refusals[id] {
            Notice(text: refusal) { Button("Dismiss") { copies.refusals[id] = nil } }.accessibilityIdentifier("project-control.copy.refusal")
        }
        if let count = copies.making[id] {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text(count == 1 ? "Makes a branch and a folder for it…" : "Makes branches and folders, \(count) to go…").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.font(.callout).padding(.horizontal, 10).accessibilityElement(children: .combine).accessibilityIdentifier("project-control.copy.making")
        }
        if copies.isChosen(for: desk) {
            VStack(alignment: .leading, spacing: 6) { ForEach(desk.folders, id: \.self, content: line) }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Trust, a commit, or another branch may have come since.
                .task(id: desk.folders.joined(separator: "\n")) {
                    while !Task.isCancelled { await copies.renewChecks(for: desk); try? await Task.sleep(for: .seconds(4)) }
                }
                .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.copy.note")
        } else if desk.place == .folder, !desk.isForManager, !desk.draft.isShell, desk.draft.hasPrompt, let folder = desk.folders.first(where: copies.isAtWork(in:)) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Another session works in \(desk.folders.count > 1 ? name(folder) ?? "this folder" : "this folder") now, with the same files.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Give it a branch of its own") { copies.choose(.copy, for: desk) }.controlSize(.small).accessibilityIdentifier("project-control.copy.offer")
            }.font(.callout).padding(.horizontal, 10)
        }
    }

    private func name(_ folder: String) -> String? { copies.model.sessions.project(in: folder).map { copies.model.projectName($0.id) } }

    @ViewBuilder private func line(_ folder: String) -> some View {
        let name = desk.folders.count > 1 ? name(folder).map { $0 + ": " } ?? "" : ""
        if let check = copies.checks[folder] {
            if let obstacle = check.obstacle {
                Notice(text: name + obstacle) {
                    switch check.fix {
                    case .trust: Button("Trust it") { copies.center.decideTrust(folder, true); Task { await copies.renewChecks(for: desk) } }
                    case .settings: Button("Settings…") { copies.model.open(.settings) }
                    case nil: Button("Use the folder itself") { copies.choose(.folder, for: desk) }
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(name + check.place.start).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.font(.callout).padding(.horizontal, 10)
            }
        }
    }
}
