import AppKit
import ProjectControlCore
import SwiftUI

/// The pages of one project beside its sessions.
enum ProjectPart: Equatable { case overview, manager, setup, evidence }

/// How a project is set up: what its sessions are told, what they start with,
/// and what goes on there by itself.
struct ProjectSetup: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel
    let project: ProjectID
    @State private var instructions = ""
    @State private var newNote = ""
    @State private var showsWords = false

    init(model: PortfolioModel, project: ProjectID) { self.model = model; workspace = model.workspace; self.project = project }

    private var center: CommandCenter { model.center }
    private var context: ProjectContext { center.context(of: project) }
    private var folder: String? { model.fleet.folder(of: project) }
    private var name: String { model.projectName(project) }
    private func change(_ change: @escaping (inout ProjectContext) -> Void) { center.setUp(project, change) }
    private func choice<Value: Equatable>(_ path: WritableKeyPath<ProjectContext, Value>) -> Binding<Value> { Binding { context[keyPath: path] } set: { value in change { $0[keyPath: path] = value } } }

    var body: some View {
        Page(maximumWidth: 720) { _ in
            PauseNotice(model: model, project: project)
            told
            notes
            start
            ScheduleSection(model: model, project: project)
            byItself
            others
            folders
            ProjectUsage(model: model, project: project)
            words
        }
        .disabled(!workspace.isReady)
        .onAppear { instructions = context.instructions }
        .onChange(of: context.instructions) { _, now in if now != stored { instructions = now } }
        .onDisappear(perform: store)
        .task(id: instructions) {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { store() }
        }
        .task { for tool in AgentProvider.allCases where center.isOn { await center.readModels(tool) } }
        .accessibilityIdentifier("project-control.view.setup")
    }

    // MARK: What its sessions are told

    /// What is written, as far as it is kept.
    private var stored: String { String(instructions.prefix(ProjectContext.maximumInstructions)) }
    private func store() { if context.instructions != stored { let text = stored; change { $0.instructions = text } } }

    private var told: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupTitle("Instructions")
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $instructions).font(.body).scrollContentBackground(.hidden).frame(minHeight: 96, maxHeight: 280).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 9).padding(.vertical, 10)
                    .overlay(alignment: .topLeading) {
                        if instructions.isEmpty { Text("What every session of \(name) should keep to, such as how you want tests written.").foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.vertical, 10).allowsHitTesting(false) }
                    }
                    .accessibilityLabel("Instructions for every session of \(name)").accessibilityIdentifier("project-control.setup.instructions")
                if instructions.count > ProjectContext.maximumInstructions * 3 / 4 {
                    Text("\(instructions.count.formatted()) of \(ProjectContext.maximumInstructions.formatted()) characters").font(.caption).foregroundStyle(instructions.count > ProjectContext.maximumInstructions ? Palette.failed : .secondary)
                        .padding(.horizontal, 14).padding(.bottom, 9)
                }
            }.panel()
            Text("Every new session here gets them, in Claude Code and in Codex. One that is there already keeps what it began with. CLAUDE.md and AGENTS.md count as before.").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
        }
    }

    private var notes: some View {
        let kept = context.kept, proposed = context.proposed
        return PanelSection("What sessions remember", count: kept.isEmpty ? nil : kept.count, footer: "Every new session gets these along with the instructions. In the cloud both go out with the first prompt.") {
            ForEach(proposed) { ProposedNote(note: $0, change: change) }
            ForEach(kept) { KeptNote(note: $0, change: change) }
            HStack(spacing: 10) {
                Image(systemName: "plus").foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                TextField("Something every session should know", text: $newNote).textFieldStyle(.plain).onSubmit(add).accessibilityIdentifier("project-control.setup.new-note")
                if !newNote.trimmingCharacters(in: .whitespaces).isEmpty { Button("Add", action: add).controlSize(.small) }
            }
            SettingToggle(title: "Sessions may propose what to remember", detail: "When a session learns something that lasts, it proposes a sentence. You keep it or not.", isOn: choice(\.takesNotes), identifier: "project-control.setup.takes-notes")
            if context.takesNotes {
                SettingToggle(title: "Keep it without asking me", detail: "Such a sentence then reaches every later session at once. You can still take it out here.", isOn: choice(\.keepsNotes), identifier: "project-control.setup.keeps-notes")
            }
        }
    }

    private func add() { let text = newNote; newNote = ""; change { $0.add(text) } }

    // MARK: What they start with

    private var start: some View {
        PanelSection("New sessions start with", footer: "What you choose beside a prompt counts for that prompt.") {
            LabeledContent("Tool") {
                Picker("Tool", selection: choice(\.tool)) {
                    Text("The one used here last").tag(Optional<AgentProvider>.none)
                    ForEach(AgentProvider.allCases.reversed()) { Text($0.displayName).tag(Optional($0)) }
                }.labelsHidden().fixedSize().accessibilityIdentifier("project-control.setup.tool")
            }
            LabeledContent("Where they work") {
                Picker("Where they work", selection: Binding { context.place ?? .folder } set: { place in change { $0.place = place == .folder ? nil : place } }) {
                    Text("In the project's folder").tag(WorkPlace.folder)
                    Text("On a branch of their own").tag(WorkPlace.copy)
                }.labelsHidden().fixedSize().accessibilityIdentifier("project-control.setup.place")
            }
            ForEach(AgentProvider.allCases.reversed()) { tool in
                let own = context.settings[tool.rawValue], composer = composer(tool)
                HStack(spacing: 6) {
                    ToolTag(provider: tool)
                    Spacer(minLength: 8)
                    if own == nil { Text("As used last:").font(.callout).foregroundStyle(.tertiary) }
                    LevelMenu(level: composer.settings.level, provider: tool, allowsFullAccess: false) { level in var next = composer.settings; next.level = level; composer.change(next) }
                    ModelMenu(context: composer)
                    if own != nil { Button("Reset") { change { $0.start(tool, with: nil) } }.controlSize(.small).help("Starts as you used \(tool.displayName) last, in any project") }
                }.accessibilityElement(children: .contain)
            }
        }
    }

    private func composer(_ tool: AgentProvider) -> ComposerContext {
        ComposerContext(provider: tool, folder: folder, settings: center.choices.startSettings(tool, in: project), models: center.models(tool), placeholder: "",
            change: { next in change { $0.start(tool, with: next) } }, send: { _ in })
    }

    // MARK: What goes on by itself

    private var byItself: some View {
        PanelSection("By itself") {
            SettingToggle(title: "Go on when the plan opens again", detail: "A session that stopped because your plan was used up goes on by itself, as soon as the plan opens again.", isOn: choice(\.goesOn), identifier: "project-control.setup.goes-on")
            SettingToggle(title: "Sessions may propose what to do next", detail: "They stand on the project's page. Nothing of it begins until you start it.", isOn: choice(\.takesSteps), identifier: "project-control.setup.takes-steps")
            LabeledContent {
                Picker("Notifications", selection: choice(\.notices)) {
                    Text("Everything").tag(ProjectContext.Notices.everything)
                    Text("Only when it needs me").tag(ProjectContext.Notices.needsMe)
                    Text("Nothing").tag(ProjectContext.Notices.nothing)
                }.labelsHidden().fixedSize().accessibilityIdentifier("project-control.setup.notices")
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Notifications").fontWeight(.medium)
                    Text(workspace.state.sessions.notifies ? "What macOS tells about this project while you are in another app." : "They are switched off for the whole app, in Settings.").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.isPaused ? "This project is paused" : "Pause this project").fontWeight(.medium)
                    Text("Stops what works here. Until you resume it, nothing begins here by itself: no scheduled prompt, no part of a command to all projects, and no question of another project.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(context.isPaused ? "Resume" : "Pause") { context.isPaused ? model.routines.resume(project) : model.routines.pause(project) }.accessibilityIdentifier("project-control.setup.pause")
            }
        }
    }

    // MARK: Other projects and folders

    private var others: some View {
        PanelSection("Other projects") {
            SettingToggle(title: "Sessions may write to other projects", detail: "A session can ask another project something, and be asked. Each time you decide whether it goes through.",
                isOn: Binding { context.talks } set: { isOn in change { $0.talks = isOn; if !isOn { $0.friends = [] } } }, identifier: "project-control.setup.talks")
            ForEach(context.friends.sorted().map(ProjectID.init(rawValue:))) { friend in
                HStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                    Text("\(model.projectName(friend)) may write here without asking you").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Ask me again") { change { $0.friends.remove(friend.rawValue) } }
                }
            }
        }
    }

    private var folders: some View {
        PanelSection("Other folders", footer: "Sessions here may read and change what is in them as well, such as files that several projects share.") {
            ForEach(context.folders, id: \.self) { folder in
                HStack(spacing: 10) {
                    Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                    Text(SortSessionsView.shortPath(folder)).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(folder)
                    Spacer(minLength: 8)
                    Button("Remove") { change { $0.remove(folder: folder) } }.accessibilityLabel("Remove \(AgentSessionRecord.folderName(folder))")
                }
            }
            Button("Add a folder…") { FolderPanel.addSharedFolder { folder in change { $0.add(folder: folder) } } }.accessibilityIdentifier("project-control.setup.add-folder")
        }
    }

    // MARK: All of it, word for word

    private var words: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showsWords.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).rotationEffect(.degrees(showsWords ? 90 : 0)).foregroundStyle(.secondary)
                    Text("What a new session here is told").font(.title3.weight(.semibold))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 2).accessibilityIdentifier("project-control.setup.words")
            if showsWords {
                let text = folder.flatMap { center.told(in: $0).words }
                Text(text.map(ReadableText.shown) ?? "Nothing beside your prompt.").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).panel(padding: 14)
            }
        }
    }
}

/// Above a page of a project that the owner has paused.
struct PauseNotice: View {
    let model: PortfolioModel
    let project: ProjectID
    var body: some View {
        if model.center.isPaused(project) {
            Notice(text: "This project is paused. Nothing begins here by itself. What you write to a session still goes out.", kind: .information) {
                Button("Resume") { model.routines.resume(project) }.accessibilityIdentifier("project-control.project.resume")
            }
        }
    }
}

/// A sentence that a session wants later sessions to know.
private struct ProposedNote: View {
    let note: ProjectNote
    let change: (@escaping (inout ProjectContext) -> Void) -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(Palette.needsYou).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text("Proposed by “\(ApplicationVisibleText.shown(note.source ?? "a session"))”, \(TimeText.ago(note.date))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Group {
                Button("Leave it") { change { $0.forget(note.id) } }
                Button("Keep it") { change { $0.keep(note.id) } }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.setup.keep-note")
            }.controlSize(.small)
        }.accessibilityElement(children: .contain)
    }
}

/// One that every new session gets. A click changes its words.
private struct KeptNote: View {
    let note: ProjectNote
    let change: (@escaping (inout ProjectContext) -> Void) -> Void
    @State private var text: String?
    @FocusState private var isWriting: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "bookmark").foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            if let written = text {
                TextField("What sessions should know", text: Binding { written } set: { text = $0 }, axis: .vertical).textFieldStyle(.plain).focused($isWriting).onSubmit(save)
                    .onChange(of: isWriting) { if !isWriting { save() } }
            } else {
                Text(note.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .onTapGesture(perform: edit).help(note.source.map { "From “\(ApplicationVisibleText.shown($0))”, \(TimeText.ago(note.date)). Click to change it." } ?? "Click to change it.")
                    .accessibilityAction(named: "Change", edit)
            }
            Spacer(minLength: 8)
            Button { change { $0.forget(note.id) } } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Take it out").accessibilityLabel("Take out: \(note.text)")
        }
    }

    private func edit() { text = note.text; isWriting = true }
    private func save() { if let written = text { text = nil; if written != note.text { change { $0.change(note.id, to: written) } } } }
}
