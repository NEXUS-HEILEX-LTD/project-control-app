import AppKit
import ProjectControlCore
import SwiftUI

/// First use: what the app is for, and the two choices it needs.
struct WelcomeView: View {
    @ObservedObject var model: PortfolioModel

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    // The app's own marks, one for each thing it tells.
                    HStack(spacing: 14) {
                        Beacon(name: "Kestrel", seed: "g", size: 52, signal: .finished, surface: Palette.canvas)
                        Beacon(name: "Harbor", seed: "d", size: 74, isLive: true, surface: Palette.canvas)
                        Beacon(name: "Atlas", seed: "b", size: 52, signal: .needsYou, surface: Palette.canvas)
                    }
                    .padding(.bottom, 8)
                    Text("Codex and Claude Code, in one place").font(.system(size: 26, weight: .semibold))
                    Text("Tell either tool what to do in any project, watch it work, answer its questions, and pick up any earlier session.")
                        .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                }
                VStack(spacing: 10) { WorkspaceProblem(workspace: model.workspace); SetupSteps(model: model) }.frame(maxWidth: 560)
            }
            .padding(.vertical, 56).padding(.horizontal, Metrics.pageMargin)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.canvas)
    }
}

/// The two choices, each with what it does.
struct SetupSteps: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel

    init(model: PortfolioModel) { self.model = model; workspace = model.workspace }

    var body: some View {
        VStack(spacing: 0) {
            SetupStep(symbol: "text.bubble", title: "Connect Codex and Claude Code", detail: ConnectCard.detail) {
                ToolPrograms(workspace: workspace)
            } action: { ConnectButton(sessions: model.sessions, workspace: workspace) }
            Divider().padding(.leading, 62).padding(.trailing, 16)
            ProjectFoldersStep(model: model)
        }
        .panel()
    }
}

private struct SetupStep<More: View, Action: View>: View {
    let symbol: String
    let title: String
    let detail: String
    var isDone = false
    @ViewBuilder let more: More
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: isDone ? "checkmark" : symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isDone ? Palette.done : Palette.live)
                .frame(width: 32, height: 32)
                .background((isDone ? Palette.done : Palette.live).opacity(0.14), in: Circle())
                .accessibilityLabel(isDone ? "Done" : "To do")
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                more
            }
            Spacer(minLength: 12)
            action
        }
        .padding(16)
        .accessibilityElement(children: .contain)
    }
}

/// The folders the owner's projects lie in. Once the sessions are listed, the
/// ones they ran in are offered, to be added with one click.
struct ProjectFoldersStep: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    @State private var suggestions: [ProjectFolderSuggestion] = []
    @State private var unchecked: Set<String> = []

    init(model: PortfolioModel) { self.model = model; sessions = model.sessions }

    private var hasFolders: Bool { !model.approvedRoots.isEmpty || !(model.workspace.state.trackedFolders ?? []).isEmpty }
    private var chosen: [ProjectFolderSuggestion] { suggestions.filter { !unchecked.contains($0.id) } }
    private var detail: String {
        if hasFolders { return model.approvedRoots.map { SortSessionsView.shortPath($0.path) }.joined(separator: ", ") }
        let effect = "Every Git repository inside becomes a project. Project Control reads its branch, commits, and changed files, and changes nothing there unless you ask for it."
        return suggestions.isEmpty ? effect : "Your sessions ran in these folders. " + effect
    }

    var body: some View {
        SetupStep(symbol: "folder", title: suggestions.isEmpty ? "Choose the folders your projects live in" : "Add your projects", detail: detail, isDone: hasFolders) {
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(suggestions) { suggestion in
                        Toggle(isOn: Binding { !unchecked.contains(suggestion.id) } set: { if $0 { unchecked.remove(suggestion.id) } else { unchecked.insert(suggestion.id) } }) {
                            HStack(spacing: 8) {
                                Text(SortSessionsView.shortPath(suggestion.path)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                Text(Self.contents(suggestion)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    HStack(spacing: 10) {
                        Button(chosen.count > 1 ? "Add these \(chosen.count) folders" : "Add this folder") {
                            let folders = chosen.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
                            Task { await model.addApprovedRoots(folders) }
                        }
                        .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || !canAdd)
                        .accessibilityIdentifier("project-control.home.add-suggested-folders")
                        choose("Choose others…")
                        if model.isScanning { ProgressView().controlSize(.small).accessibilityLabel("Reading the folders") }
                    }.padding(.top, 5)
                }.padding(.top, 8)
            }
        } action: {
            if suggestions.isEmpty {
                if model.isScanning || sessions.isChecking { ProgressView().controlSize(.small).accessibilityLabel("Reading") }
                choose(hasFolders ? "Add more…" : "Choose folders…")
            }
        }
        .task(id: Known(sessions: sessions.catalog.sessions.count, folders: model.approvedRoots)) { await suggest() }
    }

    private struct Known: Equatable { let sessions: Int; let folders: [URL] }
    private var canAdd: Bool { model.isPersistenceReady && !model.isManagingPersistence }

    private func choose(_ title: String) -> some View {
        Button(title) { FolderPanel.addProjectFolders(to: model) }.disabled(!canAdd)
            .accessibilityIdentifier("project-control.home.choose-folders")
    }

    private func suggest() async {
        let listed = sessions.catalog.sessions, approved = model.approvedRoots.map(\.path)
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        suggestions = await Task.detached(priority: .userInitiated) {
            ProjectFolderSuggestion.suggestions(for: listed, approved: approved, home: home) { PortfolioModel.repositoryRoot(of: $0) }
        }.value
    }

    static func contents(_ suggestion: ProjectFolderSuggestion) -> String {
        "\(suggestion.projectCount) project\(suggestion.projectCount == 1 ? "" : "s"), \(suggestion.sessionCount) session\(suggestion.sessionCount == 1 ? "" : "s")"
    }
}

/// Lets Project Control run the two tools, and says so while it does.
struct ConnectButton: View {
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel

    var body: some View {
        Button { Task { await sessions.connect() } } label: {
            HStack(spacing: 7) {
                if sessions.isConnecting { ProgressView().controlSize(.small) }
                Text(sessions.isConnecting ? "Connecting…" : "Connect")
            }
        }
        .buttonStyle(.borderedProminent).disabled(sessions.isConnecting || !workspace.isReady)
        .accessibilityIdentifier("project-control.home.connect")
    }
}

/// The one step that is left when the projects are known: the owner lets
/// Project Control run the two tools.
struct ConnectCard: View {
    @ObservedObject var sessions: SessionCenter
    @ObservedObject var workspace: WorkspaceModel

    static let detail = "Lists your sessions from both tools and lets you work in them here. Project Control runs the tools you already installed, with your own sign-in. Nothing starts by itself unless you schedule it: a session works when you send it something, and it asks before anything you have not allowed."

    var body: some View {
        SetupStep(symbol: "text.bubble", title: "Work with Codex and Claude Code right here", detail: Self.detail) {
            ToolPrograms(workspace: workspace)
        } action: { ConnectButton(sessions: sessions, workspace: workspace) }
            .panel()
    }
}

/// Why the last change of a choice did not work, with the page it was made on.
struct WorkspaceProblem: View {
    @ObservedObject var workspace: WorkspaceModel
    var body: some View {
        if let error = workspace.error {
            Notice(text: error) { Button("Dismiss") { workspace.error = nil } }.accessibilityIdentifier("project-control.home.error")
        }
    }
}

/// Which programs "Connect" runs, to be seen before it does.
private struct ToolPrograms: View {
    @ObservedObject var workspace: WorkspaceModel
    @State private var paths: [AgentProvider: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(AgentProvider.allCases.reversed()) { provider in
                let path = ApplicationVisibleText.shown(paths[provider] ?? "")
                Text(path.isEmpty ? "\(provider.displayName) was not found on this Mac. Install it, or choose it in Settings." : "\(provider.displayName): \(SortSessionsView.shortPath(path))")
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
        .opacity(paths.isEmpty ? 0 : 1)
        .task(id: workspace.state.preferences) {
            paths = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { ($0, workspace.executable($0)) })
        }
    }
}

@MainActor
enum FolderPanel {
    static func addProjectFolders(to model: PortfolioModel) {
        let panel = NSOpenPanel()
        panel.title = "Choose Project Folders"
        panel.message = "Choose one or more folders. Every Git repository inside becomes a project."
        panel.prompt = "Add"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let folders = panel.urls
        Task { await model.addApprovedRoots(folders) }
    }

    /// One whose files the sessions of a project may use as well.
    static func addSharedFolder(_ add: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Add a Folder for This Project"
        panel.message = "Its new sessions may read and change the files in it."
        panel.prompt = "Add"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folder = panel.url { add(folder.path) }
    }

    static func addPlainFolder(to model: PortfolioModel) {
        let panel = NSOpenPanel()
        panel.title = "Add a Folder as a Project"
        panel.message = "Use this for a project without a Git repository."
        panel.prompt = "Add"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.setTrackedFolder(folder.path, tracked: true) }
    }
}
