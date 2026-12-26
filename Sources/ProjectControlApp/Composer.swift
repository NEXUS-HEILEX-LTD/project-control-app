import AppKit
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// What the composer has to know about where a prompt goes.
struct ComposerContext {
    var provider: AgentProvider
    var folder: String?
    var settings: SessionSettings
    /// The tool's own.
    var commands: [SessionCommand] = []
    /// What the page carries out itself. Built only when it is asked for.
    var appCommands: @MainActor () -> [AppCommand] = { [] }
    var models: [SessionModelChoice] = []
    /// What the tool uses where the owner chose nothing.
    var toolModel: String?
    var toolEffort: String?
    var context: SessionContextUse?
    /// Tokens of the whole session so far.
    var use: SessionUse?
    var isWorking = false
    var placeholder: String
    /// Earlier prompts, for the up arrow, oldest first.
    var history: @MainActor () -> [String] = { [] }
    /// Those of other sessions, which Control-R finds as well.
    var recent: @MainActor () -> [String] = { [] }
    /// With both tools at once each uses its own model.
    var showsModel = true
    /// The Manager reads it, and divides it among all projects.
    var isForAll = false
    /// It is the conversation with the Manager itself. It only looks, so there is
    /// no level to choose, and it runs in no folder of the owner's.
    var isManager = false
    /// It runs in the cloud, which has its own rules and its own model.
    var isInCloud = false
    var allowsFullAccess = false
    /// Why nothing can be sent now.
    var blocked: String?
    /// Where a command of the owner runs. Nil where there is no folder yet.
    var shell: Shell?

    struct Shell {
        /// The folder of the session or the project, and where `cd` led.
        var root: String, folder: String
        /// How many projects it runs in.
        var count = 1
        /// Commands that were run before, oldest first.
        var history: [String]
    }
    /// What the owner ran and the tool was not told of yet.
    var runs: [ShellRun] = []
    var share: (String, Bool) -> Void = { _, _ in }

    /// The projects a prompt can name, and what sends it there. It returns the
    /// sessions that were started while the owner stays here. Without a text it
    /// goes to the first one.
    var projects: @MainActor () -> [ProjectTag] = { [] }
    var dispatch: @MainActor ([ProjectTag], String) -> [LiveSession] = { _, _ in [] }
    /// On Home the prompt goes where it is sent, and the owner with it.
    var staysHere = true
    var show: @MainActor (LiveSession) -> Void = { _ in }

    var change: (SessionSettings) -> Void
    var send: (SessionPrompt.Timing) -> Void
    var stop: () -> Void = {}
    var began: () -> Void = {}
    /// The up arrow: brings back the prompts that wait, to change them. Returns
    /// whether there were any.
    var takeBack: () -> Bool = { false }
    /// Control-C: stops what runs, the owner's command first. Returns whether
    /// there was anything.
    var interrupt: () -> Bool = { false }
    /// Control-B: lets the owner's command go on behind, so that the next one
    /// can begin. Returns whether there was any.
    var background: () -> Bool = { false }

    /// The one that is used, as far as it is known.
    var chosenModel: SessionModelChoice? {
        models.first { $0.id == settings.model } ?? (settings.model == nil ? models.first(where: \.isDefault) : nil)
    }
}

extension SessionSettings {
    /// Not every model thinks for as long as the last one did.
    mutating func choose(_ next: SessionModelChoice) {
        model = next.id
        if let effort, !next.efforts.contains(effort) { self.effort = nil }
    }
}

/// Where the owner writes, the same for both tools and on every page.
struct Composer: View {
    private let draft: Draft
    private let center: CommandCenter
    private let handle: PromptEditor.Handle
    /// Where the prompt goes, on a page that starts sessions.
    private let chips: AnyView?
    private let build: @MainActor () -> ComposerContext

    @State private var caret = 0
    /// The entry the owner marked in the list, its place there, and what was
    /// written then.
    @State private var marked: (id: String, index: Int, place: String)?
    @State private var files: [String] = []
    /// The list that Escape closed. It stays closed until something is typed.
    @State private var dismissed: SuggestionQuery?
    /// The earlier prompt that stands in the field, and its place.
    @State private var recalled: (index: Int, text: String)?
    @State private var note: Note?
    @State private var isTarget = false
    /// Names that Tab found for a shell command, and how it was written then.
    @State private var found: (names: ShellCompletion.Match, text: String)?
    @State private var showsKeys = false
    /// Escape was pressed a moment ago with this in the field, and there was
    /// nothing to end.
    @State private var escaped: String?

    init(draft: Draft, center: CommandCenter, handle: PromptEditor.Handle, chips: AnyView? = nil, context: @escaping @MainActor () -> ComposerContext) {
        self.draft = draft; self.center = center; self.handle = handle; self.chips = chips; build = context
    }

    /// As things stand right now. A key can come before the page was drawn
    /// again for the one before it.
    private var context: ComposerContext { build() }

    /// A word about what was just done, or why not.
    private struct Note { var text: String; var session: LiveSession? }
    /// How a suggestion was chosen.
    private enum Choice { case enter, tab, click }

    private enum Suggestion: Identifiable {
        case command(SessionCommand), file(String), name(String), choice(QuickSwitcher.Item), project(QuickSwitcher.Item), earlier(String)
        var id: String {
            switch self {
            case let .command(command): command.id
            case let .file(text), let .name(text), let .earlier(text): text
            case let .choice(item), let .project(item): item.id
            }
        }
    }

    // MARK: What is being written

    /// Every list belongs to what was written when it opened.
    private var place: String { "\(draft.isSearching) \(caret) \(draft.line)" }
    private var names: ShellCompletion.Match? { found?.text == draft.line ? found?.names : nil }

    /// The entry that Return takes. What the owner marked stays marked when the
    /// list changes its order. A list of things to choose begins at what counts
    /// now, and else nowhere: Return alone must not take what only happens to
    /// stand first.
    private func line(in suggestions: [Suggestion]) -> Int? {
        if let marked, marked.place == place {
            if suggestions.indices.contains(marked.index), suggestions[marked.index].id == marked.id { return marked.index }
            return suggestions.firstIndex { $0.id == marked.id }
        }
        guard query?.kind == .argument, query?.text.isEmpty == true, suggestions.count > 1 else { return suggestions.isEmpty ? nil : 0 }
        return suggestions.firstIndex { if case let .choice(item) = $0 { item.isOn } else { false } }
    }

    private func mark(_ step: Int, in suggestions: [Suggestion]) {
        guard !suggestions.isEmpty else { return }
        let next = line(in: suggestions).map { ($0 + step + suggestions.count) % suggestions.count } ?? (step > 0 ? 0 : suggestions.count - 1)
        marked = (suggestions[next].id, next, place)
    }

    /// The owner changed the line. What they marked or closed belonged to the
    /// one before.
    private func edited(_ line: String) {
        guard line != draft.line else { return }
        draft.type(line)
        marked = nil; dismissed = nil
    }

    /// Names the tool itself listens to.
    private var toolNames: Set<String> { Set(context.commands.filter { $0.skillPath == nil }.flatMap { [$0.name] + $0.aliases }.map { $0.lowercased() }) }

    /// What the app carries out here. Some leave it to a tool that can do the
    /// same.
    private var ownCommands: [AppCommand] {
        let tool = toolNames
        let help = AppCommand(name: "help", aliases: ["keys", "?"], detail: "Shows the keys and signs that work here") { _ in showsKeys = true; return .done }
        return (AppCommand.settings(context) + context.appCommands() + [help]).filter { !($0.yields && tool.contains($0.name)) }
    }

    /// What a prompt begins with. Blanks before it are not sent, so they do not
    /// count here either.
    private var sign: Character? { draft.isShell || draft.isSearching ? nil : draft.text.first { !$0.isWhitespace } }

    private var typed: AppCommand.Typed? { sign == "/" ? AppCommand.typed(draft.text, in: ownCommands, taken: toolNames) : nil }

    /// The projects a prompt is for, when it begins with their names.
    private var named: (projects: [ProjectTag], rest: String)? {
        guard sign == "#" else { return nil }
        let split = ProjectTag.split(draft.text, known: context.projects())
        return split.projects.isEmpty ? nil : split
    }

    private var query: SuggestionQuery? {
        // An earlier prompt that is stepped through asks for nothing.
        guard !draft.isShell, !draft.isSearching, !draft.text.isEmpty, recalled?.text != draft.text else { return nil }
        var found = SuggestionQuery.find(in: draft.text, caret: caret, provider: context.provider)
        if let typed, typed.command.choices != nil, let range = typed.range, caret >= range.location { found = SuggestionQuery(kind: .argument, text: typed.argument, range: range) }
        return found == dismissed ? nil : found
    }

    private var suggestions: [Suggestion] {
        if draft.isSearching { return earlier.map(Suggestion.earlier) }
        if draft.isShell { return names?.choices.prefix(200).map(Suggestion.name) ?? [] }
        guard let query else { return [] }
        switch query.kind {
        case .file: return ProjectFiles.matching(query.text, in: files, limit: 40).map(Suggestion.file)
        case .project: return QuickSwitcher.matches(query.text, in: context.projects().map(\.suggestion)).map(Suggestion.project)
        case .argument: return typed?.command.choices.map { QuickSwitcher.matches(query.text, in: $0()).map(Suggestion.choice) } ?? []
        case .command, .skill:
            let own = ownCommands, names = Set(own.map(\.name))
            let all = own.map { SessionCommand(name: $0.name, detail: $0.detail, argument: $0.argument, aliases: $0.aliases) }
                + context.commands.filter { $0.skillPath != nil || !names.contains($0.name.lowercased()) }
            return SuggestionQuery.commands(query, in: all).map(Suggestion.command)
        }
    }

    /// The newest first, and each only once.
    private var earlier: [String] {
        let all = draft.isShell ? context.shell?.history ?? [] : context.recent() + context.history()
        let search = draft.line.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        return Array(all.reversed().filter { (search.isEmpty || $0.localizedCaseInsensitiveContains(search)) && seen.insert($0).inserted }.prefix(60))
    }

    var body: some View {
        let suggestions = suggestions
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            if !draft.pictures.isEmpty, !draft.isShell { pictures }
            HStack(alignment: .top, spacing: 9) {
                if draft.isShell {
                    Text("!").font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(.secondary).padding(.top, 3).accessibilityHidden(true)
                }
                ZStack(alignment: .topLeading) {
                    if draft.line.isEmpty {
                        Text(draft.isSearching ? "A part of what you wrote before" : draft.isShell ? "A command for your shell. Tab completes names, Escape goes back" : context.placeholder)
                            .font(draft.isShell ? .system(size: 13, design: .monospaced) : .system(size: 14)).foregroundStyle(.tertiary).lineLimit(1).padding(.top, 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    PromptEditor(text: Binding(get: { draft.line }, set: { edited($0) }), caret: $caret, handle: handle,
                        label: draft.isSearching ? "Find what you wrote before" : draft.isShell ? "Command for your shell" : context.isManager ? "Message to the Manager" : context.isForAll ? context.staysHere ? "Command to the Manager of this project" : "Command to all projects" : "Prompt for \(context.provider.displayName)",
                        isCode: draft.isShell,
                        press: { key in
                            let isDone = press(key)
                            // The next key may come before the page is drawn again.
                            if isDone { handle.show(draft.line) }
                            return isDone
                        }, attach: attach)
                }
            }
            if let note { line(note) } else if let hint { line(Note(text: hint)) }
            controls
        }
        .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 10)
        .background(Palette.panel, in: shape)
        .overlay { shape.strokeBorder(isTarget ? Palette.live : Color.primary.opacity(0.14), lineWidth: isTarget ? 2 : 1) }
        .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
        .contentShape(shape)
        .onTapGesture { handle.focus() }
        .onDrop(of: [.fileURL, .image], isTargeted: $isTarget) { providers in drop(providers) }
        .overlay(alignment: .topLeading) {
            Group {
                if !suggestions.isEmpty { list(suggestions) } else if showsKeys { KeysPanel(provider: context.provider, isManager: context.isManager) { showsKeys = false } }
            }.alignmentGuide(.top) { $0[.bottom] + 6 }
        }
        .zIndex(1)
        .onChange(of: draft.hasPrompt) { if draft.hasPrompt { context.began() } }
        .onChange(of: draft.line) { if draft.line.isEmpty { recalled = nil } else { note = nil; showsKeys = false } }
        .onChange(of: draft.isShell) { recalled = nil; note = nil }
        // A search is over when the page is left, and what was written stands
        // there again.
        .onDisappear { draft.endSearch() }
        // Twice means twice in a row.
        .task(id: escaped) {
            guard escaped != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            escaped = nil; note = nil
        }
        .task(id: query?.kind == .file ? context.folder : nil) {
            guard query?.kind == .file, let folder = context.folder else { return }
            files = await center.files(in: folder)
        }
    }

    private var hint: String? {
        if draft.isSearching { return earlier.isEmpty ? "Nothing you wrote has that in it." : "Return takes it over, Escape goes back." }
        if draft.isShell { return draft.hasPrompt ? "Your prompt is kept. It stands here again after this command." : nil }
        guard let named else { return nil }
        let places = named.projects.map { "\($0.name) (\($0.place))" }.joined(separator: " and ")
        guard !named.rest.isEmpty else { return "Return goes to \(places)." }
        return context.staysHere ? "Starts in \(places) with \(context.showsModel ? ToolTag.shortName(context.provider) : "both tools"). You stay here." : "Starts in \(places)."
    }

    private func line(_ note: Note) -> some View {
        HStack(spacing: 6) {
            Label(note.text, systemImage: "info.circle").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let session = note.session { Button("Open") { context.show(session) }.buttonStyle(.link) }
        }.font(.caption)
    }

    // MARK: The row below the text

    private var controls: some View {
        HStack(spacing: 4) {
            if !draft.isShell { addMenu }
            if let chips { chips }
            if draft.isShell {
                if let shell = context.shell { ShellChip(root: shell.root, folder: shell.folder, count: shell.count) { draft.endShell(); handle.focus() } }
            } else {
                if !context.isInCloud {
                    if !context.isManager {
                        LevelMenu(level: context.settings.level, provider: context.provider, allowsFullAccess: context.allowsFullAccess, isForAll: context.isForAll) {
                            var next = context.settings; next.level = $0; context.change(next)
                        }
                    }
                    if context.showsModel { ModelMenu(context: context) }
                }
                if !context.runs.isEmpty { RunsChip(runs: context.runs, listener: context.showsModel ? ToolTag.shortName(context.provider) : "Both tools", share: context.share) }
            }
            Spacer(minLength: 8)
            if let use = context.context { ContextRing(use: use, all: context.use).padding(.trailing, 4) }
            if context.isWorking {
                Button(action: context.stop) {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.1), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).help("Stop (Escape)").accessibilityLabel("Stop").accessibilityIdentifier("project-control.composer.stop")
            }
            if !context.isWorking || draft.isReady {
                Button { submit(.next) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(canSend ? Color.white : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(canSend ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.08)), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).disabled(!canSend)
                .help(blocked ?? (draft.isShell ? "Run it (Return)" : context.isWorking ? "Send now: it is read after the current step (Return). Option-Return sends it after the turn." : "Send (Return)"))
                .accessibilityLabel(draft.isShell ? "Run" : "Send").accessibilityIdentifier("project-control.composer.send")
            }
        }
        .controlSize(.regular)
    }

    /// The owner's shell needs no tool, only a folder. The app's own commands
    /// need neither.
    private var blocked: String? {
        if draft.isShell { return context.shell == nil ? context.blocked ?? "There is no folder to run it in." : nil }
        return context.blocked == nil || typed != nil || named != nil && center.isOn ? nil : context.blocked
    }
    private var canSend: Bool { draft.isReady && blocked == nil }

    /// Return, or the button.
    private func submit(_ timing: SessionPrompt.Timing) {
        guard draft.isReady else { return }
        note = nil; escaped = nil
        // What can follow a command is taken from its list, as with Return.
        if query?.kind == .argument, !suggestions.isEmpty { return take(from: suggestions) }
        if let typed { return carryOut(typed, timing) }
        if let named, blocked == nil { return start(named) }
        send(timing)
    }

    private func send(_ timing: SessionPrompt.Timing) {
        if let reason = draft.isShell ? blocked : context.blocked { note = Note(text: reason) } else { context.send(timing) }
    }

    /// The command leaves the line before anything is done: what comes back to
    /// it meanwhile stays there, such as a prompt after /stop. Pictures belong to
    /// the next prompt.
    private func carryOut(_ typed: AppCommand.Typed, _ timing: SessionPrompt.Timing) {
        let text = draft.text
        func bringBack(_ text: String) { draft.text = [text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        draft.text = ""
        switch typed.command.perform(typed.argument) {
        case .done: center.typed(text, in: context.folder ?? "")
        case let .told(words): center.typed(text, in: context.folder ?? ""); note = Note(text: words)
        case let .refused(reason): bringBack(text); note = Note(text: reason)
        case let .prompt(words): bringBack(context.blocked == nil ? words : text); send(timing)
        case .toolDecides: bringBack(text); send(timing)
        case .asks: bringBack(text); offer(typed)
        }
    }

    /// Opens the list of what can follow a command, also after Escape closed it.
    private func offer(_ typed: AppCommand.Typed) {
        dismissed = nil; marked = nil; recalled = nil
        handle.show(draft.line); handle.toEnd()
        if typed.range == nil { handle.replace(NSRange(location: handle.caret, length: 0), with: " ") }
    }

    private func start(_ named: (projects: [ProjectTag], rest: String)) {
        let isAlone = named.rest.isEmpty && draft.pictures.isEmpty
        if !isAlone, let missing = named.projects.first(where: { $0.folder == nil }) { note = Note(text: "\(missing.name) has no folder on this Mac."); return }
        let started = context.dispatch(named.projects, named.rest)
        if context.staysHere { draft.text = ""; draft.pictures = [] }
        if !started.isEmpty { note = Note(text: "Started in " + named.projects.map(\.name).joined(separator: " and ") + ".", session: started.count == 1 ? started[0] : nil) }
    }

    /// Everything that can stand in a prompt, with the key that does the same.
    private var addMenu: some View {
        Menu {
            Button("Add pictures or files…", action: choosePictures)
            Divider()
            if !context.isManager { Button("Name a file  @") { insert("@") } }
            Button("Use a command  /") { insert("/") }.disabled(!draft.text.isEmpty)
            if !context.isManager {
                Button("Run a shell command  !") { _ = draft.beginShell(); handle.focus() }.disabled(!draft.isEmpty)
                Button("Send to another project  #") { insert("#") }.disabled(!draft.text.isEmpty)
            }
            Divider()
            Button("Find what you wrote before  ⌃R") { search() }
            Button("Keys and signs  ?") { showsKeys = true; handle.focus() }
        } label: { Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 24).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(ComposerButtonStyle()).menuIndicator(.hidden).fixedSize()
            .help("Add a picture, a file or a command. You can also paste or drop pictures and files here.").accessibilityLabel("Add to the prompt")
            .accessibilityIdentifier("project-control.composer.add")
    }

    /// Where the next letter goes, apart from the word before it.
    private func insert(_ words: String) {
        endSearch()
        handle.focus()
        let line = draft.line as NSString, caret = min(handle.caret, line.length), before = line.substring(to: caret)
        handle.replace(NSRange(location: caret, length: 0), with: (before.isEmpty || before.last?.isWhitespace == true ? "" : " ") + words)
    }

    /// Through the text field, so that it can be undone.
    private func write(_ line: String) {
        handle.show(draft.line)
        handle.replace(NSRange(location: 0, length: (draft.line as NSString).length), with: line)
    }

    private func search() {
        handle.focus(); marked = nil; note = nil; showsKeys = false
        draft.beginSearch()
        if earlier.isEmpty { draft.endSearch(); note = Note(text: "Nothing like it was written before.") }
    }

    private func endSearch() { draft.endSearch(); handle.show(draft.line) }

    private var pictures: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(draft.pictures) { picture in
                    if let image = NSImage(data: picture.data) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line) }
                            .overlay(alignment: .topTrailing) {
                                Button { draft.pictures.removeAll { $0.id == picture.id } } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                                }.buttonStyle(.plain).padding(3).accessibilityLabel("Remove the picture")
                            }
                            .accessibilityLabel("Attached picture")
                    }
                }
            }
        }.scrollIndicators(.never)
    }

    // MARK: Suggestions

    private func list(_ suggestions: [Suggestion]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous), selected = line(in: suggestions)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        row(suggestion)
                            .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                            .background(index == selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture { accept(suggestion, by: .click); handle.focus() }
                            .id(index)
                            .accessibilityElement(children: .combine).accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
                    }
                }.padding(5)
            }
            .frame(width: 540).frame(maxHeight: 286).fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
        }
        .background(Palette.panel, in: shape).overlay { shape.strokeBorder(Color.primary.opacity(0.14)) }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .accessibilityIdentifier("project-control.composer.suggestions")
    }

    private func isProject(_ suggestion: Suggestion) -> Bool { if case .project = suggestion { true } else { false } }

    @ViewBuilder private func row(_ suggestion: Suggestion) -> some View {
        switch suggestion {
        case let .command(command):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ApplicationVisibleText.shown(command.id)).font(.system(size: 12.5, weight: .medium, design: .monospaced)).fixedSize()
                if !command.argument.isEmpty { Text(ApplicationVisibleText.shown(command.argument)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(-1) }
                Text(ApplicationVisibleText.shown(command.detail)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        case let .name(name):
            Text(ApplicationVisibleText.shown(name)).font(.system(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
        case let .earlier(text):
            Text(ReadableText.shown(String(text.prefix(400)).split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")))
                .font(draft.isShell ? .system(size: 12.5, design: .monospaced) : .system(size: 13)).lineLimit(2)
        case let .choice(item), let .project(item):
            HStack(spacing: 9) {
                if item.hasMark { Group {
                    switch item.mark {
                    case .none: EmptyView()
                    case let .session(session, _):
                        if session.activity == .past { Image(systemName: ToolTag.symbol(session.provider)).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) } else { SessionSign(activity: session.activity, size: 12) }
                    case let .project(project): Beacon(project, size: 18)
                    case let .symbol(name): Image(systemName: name).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }.frame(width: 18, height: 18) }
                Text(item.title).lineLimit(1)
                // A time or a tool is read whole, a sentence or a path gives way.
                let isShort = item.detail.count <= 32
                Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(isProject(suggestion) ? .head : .tail).fixedSize(horizontal: isShort, vertical: false).layoutPriority(isShort ? 0 : -1)
                Spacer(minLength: 0)
                if item.isOn { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).accessibilityLabel("Chosen") }
            }
        case let .file(path):
            let name = (path as NSString).lastPathComponent, folder = (path as NSString).deletingLastPathComponent
            HStack(spacing: 8) {
                Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(ApplicationVisibleText.shown(name)).lineLimit(1)
                Text(ApplicationVisibleText.shown(folder)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
        }
    }

    /// Return in a list.
    private func take(from suggestions: [Suggestion]) {
        if let index = line(in: suggestions) { accept(suggestions[index], by: .enter) }
        else { note = Note(text: "Choose one with the arrows, or write a part of its name.") }
    }

    private func accept(_ suggestion: Suggestion, by choice: Choice) {
        defer { marked = nil }
        switch suggestion {
        case let .name(name):
            if let names { handle.replace(names.range, with: name) }
        case let .earlier(text):
            draft.endSearch()
            write(text)
        case let .choice(item):
            guard let typed, let query else { return }
            if choice == .tab { return handle.replace(query.range, with: item.title) }
            center.typed("/\(typed.command.name) \(item.title)", in: context.folder ?? "")
            // As with every command: first the line, then what it does.
            draft.text = ""
            item.open()
        case let .command(command):
            guard let query else { return }
            let isWhole = query.text.caseInsensitiveCompare(command.name) == .orderedSame
            handle.replace(query.range, with: ReadableText.shown(command.id) + " ")
            // With Return, what needs nothing more is done at once, but never
            // what only happened to stand first.
            if choice == .enter, !query.text.isEmpty, command.skillPath == nil, command.argument.isEmpty || isWhole, typed?.command.choices == nil { submit(.next) }
        case let .project(item):
            if let query { handle.replace(query.range, with: "#" + item.id + " ") }
        case let .file(path):
            if let query { handle.replace(query.range, with: Self.mention(path) + " ") }
        }
    }

    /// How a prompt names a file. Characters that do not show are written out:
    /// a repository chooses its file names, and they must not say more to the
    /// tool than the owner reads.
    static func mention(_ path: String) -> String {
        let path = ReadableText.shown(path)
        return path.contains(" ") ? "@\"\(path)\"" : "@" + path
    }

    // MARK: Keys

    /// Keys count in the order they are pressed, for what is written by then,
    /// also when the page has not followed yet.
    private func press(_ key: PromptEditor.Key) -> Bool {
        let suggestions = suggestions
        if draft.isSearching { return find(key, suggestions) }
        if !suggestions.isEmpty {
            switch key {
            case .up: mark(-1, in: suggestions); return true
            case .down: mark(1, in: suggestions); return true
            case .tab:
                if let index = line(in: suggestions) { accept(suggestions[index], by: .tab) } else { mark(1, in: suggestions) }
                return true
            case .send(.next): take(from: suggestions); return true
            case .escape:
                if draft.isShell { found = nil } else { dismissed = query }
                return true
            default: break
            }
        }
        switch key {
        case .escape where showsKeys: showsKeys = false; return true
        case let .send(timing): submit(timing); return true
        case .goOn:
            // A shell joins the lines itself, and needs the backslash for it.
            handle.replace(NSRange(location: handle.caret - (draft.isShell ? 0 : 1), length: draft.isShell ? 0 : 1), with: "\n")
            return true
        case .search: search(); return true
        case .help: showsKeys.toggle(); return true
        case .shell: return !context.isManager && draft.beginShell()
        case .deleteBack:
            guard draft.isShell else { return false }
            draft.endShell()
            return true
        case .interrupt:
            if context.interrupt() { return true }
            if draft.line.isEmpty { draft.endShell() } else { write("") }
            return true
        case .background: return context.background()
        case .tab where draft.isShell: complete(); return true
        case .escape where draft.isShell:
            // First the line, then the shell.
            if draft.line.isEmpty { draft.endShell() } else { write("") }
            return true
        case .escape: return escape()
        case .backTab where draft.isShell || context.isManager: return true
        case .backTab:
            let levels = PermissionLevel.everyday
            var next = context.settings
            next.level = levels[((levels.firstIndex(of: next.level) ?? -1) + 1) % levels.count]
            context.change(next)
            return true
        case .up: return !draft.isShell && context.takeBack() || recall(-1)
        case .down: return recall(1)
        case .tab: return false
        }
    }

    /// While something is looked for, no key sends or runs anything. Return
    /// takes over what was found, to be sent or changed.
    private func find(_ key: PromptEditor.Key, _ found: [Suggestion]) -> Bool {
        switch key {
        case .up: mark(-1, in: found)
        // Again: the one before it, as in a shell.
        case .down, .search: mark(1, in: found)
        case .send, .tab: if let index = line(in: found) { accept(found[index], by: .enter) }
        case .escape, .interrupt: endSearch()
        case .backTab: break
        case .shell, .help, .deleteBack, .background, .goOn: return false
        }
        return true
    }

    /// Once it stops the tool. Where nothing runs, twice clears what is
    /// written, and then goes back to an earlier prompt.
    private func escape() -> Bool {
        if context.isWorking { context.stop(); return true }
        let text = draft.text, isSecond = escaped == text
        guard !text.isEmpty || ownCommands.contains(where: { $0.name == "rewind" }) && !context.history().isEmpty else { return false }
        escaped = isSecond ? nil : text
        note = isSecond ? nil : Note(text: text.isEmpty ? "Escape once more goes back to an earlier prompt." : "Escape once more clears what is written.")
        if isSecond { write(text.isEmpty ? "/rewind " : "") }
        return true
    }

    /// Steps through earlier prompts, as in a terminal, but only while the
    /// field is empty or shows one of them.
    private func recall(_ step: Int) -> Bool {
        let history = draft.isShell ? context.shell?.history ?? [] : context.history()
        guard !history.isEmpty else { return false }
        func show(_ index: Int) { recalled = (index, history[index]); draft.type(history[index]) }
        if let recalled, history.indices.contains(recalled.index), draft.line == history[recalled.index] {
            let next = recalled.index + step
            if next < 0 { return true }
            if next >= history.count { self.recalled = nil; draft.type("") } else { show(next) }
            return true
        }
        guard !draft.isReady, step < 0 else { return false }
        show(history.count - 1)
        return true
    }

    /// Tab writes as much of a name as is certain, and shows the names that
    /// remain.
    private func complete() {
        guard let folder = context.shell?.folder, caret >= 0, let match = ShellCompletion.find(in: draft.line, caret: caret, folder: folder) else { return }
        if let text = match.text { handle.replace(match.range, with: text) } else { marked = nil; found = (match, draft.line) }
    }

    // MARK: Pictures and files

    private func choosePictures() {
        let panel = NSOpenPanel()
        panel.message = "Choose pictures to send along, or files to name in the prompt."
        panel.prompt = "Add"
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        if let folder = context.folder { panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
        handle.focus()
    }

    /// Pictures go along with a prompt, and other files are named in it. A
    /// command gets the names of all, as in a terminal.
    private func add(_ urls: [URL]) {
        var names: [String] = []
        for url in urls {
            if !draft.isShell, PromptPicture.isPicture(url), let data = try? Data(contentsOf: url, options: .mappedIfSafe), let picture = PromptPicture.picture(from: data) {
                draft.pictures.append(picture)
            } else { names.append(name(url)) }
        }
        if !names.isEmpty { insert(names.joined(separator: " ") + " ") }
    }

    private func name(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        if draft.isShell { return ShellCompletion.name(path, in: context.shell.flatMap { $0.count == 1 ? $0.folder : nil }) }
        return Self.mention(context.folder.map { SessionHandoff.relative(path, to: $0) } ?? path)
    }

    private func add(picture data: Data) {
        if draft.isShell { note = Note(text: "A picture cannot go into a command.") }
        else if let picture = PromptPicture.picture(from: data) { draft.pictures.append(picture) }
        else { note = Note(text: "This picture cannot be sent.") }
    }

    private func attach(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            add(urls); return true
        }
        // Text copied from a page often brings a picture of itself along.
        guard board.string(forType: .string) == nil, let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        add(picture: data)
        return true
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in add([url]) }
                }
            } else {
                _ = provider.loadDataRepresentation(for: .image) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in add(picture: data) }
                }
            }
        }
        return !providers.isEmpty
    }
}

/// Quiet until the pointer is on it.
struct ComposerButtonStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.secondary)
            .background(isHovered || configuration.isPressed ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { isHovered = $0 }
    }
}

/// How freely the session works.
struct LevelMenu: View {
    let level: PermissionLevel
    let provider: AgentProvider
    let allowsFullAccess: Bool
    var isForAll = false
    let choose: (PermissionLevel) -> Void

    static func symbol(_ level: PermissionLevel) -> String {
        switch level {
        case .plan: "map"
        case .ask: "hand.raised"
        case .edit: "pencil"
        case .auto: "bolt"
        case .full: "exclamationmark.shield"
        }
    }

    var body: some View {
        Menu {
            Section("How freely it works") {
                ForEach(PermissionLevel.allCases.filter { $0 != .full || allowsFullAccess || level == .full }) { item in
                    Button { choose(item) } label: {
                        Label(item.title, systemImage: item == level ? "checkmark" : Self.symbol(item))
                        Text(item.explanation(provider))
                    }
                }
            }
            if isForAll { Text("Full access is for one session at a time.") } else if !allowsFullAccess { Text("Full access can be allowed in Settings.") }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { sign; Text(level.title).font(.system(size: 12.5)).fixedSize() }
                sign
            }
            .foregroundStyle(level == .full ? AnyShapeStyle(Palette.failed) : AnyShapeStyle(.secondary))
        }
        .menuStyle(.button).buttonStyle(ComposerMenuStyle()).menuIndicator(.hidden)
        .help(level.explanation(provider) + " Shift-Tab changes it.")
        .accessibilityLabel("Permissions: \(level.title)").accessibilityIdentifier("project-control.composer.level").layoutPriority(1)
    }

    private var sign: some View { Image(systemName: Self.symbol(level)).font(.system(size: 11, weight: .medium)) }
}

struct ComposerMenuStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 8).frame(height: 24)
            .background(isHovered || configuration.isPressed ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// The model and how long it thinks.
struct ModelMenu: View {
    let context: ComposerContext

    /// "claude-opus-5-6[1m]" as "Opus 5.6".
    static func name(_ raw: String) -> String {
        var words = raw.split(separator: "[")[0].split(separator: "-").map(String.init)
        guard words.first == "claude", words.count > 1 else { return raw }
        words.removeFirst()
        if let last = words.last, last.count >= 8, Int(last) != nil { words.removeLast() }
        let numbers = words.filter { Int($0) != nil }.joined(separator: "."), names = words.filter { Int($0) == nil }.map(\.capitalizedFirst).joined(separator: " ")
        return numbers.isEmpty ? names : names + " " + numbers
    }

    private var title: String {
        if let model = context.settings.model { return context.models.first { $0.id == model }?.name ?? Self.name(model) }
        return context.toolModel.map { raw in context.models.first { $0.id == raw }?.name ?? Self.name(raw) } ?? "Default model"
    }
    private var effort: String? { context.settings.effort ?? context.toolEffort }

    var body: some View {
        Menu {
            Section("Model") {
                item("Default", detail: "What \(context.provider.displayName) uses by itself", isOn: context.settings.model == nil) { $0.model = nil; $0.effort = nil }
                ForEach(context.models.filter { $0.id != "default" }) { model in
                    item(model.name, detail: model.detail, isOn: context.settings.model == model.id) { $0.choose(model) }
                }
            }
            if let efforts = context.chosenModel?.efforts, !efforts.isEmpty {
                Section("How long it thinks") {
                    item("Default", isOn: context.settings.effort == nil) { $0.effort = nil }
                    ForEach(efforts, id: \.self) { effort in
                        item(SessionModelChoice.effortTitle(effort), isOn: context.settings.effort == effort) { $0.effort = effort }
                    }
                }
            }
        } label: {
            let name = Text(title).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                if let effort { HStack(spacing: 5) { name; Text(SessionModelChoice.effortTitle(effort)).foregroundStyle(.tertiary) }.fixedSize() }
                name.fixedSize()
                name
            }.font(.system(size: 12.5)).lineLimit(1)
        }
        .menuStyle(.button).buttonStyle(ComposerMenuStyle()).menuIndicator(.hidden)
        .help("The model and how long it thinks")
        .accessibilityLabel("Model: " + ([title] + [effort.map(SessionModelChoice.effortTitle)].compactMap { $0 }).joined(separator: ", "))
        .accessibilityIdentifier("project-control.composer.model").layoutPriority(1)
    }

    private func item(_ name: String, detail: String = "", isOn: Bool, _ change: @escaping (inout SessionSettings) -> Void) -> some View {
        Button {
            var next = context.settings; change(&next); context.change(next)
        } label: {
            if isOn { Label(name, systemImage: "checkmark") } else { Text(name) }
            if !detail.isEmpty { Text(detail) }
        }
    }
}

/// How full the session's memory is.
struct ContextRing: View {
    let use: SessionContextUse
    var all: SessionUse?
    var body: some View {
        if let share = use.share {
            let color = share >= 0.9 ? Palette.failed : (share >= 0.75 ? Palette.needsYou : Color.secondary)
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
                    Circle().trim(from: 0, to: max(0.02, share)).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                }.frame(width: 14, height: 14)
                Text("\(Int((share * 100).rounded()))%").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
            }
            .help("\(use.tokens.formatted()) of \((use.window ?? 0).formatted()) tokens of its memory are in use. /compact makes room." + (all.map { "\n\(TokenText.words($0))" } ?? ""))
            .accessibilityElement(children: .ignore).accessibilityLabel("\(Int((share * 100).rounded())) percent of the session's memory in use")
        }
    }
}
