import ProjectControlCore
import SwiftUI

// MARK: - How it is carried out

/// In the command line, while it speaks to all projects: which tool works.
struct FleetToolChip: View {
    let fleet: FleetCenter

    static let choices: [AgentProvider?] = [nil, .claude, .codex]
    static let ownDetail = "The one you used there last"
    static func title(_ tool: AgentProvider?) -> String { tool?.displayName ?? "Each project's own tool" }

    var body: some View {
        let chosen = fleet.settings.tool
        Menu {
            ForEach(Self.choices, id: \.self) { tool in
                Button { fleet.change { $0.tool = tool } } label: {
                    if chosen == tool { Label(Self.title(tool), systemImage: "checkmark") } else { Text(Self.title(tool)) }
                    if tool == nil { Text(Self.ownDetail) }
                }
            }
        } label: {
            ChipLabel(words: chosen.map(ToolTag.shortName) ?? "Own tool") {
                ForEach(chosen.map { [$0] } ?? AgentProvider.allCases.reversed()) { Image(systemName: ToolTag.symbol($0)).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            }
        }
        .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).help("The tool that does it")
        .accessibilityLabel("Tool: " + Self.title(chosen)).accessibilityIdentifier("project-control.home.fleet-tool").layoutPriority(1)
    }
}

/// How freely, how many at once, and for how long. What is chosen stays for the
/// next command.
struct FleetChoices: View {
    let fleet: FleetCenter
    /// The command they are for, once there is one.
    var order: FleetCenter.Order?

    static func parallel(_ count: Int?) -> String { count.map { $0 == 1 ? "One after the other" : "\($0) at once" } ?? "As many at once as fit" }
    static func rounds(_ count: Int) -> String { count == 1 ? "One round" : "Up to \(count) rounds" }
    static func place(_ place: WorkPlace) -> String { switch place { case .folder: "In the project's folder"; case .copy: "Each on its own branch"; case .cloud: "In the cloud" } }

    var body: some View {
        let settings = fleet.settings
        HStack(spacing: 4) {
            if let order {
                menu(Self.place(order.place), PlaceChip.symbol(order.place), WorkPlace.allCases.map { ($0, Self.place($0)) }, order.place,
                    "On its own branch, a session works in a folder of its own on this Mac, so that several can work in one project at the same time. "
                        + (order.pictures.isEmpty ? "In the cloud they work with what is on GitHub, and go on while this Mac sleeps or is off." : "Your command has pictures, and those cannot go to the cloud from here."), "place") { fleet.choose($0, for: order.id) }
            }
            LevelMenu(level: settings.level, provider: settings.tool ?? .claude, allowsFullAccess: false, isForAll: true) { level in fleet.change { $0.level = level } }
            menu(Self.parallel(settings.parallel), "square.grid.3x3", [nil, 1, 2, 4, 8, 16, 32].map { ($0, Self.parallel($0)) }, settings.parallel,
                "This Mac has room for about \(fleet.room().most) sessions. While it is short of memory or too busy, nothing new begins. In the cloud it sets no limit.", "parallel") { count in fleet.change { $0.parallel = count } }
            menu(Self.rounds(settings.rounds), "arrow.triangle.2.circlepath", [1, 3, 5, 10, 20, 50].map { ($0, Self.rounds($0)) }, settings.rounds,
                "After each round a session says how far it is, and goes on until it is done. After this many it waits for you.", "rounds") { count in fleet.change { $0.rounds = count } }
        }
    }

    private func menu<Value: Hashable>(_ title: String, _ symbol: String, _ choices: [(value: Value, title: String)], _ chosen: Value, _ help: String, _ name: String,
                                       choose: @escaping (Value) -> Void) -> some View {
        Menu {
            Section(help) {
                ForEach(choices, id: \.value) { choice in
                    Button { choose(choice.value) } label: { if choice.value == chosen { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) } }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(title).font(.system(size: 12.5))
            }.foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(ComposerMenuStyle()).menuIndicator(.hidden).fixedSize().help(help)
        .accessibilityLabel(title).accessibilityIdentifier("project-control.fleet." + name)
    }
}

// MARK: - A command that has not begun

/// What becomes of a command, on Home and on the page of its project: what the
/// Manager does right now, then its answer, or its plan. The rest stands in the
/// conversation, one click away.
struct OrderCard: View {
    let order: FleetCenter.Order
    let model: PortfolioModel
    /// Command-Y starts the first one on the page.
    let hasKey: Bool
    /// It stands below the conversation already.
    var isInConversation = false
    private var fleet: FleetCenter { model.fleet }
    private var command: String { "“\(FleetBrief.shownCommand(order.command))”" }

    var body: some View {
        Group {
            switch order.step {
            case .thinking: thinking
            case let .failed(reason):
                Notice(text: "\(command) was not answered. \(reason)") {
                    Button("Change it") { fleet.rewrite(order.id) }
                    remedy
                }
            case .planned: if let plan = order.plan { if plan.isAnswer { answer(plan) } else { PlanReview(order: order, plan: plan, model: model, hasKey: hasKey) } }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("project-control.fleet.order")
    }

    private var thinking: some View {
        VStack(alignment: .leading, spacing: 12) {
            header { Button("Stop") { fleet.rewrite(order.id) }.help("Brings your words back to the line").accessibilityIdentifier("project-control.fleet.stop-thinking") }
            if let session = fleet.managers.session(order.conversation) { ManagerProgress(session: session, message: order.message) }
        }.panel(padding: 16, radius: 16)
    }

    private func answer(_ plan: FleetPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header { Button("OK") { fleet.drop(order.id) }.help("Puts the answer away. It stays in the conversation.").accessibilityIdentifier("project-control.fleet.ok") }
            AnswerText(text: plan.answer)
            NamedProjects(text: plan.answer, model: model, except: order.project)
        }.panel(padding: 16, radius: 16)
    }

    private func header(@ViewBuilder _ action: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: PortfolioSection.manager.systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(command).fontWeight(.medium).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 8)
            if !isInConversation { OpenConversation(order: order, model: model) }
            action()
        }
    }

    /// The one thing that helps, as things stand now.
    @ViewBuilder private var remedy: some View {
        let tool = fleet.thinker
        if order.waitsForSignIn || model.workspace.signInProblem(order.provider) != nil && tool == order.provider {
            Button("Sign in…") { model.center.openSignIn(order.provider) }
        } else if model.sessions.today.projects.isEmpty { Button("Add project folders…") { FolderPanel.addProjectFolders(to: model) } }
        else if model.center.executable(of: tool).isEmpty { Button("Open Settings") { model.open(.settings) } }
        else {
            Button(tool == order.provider ? "Try again" : "Ask \(ToolTag.shortName(tool)) instead") { fleet.again(order.id) }.accessibilityIdentifier("project-control.fleet.again")
        }
    }
}

/// From a card to the conversation that it stands in.
private struct OpenConversation: View {
    let order: FleetCenter.Order
    let model: PortfolioModel
    var body: some View {
        Button("Open the conversation") { model.showManager(about: order.project, order.conversation) }.buttonStyle(.link).font(.callout).fixedSize()
            .help("Shows all that was said, and lets you go on").accessibilityIdentifier("project-control.fleet.open-conversation")
    }
}

/// The plan for a command: what begins where, with which words, and what is
/// left out. All of it can be changed.
struct PlanReview: View {
    let order: FleetCenter.Order
    let plan: FleetPlan
    let model: PortfolioModel
    let hasKey: Bool
    /// It stands below the conversation, where the command and the answer can be
    /// read, and where the owner says what should be otherwise.
    var isInConversation = false
    @State private var showsAll = false
    @State private var showsLeft = false
    @State private var showsPrompt = false
    private static let limit = 8
    private var fleet: FleetCenter { model.fleet }

    static func title(_ chosen: [FleetPlan.Work], _ stops: Int, isForOne: Bool = false) -> String {
        func many(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let projects = Set(chosen.map(\.project)).count, goesOn = chosen.count { $0.session != nil }, new = chosen.count - goesOn
        var parts: [String] = []
        if isForOne {
            if goesOn > 0 { parts.append("go on with \(many(goesOn, "session"))") }
            if new > 0 { parts.append("start \(many(new, "session"))") }
        } else if !chosen.isEmpty { parts.append(projects == chosen.count ? "start \(many(projects, "project"))" : "start \(many(chosen.count, "session")) in \(many(projects, "project"))") }
        if stops > 0 { parts.append("stop \(many(stops, "session"))") }
        return parts.joined(separator: " and ").capitalizedFirst
    }

    var body: some View {
        let chosen = order.chosen, title = Self.title(chosen, plan.stop.count, isForOne: order.project != nil), unknown = chosen.filter { order.unknownFolders.contains($0.folder) && $0.number == 1 }
        AskFrame(title: title.isEmpty ? "Start nothing?" : title + "?", detail: isInConversation && order.isLast ? nil : "“\(FleetBrief.shownCommand(order.command))”", symbol: "square.stack.3d.up.fill") {
            if let words = order.asks ?? (fleet.settings.startsAtOnce ? order.hold : nil) { Notice(words, kind: .information).accessibilityIdentifier("project-control.fleet.asks") }
            if !plan.answer.isEmpty, !isInConversation { AnswerText(text: plan.answer, size: 13.5) }
            if !plan.stop.isEmpty { stops }
            if !plan.work.isEmpty { projects; FleetPlaceSummary(order: order, fleet: fleet) }
            if !plan.left.isEmpty { left }
            if !plan.work.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What every \(order.project == nil ? "project" : "session") is told, with your own words").font(.callout).foregroundStyle(.secondary)
                    TextField("Nothing more", text: Binding(get: { plan.instruction }, set: { fleet.write($0, for: order.id) }), axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(2...9).padding(.horizontal, 11).padding(.vertical, 8)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line) }
                        .accessibilityLabel("What every project is told")
                }
                if !unknown.isEmpty { trust(unknown) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { FleetChoices(fleet: fleet, order: order).padding(.leading, -8); Spacer(minLength: 0); atOnce }
                    VStack(alignment: .leading, spacing: 9) { FleetChoices(fleet: fleet, order: order).padding(.leading, -8); atOnce }
                }.font(.callout)
            }
            if showsPrompt { OutputBlock(text: order.prompt, isCommand: true) }
        } actions: {
            Button(showsPrompt ? "Hide what the Manager was told" : "What the Manager was told") { showsPrompt.toggle() }.buttonStyle(.link).font(.callout)
            if !isInConversation { OpenConversation(order: order, model: model) }
            Gap()
            Button("Discard") { fleet.drop(order.id) }.accessibilityIdentifier("project-control.fleet.discard")
            if !isInConversation { Button("Change the command") { fleet.rewrite(order.id) }.help("Brings your words back to the line") }
            start(title, isEmpty: order.chosen.isEmpty && plan.stop.isEmpty)
        }
    }

    private var atOnce: some View {
        Toggle("Next time start at once", isOn: Binding(get: { fleet.settings.startsAtOnce }, set: { isOn in fleet.change { $0.startsAtOnce = isOn } }))
            .toggleStyle(.checkbox).fixedSize().help("The Manager's plan is then carried out without asking you first").accessibilityIdentifier("project-control.fleet.at-once")
    }

    @ViewBuilder private func start(_ title: String, isEmpty: Bool) -> some View {
        let button = Button(title.isEmpty ? "Start" : title) { fleet.start(order.id) }.buttonStyle(.borderedProminent).disabled(isEmpty)
            .accessibilityIdentifier("project-control.fleet.start")
        if hasKey { button.keyboardShortcut("y").help("Starts it (Command-Y)") } else { button }
    }

    private var projects: some View {
        let shown = showsAll || plan.work.count <= Self.limit + 2 ? plan.work : Array(plan.work.prefix(Self.limit))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(shown) { PlanRow(work: $0, order: order, plan: plan, fleet: fleet) }
            HStack(spacing: 14) {
                if shown.count < plan.work.count { Button("Show all \(plan.work.count)") { showsAll = true } }
                if plan.work.count > 2 {
                    let isAll = order.skipped.isEmpty
                    Button(isAll ? "Uncheck all" : "Check all") { fleet.edit(order.id) { $0.skipped = isAll ? Set(plan.work.map(\.id)) : [] } }
                }
            }.buttonStyle(.link).font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
        }
        .padding(5).background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var stops: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(plan.stop) { record in
                HStack(spacing: 8) {
                    Image(systemName: "stop.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("Stops “\(ApplicationVisibleText.shown(record.title))”").lineLimit(1)
                    Text(model.sessions.project(for: record).map(model.projectName) ?? SessionText.place(record.folder)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var left: some View {
        DisclosureGroup("\(plan.left.count) \(plan.left.count == 1 ? "project is" : "projects are") left out", isExpanded: $showsLeft) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(plan.left) { item in
                    LeftRow(item: item) {
                        if fleet.folder(of: item.project) != nil { Button("Take it in") { fleet.include(item.project, in: order.id) }.controlSize(.small) }
                    }
                }
            }.padding(.top, 6)
        }.accessibilityIdentifier("project-control.fleet.left")
    }

    private func trust(_ unknown: [FleetPlan.Work]) -> some View {
        let isOne = unknown.count == 1
        return Toggle(isOn: Binding(get: { order.trustsFolders }, set: { isOn in fleet.edit(order.id) { $0.trustsFolders = isOn } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("I trust \(isOne ? "the folder of \(unknown[0].name)" : "these \(unknown.count) folders")").fontWeight(.medium)
                Text((isOne ? "Its" : FleetPlaceSummary.list(unknown.map(\.name), most: 8) + ". Their") + " own settings, hooks, and servers then load, and those can run programs. Without this "
                    + (isOne ? "its session works there too, but nothing the project brings along is started" : "the sessions work there too, but nothing the projects bring along is started")
                    + (order.isForCloud ? (isOne ? ", and it does not run in the cloud." : ", and none of them runs in the cloud.") : "."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.toggleStyle(.checkbox).accessibilityIdentifier("project-control.fleet.trust")
    }
}

/// One project of the plan: whether it is in, with which tool, and with exactly
/// which words.
private struct PlanRow: View {
    let work: FleetPlan.Work
    let order: FleetCenter.Order
    let plan: FleetPlan
    let fleet: FleetCenter
    @State private var isOpen = false

    var body: some View {
        let isOn = !order.skipped.contains(work.id), place = fleet.place(of: work, in: order), isForOne = order.project != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Button { fleet.edit(order.id) { if isOn { $0.skipped.insert(work.id) } else { $0.skipped.remove(work.id) } } } label: {
                    Image(systemName: isOn ? "checkmark.square.fill" : "square").font(.system(size: 15))
                        .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)).frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel((isOn ? "Leave out " : "Take in ") + (isForOne ? work.title : work.name))
                Button { isOpen.toggle() } label: {
                    HStack(spacing: 10) {
                        if isForOne { Text(work.title).fontWeight(.medium).lineLimit(1).layoutPriority(1).frame(minHeight: 26) } else {
                            Beacon(name: work.name, seed: work.project.rawValue, size: 26, surface: Palette.well)
                            Text(work.name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                            Text(work.title).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if let session = work.session { Text("goes on with “\(ApplicationVisibleText.shown(session.title))”").font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 220) }
                        FleetPlaceSign(place: place, wanted: order.place)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal, 6).padding(.vertical, 4)
                }.buttonStyle(RowButtonStyle()).help("Shows exactly what is sent there").accessibilityLabel(isForOne ? work.title : "\(work.name): \(work.title)")
                ToolChip(tools: [fleet.tool(for: work, in: order.project)], choices: [[.claude], [.codex]]) { choice in choice.first.map { fleet.use($0, for: work.id, in: order.id) } }
            }.opacity(isOn ? 1 : 0.5)
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SortSessionsView.shortPath(work.folder)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    FleetPlaceNote(work: work, place: place, order: order, fleet: fleet)
                    OutputBlock(text: place.isInCloud ? words(plan.prompt(for: work, inCloud: true)) : plan.prompt(for: work), isCommand: true)
                }.padding(.leading, 36).padding(.trailing, 6).padding(.bottom, 8)
            }
        }
    }
}

private extension PlanRow {
    /// In the cloud it is told as well how it works together with this Mac. The
    /// end of its branch's name is made when it begins.
    func words(_ prompt: String) -> String {
        guard work.session == nil else { return CloudBrief.answer(prompt) }
        let tool = fleet.tool(for: work, in: order.project)
        return CloudBrief.prompt(prompt, branch: CloudBrief.branch(for: work.title, tool, mark: "…"), from: order.checks[work.id]?.check.place.branch.map { "origin/" + $0 })
    }
}

/// A project that a command does not cover, and why.
private struct LeftRow<Action: View>: View {
    let item: FleetPlan.Left
    @ViewBuilder var action: Action
    var body: some View {
        HStack(spacing: 10) {
            Beacon(name: item.name, seed: item.project.rawValue, size: 22)
            Text(item.name).lineLimit(1).layoutPriority(1)
            Text(item.reason).foregroundStyle(.secondary).lineLimit(1).help(item.reason)
            Spacer(minLength: 6)
            action
        }.padding(.horizontal, 6).padding(.vertical, 4)
    }
}

// MARK: - A command at work

/// How one project of a command stands.
@MainActor
enum PartLook: CaseIterable {
    case needsYou, failed, working, waiting, stopped, done

    init(_ item: Mission.Item, _ session: LiveSession?) {
        self = if session?.needsOwner == true { .needsYou } else {
            switch item.state {
            case .waiting: .waiting
            case .working: .working
            case .needsOwner: .needsYou
            case .done: .done
            case .failed: .failed
            case .stopped: .stopped
            }
        }
    }

    var color: Color {
        switch self {
        case .needsYou: Palette.needsYou
        case .failed: Palette.failed
        case .working: Palette.live
        case .done: Palette.done
        case .waiting: Color.primary.opacity(0.14)
        case .stopped: Color.primary.opacity(0.3)
        }
    }
    var symbol: String {
        switch self {
        case .needsYou: "exclamationmark.bubble.fill"
        case .failed: "xmark.circle.fill"
        case .working: "circle.dotted.circle"
        case .done: "checkmark.circle.fill"
        case .waiting: "clock"
        case .stopped: "stop.circle"
        }
    }
    var signal: Beacon.Signal { switch self { case .needsYou: .needsYou; case .failed: .failed; case .done: .finished; default: .none } }

    func count(_ number: Int) -> String {
        switch self {
        case .needsYou: "\(number) need\(number == 1 ? "s" : "") you"
        case .failed: "\(number) failed"
        case .working: "\(number) work\(number == 1 ? "s" : "")"
        case .done: "\(number) done"
        case .waiting: "\(number) wait\(number == 1 ? "s" : "")"
        case .stopped: "\(number) stopped"
        }
    }

    /// What it does right now, or why it does not go on.
    static func words(_ item: Mission.Item, _ session: LiveSession?, isPaused: Bool, now: Date = Date()) -> String {
        if let session, session.needsOwner, let words = session.waitingFor { return words.capitalizedFirst }
        func or(_ words: String) -> String { item.words.isEmpty ? words : item.words.capitalizedFirst }
        switch item.state {
        case .working: return session?.currentStep.map { StepText.now($0, folder: item.folder) } ?? (session?.isStarting == true ? "Starts" : "Works")
        case .waiting:
            if isPaused { return item.hasBegun ? "Paused" : "Has not begun" }
            // When comes first, because the reason may be cut off.
            if let date = item.notBefore, date > now {
                return "Goes on " + (date.timeIntervalSince(now) < 90 ? "in a moment" : "at " + TimeText.time(date)) + (item.words.isEmpty ? "" : ". " + item.words)
            }
            return item.hold ?? (item.hasBegun ? "Goes on in a moment" : "Waits for its turn")
        case .needsOwner: return or("Waits for you")
        case .done: return or("Done")
        case .failed: return or("Failed")
        case .stopped: return item.words.isEmpty ? "Stopped" : "Left: " + item.words
        }
    }
}

/// One command that runs or ran: how far all of it is, and each of its projects.
struct MissionPanel: View {
    let mission: Mission
    let model: PortfolioModel
    @State private var showsAll = false
    @State private var showsLeft = false
    private static let limit = 12
    private var fleet: FleetCenter { model.fleet }

    var body: some View {
        let sessions = Dictionary(model.center.sessions.compactMap { session in session.part.flatMap { $0.mission == mission.id ? ($0.piece, session) : nil } }, uniquingKeysWith: { first, _ in first })
        let away = mission.items.contains(where: \.isInCloud) ? Dictionary(uniqueKeysWithValues: fleet.cloud.sessions.map { ($0.id, $0) }) : [:]
        let parts = mission.items.map { (item: $0, look: PartLook(away: $0.session.flatMap { away[$0] }, $0) ?? PartLook($0, sessions[$0.id])) }
        // What wants something comes first; the rest keeps its place.
        let ordered = PartLook.allCases.flatMap { look in parts.filter { $0.look == look } }, shown = showsAll ? ordered : Array(ordered.prefix(Self.limit))
        VStack(alignment: .leading, spacing: 13) {
            header
            VStack(alignment: .leading, spacing: 8) {
                let counts = PartLook.allCases.reversed().map { look in (look: look, count: parts.count { $0.look == look }) }.filter { $0.count > 0 }
                PartsBar(counts: counts)
                HStack(spacing: 16) {
                    ForEach(counts, id: \.look) { part in
                        HStack(spacing: 5) {
                            Image(systemName: part.look.symbol).font(.system(size: 11)).foregroundStyle(part.look == .waiting || part.look == .stopped ? AnyShapeStyle(.secondary) : AnyShapeStyle(part.look.color)).accessibilityHidden(true)
                            Text(part.look.count(part.count)).monospacedDigit()
                        }
                    }
                }.font(.callout)
            }
            if mission.isPaused, !mission.isOver {
                Notice(text: "Nothing new begins until you let it go on.", kind: .information) { Button("Go on") { fleet.goOn(mission.id) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.fleet.go-on") }
            }
            let unallowed = mission.isPaused ? [] : fleet.unallowed(mission.items)
            if !unallowed.isEmpty {
                Notice(text: "You have not allowed the cloud\(unallowed.count == 1 ? "" : "s") of \(unallowed.map(\.maker).joined(separator: " and ")). What should run there waits.", kind: .information) {
                    Button("Allow it…") { fleet.carryOn(mission.id) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.fleet.allow-cloud")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: 4)], alignment: .leading, spacing: 2) {
                ForEach(shown, id: \.item.id) { PartTile(item: $0.item, look: $0.look, session: sessions[$0.item.id], away: $0.item.session.flatMap { away[$0] }, mission: mission, model: model) }
            }.padding(.horizontal, -6)
            FleetHomeBar(mission: mission, fleet: fleet)
            if ordered.count > Self.limit { Button(showsAll ? "Show fewer" : "Show all \(ordered.count)") { showsAll.toggle() }.buttonStyle(.link).font(.callout) }
            if !mission.left.isEmpty {
                DisclosureGroup("\(mission.left.count) \(mission.left.count == 1 ? "project was" : "projects were") left out", isExpanded: $showsLeft) {
                    VStack(alignment: .leading, spacing: 0) { ForEach(mission.left) { LeftRow(item: $0) { EmptyView() } } }.padding(.top, 6)
                }.font(.callout)
            }
        }
        .panel(padding: 16, radius: 16)
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.fleet.mission")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("“\(FleetBrief.shownCommand(mission.command))”").font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                Text(time).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if mission.isOver {
                let rest = mission.items.count - mission.count(.done)
                if rest > 0 { Button(rest == 1 ? "Go on with the last one" : "Go on with the other \(rest)") { fleet.goOn(mission.id) }.help("Each goes on where it stopped") }
                Button("Put away") { fleet.close(mission.id) }.help("The sessions stay in their projects").accessibilityIdentifier("project-control.fleet.close")
            } else {
                if !mission.isPaused { Button("Pause") { fleet.pause(mission.id) }.help("What works goes on to the end of its turn. Nothing new begins.") }
                Button("Stop all") { fleet.stop(mission.id) }.help("What was done so far stays, and you can let it go on later").accessibilityIdentifier("project-control.fleet.stop")
            }
        }
    }

    private var time: String {
        func many(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        let sessions = many(mission.items.count, "session"), projects = many(mission.projects, "project")
        let count = mission.project != nil ? sessions : mission.projects == mission.items.count ? projects : "\(sessions) in \(projects)"
        guard mission.isOver, let end = mission.endedAt else { return "\(count), started \(TimeText.ago(mission.startedAt))" }
        return "\(count), over \(TimeText.ago(end)) after " + StepText.duration(max(1, end.timeIntervalSince(mission.startedAt)))
    }
}

/// One bar for all projects of a command. The numbers stand below it.
private struct PartsBar: View {
    let counts: [(look: PartLook, count: Int)]
    var body: some View {
        let total = max(1, counts.reduce(0) { $0 + $1.count })
        GeometryReader { proxy in
            let room = proxy.size.width - CGFloat(max(0, counts.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(counts, id: \.look) { part in Rectangle().fill(part.look.color).frame(width: max(4, room * CGFloat(part.count) / CGFloat(total))) }
            }.clipShape(Capsule())
        }.frame(height: 8).accessibilityHidden(true)
    }
}

/// One project of a command at work. A click opens its session.
private struct PartTile: View {
    let item: Mission.Item
    let look: PartLook
    let session: LiveSession?
    let away: CloudSession?
    let mission: Mission
    let model: PortfolioModel

    var body: some View {
        let part = LiveSession.Part(mission: mission.id, piece: item.id), fleet = model.fleet!
        // Where all are of one project, or this one has several, what it does says which it is.
        let name = mission.project != nil ? item.title : item.name + (mission.items.contains { $0.project == item.project && $0.id != item.id } ? ": " + item.title : "")
        // Only while it begins does its tool say something here.
        let progress = away.flatMap { $0.state == .starting ? fleet.cloud.talk($0.id).progress : nil } ?? ""
        let words = PartLook.words(away: away, item, progress: progress) ?? PartLook.words(item, session, isPaused: mission.isPaused)
        Button { fleet.show(part) } label: {
            HStack(spacing: 10) {
                Beacon(name: item.name, seed: item.project.rawValue, size: 28, isLive: look == .working, signal: look.signal).opacity(look == .waiting || look == .stopped ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) { Text(name).fontWeight(.medium).lineLimit(1); ToolTag(provider: item.provider); if item.isInCloud { CloudMark() } else if item.hasOwnBranch { BranchMark() } }
                    Text(words).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).padding(.vertical, 6)
        }
        .buttonStyle(RowButtonStyle()).help("\(item.title)\n\(words)" + (item.rounds > 1 ? "\nRound \(item.rounds)" : ""))
        .contextMenu {
            Button("Open") { fleet.show(part) }
            if item.isOpen { Button("Stop this one") { fleet.stop(part) } }
            if [.needsOwner, .failed, .stopped].contains(item.state) { Button("Go on") { fleet.goOn(mission.id, item.id) } }
            Divider()
            Button("Show the project") { model.show(item.project) }
        }
        .accessibilityLabel("\(name): \(words)").accessibilityIdentifier("project-control.fleet.part")
    }
}

// MARK: - One of its sessions

/// It cannot go on without the owner, who can answer right here.
struct AskingCard: View {
    let session: LiveSession
    let words: String
    let fleet: FleetCenter
    let hasKey: Bool

    var body: some View {
        AskFrame(title: words.capitalizedFirst, symbol: "questionmark.bubble.fill") {
            if let answer = session.lastAnswer.map(WorkReport.rest), !answer.isEmpty {
                ScrollView { AnswerText(text: answer, size: 13.5).padding(14) }
                    .defaultScrollAnchor(.bottom).frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            ReplyField(prompt: "Answer it") { session.send(text: $0) }
        } actions: {
            Gap()
            Button("Leave it") { fleet.leave(session) }.help("Takes it off the list. It does not go on.")
            let button = Button("Go on") { fleet.goOn(session) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.fleet.go-on-one")
            if hasKey { button.keyboardShortcut("y").help("Lets it go on without an answer (Command-Y)") } else { button.help("Lets it go on without an answer") }
        }
    }
}

/// On the page of a session that works on a command to all projects: what it is
/// a part of, and what comes next.
struct PartStrip: View {
    let session: LiveSession
    let model: PortfolioModel

    var body: some View {
        if let part = session.part, let fleet = model.fleet, let mission = fleet[mission: part.mission], !mission.isClosed, let item = mission[part.piece] {
            HStack(spacing: 8) {
                Image(systemName: session.asking == nil ? "square.stack.3d.up" : PartLook.needsYou.symbol)
                    .foregroundStyle(session.asking == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.needsYou)).accessibilityHidden(true)
                Text(words(item, mission)).lineLimit(2)
                Spacer(minLength: 8)
                if session.asking != nil {
                    Button("Leave it") { fleet.leave(session) }
                    Button("Go on") { fleet.goOn(session) }
                } else if session.resting != nil { Button("Stop") { session.stop() } }
                else if !session.isWorking, [.failed, .stopped, .needsOwner].contains(item.state) { Button("Go on") { fleet.goOn(session) } }
                Button("Show all") { mission.project.map { model.show($0) } ?? model.open(.home) }.help("Shows all of this command")
            }
            .font(.callout).controlSize(.small).padding(.horizontal, 10)
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.session.part")
        }
    }

    private func words(_ item: Mission.Item, _ mission: Mission) -> String {
        if let asking = session.asking { return "It needs you: " + asking }
        if let resting = session.resting { return resting }
        let round = item.state == .working && mission.settings.rounds > 1 ? "Round \(item.rounds) of at most \(mission.settings.rounds) for " : "A part of "
        return round + "“\(FleetBrief.shownCommand(mission.command))”" + (item.state == .done ? ": done" : "")
    }
}
