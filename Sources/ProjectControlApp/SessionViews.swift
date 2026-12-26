import AppKit
import ProjectControlCore
import SwiftUI

/// How a session's state reads, the same everywhere.
enum SessionText {
    static func date(_ session: AgentSessionRecord) -> Date? { session.lastActivityAt ?? session.startedAt }

    /// The state in a few words, without the time.
    static func state(_ session: AgentSessionRecord) -> String {
        if session.isInCloud { return cloud(session) }
        return switch session.activity {
        case .needsAnswer: session.waitingFor ?? "Waits for you"
        case .working: "Working"
        case .finished: "Finished"
        case .failed: "Stopped with an error"
        case .past: session.isBackground ? "In the background" : "Closed"
        }
    }

    /// The state with its time, where there is one line for both.
    static func status(_ session: AgentSessionRecord) -> String {
        guard session.activity != .needsAnswer, session.activity != .working, let date = date(session) else { return state(session) }
        return (session.activity == .past ? "Last active" : state(session)) + " " + TimeText.ago(date)
    }

    static func symbol(_ activity: AgentSessionActivity) -> String {
        switch activity {
        case .needsAnswer: "exclamationmark.bubble.fill"
        case .working: "circle.dotted.circle"
        case .finished: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .past: "circle.fill"
        }
    }

    static func color(_ activity: AgentSessionActivity) -> Color {
        switch activity {
        case .needsAnswer: Palette.needsYou
        case .working: Palette.live
        case .finished: Palette.done
        case .failed: Palette.failed
        case .past: .secondary
        }
    }

    /// What a session outside every project is told apart by.
    static func place(_ folder: String) -> String {
        folder == FileManager.default.homeDirectoryForCurrentUser.path ? "Home folder" : AgentSessionRecord.folderName(folder)
    }

    /// Why one tool's list is missing or old, in plain words.
    static func problem(_ source: AgentSessionSourceState?, provider: AgentProvider) -> String? {
        switch source?.status {
        case nil, .ok: nil
        case .notInstalled:
            "\(provider.displayName) was not found. Choose its executable in Settings."
        case let .failed(message):
            "\(provider.displayName) sessions could not be read, so this list may be old. \(message)"
        }
    }
}

/// Why the last click on a session could not do all it says, with the step
/// that is left where there is one.
struct SessionNotice: View {
    @ObservedObject var sessions: SessionCenter

    var body: some View {
        if let notice = sessions.notice {
            Notice(text: notice) {
                if let app = sessions.offered { Button("Show \(app.name)") { sessions.bringForward(app) } }
                Button("Dismiss") { sessions.notice = nil }
            }
        }
    }
}

/// Where a session works when that is not the project's own folder, and its
/// pull request.
struct WorkMarks: View {
    let session: AgentSessionRecord
    let model: PortfolioModel

    var body: some View {
        if session.isInCloud { CloudMark() } else if model.copies.copy(of: session) != nil { BranchMark() }
        if let owner = model.pulls.owner(of: session), let request = model.pulls.request(of: owner), let words = model.pulls.words(owner) { PullMark(request: request, words: words) }
    }
}

/// A session in one row: its project's mark, what it is about, and what it
/// wants. A click anywhere opens it.
struct SessionRow: View {
    enum Style {
        /// On Home, where the project tells sessions apart.
        case inbox
        /// On a project's page, where the title does.
        case project
    }

    let session: AgentSessionRecord
    let model: PortfolioModel
    let sessions: SessionCenter
    var style = Style.inbox
    var isPinned = false

    private var project: ProjectSnapshot? {
        sessions.project(for: session).flatMap { id in sessions.today.projects.first { $0.id == id }?.project }
    }

    var body: some View {
        HStack(spacing: 12) {
            mark
            VStack(alignment: .leading, spacing: 2) {
                if style == .inbox {
                    HStack(spacing: 7) {
                        Text(project.map { model.projectName($0.id) } ?? SessionText.place(session.folder)).fontWeight(.semibold).lineLimit(1)
                        ToolTag(provider: session.provider)
                        WorkMarks(session: session, model: model)
                    }
                    Text(session.title).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        Text(session.title).fontWeight(.medium).lineLimit(1)
                        if isPinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.tertiary).accessibilityLabel("Pinned") }
                    }
                    HStack(spacing: 8) {
                        ToolTag(provider: session.provider)
                        WorkMarks(session: session, model: model)
                        if let branch = session.branch { BranchText(branch) }
                    }
                }
            }
            .help(session.title)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                if session.activity != .past || style == .inbox {
                    LiveStatusText(session: session, live: model.center.session(session.id)).font(.callout).lineLimit(1).truncationMode(.middle)
                }
                if session.activity != .working, let date = SessionText.date(session) {
                    Text(TimeText.ago(date)).font(session.activity == .past && style == .project ? .callout : .caption).foregroundStyle(.secondary)
                }
            }
            .layoutPriority(1)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(HoverRow())
        .onTapGesture { sessions.open(session) }
        .contextMenu { SessionMenu(session: session, model: model, sessions: sessions) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { sessions.open(session) }
        .accessibilityIdentifier("project-control.session.\(session.id)")
    }

    @ViewBuilder private var mark: some View {
        if style == .project {
            // A closed session is the normal case, so its sign is only a dot.
            Image(systemName: SessionText.symbol(session.activity)).font(.system(size: session.activity == .past ? 6 : 16))
                .foregroundStyle(session.activity == .past ? AnyShapeStyle(.quaternary) : AnyShapeStyle(SessionText.color(session.activity))).frame(width: 24)
                .overlay { if session.activity == .working { LiveRing(width: 2).frame(width: 18, height: 18).background(Palette.panel) } }
                .accessibilityLabel(SessionText.state(session))
        } else if let project {
            Beacon(session, in: project)
        } else { LooseMark(isLive: session.activity == .working, signal: Beacon.signal(session.activity)) }
    }
}

/// A branch, in the type that code is written in.
struct BranchText: View {
    let name: String
    init(_ name: String) { self.name = name }
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .semibold))
            Text(ApplicationVisibleText.shown(name)).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore).accessibilityLabel("Branch \(name)")
    }
}

struct SessionMenu: View {
    let session: AgentSessionRecord
    let model: PortfolioModel
    let sessions: SessionCenter

    var body: some View {
        let live = model.center.session(session.id), isPinned = model.center.choices.pinned.contains(session.id)
        Button("Open") { sessions.open(session) }
        if let live, live.isWorking { Button("Stop") { live.stop() } }
        if sessions.state.isNews(session) { Button("Mark as seen") { sessions.markSeen(session) } }
        // What goes on is where it is by itself.
        if ![.working, .needsAnswer].contains(session.activity), sessions.project(for: session) != nil {
            let isResolved = model.group(of: session) == .resolved
            Button(isResolved ? "Open it again" : "Mark as resolved") { model.mark(session, isResolved: !isResolved) }
        }
        // Only a project's page has a place at the top for it.
        if let id = sessions.project(for: session) {
            Button(isPinned ? "Unpin" : "Pin to the top") { model.center.update { $0.setPinned(session.id, !isPinned) } }
            Divider()
            Button("Show the project") { model.show(id) }
        } else { Divider() }
        // Two places at once would mix the conversation up.
        if session.isInCloud { CloudMenu(id: session.id, model: model) }
        else if live == nil { Button(session.isOpen && session.provider == .claude ? "Show it where it is open" : "Open in \(SessionPage.host(session.provider))") { sessions.openInTool(session) } }
        Menu("Put in project") {
            ForEach(sessions.projectChoices) { project in
                Button(model.projectName(project.id)) { sessions.assign([session], to: project.id) }
            }
        }
        if sessions.state.sessionProjects[session.id] != nil {
            Button("Use the automatic choice") { sessions.assign([session], to: nil) }
        }
        Button("Copy the folder's path") { CopyButton.copy(session.folder) }
        Divider()
        Button("Hide from this list") { sessions.hide([session]) }
    }
}

/// A request of a session that works here, answered without opening it.
struct OpenRequest: View {
    let session: LiveSession
    let model: PortfolioModel
    let sessions: SessionCenter
    let hasKey: Bool
    /// On a project's own page the title is enough.
    var showsProject = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RequestHead(project: sessions.project(in: session.folder, id: session.recordID), folder: session.folder, title: session.title, provider: session.provider, model: model, showsProject: showsProject) { model.show(session) }
            if session.asksTrust { TrustCard(session: session) }
            else if session.lacksSignIn { SignInCard(session: session, center: model.center) }
            else if let request = session.requests.first { RequestCard(session: session, request: request, hasKey: hasKey).id(request.id) }
            else if let plan = session.openPlan { PlanCard(plan: plan, provider: session.provider, start: session.startPlan, keepPlanning: { session.send(text: $0) }) }
            else if let words = session.asking { AskingCard(session: session, words: words, fleet: model.fleet, hasKey: hasKey) }
        }
    }
}

/// Above a request: which session asks, and in which project.
struct RequestHead: View {
    let project: ProjectSnapshot?
    let folder: String
    let title: String
    let provider: AgentProvider
    var isInCloud = false
    let model: PortfolioModel
    var showsProject = true
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                if showsProject {
                    if let project { Beacon(name: project.displayName, seed: project.id.rawValue, size: 26, signal: .needsYou, surface: Palette.canvas) }
                    else { LooseMark(size: 26, signal: .needsYou) }
                    Text(project.map { model.projectName($0.id) } ?? SortSessionsView.shortPath(folder)).fontWeight(.semibold).lineLimit(1)
                } else { SessionSign(activity: .needsAnswer, size: 14) }
                Text(title).foregroundStyle(showsProject ? .secondary : .primary).fontWeight(showsProject ? .regular : .medium).lineLimit(1)
                ToolTag(provider: provider)
                if isInCloud { CloudMark() }
                Spacer(minLength: 8)
                Text("Open").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal, 8).padding(.vertical, 5)
        }.buttonStyle(RowButtonStyle()).help("Opens the session")
    }
}

/// Sessions that run right now, each with what it does at this moment.
struct WorkingTiles: View {
    let running: [AgentSessionRecord]
    let model: PortfolioModel
    let sessions: SessionCenter

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 4)], alignment: .leading, spacing: 2) {
            ForEach(running) { session in
                let live = model.center.session(session.id)
                Button { sessions.open(session) } label: {
                    HStack(spacing: 11) {
                        let project = sessions.project(for: session).flatMap { id in sessions.today.projects.first { $0.id == id }?.project }
                        if let project { Beacon(session, in: project, size: 32) } else { LooseMark(size: 32, isLive: true) }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Text(project.map { model.projectName($0.id) } ?? SessionText.place(session.folder)).fontWeight(.semibold).lineLimit(1)
                                ToolTag(provider: session.provider)
                                if session.isInCloud { CloudMark() }
                            }
                            Text(session.title).font(.callout).lineLimit(1)
                            LiveStatusText(session: session, live: live).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: live == nil ? 0 : 30)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .buttonStyle(RowButtonStyle())
                .overlay(alignment: .trailing) {
                    if let live {
                        Button { live.stop() } label: {
                            Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 24, height: 24)
                                .background(Color.primary.opacity(0.07), in: Circle()).contentShape(Circle())
                        }.buttonStyle(.plain).padding(.trailing, 10).help("Stop").accessibilityLabel("Stop \(session.title)")
                    }
                }
                .help(session.title)
                .contextMenu { SessionMenu(session: session, model: model, sessions: sessions) }
                .accessibilityIdentifier("project-control.session.\(session.id)")
            }
        }
        .padding(6)
        .panel()
    }
}
