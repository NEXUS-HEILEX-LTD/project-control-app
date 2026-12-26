import AppKit
import ProjectControlCore
import SwiftUI

extension PullText {
    static func color(_ standing: PullRequest.Standing) -> AnyShapeStyle {
        switch standing {
        case .running, .landing: AnyShapeStyle(Palette.live)
        case .failed: AnyShapeStyle(Palette.failed)
        case .changesRequested, .conflicts: AnyShapeStyle(Palette.needsYou)
        case .ready, .merged: AnyShapeStyle(Palette.done)
        case .waits, .draft, .closed: AnyShapeStyle(.secondary)
        }
    }
}

/// The pull request of a session in the lists: its number, and how it stands.
struct PullMark: View {
    let request: PullRequest
    let words: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: PullText.symbol(request.standing)).foregroundStyle(PullText.color(request.standing))
            Text("#\(String(request.number))").foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium)).help("Pull request #\(String(request.number)): \(words)")
        .accessibilityElement(children: .ignore).accessibilityLabel("Pull request \(request.number). \(words)")
    }
}

/// How the pull request of a session stands, and what the owner can do next.
/// The one thing that helps most is a button, and all else is in the menu.
struct PullRow: View {
    let owner: PullOwner
    let request: PullRequest
    let pulls: PullCenter
    /// Its session works, so there is only something to see.
    let isBusy: Bool
    /// Changes on this Mac that are in no commit yet.
    var uncommitted = 0

    private var sight: PullSight { pulls.sight(owner) }
    private var unpushed: Int { request.state == .open ? sight.unpushed ?? 0 : 0 }

    var body: some View {
        VStack(spacing: 10) {
            if let problem = sight.problem {
                Notice(text: problem) { Button("Dismiss") { pulls.sight(owner) { $0.problem = nil } } }.accessibilityIdentifier("project-control.pull.problem")
            }
            if let done = sight.done { Notice(text: done, kind: .done) { Button("OK") { pulls.sight(owner) { $0.done = nil } } }.accessibilityIdentifier("project-control.pull.done") }
            if let failure = sight.failure { Notice(text: "GitHub could not be read, so this may be old. \(failure)") { Button("Try again") { look() } } }
            ActionRow {
                HStack(spacing: 10) {
                    sign
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text("#\(String(request.number))").foregroundStyle(.secondary).monospacedDigit()
                            Text(ApplicationVisibleText.shown(request.title)).fontWeight(.medium).lineLimit(1)
                        }
                        Text(words).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                Gap()
                if let doing = sight.doing { ProgressView().controlSize(.small); Text(doing).font(.callout).foregroundStyle(.secondary) }
                else {
                    remarks
                    menu
                    if !isBusy { next }
                }
            }
        }
        // Whoever looks at it sees how it stands now.
        .task(id: request.state) {
            while !Task.isCancelled {
                if NSApp?.isActive == true { await pulls.look(owner) }
                guard request.state == .open else { return }
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.pull")
    }

    @ViewBuilder private var sign: some View {
        if request.standing == .running { LiveRing(width: 2).frame(width: 16, height: 16) }
        else { Image(systemName: PullText.symbol(request.standing)).foregroundStyle(PullText.color(request.standing)).frame(width: 16).accessibilityHidden(true) }
    }

    private var words: String {
        let open = unpushed > 0 && !isBusy ? "\(unpushed.of("new commit")) \(unpushed == 1 ? "is" : "are") only on this Mac" : uncommitted > 0 && !isBusy && request.state == .open ? "\(uncommitted.of("changed file")) \(uncommitted == 1 ? "is" : "are") only on this Mac" : nil
        let rest = pulls.rest(owner)
        return (open ?? PullText.words(request, rest)) + (request.repairs && request.state == .open && rest == nil ? ". It repairs itself" : "")
    }

    @ViewBuilder private var remarks: some View {
        let count = request.remarks + request.foreignRemarks
        if count > 0 {
            Button { pulls.reading = owner } label: { Label(count.of("remark"), systemImage: "text.bubble") }.help("Shows what others wrote about it").accessibilityIdentifier("project-control.pull.remarks")
        }
    }

    /// What helps most now.
    @ViewBuilder private var next: some View {
        if request.state == .open, unpushed > 0 || uncommitted > 0, case let .copy(id) = owner {
            Button("Send \(unpushed > 0 || uncommitted != 1 ? "them" : "it") to GitHub") { Task { await pulls.push(id) } }.buttonStyle(.borderedProminent)
                .help("What is in no commit yet becomes one first.").accessibilityIdentifier("project-control.pull.push")
        } else {
            switch request.standing {
            case .failed: repair("Let it repair this")
            case .changesRequested: if request.remarks > 0 { repair("Let it work on this") }
            case .conflicts: repair("Let it solve this")
            case .ready: Button("Merge…") { pulls.askToMerge(owner) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.pull.merge")
            case .waits, .running: if request.way != .notYet { Button("Merge when ready…") { pulls.askToMerge(owner) }.accessibilityIdentifier("project-control.pull.merge") }
            case .landing: Button("Do not merge it yet") { Task { await pulls.stopLanding(owner) } }.accessibilityIdentifier("project-control.pull.stop-landing")
            case .draft: Button("It is ready") { Task { await pulls.markReady(owner) } }.help("Reviewers are asked from now on, as the repository wants it.").accessibilityIdentifier("project-control.pull.ready")
            case .merged: Button("Update “\(ApplicationVisibleText.shown(String(request.base.prefix(30))))” here") { Task { await pulls.catchUp(owner) } }
                .help("Fetches it from GitHub into the project on this Mac. Nothing that is only here gets lost.").accessibilityIdentifier("project-control.pull.catch-up")
            case .closed: EmptyView()
            }
        }
    }

    private func repair(_ title: String) -> some View {
        Button(title) { Task { await pulls.repair(owner) } }.buttonStyle(.borderedProminent).disabled(sight.news == nil)
            .help("Its session gets what failed and what reviewers wrote.").accessibilityIdentifier("project-control.pull.repair")
    }

    private var menu: some View {
        Menu {
            Button("Show it on GitHub") { pulls.showPage(owner) }
            Button("Look again") { look() }
            Button("Copy its address") { CopyButton.copy(request.page.absoluteString) }
            if request.state == .open {
                Divider()
                Toggle("Repair it by itself", isOn: Binding { request.repairs } set: { pulls.setRepairs(owner, $0) })
                if request.standing != .landing { Button("Merge…") { pulls.askToMerge(owner) } }
            }
        } label: { Image(systemName: "ellipsis").frame(width: 18) }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("What else you can do with this pull request").accessibilityLabel("More about this pull request").accessibilityIdentifier("project-control.pull.more")
    }

    private func look() { Task { await pulls.look(owner) } }
}

/// The three windows of pull requests over any page.
struct PullWindows: ViewModifier {
    @Bindable var pulls: PullCenter
    let copies: CopyCenter
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .sheet(item: $pulls.asking) { PullSheet(ask: $0, pulls: pulls, copies: copies) }
            .sheet(item: $pulls.merging) { MergeSheet(merge: $0, pulls: pulls) }
            .sheet(isPresented: Binding { pulls.reading != nil } set: { if !$0 { pulls.reading = nil } }) { if let owner = pulls.reading { RemarksSheet(owner: owner, pulls: pulls) } }
            .onChange(of: scenePhase) { if scenePhase == .active { pulls.cameBack() } }
    }
}

/// A line that says what a click does, before it does it.
struct SheetNote: View {
    let text: String
    var isWarning = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(isWarning ? AnyShapeStyle(Palette.needsYou) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.font(.callout)
    }
}

/// What is being done right now, in a window whose button waits for it.
struct UnderWay: View {
    let words: String?
    var body: some View {
        if let words { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(words).foregroundStyle(.secondary).lineLimit(1) }.accessibilityElement(children: .combine) }
    }
}

/// Who a commit is by, where Git does not know it.
struct AuthorFields: View {
    @Binding var name: String
    @Binding var email: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Git does not know yet who you are. Every commit names who made it, and everyone who can read the repository sees it.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Your name", text: $name).accessibilityIdentifier("project-control.copy.author-name")
                TextField("Your e-mail", text: $email).accessibilityIdentifier("project-control.copy.author-email")
            }.textFieldStyle(.roundedBorder)
        }
    }
}

/// Says what goes to GitHub, and what is written there, before it does.
struct PullSheet: View {
    let ask: PullCenter.Ask
    let pulls: PullCenter
    let copies: CopyCenter
    @State private var form: PullCenter.Form
    @State private var name = ""
    @State private var email = ""
    @State private var isAsking = false

    init(ask: PullCenter.Ask, pulls: PullCenter, copies: CopyCenter) {
        self.ask = ask; self.pulls = pulls; self.copies = copies
        _form = State(initialValue: ask.written ?? PullCenter.Form(title: ask.title, text: ask.text, base: ask.targets.first ?? "main", repairs: copies.state.repairs))
    }

    /// The window stays while the owner signs in to GitHub's program.
    private var way: PullCenter.Ask.Way { pulls.asking?.way ?? ask.way }
    private var author: GitAuthor { GitAuthor(name: name, email: email) }
    private var canGo: Bool { !form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!ask.needsAuthor || author.isUsable) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Open a pull request for this work?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    if let work = ask.work { Text(CopyText.summary(work)).foregroundStyle(.secondary); ChangeCounts(added: work.added, removed: work.removed) }
                    BranchText(ask.branch)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary).accessibilityLabel("into")
                    Picker("Into", selection: $form.base) { ForEach(ask.targets.prefix(300), id: \.self) { Text(ApplicationVisibleText.shown($0)).tag($0) } }.labelsHidden().fixedSize()
                        .help("The branch it goes into").accessibilityIdentifier("project-control.pull.base")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                TextField("What was done", text: $form.title).textFieldStyle(.roundedBorder).accessibilityLabel("Title").accessibilityIdentifier("project-control.pull.title")
                TextEditor(text: $form.text).font(.body).frame(height: 130).scrollContentBackground(.hidden).padding(6)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line) }
                    .accessibilityLabel("What it does, and why").accessibilityIdentifier("project-control.pull.text")
            }
            if way == .tool {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("It is a draft", isOn: $form.isDraft).accessibilityIdentifier("project-control.pull.draft")
                    Toggle(isOn: $form.repairs) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Repair it by itself")
                            Text("Where a check fails or somebody who works on the repository writes about it, its session goes to work, and its commits go to GitHub. After \(PullRequest.maximumRounds) times in a row it waits for you.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.accessibilityIdentifier("project-control.pull.repairs")
                }
            } else { missing }
            if ask.needsAuthor { AuthorFields(name: $name, email: $email) }
            VStack(alignment: .leading, spacing: 6) {
                if let work = ask.work, work.uncommitted > 0 { SheetNote(text: "\(work.uncommitted.of("changed file")) \(work.uncommitted == 1 ? "is in no commit yet. It becomes" : "are in no commit yet. They become") one, with the title above.") }
                if ask.others > 0 {
                    SheetNote(text: "The project has \(ask.others.of("commit")) that GitHub does not have yet. \(ask.others == 1 ? "It goes" : "They go") along, because this work began after \(ask.others == 1 ? "it" : "them").", isWarning: true)
                }
                SheetNote(text: ask.work == nil ? "Everyone who can read \(ask.repository.shown) sees it." : "Its branch goes to GitHub with your Git. Everyone who can read \(ask.repository.shown) sees it.")
            }
            HStack {
                UnderWay(words: pulls.doing(ask.owner))
                Spacer()
                Button("Cancel") { pulls.asking = nil }.keyboardShortcut(.cancelAction)
                Button(way == .tool ? "Open it" : "Go on on GitHub's page") { go() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!canGo || pulls.doing(ask.owner) != nil).accessibilityIdentifier("project-control.pull.open-now")
            }
        }
        .padding(24).frame(width: 560).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.pull.sheet")
    }

    /// What is missing for doing it from here, and what the owner can do then.
    private var missing: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(Palette.live).accessibilityHidden(true)
            Text(way == .signIn ? "GitHub's program “gh” does not know you yet. Sign in to it, and Project Control shows checks and reviews here, and lets the session repair what fails."
                : "GitHub's program “gh” is not on this Mac. The pull request is finished on GitHub's page. With “gh”, checks and reviews would show here as well.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if way == .signIn {
                Button("Sign in…") { Task { _ = await pulls.signIn(for: ask.owner) } }.help("Opens Terminal, where GitHub's program asks who you are.")
                Button { isAsking = true; Task { await pulls.lookForTool(); isAsking = false } } label: { if isAsking { ProgressView().controlSize(.small) } else { Text("Done") } }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).background(Palette.live.opacity(0.1), in: RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.pull.missing")
    }

    private func go() {
        if ask.needsAuthor { copies.sign(as: author) }
        var ask = ask; ask.way = way
        Task { await pulls.open(ask, form) }
    }
}

/// Says what is merged into which branch, before it is.
struct MergeSheet: View {
    let merge: PullCenter.Merge
    let pulls: PullCenter
    @State private var method: GitHubTool.Method

    init(merge: PullCenter.Merge, pulls: PullCenter) { self.merge = merge; self.pulls = pulls; _method = State(initialValue: merge.methods.first ?? .merge) }

    private var request: PullRequest { merge.request }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Merge #\(String(request.number)) into “\(ApplicationVisibleText.shown(request.base))”?").font(.title2.weight(.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                Text(ApplicationVisibleText.shown(request.title)).foregroundStyle(.secondary).lineLimit(2)
            }
            if merge.methods.count > 1 {
                Picker("How", selection: $method) { ForEach(merge.methods) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("How it is merged").accessibilityIdentifier("project-control.pull.method")
            } else { Text(method.title).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 6) {
                if merge.unpushed > 0 { SheetNote(text: "\(merge.unpushed.of("commit")) \(merge.unpushed == 1 ? "is" : "are") only on this Mac, and \(merge.unpushed == 1 ? "does" : "do") not go in.", isWarning: true) }
                if request.way != .now { SheetNote(text: PullText.words(request) + ".", isWarning: request.way == .anyway || request.merging == .conflicts) }
                if let what { SheetNote(text: what) }
            }
            HStack {
                UnderWay(words: pulls.doing(merge.owner))
                Spacer()
                Button("Cancel") { pulls.merging = nil }.keyboardShortcut(.cancelAction)
                Button(button) { Task { await pulls.merge(merge, method) } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(request.way == .notYet || pulls.doing(merge.owner) != nil).accessibilityIdentifier("project-control.pull.merge-now")
            }
        }
        .padding(24).frame(width: 520).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.pull.merge-sheet")
    }

    private var button: String {
        switch request.way {
        case .now, .notYet: "Merge it"
        case .byRules: "Merge it when it is ready"
        case .afterChecks: "Merge it when they have passed"
        case .anyway: "Merge it anyway"
        }
    }

    /// What the click does.
    private var what: String? {
        let tip = request.tip.map { "up to the commit \($0.prefix(7))" } ?? "as it is"
        return switch request.way {
        case .now: "GitHub merges it \(tip), and refuses where somebody has added another one since."
        case .byRules: "GitHub merges it by itself as soon as the rules of the repository allow it. What is added until then goes in as well" + (request.repairs ? ", also what its session repairs by itself." : ".")
        case .afterChecks: "No rule of this repository waits for them, so Project Control does, for up to a day, while it is open and the Mac is awake. Then it is merged \(tip). Where a check fails or a new commit comes, it waits for you again."
        case .anyway: "No rule of this repository minds that, so GitHub merges it at once, \(tip)."
        case .notYet: nil
        }
    }
}

/// What others wrote about a pull request. The words of people who do not work
/// on the repository go to its session only one by one, by the owner's click.
struct RemarksSheet: View {
    let owner: PullOwner
    let pulls: PullCenter

    var body: some View {
        let news = pulls.sight(owner).news, unread = news?.unread ?? [], colleagues = unread.filter(\.isByColleague), doing = pulls.doing(owner), isAtWork = pulls.isAtWork(owner) || doing != nil
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What others wrote").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let request = news?.request { Text("#\(String(request.number)) \(ApplicationVisibleText.shown(request.title))").foregroundStyle(.secondary).lineLimit(1) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(unread) { remark in row(remark, isAtWork) }
                    if unread.isEmpty { Text("Nothing new.").foregroundStyle(.secondary).padding(.vertical, 20).frame(maxWidth: .infinity) }
                }
            }.frame(minHeight: 120, maxHeight: 420)
            HStack {
                Button("I have read them") { pulls.read(owner, unread); pulls.reading = nil }.disabled(unread.isEmpty).help("They are not shown again, and no session gets them.").accessibilityIdentifier("project-control.pull.read")
                UnderWay(words: doing)
                Spacer()
                Button("Close") { pulls.reading = nil }.keyboardShortcut(.cancelAction)
                if !colleagues.isEmpty {
                    Button("Let its session work on \(colleagues.count == 1 ? "it" : "them")") { pulls.reading = nil; Task { await pulls.repair(owner) } }.buttonStyle(.borderedProminent).disabled(isAtWork)
                        .help(isAtWork ? "Its session works or waits for you now." : "Its session gets the words of people who work on this repository, and what failed.").accessibilityIdentifier("project-control.pull.work-on")
                }
            }
        }
        .padding(24).frame(width: 600).accessibilityElement(children: .contain).accessibilityIdentifier("project-control.pull.remarks-sheet")
    }

    private func row(_ remark: PullRemark, _ isAtWork: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(ApplicationVisibleText.shown(remark.author)).fontWeight(.medium).lineLimit(1)
                if !remark.isByColleague {
                    Text("Does not work on this repository").font(.caption).padding(.horizontal, 7).padding(.vertical, 2).background(Palette.needsYou.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 8)
                if let date = remark.date { Text(TimeText.ago(date)).font(.caption).foregroundStyle(.secondary) }
                Button("On GitHub") { pulls.showPage(owner, remark) }.buttonStyle(.link).font(.callout)
            }
            if let file = remark.file { Text(ApplicationVisibleText.shown(file) + (remark.line.map { ", line \($0)" } ?? "")).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            // As it was written: nothing in it is drawn, opened or followed.
            // It is also exactly what a session gets.
            Text(PullBrief.words(of: remark)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !remark.isByColleague {
                Button("Give it to its session") { pulls.reading = nil; Task { await pulls.repair(owner, foreign: remark) } }.controlSize(.small).disabled(isAtWork)
                    .help("Read it first: anybody can write here, also to mislead a session.").accessibilityIdentifier("project-control.pull.give")
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).panel(radius: 10)
    }
}
