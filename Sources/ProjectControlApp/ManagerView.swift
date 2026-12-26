import ProjectControlCore
import SwiftUI

/// How a planning run stands.
enum RunText {
    static func state(_ status: AgentRunStatus) -> String {
        switch status {
        case .queued: "Waits for its turn"
        case .running: "Working"
        case .needsInput: "Waits for you"
        case .succeeded: "Finished"
        case .failed: "Failed"
        case .interrupted: "Stopped"
        case .unknown: "Ended without a confirmed result"
        }
    }
    static func activity(_ status: AgentRunStatus) -> AgentSessionActivity {
        switch status {
        case .queued, .running: .working
        case .needsInput: .needsAnswer
        case .succeeded: .finished
        case .failed, .unknown: .failed
        case .interrupted: .past
        }
    }
}

/// Planning across projects: the owner asks, the Manager answers from the plans
/// it is shown, and proposes changes the owner picks from. It cannot read or
/// change files.
struct ManagerView: View {
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    var openSettings: () -> Void = {}
    /// Gives a command to all projects, or shows the line for one. Returns why
    /// not.
    var command: (String) -> String? = { _ in nil }
    @State private var showNew = false
    @State private var prompt = ""
    @State private var modelID = ""
    @State private var showsContext = false

    private var conversations: [RuntimeConversation] { workspace.runtime.conversations.filter { $0.mode == .planning }.reversed() }
    private var conversation: RuntimeConversation? { conversations.first { $0.id == workspace.selectedConversationID } ?? conversations.first }

    var body: some View {
        Group {
            if conversations.isEmpty { empty } else {
                HSplitView {
                    // Together they fit into the narrowest page there can be.
                    list.frame(minWidth: 160, idealWidth: 260, maxWidth: 340)
                    if let conversation { detail(conversation).frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity) }
                }
            }
        }
        .background(Palette.canvas)
        .navigationTitle("Manager")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New plan", systemImage: "square.and.pencil") { showNew = true }.disabled(!workspace.isReady || !workspace.engineAccessEnabled)
            }
        }
        .accessibilityIdentifier("project-control.view.manager")
        .sheet(isPresented: $showNew) { NewPlanSheet(workspace: workspace, center: center) }
        .onChange(of: workspace.selectedConversationID) { prompt = ""; modelID = ""; takeBack() }
        .onChange(of: workspace.returnedQuestion, initial: true) { takeBack() }
    }

    private var empty: some View {
        Page(maximumWidth: 620) { _ in
            VStack(spacing: 18) {
                Image(systemName: "map").font(.system(size: 34, weight: .medium)).foregroundStyle(Palette.live)
                VStack(spacing: 6) {
                    Text("Let the Manager run your projects").font(.title2.weight(.semibold))
                    Text("Say on Home what should be done, such as “finish all projects that have no first release”. The Manager finds out which ones you mean, starts a session in each, and stays with them until they are done.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                    Text("Or plan with it first: ask for priorities or a breakdown into tasks, and choose which of its changes to apply.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460).padding(.top, 4)
                }
                if workspace.engineAccessEnabled {
                    HStack(spacing: 10) {
                        Button("Start planning") { showNew = true }
                        Button("Command all projects") { workspace.error = command("") }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.manager.command-all")
                    }.controlSize(.large).disabled(!workspace.isReady)
                }
            }.frame(maxWidth: .infinity, minHeight: 360)
            WorkspaceBanner(workspace: workspace, openSettings: openSettings)
        }
    }

    // MARK: The list

    private var list: some View {
        List(conversations, selection: $workspace.selectedConversationID) { item in
            let run = workspace.runtime.runs.last { $0.conversationID == item.id }
            HStack(spacing: 10) {
                mark(item, activity: run.map { RunText.activity($0.status) } ?? .past)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ApplicationVisibleText.shown(item.title)).fontWeight(.medium).lineLimit(1)
                    HStack(spacing: 7) { Text(workspace.title(for: item.projectID)).lineLimit(1); ToolTag(provider: item.provider) }
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4).tag(item.id)
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func mark(_ item: RuntimeConversation, activity: AgentSessionActivity, size: CGFloat = 30) -> some View {
        if let id = item.projectID {
            Beacon(name: workspace.title(for: id), seed: workspace.canonicalProjectID(id).rawValue, size: size, isLive: activity == .working,
                signal: activity == .failed ? .failed : .none, surface: Palette.canvas)
        } else { LooseMark(size: size, isLive: activity == .working) }
    }

    // MARK: One conversation

    private func detail(_ conversation: RuntimeConversation) -> some View {
        let runs = workspace.runtime.runs.filter { $0.conversationID == conversation.id }
        let messages = workspace.runtime.messages.filter { $0.conversationID == conversation.id }
        let activity = runs.last.map { RunText.activity($0.status) } ?? .past
        return FootLayout {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(messages) { message($0) }
                    ForEach(runs.suffix(1)) { run in RunLine(run: run, repeatsAnswer: messages.contains { $0.role == "assistant" }) }
                    proposals(conversation)
                }
                .frame(maxWidth: Transcript.width, alignment: .leading)
                .padding(.horizontal, 24).frame(maxWidth: .infinity)
            }
            .contentMargins(.vertical, 20, for: .scrollContent)
            .defaultScrollAnchor(.bottom)
            VStack(spacing: 12) {
                WorkspaceBanner(workspace: workspace, openSettings: openSettings)
                SignInNotice(workspace: workspace, center: center, provider: conversation.provider)
                composer(conversation, isRunning: activity == .working || activity == .needsAnswer)
            }
            .frame(maxWidth: Transcript.width).padding(.horizontal, 24).padding(.bottom, 16).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func message(_ message: RuntimeMessage) -> some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 80)
                Text(ReadableText.shown(String(message.text.prefix(20_000)))).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            }.accessibilityElement(children: .combine).accessibilityLabel("You: \(message.text.prefix(400))")
        } else { AnswerText(text: message.text).frame(maxWidth: .infinity, alignment: .leading) }
    }

    @ViewBuilder private func proposals(_ conversation: RuntimeConversation) -> some View {
        let proposals = workspace.planning.proposals.filter { $0.conversationID == nil || $0.conversationID == conversation.id }
        ForEach(proposals.filter { $0.baseRevision == workspace.planning.revision }) { ProposalPreview(workspace: workspace, proposal: $0) }
        ForEach(proposals.filter { $0.baseRevision != workspace.planning.revision }) { proposal in
            Notice(text: "The plan changed since this proposal was made. Ask the Manager for a fresh one.") {
                Button("Dismiss") { workspace.dismissProposal(proposal) }
            }
        }
    }

    private func composer(_ conversation: RuntimeConversation, isRunning: Bool) -> some View {
        let isEmpty = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            context(conversation)
            ZStack(alignment: .topLeading) {
                if prompt.isEmpty {
                    Text("Ask what to do next, or how to split something up")
                        .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                }
                TextEditor(text: $prompt).scrollContentBackground(.hidden).scrollIndicators(.never).font(.body).frame(minHeight: 44, maxHeight: 150).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Question for the Manager").accessibilityIdentifier("project-control.manager.input")
            }
            // Where one line is too narrow, the buttons go below.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { choices(conversation); buttons(conversation, isRunning: isRunning, isEmpty: isEmpty) }
                VStack(spacing: 10) {
                    HStack(spacing: 10) { choices(conversation) }
                    HStack(spacing: 10) { Spacer(minLength: 0); buttons(conversation, isRunning: isRunning, isEmpty: isEmpty) }
                }
            }
        }
        .panel(padding: 14, radius: 16)
    }

    @ViewBuilder private func choices(_ conversation: RuntimeConversation) -> some View {
        Picker("Model", selection: $modelID) {
            Text("Default model").tag("")
            ForEach(workspace.models[conversation.provider] ?? []) { Text($0.displayName).tag($0.id) }
        }.labelsHidden().fixedSize()
        Text("Reads only. You review every change.").font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 110, idealWidth: 110, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func buttons(_ conversation: RuntimeConversation, isRunning: Bool, isEmpty: Bool) -> some View {
        Button("Do it in my projects", systemImage: "square.stack.3d.up") {
            let text = prompt
            if let problem = command(text) { workspace.error = problem } else if prompt == text { prompt = "" }
        }
        .disabled(isEmpty || !workspace.engineAccessEnabled).accessibilityIdentifier("project-control.manager.do-it")
        .help("Gives this to all projects as a command. The Manager finds out which ones you mean and shows you its plan on Home.")
        if isRunning { Button("Stop", systemImage: "stop.fill") { Task { await workspace.interrupt(conversationID: conversation.id) } } }
        Button("Send", systemImage: "arrow.up") {
            // The question stays where it is until somebody can answer.
            if workspace.signInProblem(conversation.provider) == nil { ask(conversation.id) }
            else { center.openSignIn(conversation.provider, asksFirst: true) { ask(conversation.id) } }
        }
        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(isEmpty || !workspace.engineAccessEnabled)
        .help("Sends the question (Command-Return)").accessibilityIdentifier("project-control.manager.send")
    }

    /// A question that nobody took is there to be sent again.
    private func takeBack() {
        guard let returned = workspace.returnedQuestion, returned.conversationID == conversation?.id, prompt.isEmpty else { return }
        prompt = returned.text
        workspace.returnedQuestion = nil
    }

    private func ask(_ conversationID: String) {
        let text = prompt
        Task {
            if await workspace.send(text, conversationID: conversationID, model: modelID.isEmpty ? nil : modelID), prompt == text { prompt = "" }
        }
    }

    private func context(_ conversation: RuntimeConversation) -> some View {
        let preview = workspace.managerContextPreview(for: conversation)
        return DisclosureGroup("Sent along: \(preview.summary)", isExpanded: $showsContext) {
            ScrollView {
                Text(preview.json).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 160)
            Text("This is the exact context document; fixed planning instructions are added around it. A project conversation sends only that project. Choose Portfolio to send every project.")
                .font(.caption).foregroundStyle(.secondary)
        }.font(.callout).accessibilityIdentifier("project-control.manager.context-preview")
    }
}

/// How the last run stands. Its result repeats the answer, so it is shown only
/// when there is something else to say.
private struct RunLine: View {
    let run: RuntimeRun
    let repeatsAnswer: Bool
    var body: some View {
        let activity = RunText.activity(run.status)
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if activity == .working { LiveRing(width: 2).frame(width: 13, height: 13) }
            else { Image(systemName: SessionText.symbol(activity)).foregroundStyle(SessionText.color(activity)) }
            Text(RunText.state(run.status))
            if let result = run.result, !(run.status == .succeeded && repeatsAnswer) { Text(result).lineLimit(3).textSelection(.enabled) }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

/// What to plan, and with which tool.
private struct NewPlanSheet: View {
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    @Environment(\.dismiss) private var dismiss
    @State private var projectID: ProjectID?
    @State private var provider = AgentProvider.codex

    var body: some View {
        SheetFrame(title: "Plan with the Manager", subtitle: "It reads the plan you choose and proposes changes. It cannot touch any files.") {
            Form {
                if workspace.error != nil { WorkspaceBanner(workspace: workspace, showsEngineState: false) }
                Picker("Project", selection: $projectID) {
                    Text("Portfolio").tag(Optional<ProjectID>.none)
                    ForEach(workspace.projects) { Text(workspace.title(for: $0.id)).tag(Optional($0.id)) }
                }
                Picker("Tool", selection: $provider) { ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) } }
                if let problem = workspace.signInProblem(provider) {
                    Notice(text: problem) {
                        // One window at a time: this one makes room.
                        Button("Sign in…") { dismiss(); center.openSignIn(provider) }
                    }
                } else { Text(workspace.readiness[provider]?.detail ?? "Check both tools in Settings.").font(.caption).foregroundStyle(.secondary) }
                Text("Planning runs in Project Control's own empty folder. It sends the selected project's plan and evidence as context and has no tools, so no repository files or instructions are read.")
                    .font(.caption).foregroundStyle(.secondary)
            }.formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Start") { start() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(width: 520, height: 380)
        .onAppear { provider = workspace.state.preferences.preferredProvider }
    }

    private func start() {
        workspace.error = nil
        workspace.newPlan(projectID: projectID, provider: provider)
        if workspace.error == nil { dismiss() }
    }
}

struct ProposalPreview: View {
    @ObservedObject var workspace: WorkspaceModel
    let proposal: ManagerProposal
    /// Nothing is pre-selected; the owner chooses each change to apply.
    @State private var selection: Set<String> = []
    @State private var confirmingDismissal = false
    private var source: String {
        guard let id = proposal.conversationID,
              let conversation = workspace.runtime.conversations.first(where: { $0.id == id }) else {
            return "From an earlier Manager conversation"
        }
        return "From “\(ApplicationVisibleText.shown(conversation.title))” with \(conversation.provider.displayName), about \(workspace.title(for: conversation.projectID))"
    }
    var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Proposed changes to the plan").font(.headline)
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
                Text(proposal.summary).textSelection(.enabled)
                ForEach(proposal.changes) { change in
                    let review = ManagerProposalReview.review(change, in: workspace.planning) { workspace.title(for: $0) }
                    Toggle(isOn: Binding(get: { selection.contains(change.id) }, set: { if $0 { selection.insert(change.id) } else { selection.remove(change.id) } })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(review.action.label): \(review.subject)").font(.headline)
                            if !change.rationale.isEmpty { Text(change.rationale).font(.caption).foregroundStyle(.secondary) }
                            ForEach(review.fields, id: \.field) { field in
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(field.field + ":").font(.caption.bold())
                                    if review.action == .update {
                                        Text(field.before ?? "none").font(.caption).strikethrough().foregroundStyle(.secondary)
                                        Image(systemName: "arrow.right").font(.caption2)
                                    }
                                    Text(field.after ?? "none").font(.caption)
                                }
                            }
                            if !change.referenceIDs.isEmpty {
                                Text("References: " + change.referenceIDs.joined(separator: ", ")).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }.accessibilityIdentifier("project-control.proposal-change.\(change.id)")
                }
                HStack {
                    Button("Select all") { selection = Set(proposal.changes.map(\.id)) }.disabled(proposal.changes.isEmpty)
                    Button("Clear") { selection = [] }.disabled(selection.isEmpty)
                    Spacer()
                    Button("Dismiss proposal…", role: .destructive) { confirmingDismissal = true }
                        .accessibilityIdentifier("project-control.proposal-dismiss")
                    Button("Apply selected changes") { workspace.applyProposal(proposal, selectedIDs: selection) }
                        .disabled(selection.isEmpty || proposal.baseRevision != workspace.planning.revision)
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.proposal-apply")
                }
            }
            .panel(padding: 16)
            .confirmationDialog("Dismiss this proposal?", isPresented: $confirmingDismissal, titleVisibility: .visible) {
            Button("Dismiss proposal", role: .destructive) { workspace.dismissProposal(proposal) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("None of its changes are applied. The conversation keeps the Manager's response.")
        }
    }
}

private extension ProposalChangeReview.Action {
    var label: String {
        switch self {
        case .add: "Add"
        case .update: "Change"
        case .delete: "Delete"
        }
    }
}
