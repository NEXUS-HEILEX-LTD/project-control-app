import AppKit
import ProjectControlCore
import SwiftUI

enum InspectedPart: String, CaseIterable, Identifiable {
    case changes = "Changes", plan = "Plan", details = "Details"
    var id: String { rawValue }
}

/// Beside the conversation: what is changed in the folder, what the session
/// still plans to do, and how it is set up.
struct SessionInspector: View {
    let session: LiveSession
    let center: CommandCenter
    let listed: AgentSessionRecord?
    @Binding var part: InspectedPart
    /// The file to show, as the conversation names it.
    @Binding var chosen: String?
    /// Types something into the composer.
    let write: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $part) { ForEach(InspectedPart.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().padding(12)
            Divider()
            switch part {
            case .changes: ChangesPane(session: session, center: center, chosen: $chosen, write: write)
            case .plan: PlanPane(session: session)
            case .details: DetailsPane(session: session, center: center, listed: listed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("project-control.session.inspector-pane")
    }
}

/// Everything changed in the folder since the last commit, and on a branch of
/// its own all that the branch would bring. Reading only.
private struct ChangesPane: View {
    let session: LiveSession
    let center: CommandCenter
    @Binding var chosen: String?
    let write: (String) -> Void
    @State private var changes: WorkingChanges?
    @State private var isRead = false
    @State private var problem: String?
    @State private var open: Set<String> = []
    @State private var showsBranch = true

    /// What its branch began with, or what the project has of it by now.
    private var start: String? {
        guard let copies = center.copies, let copy = copies.copy(in: session.folder), copy.removedAt == nil else { return nil }
        return copies.sight(copy.id).work.map { copies.isTaken(copy, $0) ? $0.tip : $0.base } ?? copy.startCommit
    }
    private var base: String? { showsBranch ? start : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if start != nil {
                    Picker("Show", selection: $showsBranch) { Text("All of its branch").tag(true); Text("Not committed").tag(false) }.pickerStyle(.segmented).labelsHidden().padding(.bottom, 4)
                        .accessibilityIdentifier("project-control.session.changes-since")
                }
                if let problem { Notice(problem) }
                if let changes {
                    HStack(spacing: 8) {
                        if let branch = changes.branch { BranchText(branch) }
                        Spacer(minLength: 0)
                        if !changes.files.isEmpty { ChangeCounts(added: changes.added, removed: changes.removed) }
                    }.padding(.horizontal, 4)
                    if changes.files.isEmpty { QuietLine(text: changes.since == nil ? "Everything is committed." : "It has nothing that the project does not have.", color: Palette.done).panel(radius: 10) }
                    ForEach(changes.files) { file in
                        FileChangeRow(file: file, changes: changes, isOpen: Binding { open.contains(file.id) } set: { if $0 { open.insert(file.id) } else { open.remove(file.id) } })
                    }
                    if changes.isCut { Text("There are more files than can be shown.").font(.callout).foregroundStyle(.secondary) }
                    if !changes.files.isEmpty, changes.since == nil {
                        Button("Ask it to commit…") { write("Commit the changes with a fitting message.") }
                            .help("Types the request into the composer. You send it.").padding(.top, 4)
                    }
                } else if isRead {
                    Text("This folder has no Git repository. These are the files this session changed.").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
                    if own.isEmpty { QuietLine(text: "It has changed no files.", symbol: "doc").panel(radius: 10) }
                }
                // A file the conversation named that is no longer in the list,
                // for example because it was committed since.
                ForEach(changes == nil ? own : own.filter { isChosen($0.path) && !isListed($0.path) }) { file in
                    VStack(alignment: .leading, spacing: 6) {
                        FileName(path: SessionHandoff.relative(file.path, to: session.folder), kind: file.kind, added: file.counts.added, removed: file.counts.removed)
                        if !file.diff.isEmpty { DiffView(diff: file.diff, maximumHeight: 600) }
                    }.padding(10).panel(radius: 10)
                }
            }.padding(12)
        }
        .overlay { if !isRead { ProgressView().controlSize(.small) } }
        .task(id: "\(session.id)/\(session.changeCount)/\(base ?? "")") { await read() }
        .onChange(of: chosen) { reveal() }
    }

    private func read() async {
        // Many edits in a row are read once.
        if isRead { try? await Task.sleep(for: .milliseconds(400)) }
        guard !Task.isCancelled else { return }
        do {
            let list = await center.ignoreList(in: session.folder, session.provider)
            let next = try await GitClient.working.workingChanges(in: URL(fileURLWithPath: session.folder, isDirectory: true), since: base, ignoring: list)
            guard !Task.isCancelled else { return }
            changes = next; problem = nil
        } catch { problem = "The changes could not be read. " + error.localizedDescription }
        isRead = true
        reveal()
    }

    private func full(_ path: String) -> String { path.hasPrefix("/") ? path : (session.folder as NSString).appendingPathComponent(path) }
    private func isChosen(_ path: String) -> Bool { chosen.map { full($0) == full(path) } ?? false }
    private func isListed(_ path: String) -> Bool { changes?.files.contains { ($0.path as String).isEmpty == false && same($0, path) } ?? false }
    /// Git names files from the top of the repository, and the top without
    /// symbolic links.
    private func same(_ file: WorkingChanges.File, _ path: String) -> Bool {
        guard let changes else { return false }
        let listed = (changes.root as NSString).appendingPathComponent(file.path)
        return listed == full(path) || listed == URL(fileURLWithPath: full(path)).resolvingSymlinksInPath().path
    }
    private func reveal() {
        guard let chosen, let file = changes?.files.first(where: { same($0, chosen) }) else { return }
        open.insert(file.id)
    }

    /// The session's own changes, file by file.
    private var own: [FileChange] {
        var files: [FileChange] = []
        for entry in session.timeline.entries {
            guard case let .step(step) = entry.content, step.status == .succeeded else { continue }
            for change in step.changes {
                if let index = files.firstIndex(where: { $0.path == change.path }) { files[index].diff += change.diff } else { files.append(change) }
            }
        }
        return files
    }
}

private struct FileName: View {
    let path: String
    let kind: FileChange.Kind
    let added: Int?, removed: Int?
    var body: some View {
        let name = (path as NSString).lastPathComponent, folder = (path as NSString).deletingLastPathComponent
        HStack(spacing: 7) {
            Text(letter).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(color).frame(width: 14).accessibilityLabel(word)
            Text(ApplicationVisibleText.shown(name)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Text(ApplicationVisibleText.shown(folder)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).layoutPriority(-1)
            Spacer(minLength: 4)
            if let added, let removed { ChangeCounts(added: added, removed: removed) }
        }.help(ApplicationVisibleText.shown(path))
    }
    private var letter: String { switch kind { case .added: "A"; case .deleted: "D"; case .moved: "R"; case .edited: "M" } }
    private var word: String { switch kind { case .added: "New"; case .deleted: "Deleted"; case .moved: "Moved"; case .edited: "Changed" } }
    private var color: Color { switch kind { case .added: Palette.done; case .deleted: Palette.failed; default: .secondary } }
}

private struct FileChangeRow: View {
    let file: WorkingChanges.File
    let changes: WorkingChanges
    @Binding var isOpen: Bool
    @State private var diff: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
                    FileName(path: file.path, kind: file.kind, added: file.added, removed: file.removed)
                }.padding(.horizontal, 10).padding(.vertical, 8)
            }.buttonStyle(RowButtonStyle())
            if isOpen {
                Group {
                    if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                    else if let diff {
                        if DiffText.lines(diff, limit: 1).isEmpty { Text("There is no text to show for this file.").font(.callout).foregroundStyle(.secondary) }
                        else { DiffView(diff: diff, maximumHeight: 600) }
                    } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
        .panel(radius: 10)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: changes.root, isDirectory: true).appendingPathComponent(file.path)]) }
            Button("Copy the path") { CopyButton.copy(file.path) }
        }
        .task(id: isOpen ? changes : nil) {
            guard isOpen else { return }
            do { diff = try await GitClient.working.workingDiff(of: file, in: changes).diff; problem = nil }
            catch { problem = "This change could not be read. " + error.localizedDescription }
        }
    }
}

/// The session's own to-do list, and what runs beside the conversation.
private struct PlanPane: View {
    let session: LiveSession
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if session.plan.isEmpty, session.background.isEmpty {
                    QuietLine(text: "It has made no list of steps.", symbol: "checklist").panel(radius: 10)
                }
                if !session.plan.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(session.plan) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                switch item.status {
                                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.done).accessibilityLabel("Done")
                                case .active: Image(systemName: "circle.dotted.circle").foregroundStyle(Palette.live).accessibilityLabel("Working on it")
                                case .open: Image(systemName: "circle").foregroundStyle(.secondary).accessibilityLabel("Open")
                                }
                                Text(ReadableText.shown(item.text)).fontWeight(item.status == .active ? .medium : .regular)
                                    .foregroundStyle(item.status == .done ? .secondary : .primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }.panel(padding: 14, radius: 10)
                }
                if !session.background.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("In the background").font(.headline)
                        ForEach(session.background) { task in
                            HStack(spacing: 9) {
                                LiveRing(width: 2).frame(width: 12, height: 12)
                                Text(ApplicationVisibleText.shown(task.title)).lineLimit(2)
                                Spacer(minLength: 6)
                                Button("Stop") { session.stopBackground(task.id) }.controlSize(.small)
                            }
                        }
                    }.panel(padding: 14, radius: 10)
                }
            }.padding(12)
        }
    }
}

private struct DetailsPane: View {
    let session: LiveSession
    let center: CommandCenter
    let listed: AgentSessionRecord?
    @State private var trust: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PanelRows {
                    row("Tool", session.provider.displayName)
                    row("Model", (session.settings.model ?? session.toolModel).map(ModelMenu.name) ?? "The tool's default")
                    row("Works", session.settings.level.title)
                    if let use = session.context {
                        row("Memory", use.share.map { "\(Int(($0 * 100).rounded()))% of \((use.window ?? 0).formatted()) tokens" } ?? "\(use.tokens.formatted()) tokens")
                    }
                    if let started = listed?.startedAt ?? session.startedAt { row("Started", started.formatted(date: .abbreviated, time: .shortened)) }
                    if let task = center.task(of: session) { row("Task", ApplicationVisibleText.shown(task.title)) }
                }
                PanelRows {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Folder")
                        Text(ApplicationVisibleText.shown(session.folder)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trust == true ? "Its own settings load" : "Its own settings do not load")
                        Text(trust == true ? "You trust this folder, so the project's settings, hooks, and servers run." : "Project Control asks you before anything the project brings along can run.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let native = session.nativeID {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Session ID")
                            Text(native).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }.padding(12)
        }
        .task(id: session.folder) { trust = await center.trust(of: session.folder) }
    }

    private func row(_ title: String, _ value: String) -> some View { LabeledContent(title) { Text(value).textSelection(.enabled) } }
}
