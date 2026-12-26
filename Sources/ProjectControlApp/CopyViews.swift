import AppKit
import ProjectControlCore
import SwiftUI

/// The sign of a session that works on a branch of its own on this Mac.
struct BranchMark: View {
    var body: some View {
        Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            .help("It works on a branch of its own, in a folder of its own.").accessibilityLabel("On its own branch")
    }
}

/// The work on a branch in a few words.
enum CopyText {
    static func summary(_ work: CopyWork) -> String {
        let parts = [work.count == 0 ? nil : work.count.of("commit"), work.files.isEmpty ? nil : work.files.count.of("file")].compactMap { $0 }
        return parts.isEmpty ? "Nothing yet" : parts.joined(separator: ", ")
    }
    static func branch(_ name: String?) -> String { name.map { "“\(ApplicationVisibleText.shown($0))”" } ?? "the project" }
}

/// On the page of a session that works on a branch of its own: how much is
/// there, and what the owner can do with it.
struct WorkBar: View {
    let copy: WorkCopy
    let session: LiveSession
    let model: PortfolioModel
    @State private var isThrowingAway = false
    private var copies: CopyCenter { model.copies }

    var body: some View {
        let sight = copies.sight(copy.id), isBusy = session.isWorking || session.hasRequest
        VStack(spacing: 10) {
            if let problem = sight.problem { self.problem(problem) }
            if let done = sight.done {
                Notice(text: done, kind: .done) { Button("OK") { copies.sight(copy.id) { $0.done = nil } } }.accessibilityIdentifier("project-control.copy.done")
            }
            if let doing = sight.doing {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text(doing).foregroundStyle(.secondary); Spacer(minLength: 0) }.padding(14).panel(radius: 16)
            } else if let work = sight.work {
                if isBusy {
                    quiet(work)
                    if let request = copy.request, request.state == .open {
                        PullRow(owner: .copy(copy.id), request: request, pulls: model.pulls, isBusy: true).padding(.horizontal, 14).padding(.vertical, 10).panel(radius: 16)
                    }
                }
                else {
                    VStack(spacing: 12) {
                        row(work)
                        if let request = copy.request { Divider(); pull(request, work) }
                    }.padding(14).panel(radius: 16)
                }
            } else if let failure = sight.failure {
                Notice(text: "The work on this branch could not be read. \(failure)") { Button("Try again") { look() } }
            }
        }
        .task(id: isBusy) {
            while !Task.isCancelled { await copies.look(copy.id); try? await Task.sleep(for: .seconds(isBusy ? 12 : 60)) }
        }
        .confirmationDialog("Throw this work away?", isPresented: $isThrowingAway) {
            Button("Throw it away", role: .destructive) { Task { await copies.putAway(copy.id, .throwsAway) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(Self.farewell(sight.work)) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.copy.work")
    }

    static func farewell(_ work: CopyWork?) -> String {
        let what = work.map { $0.hasWork ? "\(CopyText.summary($0)) that nothing else has" : "Nothing was changed there" } ?? "What was done there"
        return what + ". The branch and its folder are deleted, with everything in it. The conversation stays in the list."
    }

    /// While it works there is nothing to decide, only to see.
    private func quiet(_ work: CopyWork) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(work.hasWork ? "\(CopyText.summary(work)) so far on its own branch" : "Works on its own branch, in a folder of its own").foregroundStyle(.secondary).lineLimit(1)
            if work.hasWork { ChangeCounts(added: work.added, removed: work.removed) }
            Spacer(minLength: 0)
        }.font(.callout).padding(.horizontal, 10).accessibilityElement(children: .combine)
    }

    private func pull(_ request: PullRequest, _ work: CopyWork) -> some View {
        PullRow(owner: .copy(copy.id), request: request, pulls: model.pulls, isBusy: false, uncommitted: work.uncommitted)
    }

    /// A new one can follow where the last one is over and something came since.
    private func canAsk(_ work: CopyWork) -> Bool {
        work.hasWork && work.repository != nil && copy.request.map { $0.state != .open && ($0.tip != work.tip || work.uncommitted > 0) } ?? true
    }

    private func row(_ work: CopyWork) -> some View {
        let isTaken = copies.isTaken(copy, work) || copies.isMerged(copy, work)
        return ActionRow {
            HStack(spacing: 10) {
                Image(systemName: isTaken ? "checkmark.circle.fill" : "arrow.triangle.branch").foregroundStyle(isTaken ? AnyShapeStyle(Palette.done) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(title(work)).fontWeight(.medium)
                        if work.hasWork, !work.isHome { ChangeCounts(added: work.added, removed: work.removed) }
                    }
                    HStack(spacing: 8) {
                        BranchText(work.branch ?? "no branch")
                        if work.uncommitted > 0 { Text("\(work.uncommitted.of("file")) not committed").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Gap()
            more(work)
            if isTaken {
                Button("Put its folder away") { Task { await copies.putAway(copy.id, .tidies) } }
                    .help("Its work is in the project. The conversation stays, and gets its folder again when you go on with it. Files that Git ignores go with the folder.").accessibilityIdentifier("project-control.copy.put-away")
            } else if work.hasWork {
                if canAsk(work) {
                    Button("Pull request…") { model.pulls.ask(.copy(copy.id)) }.help("Shows what goes to GitHub, and sends it when you say so.").accessibilityIdentifier("project-control.copy.pull-request")
                }
                // One way is enough: with a pull request it goes in on GitHub.
                if copy.request?.state != .open {
                    Button("\(takeIn(work))…") { copies.askToTakeIn(copy.id) }
                        .buttonStyle(.borderedProminent).disabled(work.target == nil)
                        .help(work.target == nil ? "No branch is open in the project's folder. Open one there first." : "Shows what goes into the project, and does it when you say so. Nothing is pushed.")
                        .accessibilityIdentifier("project-control.copy.take-in")
                }
            }
        }
    }

    private func takeIn(_ work: CopyWork) -> String { "Take into \(work.target.map { ApplicationVisibleText.shown(String($0.prefix(40))) } ?? "the project")" }

    private func title(_ work: CopyWork) -> String {
        copies.isTaken(copy, work) ? "All of its work is in \(CopyText.branch(work.home ?? work.target))" : copies.isMerged(copy, work) ? "All of its work is in \(CopyText.branch(copy.request?.base)) on GitHub"
            : work.hasWork ? CopyText.summary(work) : "On its own branch, with nothing changed yet"
    }

    private func more(_ work: CopyWork) -> some View {
        Menu {
            Button("Look again") { look() }
            Button("Show its folder in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: copy.folder) }
            Button("Copy the branch's name") { CopyButton.copy(work.branch ?? copy.branch) }
            if work.hasWork, work.target != nil, copy.request?.state == .open { Button("\(takeIn(work)) on this Mac…") { copies.askToTakeIn(copy.id) } }
            if work.hasWork, work.repository != nil, copy.request?.state != .open { Button("Look for its pull request on GitHub") { Task { await model.pulls.search(.copy(copy.id)) } } }
            Divider()
            if !work.isHome || !work.hasWork {
                Button("Keep the branch, remove the folder") { Task { await copies.putAway(copy.id, .keepsBranch) } }
                    .help("What is not committed yet becomes a commit first. Files that Git ignores go with the folder.")
            }
            if work.hasWork, !work.isHome { Button("Throw the work away…", role: .destructive) { isThrowingAway = true } }
            else if !work.hasWork { Button("Remove the branch and the folder") { Task { await copies.putAway(copy.id, .tidies) } } }
        } label: { Image(systemName: "ellipsis").frame(width: 18) }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("What else you can do with this branch").accessibilityLabel("More about this branch").accessibilityIdentifier("project-control.copy.more")
    }

    @ViewBuilder private func problem(_ problem: CopyProblem) -> some View {
        switch problem {
        case let .conflicts(_, target):
            AskFrame(title: "Both changed the same places", detail: problem.localizedDescription, symbol: "arrow.triangle.merge") {
                Text("Project Control can bring \(CopyText.branch(target)) into its branch, and its session solves there what does not fit. Then you take the work in once more.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Not now") { dismiss() }
                Gap()
                Button("Let it solve them") { Task { await copies.solve(with: target, session) } }.buttonStyle(.borderedProminent).disabled(session.isBusy).accessibilityIdentifier("project-control.copy.solve")
            }.accessibilityElement(children: .contain).accessibilityIdentifier("project-control.copy.conflicts")
        case .needsAuthor: Notice(text: problem.localizedDescription) { Button("Say who…") { dismiss(); copies.askToTakeIn(copy.id) } }
        case .refused: Notice(text: problem.localizedDescription) { Button("Dismiss") { dismiss() } }.accessibilityIdentifier("project-control.copy.problem")
        }
    }

    private func dismiss() { copies.sight(copy.id) { $0.problem = nil } }
    private func look() { Task { await copies.look(copy.id) } }
}

/// In place of the place to write, where the folder of a session is gone.
struct GoneBar: View {
    let copy: WorkCopy
    let copies: CopyCenter

    var body: some View {
        let sight = copies.sight(copy.id)
        VStack(spacing: 10) {
            if let problem = sight.problem { Notice(problem.localizedDescription) }
            ActionRow {
                VStack(alignment: .leading, spacing: 1) {
                    Text(copy.homeAt == nil ? "The folder of this session was put away" : "Its work is in \(CopyText.branch(copy.homeBranch)), and its folder was put away").fontWeight(.medium)
                    Text("To go on, it gets its folder and its branch again.").font(.callout).foregroundStyle(.secondary)
                }
                Gap()
                if let doing = sight.doing { ProgressView().controlSize(.small); Text(doing).foregroundStyle(.secondary) }
                else { Button("Go on with it") { Task { await copies.restore(copy.id) } }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.copy.restore") }
            }.padding(14).panel(radius: 16)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("project-control.copy.gone")
    }
}

/// The window of the branches over any page.
struct CopyWindow: ViewModifier {
    @Bindable var copies: CopyCenter
    func body(content: Content) -> some View { content.sheet(item: $copies.takingIn) { TakeInSheet(request: $0, copies: copies) } }
}

/// Says what goes into the project, and how, before it does.
struct TakeInSheet: View {
    let request: CopyCenter.TakeIn
    let copies: CopyCenter
    @State private var asOne = false
    @State private var message: String
    @State private var name = ""
    @State private var email = ""

    init(request: CopyCenter.TakeIn, copies: CopyCenter) { self.request = request; self.copies = copies; _message = State(initialValue: request.title) }

    private var work: CopyWork { request.work }
    /// One commit is one commit, however it goes in.
    private var hasChoice: Bool { work.count + (work.uncommitted > 0 ? 1 : 0) > 1 }
    private var needsMessage: Bool { asOne || work.uncommitted > 0 }
    private var author: GitAuthor { GitAuthor(name: name, email: email) }
    private var doing: String? { copies.sight(request.copy.id).doing }
    private var canGo: Bool { work.target != nil && (!needsMessage || !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && (!request.needsAuthor || author.isUsable) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Take this work into \(CopyText.branch(work.target))?").font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Text(CopyText.summary(work)).foregroundStyle(.secondary)
                    ChangeCounts(added: work.added, removed: work.removed)
                    BranchText(work.branch ?? request.copy.branch)
                }
            }
            if !work.commits.isEmpty { commits }
            if hasChoice {
                Picker("How", selection: $asOne) { Text("With its commits").tag(false); Text("As one commit").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityLabel("How it goes in").accessibilityIdentifier("project-control.copy.as-one")
            }
            if needsMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(asOne ? "What the commit says" : "\(work.uncommitted.of("changed file")) \(work.uncommitted == 1 ? "is" : "are") not committed yet. The commit says").font(.callout).foregroundStyle(.secondary)
                    TextField("What was done", text: $message, axis: .vertical).lineLimit(1...5).textFieldStyle(.roundedBorder).accessibilityIdentifier("project-control.copy.message")
                }
            }
            if request.needsAuthor { AuthorFields(name: $name, email: $email) }
            VStack(alignment: .leading, spacing: 6) {
                if work.behind > 0 { SheetNote(text: "\(CopyText.branch(work.target)) has \(work.behind.of("commit")) more since it began. Git puts both together, and changes nothing where they do not fit.") }
                if copies.isAtWork(in: request.copy.origin) { SheetNote(text: "A session works in the project's folder now. It will see these files change.", isWarning: true) }
                SheetNote(text: "It goes into the project's folder on this Mac. Nothing is pushed.")
            }
            HStack {
                UnderWay(words: doing)
                Spacer()
                Button("Cancel") { copies.takingIn = nil }.keyboardShortcut(.cancelAction)
                Button("Take it in") { go() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canGo || doing != nil).accessibilityIdentifier("project-control.copy.take-in-now")
            }
        }
        .padding(24).frame(width: 520).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.copy.sheet")
    }

    private var commits: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(work.commits.prefix(6)) { commit in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(commit.id.prefix(7))).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    Text(ApplicationVisibleText.shown(commit.subject)).lineLimit(1)
                }
            }
            if work.count > 6 { Text("and \(work.count - 6) more").foregroundStyle(.secondary) }
        }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func go() {
        let copy = request.copy.id, words = message, isOne = asOne && hasChoice, target = work.target
        if request.needsAuthor { copies.sign(as: author) }
        copies.takingIn = nil
        Task { await copies.takeIn(copy, words, into: target, asOne: isOne) }
    }
}
