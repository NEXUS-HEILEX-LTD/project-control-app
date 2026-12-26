import ProjectControlCore
import SwiftUI

/// A command the owner ran and what it printed, as it would stand in a
/// terminal.
struct ShellRunView: View {
    let run: ShellRun
    /// Said only where runs of several projects stand together.
    var project: String?
    let stop: () -> Void
    let share: (Bool) -> Void
    let again: () -> Void
    let behind: () -> Void
    @State private var opened: Bool?
    @State private var isHovered = false
    @Environment(\.searched) private var searched
    private var isOpen: Bool { opened ?? false }
    private var isInCommand: Bool { searched.map { ConversationSearch.holds(run.command, $0) } ?? false }
    private static let folded = 12, shownBytes = 40_000

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            if !run.output.isEmpty { output }
        }
        .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).panel(radius: 10)
        .onHover { isHovered = $0 }
        .modifier(OpensWhenFound(opened: $opened))
        .contextMenu {
            Button("Copy the Command") { CopyButton.copy(run.command) }
            Button("Copy the Output") { CopyButton.copy(run.output) }.disabled(run.output.isEmpty)
            Divider()
            if run.status == .running {
                Button("Stop", action: stop)
                if !run.isInBackground { Button("Let It Go On Behind", action: behind) }
            } else { Button(run.hasRun ? "Run Again" : "Run", action: again) }
            if run.hasRun, run.sharing != .told || run.status == .running {
                Button(run.sharing == .next ? "Leave Out of the Next Prompt" : run.sharing == .told || run.tellings > 0 ? "Take Along Once More with the Next Prompt" : "Take Along with the Next Prompt") { share(run.sharing != .next) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Command you ran: \(ApplicationVisibleText.shown(run.command))")
        .accessibilityIdentifier("project-control.shell.run")
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                switch run.status {
                case .running: LiveRing(width: 2).frame(width: 12, height: 12).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }.accessibilityLabel("Running")
                case .stopped: Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(.secondary).accessibilityLabel("Stopped")
                case .waiting, .withdrawn: Image(systemName: "minus").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).accessibilityLabel("Did not run")
                case .ended where run.hasFailed: Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.failed).accessibilityLabel("Did not work")
                case .ended: Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }.frame(width: 14)
            if let project { Text(project).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1) }
            if run.folder != run.root, !run.folder.isEmpty {
                Text(ApplicationVisibleText.shown(SessionHandoff.relative(run.folder, to: run.root))).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head).layoutPriority(-1)
            }
            let isFound = isInCommand
            Text(AttributedString(ApplicationVisibleText.shown(isFound && !isOpen ? ConversationSearch.excerpt(run.command, searched) ?? run.command : run.command)).marking(searched))
                .font(.system(size: 12.5, weight: .medium, design: .monospaced)).foregroundStyle(run.hasRun ? .primary : .secondary).lineLimit(isOpen || isFound ? nil : 3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).modifier(FoundPlace(isHere: isFound))
            Spacer(minLength: 8)
            if run.status != .running {
                HStack(spacing: 2) {
                    if !run.output.isEmpty { CopyButton(text: run.output) }
                    Button(action: again) { Image(systemName: "arrow.clockwise").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 22, height: 18).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help(run.hasRun ? "Run it again, in the same folder" : "Run it").accessibilityLabel(run.hasRun ? "Run it again" : "Run it")
                }.opacity(isHovered ? 1 : 0).frame(height: 14)
            }
            if run.hasRun, run.sharing == .never, run.tellings == 0 {
                Button { share(true) } label: { Label("Only you see it", systemImage: "eye.slash").font(.callout).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).fixedSize().help("It does not go along with your next prompt. Click to take it along.")
            }
            state
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var state: some View {
        switch run.status {
        case .running:
            if run.isInBackground { Text("In the background").font(.callout).foregroundStyle(.secondary).fixedSize() }
            if let start = run.startedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(StepText.duration(max(0, context.date.timeIntervalSince(start)))).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Button("Stop", action: stop).controlSize(.small).help("Ends it, and what it started").accessibilityIdentifier("project-control.shell.stop")
        case .stopped: Text("Stopped").font(.callout).foregroundStyle(.secondary)
        case .waiting, .withdrawn: Text("Did not run").font(.callout).foregroundStyle(.secondary).fixedSize()
        case .ended:
            if run.hasFailed, let code = run.exitCode { Text("exit \(code)").font(.callout).monospacedDigit().foregroundStyle(Palette.failed).fixedSize() }
            else if let seconds = run.seconds, seconds >= 1 { Text(StepText.duration(seconds)).font(.callout).monospacedDigit().foregroundStyle(.tertiary).fixedSize() }
        }
    }

    @ViewBuilder private var output: some View {
        let isCut = run.output.utf8.count > Self.shownBytes
        let all = isCut ? String(run.output.suffix(Self.shownBytes)) : run.output, lines = all.split(separator: "\n", omittingEmptySubsequences: false)
        let isLong = lines.count > Self.folded + 2
        VStack(alignment: .leading, spacing: 6) {
            if isLong {
                Button(isOpen ? "Show only the end" : (isCut ? "Show more" : "Show all \(lines.count) lines")) { opened = !isOpen }.buttonStyle(.link).font(.callout)
            }
            if opened == nil, let part = ConversationSearch.excerpt(run.output, searched) { text(part) }
            else if isOpen, isLong {
                ScrollView { text((isCut ? "…\n" : "") + all) }.frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true).defaultScrollAnchor(.bottom)
            } else { text(isLong ? lines.suffix(Self.folded).joined(separator: "\n") : all) }
        }
        .modifier(FoundPlace(isHere: searched != nil && !isInCommand))
        .padding(.leading, 34).padding(.trailing, 12).padding(.top, 6)
    }

    private func text(_ text: String) -> some View {
        Text(AttributedString(ApplicationVisibleText.shown(text)).marking(searched)).font(.system(size: 11.5, design: .monospaced)).lineSpacing(2).foregroundStyle(.secondary)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// A command that begins when the one before it is done, as in a terminal.
struct WaitingRunView: View {
    let run: ShellRun
    var project: String?
    let shell: OwnerShell

    var body: some View {
        let isNext = shell.isNext(run)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                Image(systemName: "clock").font(.system(size: 10.5, weight: .medium)).frame(width: 14).accessibilityHidden(true)
                if let project { Text(project).font(.system(size: 12, weight: .medium)).lineLimit(1).layoutPriority(-1) }
                Text(ApplicationVisibleText.shown(run.command)).font(.system(size: 12.5, design: .monospaced)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(isNext ? "Waits for the one before it" : "Waits").fixedSize()
            }.foregroundStyle(.secondary)
            if isNext { Button("Run now") { shell.background(in: run.root) }.buttonStyle(.link).fixedSize().help("The one before it goes on in the background (Control-B)") }
            Button("Don't run") { shell.stop(run.id) }.buttonStyle(.link).fixedSize()
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
        .accessibilityElement(children: .contain).accessibilityLabel("Command that waits: \(ApplicationVisibleText.shown(run.command))")
        .accessibilityIdentifier("project-control.shell.waiting")
    }
}

/// What goes along with the next prompt, right where that is written.
struct RunsChip: View {
    /// Commands the tool was not told of yet.
    let runs: [ShellRun]
    let listener: String
    let share: (String, Bool) -> Void

    var body: some View {
        let count = runs.count { $0.sharing == .next }
        Menu {
            Section("\(listener) sees with this prompt") {
                ForEach(runs) { run in
                    Toggle(ApplicationVisibleText.shown(String(run.command.prefix(80))), isOn: Binding(get: { run.sharing == .next }, set: { share(run.id, $0) }))
                }
            }
            if runs.count > 1 {
                Divider()
                Button(count > 0 ? "Leave All Out" : "Take All Along") { for run in runs { share(run.id, count == 0) } }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: count > 0 ? "terminal" : "eye.slash").font(.system(size: 11, weight: .medium))
                ViewThatFits(in: .horizontal) {
                    Text(count == 0 ? "None go along" : count == 1 ? "1 command" : "\(count) commands").fixedSize()
                    Text("\(count)").fixedSize()
                }
            }.font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(ComposerMenuStyle()).menuIndicator(.hidden)
        .help(count == 0 ? "\(listener) does not hear of what you ran." : "\(listener) sees what you ran, and what it printed, together with this prompt.")
        .accessibilityLabel("\(count.of("command")) \(count == 1 ? "goes" : "go") along with this prompt").accessibilityIdentifier("project-control.composer.runs")
    }
}

/// What was run from the command line of Home or of a project, right above it.
struct ShellConsole: View {
    let shell: OwnerShell
    /// The name of the project a folder belongs to, where that is not clear.
    var name: (String) -> String?
    let again: (ShellRun) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Your shell", systemImage: "terminal").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { shell.clear() }.buttonStyle(.link).font(.callout).disabled(shell.runs.allSatisfy { !$0.isOver })
                    .help("Puts away what is over. The command clear does the same.").accessibilityIdentifier("project-control.shell.clear")
            }.padding(.horizontal, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(shell.runs) { run in
                        if run.status == .waiting { WaitingRunView(run: run, project: name(run.root), shell: shell) }
                        else {
                            ShellRunView(run: run, project: name(run.root), stop: { shell.stop(run.id) }, share: { shell.share(run.id, $0) },
                                again: { again(run) }, behind: { shell.background(in: run.root) })
                        }
                    }
                }
            }
            .defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize).frame(maxHeight: 320)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.shell.console")
    }
}

/// Says in the command line that a command is being written and where it runs.
struct ShellChip: View {
    let root: String
    let folder: String
    /// For more than one project.
    var count = 1
    let leave: () -> Void

    private var place: String {
        if count > 1 { return "in \(count) projects" }
        let inner = SessionHandoff.relative(folder, to: root), name = AgentSessionRecord.folderName(root)
        return ApplicationVisibleText.shown(inner == "." ? name : (inner.hasPrefix("/") ? SortSessionsView.shortPath(inner) : name + "/" + inner))
    }

    var body: some View {
        Button(action: leave) {
            HStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text("Shell").fontWeight(.medium)
                Text(place).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(ChipStyle()).help("Runs on this Mac in your own shell, in \(folder). Escape goes back to writing a prompt.")
        .accessibilityLabel("Shell command in \(place). Go back to writing a prompt").accessibilityIdentifier("project-control.composer.shell")
    }
}
