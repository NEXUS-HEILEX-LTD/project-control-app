import AppKit
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// What can be done with a project, the same wherever it is listed.
struct ProjectMenu: View {
    let item: ProjectToday
    let model: PortfolioModel
    /// Its page is the one on screen.
    var isOpen = false

    var body: some View {
        let choices = model.center.choices, id = item.id.rawValue, isPinned = choices.pinnedProjects.contains(id), isHidden = choices.hiddenProjects.contains(id)
        if !isOpen { Button("Show the project") { model.show(item.id) } }
        if let folder = ProjectFolders.main(item, model) {
            ForEach(AgentProvider.allCases.reversed()) { tool in Button("New session with \(tool.displayName)") { model.newSession(tool, in: folder) } }
        }
        Button("Ask its Manager") { model.showManager(about: item.id) }.disabled(!model.hasManager(item.id))
        Button("New task…") { model.writeTask(in: item.id) }
        Button("Suggest what to do next") { model.show(item.id); model.talks.suggest(in: item.id) }.disabled(!model.center.isOn || model.talks.looker(at: item.id) != nil)
        Button("Schedule a prompt…") { model.routines.editing = model.routines.draft(for: item.id) }.disabled(!model.workspace.isReady)
        Divider()
        Button("Edit the goal…") { model.writtenGoal = item.id }.disabled(!model.workspace.isReady)
        Button("Set it up…") { model.show(item.id, .setup) }
        if model.center.isPaused(item.id) { Button("Resume") { model.routines.resume(item.id) } } else { Button("Pause") { model.routines.pause(item.id) }.disabled(!model.workspace.isReady) }
        Divider()
        Button(isPinned ? "Unpin" : "Pin to the top") { model.center.update { $0.setPinned(item.id, !isPinned) } }
        Button("Rename…") { model.renaming = item.id }
        Button(isHidden ? "Show in the sidebar" : "Hide from the sidebar") { model.center.update { $0.setHidden(item.id, !isHidden) } }
        Divider()
        FolderMenu(folders: model.workspace.paths(for: item.id))
    }
}

/// The ways out of the app, into a project's files. With several checkouts
/// each has its own.
struct FolderMenu: View {
    let folders: [String]

    var body: some View {
        if folders.count > 1 { ForEach(folders, id: \.self) { folder in Menu(SortSessionsView.shortPath(folder)) { choices(folder) } } }
        else if let folder = folders.first { choices(folder) }
    }

    @ViewBuilder private func choices(_ folder: String) -> some View {
        Button("Show in Finder") { FolderApp.finder.open(folder) }
        ForEach(FolderApp.installed) { app in Button("Open in \(app.name)") { app.open(folder) } }
        // What every session there is told first.
        ForEach(InstructionFile.inside(folder)) { file in Button("Open \(file.title)") { file.open() } }
        Button("Copy the folder's path") { CopyButton.copy(folder) }
    }
}

/// An app that opens a whole folder: a terminal or an editor.
struct FolderApp: Identifiable, Equatable {
    enum Kind { case finder, terminal, editor }
    let name: String
    let identifier: String
    let kind: Kind
    var id: String { identifier }
    var symbol: String { switch kind { case .finder: "folder"; case .terminal: "terminal"; case .editor: "chevron.left.forwardslash.chevron.right" } }

    static let finder = FolderApp(name: "Finder", identifier: "com.apple.finder", kind: .finder)
    /// Those that are looked for, the ones made for the purpose first.
    static let known: [FolderApp] = [
        FolderApp(name: "Ghostty", identifier: "com.mitchellh.ghostty", kind: .terminal), FolderApp(name: "iTerm", identifier: "com.googlecode.iterm2", kind: .terminal),
        FolderApp(name: "Warp", identifier: "dev.warp.Warp-Stable", kind: .terminal), FolderApp(name: "Terminal", identifier: "com.apple.Terminal", kind: .terminal),
        FolderApp(name: "Visual Studio Code", identifier: "com.microsoft.VSCode", kind: .editor), FolderApp(name: "Cursor", identifier: "com.todesktop.230313mzl4w4u92", kind: .editor),
        FolderApp(name: "Zed", identifier: "dev.zed.Zed", kind: .editor), FolderApp(name: "Sublime Text", identifier: "com.sublimetext.4", kind: .editor),
        FolderApp(name: "IntelliJ IDEA", identifier: "com.jetbrains.intellij", kind: .editor), FolderApp(name: "PyCharm", identifier: "com.jetbrains.pycharm", kind: .editor),
        FolderApp(name: "WebStorm", identifier: "com.jetbrains.WebStorm", kind: .editor), FolderApp(name: "Xcode", identifier: "com.apple.dt.Xcode", kind: .editor)
    ]

    /// Looked up once: a menu is built again with every change of the page.
    @MainActor static let installed = known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.identifier) != nil }
    @MainActor static func first(_ kind: Kind) -> FolderApp? {
        // The terminal the owner chose for macOS is the one they use.
        if kind == .terminal, let chosen = NSWorkspace.shared.urlForApplication(toOpen: .unixExecutable).flatMap({ Bundle(url: $0)?.bundleIdentifier }),
           let app = installed.first(where: { $0.identifier == chosen }) { return app }
        return installed.first { $0.kind == kind }
    }

    @MainActor func open(_ folder: String) {
        guard kind != .finder else { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder); return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: folder, isDirectory: true)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The windows that any menu, key, or command can ask for.
struct ProjectDialogs: ViewModifier {
    @ObservedObject var model: PortfolioModel
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename this project", isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } }), presenting: model.renaming) { id in
                TextField("Name", text: $name)
                Button("Rename") { model.rename(id, to: name) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Only here: the folder keeps its name. Leave the field empty to use the folder's name again.") }
            .onChange(of: model.renaming) { _, id in if let id { name = model.workspace.projects.first { $0.id == id }?.displayName ?? "" } }
            .sheet(item: $model.writtenTask) { TaskEditor(model: model, task: $0) }
            .sheet(item: $model.writtenGoal) { ProjectPlanEditor(workspace: model.workspace, initialProjectID: $0) }
            .sheet(item: Binding { model.routines.editing } set: { model.routines.editing = $0 }) { ScheduleSheet(model: model, schedule: $0) }
            .confirmationDialog("Stop its work and close it?", isPresented: Binding(get: { model.closing != nil }, set: { if !$0 { model.closing = nil } }),
                titleVisibility: .visible, presenting: model.closing) { session in
                Button("Stop and close") { model.closeNow(session) }
                Button("Cancel", role: .cancel) {}
            } message: { session in
                Text(model.routines.rest(of: session) != nil ? "“\(session.title)” goes on by itself when the plan opens again. It does not once it is closed. What it has done so far stays."
                    : !session.isWorking && session.background.isEmpty ? "A command you ran in “\(session.title)” is still running. It ends with it."
                    : "“\(session.title)” is still working here. What it has done so far stays, and you can go on with it later.")
            }
    }
}
