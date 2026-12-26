import ProjectControlCore
import SwiftUI

/// Words of a session that the owner decides about: the beginning, and all of
/// it with one click. Nothing in it is hidden.
struct SpokenWords: View {
    let text: String
    var limit = 8
    @State private var showsAll = false

    /// Cut off by the number of its lines or by its length.
    private var isLong: Bool { text.count > 700 || text.split(separator: "\n", omittingEmptySubsequences: false).count > limit }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ReadableText.shown(text)).lineLimit(showsAll ? nil : limit).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if isLong { Button(showsAll ? "Show less" : "Show all of it") { showsAll.toggle() }.buttonStyle(.link) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A session of one project wants to ask another project something. It goes
/// there, or not, by the owner's click.
struct TalkCard: View {
    let talk: ProjectTalk
    let model: PortfolioModel
    /// On the page of the session that asks it is clear which one it is.
    var showsSession = true

    private var talks: TalkCenter { model.talks }
    private var from: String { model.projectName(talk.from) }
    private var name: String { talks.name(talk) }

    var body: some View {
        if talk.stage == .answered { answer } else { question }
    }

    private var question: some View {
        AskFrame(title: "\(from) wants to ask \(talk.to == nil ? "“\(name)”" : name) something", detail: detail, symbol: "bubble.left.and.bubble.right.fill") {
            SpokenWords(text: talk.text)
            if talk.to == nil {
                HStack(spacing: 10) {
                    Text("No project here is called “\(name)”. Which one is meant?").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Menu("Choose") {
                        ForEach(model.sessions.projectChoices.filter { $0.id != talk.from }) { project in Button(model.projectName(project.id)) { talks.choose(project.id, for: talk.id) } }
                    }.fixedSize().accessibilityIdentifier("project-control.talk.choose")
                }.font(.callout)
            }
            if let problem = talk.problem { SheetNote(text: problem, isWarning: true) }
        } actions: {
            if showsSession { Button("Open the session") { open(talk.asker) } }
            Gap()
            Button("Don't allow") { talks.drop(talk.id) }.accessibilityIdentifier("project-control.talk.drop")
            if talk.to != nil {
                Button("Always allow") { Task { await talks.allow(talk.id, always: true) } }
                    .help("From now on \(from) and \(name) write to each other without asking you, up to \(TalkCenter.mostByThemselves) times an hour. You can end that in their setup.").accessibilityIdentifier("project-control.talk.always")
                Button(talk.problem == nil ? "Allow once" : "Try again") { Task { await talks.allow(talk.id) } }.buttonStyle(.borderedProminent)
                    .help("A session of \(name) answers this one question. The answer goes back by itself.").accessibilityIdentifier("project-control.talk.allow")
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.talk")
    }

    private var detail: String {
        let who = showsSession ? "Its session “\(ApplicationVisibleText.shown(talk.asker.title))” writes this. " : ""
        return who + (talk.to == nil ? "" : "A session of \(name) answers, and the answer comes back.")
    }

    /// The answer is there, and the session that asked could not have it.
    private var answer: some View {
        AskFrame(title: "\(name) has answered \(from)", detail: talk.problem, symbol: "bubble.left.and.bubble.right.fill") {
            SpokenWords(text: talk.answer ?? "")
        } actions: {
            Button("Copy the answer") { CopyButton.copy(talk.answer ?? "") }
            Gap()
            Button("Drop it") { talks.drop(talk.id) }
            Button("Give it to its session") { Task { await talks.deliver(talk.id) } }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.talk.deliver")
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.talk")
    }

    private func open(_ session: SessionAddress) { model.show(model.center.open(session.record)) }
}

/// One line above the place to write: what goes on beside this session, and
/// what can be done about it.
struct SessionLine<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).lineLimit(2)
            Spacer(minLength: 8)
            actions
        }
        .font(.callout).controlSize(.small).padding(.horizontal, 10)
        .accessibilityElement(children: .contain)
    }
}

/// On the page of a session: what it waits for, what it asked other projects,
/// whom it answers, and what it proposes to do next.
struct BesideSession: View {
    let session: LiveSession
    let model: PortfolioModel
    @State private var showsSteps = false

    var body: some View {
        let talks = model.talks!, routines = model.routines!
        let asked = talks.talks.filter { $0.asker.id == session.recordID }, steps = session.isWorking ? [] : talks.steps(from: session)
        if let rest = routines.rest(of: session) {
            SessionLine(symbol: "moon.zzz", text: "The plan of \(session.provider.displayName) is used up. This session goes on by itself at \(TimeText.time(rest.at)).") {
                Button("Don't go on") { session.stop() }
                Button("Go on now") { routines.goOnNow(session) }
            }.accessibilityIdentifier("project-control.session.rest")
        }
        if let talk = asked.first(where: { $0.stage != .sent }) { TalkCard(talk: talk, model: model, showsSession: false) }
        ForEach(asked.filter { $0.stage == .sent }) { talk in
            SessionLine(symbol: "bubble.left.and.bubble.right", text: "\(talks.name(talk)) answers “\(CloudBrief.line(talk.text, 80))”. The answer comes here.") {
                Button("Show") { if let answerer = model.center.session(talk.answerer) { model.show(answerer) } }
            }
        }
        if let talk = talks.talks.first(where: { $0.stage == .sent && $0.answerer == session.recordID }) {
            SessionLine(symbol: "bubble.left.and.bubble.right", text: "It answers a question of \(model.projectName(talk.from)). Its last message goes back there.") {
                Button("Show") { model.show(model.center.open(talk.asker.record)) }
            }
        }
        if !steps.isEmpty {
            SessionLine(symbol: "lightbulb", text: steps.count == 1 ? "It proposes something to do next." : "It proposes \(steps.count) things to do next.") {
                Button(showsSteps ? "Hide" : "Show") { showsSteps.toggle() }.accessibilityIdentifier("project-control.session.steps")
            }
            if showsSteps { ScrollView { StepRows(steps: steps, model: model, showsSource: false) }.frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true).panel() }
        }
    }
}

// MARK: What could be done next

/// What sessions propose. Each begins with a click.
struct StepRows: View {
    let steps: [ProjectStep]
    let model: PortfolioModel
    var showsSource = true
    var body: some View {
        VStack(spacing: 2) { ForEach(steps) { StepRow(step: $0, model: model, showsSource: showsSource) } }.padding(6)
    }
}

private struct StepRow: View {
    let step: ProjectStep
    let model: PortfolioModel
    let showsSource: Bool
    @State private var showsAll = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb").foregroundStyle(.secondary).frame(width: 18).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(ReadableText.shown(step.text)).lineLimit(showsAll ? nil : 3).fixedSize(horizontal: false, vertical: true)
                if showsSource { Text("\(ApplicationVisibleText.shown(step.from.title)), \(TimeText.ago(step.date))").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Menu {
                Button("Start it on a branch of its own") { start(isApart: true) }
                Button("Keep it as a task") { model.talks.keepAsTask(step: step.id) }
                Button("Schedule it…") { model.routines.editing = model.routines.draft(for: step.project, step.text) }
                Button("Open the session that proposes it") { model.show(model.center.open(step.from.record)) }
                Divider()
                Button("Leave it") { model.talks.drop(step: step.id) }
            } label: { Image(systemName: "ellipsis").frame(width: 18) }
                .menuStyle(.button).buttonStyle(.borderless).controlSize(.small).menuIndicator(.hidden).fixedSize().help("What else you can do with it").accessibilityLabel("More about this proposal")
            Button("Start") { start() }.controlSize(.small).help("A session begins with these words.").accessibilityIdentifier("project-control.step.start")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .modifier(HoverRow())
        .onTapGesture { showsAll.toggle() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.step")
    }

    private func start(isApart: Bool = false) { Task { await model.talks.begin(step: step.id, isApart: isApart) } }
}

/// On a project's page: what its sessions propose, and the way to ask for it.
struct SuggestedSteps: View {
    let project: ProjectID
    let model: PortfolioModel

    var body: some View {
        let talks = model.talks!, steps = talks.steps(of: project), looker = talks.looker(at: project)
        if !steps.isEmpty || looker != nil || talks.stepProblems[project] != nil {
            VStack(alignment: .leading, spacing: 10) {
                GroupTitle(title: "Suggested next", count: steps.isEmpty ? nil : steps.count) {
                    if steps.count > 1 {
                        Button("Start all") { Task { await talks.beginAll(of: project) } }.help("Each in a session of its own, on a branch of its own where that is possible").accessibilityIdentifier("project-control.steps.start-all")
                    }
                }
                if let problem = talks.stepProblems[project] { Notice(text: problem) { Button("OK") { talks.stepProblems[project] = nil } } }
                if let looker {
                    HStack(spacing: 10) {
                        LiveRing(width: 2).frame(width: 14, height: 14)
                        Text("\(ToolTag.shortName(looker.provider)) looks at the project to say what could come next. It changes nothing.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Show") { model.show(looker) }.controlSize(.small)
                    }.padding(.horizontal, 14).padding(.vertical, 11).panel()
                }
                if !steps.isEmpty { StepRows(steps: steps, model: model).panel() }
            }
        }
    }
}
