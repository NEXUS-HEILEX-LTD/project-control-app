import AppKit
import ProjectControlCore
import SwiftUI

/// What steps are called.
enum StepText {
    static func symbol(_ kind: TimelineStep.Kind) -> String {
        switch kind {
        case .command: "terminal"
        case .read: "doc.text"
        case .edit: "pencil"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .agent: "person.2"
        case .question: "questionmark.bubble"
        case .other: "wrench.and.screwdriver"
        }
    }

    static func verb(_ step: TimelineStep) -> String {
        switch step.status {
        case .declined: return "Not allowed:"
        case .stopped: return "Stopped:"
        default: break
        }
        let isRunning = step.status == .running
        switch step.kind {
        case .command: return isRunning ? "Running" : "Ran"
        case .read: return isRunning ? "Reading" : "Read"
        case .edit:
            if isRunning { return "Changing" }
            let kinds = Set(step.changes.map(\.kind))
            return kinds == [.added] ? "Created" : (kinds == [.deleted] ? "Deleted" : (kinds == [.moved] ? "Moved" : "Changed"))
        case .search: return isRunning ? "Searching for" : "Searched for"
        case .web: return isRunning ? "Looking up" : "Looked up"
        case .agent: return isRunning ? "An agent works on" : "An agent worked on"
        case .question: return isRunning ? "Asking you" : "Asked you"
        case .other: return step.tool
        }
    }

    /// A step that waits for the owner's word has not begun.
    static func asking(_ step: TimelineStep) -> String {
        switch step.kind {
        case .command: "Asks to run"
        case .read: "Asks to read"
        case .edit: "Asks to change"
        case .search: "Asks to search for"
        case .web: "Asks to look up"
        case .agent: "Asks to send an agent for"
        case .question: "Asks you"
        case .other: "Asks to use " + step.tool
        }
    }

    static func subject(_ step: TimelineStep, folder: String) -> String {
        let text: String
        switch step.kind {
        case .read, .edit:
            let paths = step.changes.isEmpty ? [step.subject] : step.changes.map { $0.movedTo ?? $0.path }
            text = SessionHandoff.relative(paths.first ?? "", to: folder) + (paths.count > 1 ? " and \(paths.count - 1) more" : "")
        case .search:
            // "tiles in /Users/…/atlas/Sources"
            guard let place = step.subject.range(of: " in /", options: .backwards) else { text = step.subject; break }
            let path = SessionHandoff.relative(String(step.subject[place.lowerBound...].dropFirst(4)), to: folder)
            text = step.subject[..<place.lowerBound] + (path == "." ? "" : " in " + path)
        case .question:
            let questions = step.subject.split(whereSeparator: \.isNewline)
            text = (questions.first.map(String.init) ?? "") + (questions.count > 1 ? " and \(questions.count - 1) more" : "")
        default: text = step.subject
        }
        return ApplicationVisibleText.shown(text.split(whereSeparator: \.isNewline).joined(separator: " ⏎ "))
    }

    /// The whole of what the line can show only a part of. Files of a change
    /// have their names above what changed in them.
    static func whole(_ step: TimelineStep, folder: String) -> String? {
        guard step.changes.isEmpty, step.subject.contains(where: \.isNewline) || step.subject.count > lineLength else { return nil }
        return [.read, .edit].contains(step.kind) ? SessionHandoff.relative(step.subject, to: folder) : step.subject
    }
    /// About as much as one line holds.
    private static let lineLength = 90

    /// The name above a change, where the line does not say it.
    static func name(of change: FileChange, in step: TimelineStep, folder: String) -> String? {
        let name = SessionHandoff.relative(change.path, to: folder) + (change.movedTo.map { " → " + SessionHandoff.relative($0, to: folder) } ?? "")
        return step.changes.count > 1 || name.count > lineLength ? name : nil
    }

    /// An edit's own report repeats the change that is shown.
    static func showsOutput(_ step: TimelineStep) -> Bool { !step.output.isEmpty && (step.changes.isEmpty || step.status != .succeeded) }

    /// What it does right now, in one line, for tiles and the end of a page.
    static func now(_ step: TimelineStep, folder: String) -> String { verb(step) + " " + String(subject(step, folder: folder).prefix(200)) }

    /// "Read 4 files, ran 3 commands". What still runs is not counted yet.
    static func summary(_ entries: [TimelineEntry]) -> String {
        let steps = entries.compactMap { if case let .step(step) = $0.content, step.status != .running { step } else { nil } }
        func count(_ number: Int, _ one: String, _ many: String) -> String? { number == 0 ? nil : (number == 1 ? one : many.replacingOccurrences(of: "#", with: "\(number)")) }
        func number(_ kind: TimelineStep.Kind) -> Int { steps.count { $0.kind == kind } }
        let changed = Set(steps.filter { $0.kind == .edit }.flatMap { $0.changes.isEmpty ? [$0.subject] : $0.changes.map(\.path) }).count
        let parts = [
            count(changed, "changed a file", "changed # files"), count(number(.command), "ran a command", "ran # commands"),
            count(Set(steps.filter { $0.kind == .read }.map(\.subject)).count, "read a file", "read # files"), count(number(.search), "searched", "searched # times"),
            count(number(.web), "looked something up", "looked up # pages"), count(number(.agent), "sent an agent", "sent # agents"),
            count(number(.question), "asked you", "asked you # times"), count(number(.other), "used another tool", "used other tools # times")
        ].compactMap { $0 }
        guard parts.isEmpty else { return parts.joined(separator: ", ").capitalizedFirst }
        let isRunning = entries.contains { if case let .step(step) = $0.content { step.status == .running } else { false } }
        return isRunning ? "Begins" : "Thought about it"
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds.rounded()))) s" }
        let minutes = Int(seconds) / 60
        return minutes < 60 ? "\(minutes) min \(Int(seconds) % 60) s" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// The conversation of one session. It opens at the end and stays there while
/// the session writes, until the owner scrolls away.
struct Transcript: View {
    let session: LiveSession
    /// Shows a file of the session in the list of changes.
    var showChange: (String) -> Void = { _ in }
    /// Goes back to before a prompt, by its ID.
    var tryAgain: (String) -> Void = { _ in }
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    @State private var limit = Self.page
    /// Whether the scroll bar takes room, where macOS always shows it.
    @State private var scrolls = false
    @State private var places = FoundPlaces()
    @AppStorage(Self.showsStepsKey) private var showsSteps = false

    /// Every step stands there instead of "Read 4 files".
    static let showsStepsKey = "sessionShowsSteps"
    static let page = 60
    static let width: CGFloat = 780

    private struct Frame: Equatable { var offset: CGFloat, content: CGFloat, visible: CGFloat
        var isAtEnd: Bool { offset + visible >= content - 48 }
    }
    private struct Hit: Equatable { var row: String?, words: String, drawn: Int }

    var body: some View {
        let rows = session.rows.suffix(limit), asked = Set(session.requests.compactMap(\.stepID)), search = session.search
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if session.hasEarlier || session.rows.count > rows.count {
                    Button(session.history == .loading ? "Reading…" : "Show earlier") { showEarlier(rows.first?.id) }
                        .buttonStyle(.link).disabled(session.history == .loading).frame(maxWidth: .infinity)
                }
                ForEach(rows) { row in
                    TimelineRowView(row: row, folder: session.folder, isLast: row.id == rows.last?.id && session.isWorking, asked: asked,
                        showsSteps: showsSteps, searched: row.id == search.current ? search.words.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                        showChange: showChange, takeBack: { session.takeBack(row.id) }, tryAgain: { tryAgain(row.id) }, session: session).equatable()
                }
                // What it waits for is right below, with the way to answer.
                if session.isWorking || session.isGettingPlan, !session.needsOwner { WorkingLine(session: session) }
                ForEach(session.queue) { next in
                    switch next {
                    case let .command(run): WaitingRunView(run: run, shell: session.shell)
                    case let .prompt(entry): if case let .prompt(prompt) = entry.content { WaitingPrompt(id: entry.id, prompt: prompt, session: session) }
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: Self.width, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            .frame(maxWidth: .infinity).padding(.trailing, scrolls ? 0 : Metrics.scrollBar)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Frame.self) { Frame(offset: $0.contentOffset.y + $0.contentInsets.top, content: $0.contentSize.height, visible: $0.containerSize.height) } action: { old, new in
            if scrolls != (new.content > new.visible) { scrolls.toggle() }
            // Only a scroll moves away from the end; growing text does not.
            if old.content == new.content, old.visible == new.visible { isAtEnd = new.isAtEnd }
            // What was found stays in sight.
            else if isAtEnd, search.current == nil { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: session.writtenCount) { isAtEnd = true; position.scrollTo(edge: .bottom) }
        .task(id: Hit(row: search.current, words: search.words, drawn: places.drawn)) {
            guard let id = search.current, let index = session.rows.firstIndex(where: { $0.id == id }) else { return }
            isAtEnd = false
            limit = max(limit, session.rows.count - index + 10)
            // Only what is there can be gone to: the row first, and then the
            // words in it. Once they are drawn this begins again, however long
            // the row took to be there and to open for them.
            for wait in [20, 60, 200] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                if wait == 20 { position.scrollTo(id: id, anchor: .center) } else { proxy.scrollTo(ConversationSearch.place, anchor: .center) }
            }
        }
        .overlay(alignment: .bottom) {
            if !isAtEnd {
                Button { isAtEnd = true; withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .bottom) } } label: {
                    Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold)).frame(width: 32, height: 32)
                        .background(Palette.panel, in: Circle()).overlay { Circle().strokeBorder(Color.primary.opacity(0.14)) }
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                }
                .buttonStyle(.plain).padding(.bottom, 10).help("Go to the end").accessibilityLabel("Go to the end")
            }
        }
        .environment(\.foundPlaces, places)
        .accessibilityIdentifier("project-control.transcript")
        }
    }

    private func showEarlier(_ first: String?) {
        isAtEnd = false
        Task {
            if session.rows.count <= limit { await session.loadEarlier() }
            limit += Self.page
            // What was at the top stays where it was.
            if let first { position.scrollTo(id: first, anchor: .top) }
        }
    }
}

/// One row, drawn again only when it changes.
struct TimelineRowView: View, Equatable {
    let row: TimelineRow
    let folder: String
    /// It is the one that is being worked on.
    let isLast: Bool
    /// The steps that wait for the owner's word.
    var asked: Set<String> = []
    var showsSteps = false
    /// The words this row was found by, while it is shown for them.
    var searched: String?
    var showChange: (String) -> Void = { _ in }
    var takeBack: () -> Void = {}
    var tryAgain: () -> Void = {}
    var session: LiveSession?

    nonisolated static func == (left: TimelineRowView, right: TimelineRowView) -> Bool {
        left.row == right.row && left.isLast == right.isLast && left.folder == right.folder && left.asked == right.asked
            && left.showsSteps == right.showsSteps && left.searched == right.searched
    }

    var body: some View {
        content.environment(\.searched, searched)
            .background { if searched != nil { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .findHighlightColor).opacity(0.14)).padding(-9) } }
    }

    @ViewBuilder private var content: some View {
        switch row.content {
        case let .prompt(prompt): PromptBubble(prompt: prompt, date: row.date, isManager: session?.manages != nil, takeBack: takeBack, tryAgain: tryAgain)
        case let .answer(text):
            if let session, let managers = session.managers {
                VStack(alignment: .leading, spacing: 11) {
                    AnswerView(text: text, isStreaming: row.isStreaming)
                    if !row.isStreaming { NamedProjects(text: text, model: managers.model, except: session.manages?.project) }
                }
            } else { AnswerView(text: text, isStreaming: row.isStreaming) }
        case let .steps(entries): StepsView(entries: entries, folder: folder, isLive: isLast, asked: asked, showsAll: showsSteps)
        case let .shell(run):
            ShellRunView(run: run, stop: { session?.shell.stop(run.id) }, share: { session?.shell.share(run.id, $0) }, again: { session?.runAgain(run) },
                behind: { session?.shell.background(in: run.root) })
        case let .proposal(text):
            VStack(alignment: .leading, spacing: 10) {
                Label("Its plan", systemImage: "map").font(.headline)
                AnswerText(text: text)
            }.panel(padding: 16)
        case let .notice(notice):
            if let session, let managers = session.managers, let line = managers[session]?.lines.first(where: { $0.id == row.id }) { ManagerLine(line: line, model: managers.model) }
            else { NoticeLine(notice: notice) }
        case let .turnEnd(end, changes): TurnEndView(end: end, changes: changes, folder: folder, showChange: showChange)
        }
    }
}

/// What the owner said, on the right.
private struct PromptBubble: View {
    let prompt: TimelinePrompt
    let date: Date?
    /// It was said to the Manager. That conversation has no copies: the words
    /// only come back to the line.
    let isManager: Bool
    let takeBack: () -> Void
    let tryAgain: () -> Void
    @State private var isOpen = false
    @State private var isHovered = false
    @Environment(\.searched) private var searched
    private static let folded = 14
    private var again: String { isManager ? "Say it again" : "Change it and try again" }
    private var againHelp: String {
        isManager ? "Puts these words where you write, to send them again or to change them." : "Opens a copy that ends right before this prompt, with the prompt ready to change. This session stays as it is."
    }

    var body: some View {
        // Of a command to all projects, its title and the owner's own words, and
        // of what this app says about a pull request the beginning.
        let lines = prompt.text.split(separator: "\n", omittingEmptySubsequences: false), folded = FleetPlan.wrote(prompt.text) || PullBrief.wrote(prompt.text) ? 3 : Self.folded
        let part = isOpen ? nil : ConversationSearch.excerpt(prompt.text, searched, around: folded)
        let isLong = lines.count > folded || prompt.text.utf8.count > 4_000 || part != nil
        let shown = part ?? (isOpen || !isLong || searched != nil ? prompt.text : String(lines.prefix(folded).joined(separator: "\n").prefix(2_000)) + " …")
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 0) {
                Spacer(minLength: 80)
                VStack(alignment: .leading, spacing: 7) {
                    if prompt.attachments > 0 {
                        Label(prompt.attachments == 1 ? "A picture" : "\(prompt.attachments) pictures", systemImage: "photo").font(.callout).foregroundStyle(.secondary)
                    }
                    if !prompt.text.isEmpty {
                        Text(AttributedString(ReadableText.shown(shown)).marking(searched)).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .modifier(FoundPlace(isHere: searched != nil))
                    }
                    if isLong { Button(isOpen ? "Show less" : "Show all of it") { isOpen.toggle() }.buttonStyle(.link).font(.callout) }
                }
                .padding(.horizontal, 15).padding(.vertical, 10)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .opacity(prompt.delivery == .sending ? 0.6 : 1)
                .overlay(alignment: .bottomLeading) {
                    if isHovered, prompt.delivery == .sent {
                        HStack(spacing: 2) {
                            CopyButton(text: prompt.text)
                            Button(action: tryAgain) {
                                Image(systemName: "arrow.uturn.backward").font(.system(size: 11)).foregroundStyle(.secondary)
                                    .frame(width: 22, height: 20).background(Palette.panel, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(again + ". " + againHelp).accessibilityLabel(again)
                        }
                        .fixedSize().offset(x: -52, y: -8)
                    }
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            if case let .failed(reason) = prompt.delivery {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.failed)
                    Text("Not sent. " + reason).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    Button("Edit and send again", action: takeBack).buttonStyle(.link)
                }.font(.callout)
            }
        }
        .contextMenu {
            Button("Copy") { CopyButton.copy(prompt.text) }
            if prompt.delivery == .sent { Button(again, action: tryAgain) }
        }
        // Of a long one only the lines around what was found, also where the owner had opened it.
        .onChange(of: searched) { if searched != nil { isOpen = false } }
        .help(date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
        .accessibilityElement(children: .contain).accessibilityLabel("You")
        .accessibilityAction(named: again) { if prompt.delivery == .sent { tryAgain() } }
    }
}

/// A prompt the tool has not read yet.
private struct WaitingPrompt: View {
    let id: String
    let prompt: TimelinePrompt
    let session: LiveSession
    var body: some View {
        let isHeld = session.isHeld(id), canWithdraw = session.canWithdraw(id), tool = ToolTag.shortName(session.provider)
        VStack(alignment: .trailing, spacing: 5) {
            Text(ReadableText.shown(String(prompt.text.prefix(600)))).font(.system(size: 14)).lineLimit(4).foregroundStyle(.secondary)
                .padding(.horizontal, 15).padding(.vertical, 10)
                .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            HStack(spacing: 8) {
                if let run = session.awaited(by: id) {
                    Text("Waits for \(Text(ApplicationVisibleText.shown(run.command.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")).font(.system(size: 12, design: .monospaced)))")
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                } else {
                    Text(isHeld ? "Waits for the one before it" : session.lacksSignIn ? "Waits until you are signed in" : session.reading(of: id)).foregroundStyle(.secondary)
                        .help(canWithdraw ? "" : "\(tool) has it already. If you stop \(tool) before it reads this, the text comes back")
                }
                if isHeld { Button("Send now") { session.goOn(through: id) }.buttonStyle(.link).fixedSize().help("The command goes on, and \(tool) hears what it has printed so far") }
                if canWithdraw { Button("Take back") { session.withdraw(id) }.buttonStyle(.link).fixedSize().help("Puts it back where you write. The up arrow does that with all that wait") }
            }.font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 80)
        .accessibilityElement(children: .contain)
    }
}

private struct AnswerView: View {
    let text: String
    let isStreaming: Bool
    @State private var isHovered = false
    var body: some View {
        AnswerText(text: text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) { if isHovered, !isStreaming { CopyButton(text: text).offset(x: 24) } }
            .onHover { isHovered = $0 }
            .contextMenu { Button("Copy the answer") { CopyButton.copy(text) } }
    }
}

/// Steps in a row. A finished group is one line; the running one shows its
/// newest steps.
private struct StepsView: View {
    let entries: [TimelineEntry]
    let folder: String
    let isLive: Bool
    let asked: Set<String>
    let showsAll: Bool
    /// What the owner chose for this group.
    @State private var opened: Bool?
    @Environment(\.searched) private var searched
    private static let liveSteps = 3
    private var isOpen: Bool { opened ?? (showsAll || searched != nil) }

    private var steps: [TimelineStep] { entries.compactMap { if case let .step(step) = $0.content { step } else { nil } } }

    var body: some View {
        let found = searched.flatMap { words in entries.first { ConversationSearch.isIn($0, words, folder) }?.id }
        if entries.count == 1 || isLive && entries.count <= Self.liveSteps {
            VStack(alignment: .leading, spacing: 4) { ForEach(entries) { line($0, found) } }
        } else {
            let failed = steps.count { $0.status == .failed }, refused = steps.count { $0.status == .declined }
            VStack(alignment: .leading, spacing: 4) {
                Button { opened = !isOpen } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 16)
                        Text(StepText.summary(entries))
                        if failed > 0 { Text(failed == 1 ? "1 did not work" : "\(failed) did not work").foregroundStyle(.tertiary) }
                        if refused > 0 { Text("\(refused) not allowed").foregroundStyle(.tertiary) }
                    }
                    .font(.callout).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(StepText.summary(entries)).accessibilityHint(isOpen ? "Hides the steps" : "Shows the steps")
                if isOpen { ForEach(entries) { line($0, found) } }
                else if isLive { ForEach(entries.suffix(Self.liveSteps)) { line($0, found) } }
            }
            .onChange(of: showsAll) { opened = nil }
            .modifier(OpensWhenFound(opened: $opened))
        }
    }

    private func line(_ entry: TimelineEntry, _ found: String?) -> some View {
        Group {
            switch entry.content {
            case let .step(step): StepLine(step: step, folder: folder, isAsked: asked.contains(entry.id)).equatable()
            case let .thinking(text): ThoughtLine(text: text, isStreaming: entry.isStreaming)
            default: EmptyView()
            }
        }.environment(\.holdsPlace, found == entry.id)
    }
}

/// What the owner folded away opens again when something is found in it.
struct OpensWhenFound: ViewModifier {
    @Binding var opened: Bool?
    @Environment(\.searched) private var searched
    func body(content: Content) -> some View { content.onChange(of: searched) { if searched != nil { opened = nil } } }
}

private struct ThoughtLine: View {
    let text: String
    let isStreaming: Bool
    @State private var opened: Bool?
    @Environment(\.searched) private var searched
    var body: some View {
        let isOpen = opened ?? (searched.map { ConversationSearch.isIn(TimelineEntry(id: "", content: .thinking(text)), $0, "") } ?? false)
        VStack(alignment: .leading, spacing: 6) {
            Button { opened = !isOpen } label: {
                HStack(spacing: 8) {
                    Image(systemName: "brain").font(.system(size: 11)).frame(width: 16)
                    Text(isStreaming ? "Thinking" : "Thought")
                    if !isOpen, let last = text.split(separator: "\n").last { Text(ReadableText.shown(String(last.prefix(240)))).foregroundStyle(.tertiary).lineLimit(1) }
                }.font(.callout).foregroundStyle(.secondary).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(text.isEmpty)
            if isOpen { AnswerText(text: text, size: 13).foregroundStyle(.secondary).padding(.leading, 24) }
        }.modifier(OpensWhenFound(opened: $opened))
    }
}

/// One step: what was done, and on a click what came of it.
struct StepLine: View, Equatable {
    let step: TimelineStep
    let folder: String
    var isAsked = false
    @State private var opened: Bool?
    @Environment(\.searched) private var searched
    /// What was looked for may stand only in what a click shows.
    private var found: ConversationSearch.Part? { searched.flatMap { ConversationSearch.part(of: step, $0, folder) } }

    nonisolated static func == (left: StepLine, right: StepLine) -> Bool {
        left.step == right.step && left.folder == right.folder && left.isAsked == right.isAsked
    }
    private var waits: Bool { isAsked && step.status == .running }

    private var hasMore: Bool {
        step.note != nil || StepText.whole(step, folder: folder) != nil || StepText.showsOutput(step)
            || step.changes.contains { !$0.diff.isEmpty || StepText.name(of: $0, in: step, folder: folder) != nil }
    }

    var body: some View {
        let found = found, isOpen = opened ?? (found != nil && found != .line)
        VStack(alignment: .leading, spacing: 8) {
            // Without more to show it is a line of text, not a faded button.
            Group { if hasMore { Button { opened = !isOpen } label: { line }.buttonStyle(.plain).help("Shows what came of it") } else { line } }
                .modifier(FoundPlace(isHere: found == .line))
            if isOpen { detail(found).padding(.leading, 24) }
        }
        .modifier(OpensWhenFound(opened: $opened))
        .accessibilityElement(children: .contain)
    }

    private var line: some View {
        HStack(spacing: 8) {
            sign.frame(width: 16)
            Text(waits ? StepText.asking(step) : StepText.verb(step)).foregroundStyle(.secondary).fixedSize()
            let subject = StepText.subject(step, folder: folder)
            if !subject.isEmpty {
                Text(AttributedString(subject).marking(searched)).font([.agent, .question, .web].contains(step.kind) ? .callout : .system(size: 12, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
            }
            if let latest = step.innerLatest, step.status == .running {
                Text("\(step.innerSteps) steps, now \(ApplicationVisibleText.shown(latest))").foregroundStyle(.tertiary).lineLimit(1)
            }
            if !step.changes.isEmpty {
                let counts = step.changes.map(\.counts)
                ChangeCounts(added: counts.reduce(0) { $0 + $1.added }, removed: counts.reduce(0) { $0 + $1.removed })
            }
            if let start = step.startedAt, let end = step.endedAt, end.timeIntervalSince(start) >= 3 {
                Text(StepText.duration(end.timeIntervalSince(start))).foregroundStyle(.tertiary).monospacedDigit().fixedSize()
            }
            if step.status == .failed, let code = step.exitCode, code != 0 { Text("exit \(code)").foregroundStyle(Palette.failed).fixedSize() }
            Spacer(minLength: 0)
        }
        .font(.callout).padding(.vertical, 2).contentShape(Rectangle())
    }

    @ViewBuilder private var sign: some View {
        switch step.status {
        case .running where waits: Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(Palette.needsYou)
        case .running: LiveRing(width: 2).frame(width: 12, height: 12)
        case .failed: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.failed).accessibilityLabel("Did not work")
        case .declined, .stopped: Image(systemName: "nosign").font(.system(size: 11)).foregroundStyle(.secondary)
        case .succeeded: Image(systemName: StepText.symbol(step.kind)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func detail(_ found: ConversationSearch.Part?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let note = step.note {
                Group {
                    // Codex looks at files with commands.
                    if step.tool == "Shell" { OutputBlock(text: note, isCommand: true) }
                    else { marked(ReadableText.shown(note)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                }.modifier(FoundPlace(isHere: found == .note))
            }
            if let subject = StepText.whole(step, folder: folder) ?? ([.command, .other].contains(step.kind) && !step.subject.isEmpty ? step.subject : nil) {
                OutputBlock(text: subject, isCommand: true).modifier(FoundPlace(isHere: found == .subject))
            }
            ForEach(step.changes) { change in
                VStack(alignment: .leading, spacing: 8) {
                    if let name = StepText.name(of: change, in: step, folder: folder) {
                        marked(ApplicationVisibleText.shown(name)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if !change.diff.isEmpty { DiffView(diff: change.diff) }
                }.modifier(FoundPlace(isHere: found == .change(change.id)))
            }
            if StepText.showsOutput(step) { OutputBlock(text: step.output).modifier(FoundPlace(isHere: found == .output)) }
        }
    }

    private func marked(_ text: String) -> Text { Text(AttributedString(text).marking(searched)) }
}

/// What a command printed, or the command itself.
struct OutputBlock: View {
    let text: String
    var isCommand = false
    @Environment(\.searched) private var searched
    private static let shownBytes = 40_000

    var body: some View {
        let isCut = text.utf8.count > Self.shownBytes
        let all = isCut ? String(text.suffix(Self.shownBytes / 2)) : text, part = ConversationSearch.excerpt(text, searched)
        let shown = ApplicationVisibleText.shown(part ?? all)
        ScrollView {
            Text(AttributedString(isCommand || part != nil ? shown : (isCut ? "…" : "") + shown).marking(searched)).font(.system(size: 11.5, design: .monospaced)).lineSpacing(2)
                .foregroundStyle(isCommand ? .primary : .secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
        }
        .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
        .defaultScrollAnchor(isCommand ? .top : .bottom)
        .background(isCommand ? Palette.panel : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { if isCommand { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line) } }
        .contextMenu { Button("Copy") { CopyButton.copy(text) } }
    }
}

private struct NoticeLine: View {
    let notice: TimelineNotice
    @State private var opened: Bool?
    @Environment(\.searched) private var searched
    var body: some View {
        // What it says at once needs no unfolding.
        let isHere = searched.map { ConversationSearch.holds(notice.text, $0) } ?? false, isOpen = opened ?? (searched != nil && !isHere)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: notice.level == .information ? "info.circle" : "exclamationmark.triangle.fill").font(.system(size: 11)).frame(width: 16)
                    .foregroundStyle(notice.level == .failure ? AnyShapeStyle(Palette.failed) : (notice.level == .warning ? AnyShapeStyle(Palette.needsYou) : AnyShapeStyle(.secondary)))
                Text(AttributedString(ReadableText.shown(notice.text)).marking(searched)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .modifier(FoundPlace(isHere: isHere))
                if notice.detail != nil { Button(isOpen ? "Less" : "More") { opened = !isOpen }.buttonStyle(.link) }
            }.font(.callout)
            if isOpen, let detail = notice.detail { AnswerText(text: detail, size: 13).foregroundStyle(.secondary).padding(.leading, 24) }
        }.modifier(OpensWhenFound(opened: $opened))
    }
}

/// How a turn ended, and the files it changed.
private struct TurnEndView: View {
    let end: TimelineTurnEnd
    let changes: [ChangedFile]
    let folder: String
    let showChange: (String) -> Void
    @State private var showsAll = false
    @Environment(\.searched) private var searched
    private static let shown = 6
    private var found: Int? { searched.flatMap { ConversationSearch.file(in: changes, $0, folder) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                switch end.outcome {
                case .finished: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.done).frame(width: 16)
                case .stopped: Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 16)
                case .failed: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.failed).frame(width: 16)
                }
                Text(AttributedString(line).marking(searched)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .modifier(FoundPlace(isHere: searched != nil && found == nil))
            }.font(.callout).foregroundStyle(.secondary)
            if !changes.isEmpty { files(found) }
        }
    }

    private var line: String {
        let time = end.seconds.map { " after " + StepText.duration($0) } ?? ""
        switch end.outcome {
        case .finished: return "Finished" + time
        case .stopped: return "You stopped it" + time
        case .failed: return end.message.map(ReadableText.shown) ?? "It ended with an error" + time
        }
    }

    private func files(_ found: Int?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(changes.count == 1 ? "1 file changed" : "\(changes.count) files changed").fontWeight(.medium)
                ChangeCounts(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed })
                Spacer()
            }.padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 5)
            ForEach(showsAll || (found ?? 0) >= Self.shown ? changes : Array(changes.prefix(Self.shown))) { file in
                Button { showChange(file.path) } label: {
                    HStack(spacing: 8) {
                        Text(AttributedString(ApplicationVisibleText.shown(SessionHandoff.relative(file.path, to: folder))).marking(searched)).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
                        if file.kind == .added { Text("new").foregroundStyle(.tertiary) }
                        if file.kind == .deleted { Text("deleted").foregroundStyle(.tertiary) }
                        Spacer(minLength: 8)
                        ChangeCounts(added: file.added, removed: file.removed)
                    }.font(.callout).padding(.horizontal, 8).padding(.vertical, 4)
                }.buttonStyle(RowButtonStyle()).padding(.horizontal, 4).help("Shows the change").modifier(FoundPlace(isHere: found.map { changes[$0].id == file.id } ?? false))
            }
            if changes.count > Self.shown {
                Button(showsAll ? "Show fewer" : "Show all \(changes.count)") { showsAll.toggle() }.buttonStyle(.link).font(.callout).padding(.horizontal, 12).padding(.top, 4)
            }
        }
        .padding(.bottom, 7).panel(radius: 10)
    }
}

/// The last line while the session works: for how long, and on what.
struct WorkingLine: View {
    let session: LiveSession

    /// The Manager's plan is not shown before it is whole, and for many projects
    /// that takes a while.
    static func words(_ session: LiveSession) -> String {
        guard let scope = session.manages else { return "Working" }
        if session.isReadingFacts { return scope.project == nil ? "Reads how your projects stand" : "Reads how the project stands" }
        if session.isGettingPlan, !session.isWorking { return "Gets the plan ready" }
        guard let size = session.planSize else { return "Working" }
        return scope.project == nil && size > 1 ? "Writing the plan, \(size) projects so far" : "Writing the plan…"
    }

    var body: some View {
        HStack(spacing: 8) {
            if case let .holding(_, reason) = session.phase {
                Image(systemName: "hourglass").font(.system(size: 11)).foregroundStyle(Palette.needsYou).frame(width: 16)
                Text(reason)
            } else {
                LiveRing(width: 2).frame(width: 12, height: 12).frame(width: 16)
                Text(Self.words(session)).monospacedDigit()
            }
            if let since = session.phase.since {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(StepText.duration(max(0, context.date.timeIntervalSince(since)))).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
