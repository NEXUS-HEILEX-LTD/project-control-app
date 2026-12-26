import AppKit
import ProjectControlCore
import SwiftUI

/// One session in the cloud: what it was told, what it has done as far as this
/// Mac knows, and what the owner can do with it.
struct CloudPage: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var sessions: SessionCenter
    let cloud: CloudCenter
    let session: CloudSession
    @Environment(\.scenePhase) private var scenePhase
    /// What came of bringing its work home.
    @State private var home: CloudHome?
    @State private var isBringing = false
    @State private var isLeaving = false
    /// Why it cannot be stopped from here.
    @State private var stopWords: String?
    @State private var address = ""
    /// More than fits, so that a scroll bar may take its room.
    @State private var scrolls = false

    init(model: PortfolioModel, session: CloudSession) { self.model = model; self.session = session; sessions = model.sessions; cloud = model.cloud }

    private var talk: CloudTalk { cloud.talk(session.id) }
    private var project: ProjectSnapshot? { sessions.project(in: session.folder, id: session.recordID) }

    var body: some View {
        VStack(spacing: 0) {
            ProjectTabs(model: model, place: model.place(of: session))
            FootLayout {
                story
                foot
            }
        }
        .background(Palette.canvas)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(project.map { model.projectName($0.id) } ?? SessionText.place(session.folder))
        .navigationSubtitle([session.title, session.provider.displayName + " in the cloud", ApplicationVisibleText.shown(session.branch)].joined(separator: "  ·  "))
        .toolbar { ToolbarItem(placement: .primaryAction) { more } }
        .task(id: session.id) { await cloud.look([session.id]) }
        .task(id: session.state) { seen() }
        .onChange(of: scenePhase) { if scenePhase == .active { seen() } }
        // There is more of it now than what came home.
        .onChange(of: session.tip) { home = nil }
        .confirmationDialog("Take it off this list?", isPresented: $isLeaving, titleVisibility: .visible) {
            Button("Take it off") { cloud.putAway(session.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(cloud.unsent(session) != nil ? "Its prompt perhaps never arrived, and stands nowhere else. It is removed with it."
                : "It goes on in the cloud, and still uses your plan. Project Control only forgets about it.")
        }
        .confirmationDialog("It cannot be stopped from here", isPresented: Binding { stopWords != nil } set: { if !$0 { stopWords = nil } }, titleVisibility: .visible) {
            if session.provider == .claude {
                Button("Open its page") { cloud.openPage(of: session) }
                Button("Tell it to stop") { cloud.reply(CloudBrief.stop, to: session.id, isWritten: false) }
            } else { Button("Open it in Terminal") { openInTerminal() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(stopWords ?? "") }
        .accessibilityIdentifier("project-control.view.cloud-session")
    }

    // MARK: What happened

    private var story: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                CloudHead(session: session, isWatched: cloud.isWatched(session.id), isLooking: talk.isLooking)
                ForEach(talk.shown) { entry in CloudEntry(entry: entry, repository: session.repository, openPage: cloud.center.openPage) }
                if let news = talk.news, !news.files.isEmpty { CloudFiles(files: news.files, session: session) }
            }
            .frame(maxWidth: Transcript.width, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity).padding(.trailing, scrolls ? 0 : Metrics.scrollBar)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height } action: { _, new in scrolls = new }
    }

    // MARK: What the owner can do

    private var foot: some View {
        VStack(spacing: 10) {
            if let problem = talk.problem { Notice(text: problem) { Button("Dismiss") { cloud.talk(session.id) { $0.problem = nil } } }.accessibilityIdentifier("project-control.cloud.problem") }
            if let problem = cloud.problems[session.folder] { Notice(text: "GitHub could not be read, so this may be old. \(problem)") { Button("Try again") { look() } } }
            if let home { homecoming(home) }
            CloudPartStrip(session: session, model: model)
            pull
            switch session.state {
            case .starting: starting
            case .unclear: unclear
            case .failed where session.nativeID == nil: failed
            default:
                if session.hasWork, !session.isHome, home == nil { bring }
                reply
            }
        }
        .modifier(Docked())
    }

    private var starting: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(talk.progress.isEmpty ? "\(session.provider.displayName) asks for a place in the cloud…" : talk.progress).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 8)
            Button("Stop") { stop() }.help("It may have begun already").accessibilityIdentifier("project-control.cloud.stop")
        }.padding(14).panel(radius: 16).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.starting")
    }

    /// Nobody here can tell whether it runs, so the owner looks.
    private var unclear: some View {
        AskFrame(title: "Perhaps it did not begin", detail: "Look at it in \(session.provider.displayName) before you send it again: it would do the same twice.", symbol: "questionmark.circle.fill") {
            if !session.words.isEmpty { Text(session.words).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if session.nativeID == nil {
                HStack(spacing: 8) {
                    TextField(session.provider == .claude ? "It runs: paste the address of its page" : "It runs: paste its ID", text: $address).textFieldStyle(.roundedBorder).onSubmit(found)
                    Button("Use it", action: found).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } actions: {
            if session.nativeID == nil { Button("Open the page") { cloud.openPage(of: session) } } else { Button("Open it in Terminal") { openInTerminal() } }
            Button("Take it off the list…", action: leave)
            Gap()
            if session.nativeID != nil { Button("It works") { cloud.confirm(session.id) } }
            if cloud.unsent(session) != nil { Button("It did not begin: send it again", action: again).buttonStyle(.borderedProminent) }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.unclear")
    }

    private var failed: some View {
        AskFrame(title: "It did not begin", detail: session.words, symbol: "xmark.circle.fill") {} actions: {
            Button("Access to the files…") { cloud.explain([session.provider]) }.help("Connect GitHub to \(session.provider.maker), or read what leaves this Mac")
            Button("Take it off the list…", action: leave)
            Gap()
            if cloud.unsent(session) != nil {
                Button("Run it on this Mac instead") { runHere() }
                Button("Send it again", action: again).buttonStyle(.borderedProminent)
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.cloud.failed")
    }

    /// Its pull request, or how far it is with making one.
    @ViewBuilder private var pull: some View {
        let sight = model.pulls.sight(owner)
        if let request = session.request {
            PullRow(owner: owner, request: request, pulls: model.pulls, isBusy: model.pulls.isAtWork(owner)).padding(14).panel(radius: 16)
        } else {
            if let problem = sight.problem { Notice(text: problem) { Button("Dismiss") { model.pulls.sight(owner) { $0.problem = nil } } }.accessibilityIdentifier("project-control.pull.problem") }
            if let done = sight.done { Notice(text: done, kind: .done) { Button("OK") { model.pulls.sight(owner) { $0.done = nil } } } }
            if let doing = sight.doing { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(doing).foregroundStyle(.secondary); Spacer(minLength: 0) }.padding(14).panel(radius: 16) }
        }
    }
    private var owner: PullOwner { .cloud(session.id) }

    private var bring: some View {
        ActionRow {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.to.line").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(session.commits.of("commit")) on GitHub").fontWeight(.medium)
                    BranchText(session.branch)
                }
            }
            Gap()
            if session.request?.state != .open {
                Button("Pull request…") { model.pulls.ask(owner) }.help("Shows what is written on GitHub, and opens it when you say so.").accessibilityIdentifier("project-control.cloud.pull-request")
            }
            Button("Only fetch the branch") { bringHome(opens: false) }.help("Makes the branch, and leaves the project's files as they are")
            Button { bringHome(opens: true) } label: { if isBringing { ProgressView().controlSize(.small).frame(width: 90) } else { Text("Open it here") } }
                .buttonStyle(.borderedProminent).help("Fetches the branch and opens it in the project. Work that is not committed is never touched.")
                .accessibilityIdentifier("project-control.cloud.bring-home")
        }
        .disabled(isBringing).padding(14).panel(radius: 16)
    }

    private func homecoming(_ home: CloudHome) -> some View {
        let text = switch home {
        case let .open(branch): "The project has the branch “\(ApplicationVisibleText.shown(branch))” open now."
        case let .beside(branch, reason): "The branch “\(ApplicationVisibleText.shown(branch))” is in the project now." + (reason.isEmpty ? " Its files stay as they were." : " " + reason)
        }
        return Notice(text: text, kind: .done) {
            HStack(spacing: 8) {
                if case .open = home { Button("Go on here…") { model.show(cloud.goOnHere(session)) }.help("Opens a session on this Mac with a first prompt about it. You send it.") }
                Button("Dismiss") { self.home = nil }
            }
        }.accessibilityIdentifier("project-control.cloud.home")
    }

    @ViewBuilder private var reply: some View {
        let obstacle = cloud.obstacle(toAnswering: session)
        if session.state == .paused { next("It says that there is more to do.", "Go on", CloudBrief.goOn, obstacle) }
        else if session.isSilent() { next("Nothing has come from it for hours.", "Ask how far it is", CloudBrief.howFar, obstacle) }
        CloudReply(text: Binding { talk.draft } set: { text in cloud.talk(session.id) { $0.draft = text } }, obstacle: obstacle, isSending: talk.isSending,
            placeholder: session.state == .needsOwner ? "Answer it" : session.provider == .claude && session.state == .working ? "Add something while it works" : "Say what comes next",
            stop: session.state == .working ? { stop() } : nil) { cloud.reply(talk.draft, to: session.id) }
    }

    /// One click for what is most likely next.
    private func next(_ text: String, _ title: String, _ words: String, _ obstacle: String?) -> some View {
        Notice(text: text) { Button(title) { cloud.reply(words, to: session.id, isWritten: false) }.disabled(obstacle != nil || talk.isSending).accessibilityIdentifier("project-control.cloud.next") }
    }

    private var more: some View {
        Menu {
            CloudPlaces(session: session, cloud: cloud)
            Button("Look at GitHub now") { look() }
            Divider()
            if session.hasWork {
                Button("Open its branch here") { bringHome(opens: true) }
                Button("Only fetch its branch") { bringHome(opens: false) }
                if session.request?.state != .open {
                    Button("Open a pull request…") { model.pulls.ask(owner) }
                    Button("Look for its pull request on GitHub") { Task { await model.pulls.search(owner) } }
                }
            }
            Button("Continue on this Mac…") { model.show(cloud.goOnHere(session)) }.help("Opens a new session here with a first prompt about it. You send it.")
            if session.state == .working || session.state == .paused || session.state == .needsOwner { Button("Mark as over") { cloud.settle(session.id) } }
            Divider()
            if let project { Button("Show the project") { model.show(project.id) } }
            Button("Copy the branch's name") { CopyButton.copy(session.branch) }
            if let native = session.nativeID { Button("Copy the session's ID") { CopyButton.copy(native) } }
            Button("What leaves this Mac…") { cloud.explain([session.provider]) }
            Divider()
            Button("Take it off the list…", action: leave)
        } label: { Label("More", systemImage: "ellipsis") }
            .menuIndicator(.hidden).help("What you can do with this session").accessibilityIdentifier("project-control.cloud.more")
    }

    // MARK: Doing it

    /// The owner is here, and not only the page.
    private func seen() { if NSApp?.isActive == true { cloud.seen(session.id) } }
    /// Without a question only where nothing gets lost or goes on.
    private func leave() { if cloud.unsent(session) != nil || session.state.isOpen { isLeaving = true } else { cloud.putAway(session.id) } }
    private func look() { Task { await cloud.look([session.id]) } }
    private func found() { if let problem = cloud.found(address, for: session.id) { cloud.talk(session.id) { $0.problem = problem } } else { address = "" } }

    private func again() { cloud.allow([session.provider]) { cloud.again(session.id) } }
    private func stop() { Task { stopWords = await cloud.stop(session.id) } }
    private func openInTerminal() { if let problem = cloud.openInTerminal(session) { cloud.talk(session.id) { $0.problem = problem } } }

    private func bringHome(opens: Bool) {
        isBringing = true
        Task {
            do { home = try await cloud.bringHome(session.id, opens: opens) } catch { cloud.talk(session.id) { $0.problem = error.localizedDescription } }
            isBringing = false
        }
    }

    private func runHere() {
        guard let text = cloud.unsent(session) else { return }
        let local = cloud.center.new(session.provider, in: session.folder)
        local.draft.text = text
        cloud.putAway(session.id)
        model.show(local)
    }
}

/// Where the session stands, in one look.
private struct CloudHead: View {
    let session: CloudSession
    let isWatched: Bool
    let isLooking: Bool

    var body: some View {
        let record = session.record()
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "cloud.fill").font(.system(size: 26)).foregroundStyle(.secondary).frame(width: 40, height: 34)
                SessionSign(activity: record.activity, size: 14).background(Palette.canvas, in: Circle())
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(session.title).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(Self.state(session)).foregroundStyle(SessionText.color(record.activity)).fontWeight(.medium)
                    ToolTag(provider: session.provider)
                    BranchText(session.branch)
                }.font(.callout)
                if !session.words.isEmpty, session.state != .unclear, session.state != .failed || session.nativeID != nil { Text(session.words).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                Text(Self.source(session, isWatched: isWatched)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(session.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if isLooking { ProgressView().controlSize(.small) }
        }
        .padding(16).panel(radius: 16)
        .accessibilityElement(children: .combine).accessibilityIdentifier("project-control.cloud.state")
    }

    static func state(_ session: CloudSession) -> String {
        switch session.state {
        case .starting: "Beginning in \(session.provider.maker)'s cloud"
        case .working: session.isSilent() ? "No news for hours" : "Works in \(session.provider.maker)'s cloud"
        case .paused: "It can go on"
        case .needsOwner: "It needs you"
        case .done: "Finished"
        case .failed: session.nativeID == nil ? "It did not begin" : "Stopped with an error"
        case .stopped: "Over"
        case .unclear: "Perhaps it did not begin"
        }
    }

    /// How this app knows, and when it heard something last.
    static func source(_ session: CloudSession, isWatched: Bool) -> String {
        if session.state == .starting { return "It goes on without this Mac as soon as it has begun." }
        if session.state == .unclear || session.nativeID == nil { return "Asked \(TimeText.ago(session.startedAt))." }
        let news = session.newsAt.map { "Last news \(TimeText.ago($0))." } ?? "Nothing has come back yet."
        let way = isWatched ? "Codex tells what it does as long as Project Control is open."
            : "Project Control sees what it pushes to GitHub. The rest stands \(session.provider == .claude ? "on its page" : "in Codex")."
        return news + " " + way + (session.isHome ? " Its branch is in the project on this Mac." : "")
    }
}

private struct CloudEntry: View {
    let entry: CloudTalk.Entry
    let repository: CloudRepository
    let openPage: (URL) -> Void

    var body: some View {
        switch entry.content {
        case let .asked(text):
            Text(text).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
        case let .step(step): CloudStepRow(step: step)
        case let .commit(commit):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(commit.subject).fontWeight(.medium).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(String(commit.id.prefix(7))) { if let page = URL(string: "https://github.com/\(repository.shown)/commit/\(commit.id)") { openPage(page) } }
                        .buttonStyle(.link).font(.system(size: 11, design: .monospaced)).help("Shows this commit on GitHub")
                    Text(TimeText.ago(commit.date)).font(.caption).foregroundStyle(.secondary)
                }
                if !commit.words.isEmpty { AnswerText(text: commit.words, size: 13) }
            }
        }
    }
}

private struct CloudStepRow: View {
    let step: CloudStep
    var body: some View {
        switch step.content {
        case let .said(text): AnswerText(text: text)
        case let .ran(command, code):
            row(step.isRunning ? "circle.dotted" : code ?? 0 == 0 ? "terminal" : "xmark.circle", CloudBrief.line(command, 300), isCode: true, failed: code ?? 0 != 0)
        case let .changed(files): row("doc.badge.ellipsis", files.count == 1 ? "Changed \(files[0])" : "Changed \(files.count) files")
        case let .note(text): row("info.circle", text)
        }
    }

    private func row(_ symbol: String, _ text: String, isCode: Bool = false, failed: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(failed ? Palette.failed : .secondary).frame(width: 16).accessibilityHidden(true)
            Text(text).font(isCode ? .system(size: 12, design: .monospaced) : .callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
        }
    }
}

private struct CloudFiles: View {
    let files: [CloudFile]
    let session: CloudSession
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(files.prefix(100)) { file in
                    HStack(spacing: 8) {
                        Text(file.path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let added = file.added, let removed = file.removed { ChangeCounts(added: added, removed: removed) }
                    }
                }
                if files.count > 100 { Text("and \(files.count - 100) more").foregroundStyle(.secondary) }
            }.padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Text("\(session.files) file\(session.files == 1 ? "" : "s") changed").fontWeight(.medium)
                ChangeCounts(added: session.added, removed: session.removed)
            }
        }
        .padding(14).panel(radius: 14)
    }
}

/// Where the owner writes to a session in the cloud. The text stays until it
/// has gone out.
private struct CloudReply: View {
    @Binding var text: String
    let obstacle: String?
    let isSending: Bool
    let placeholder: String
    let stop: (() -> Void)?
    let send: () -> Void
    @FocusState private var isFocused: Bool

    private var canSend: Bool { obstacle == nil && !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(obstacle ?? placeholder, text: $text, axis: .vertical).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...10).focused($isFocused)
                .onSubmit { if canSend { send() } }.padding(.vertical, 5)
                .accessibilityLabel("Write to this session").accessibilityIdentifier("project-control.cloud.reply")
            if let stop {
                Button(action: stop) {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).frame(width: 28, height: 28).background(Color.primary.opacity(0.1), in: Circle()).contentShape(Circle())
                }.buttonStyle(.plain).help("Stop").accessibilityLabel("Stop").accessibilityIdentifier("project-control.cloud.stop")
            }
            Button(action: send) {
                Group { if isSending { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(canSend ? Color.white : Color.secondary) } }
                    .frame(width: 28, height: 28).background(canSend ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.08)), in: Circle()).contentShape(Circle())
            }.buttonStyle(.plain).disabled(!canSend).help(obstacle ?? "Send (Return)").accessibilityLabel("Send").accessibilityIdentifier("project-control.cloud.send")
        }
        .padding(.leading, 16).padding(.trailing, 9).padding(.vertical, 8)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(isFocused ? 0.22 : 0.12)) }
        .onAppear { isFocused = true }
    }
}
