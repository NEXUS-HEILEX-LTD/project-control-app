import AppKit
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// A command that the app itself carries out, typed like one of the tools' own.
@MainActor
struct AppCommand {
    enum Outcome: Equatable {
        case done
        /// Done, with a word about it.
        case told(String)
        /// Nothing was done. What was typed stays, and this is why.
        case refused(String)
        /// It goes on as a prompt with these words.
        case prompt(String)
        /// Several things can follow it, and none was named beyond doubt.
        case asks
        /// The tool may know what to do with it.
        case toolDecides
    }

    let name: String
    /// Other names the tools have for it. They never stand in the way of a
    /// command of the tool itself.
    var aliases: [String] = []
    let detail: String
    /// What may follow the name.
    var argument = ""
    /// Where the tool has a command of this name, or the project brings one
    /// along, that one counts. Only what this page alone can do does not yield.
    var yields = true
    /// What can be chosen after the name.
    var choices: (() -> [QuickSwitcher.Item])?
    let run: (String) -> Outcome

    /// What follows the name says which of the choices is meant. Words behind a
    /// command that takes none are never dropped.
    func perform(_ argument: String) -> Outcome {
        if let choices = choices?() {
            if let item = QuickSwitcher.meant(argument, in: choices) { item.open(); return .done }
            if !QuickSwitcher.matches(argument, in: choices).isEmpty { return .asks }
        } else if !argument.isEmpty, self.argument.isEmpty { return .refused("/\(name) takes nothing after it.") }
        return run(argument)
    }

    struct Typed {
        let command: AppCommand
        let argument: String
        /// Where the argument stands, once there is a space for it.
        let range: NSRange?
    }

    /// The command at the start of a text, and what stands after it. `taken`
    /// are names the tool itself listens to.
    static func typed(_ text: String, in all: [AppCommand], taken: Set<String>) -> Typed? {
        let blanks = text.prefix(while: \.isWhitespace), word = text.dropFirst(blanks.count).prefix { !$0.isWhitespace }, name = word.dropFirst().lowercased()
        guard word.first == "/" else { return nil }
        guard let command = all.first(where: { $0.name == name }) ?? (taken.contains(name) ? nil : all.first { $0.aliases.contains(name) }) else { return nil }
        let start = blanks.utf16.count + word.utf16.count + 1, length = text.utf16.count
        return Typed(command: command, argument: text.dropFirst(blanks.count + word.count).trimmingCharacters(in: .whitespacesAndNewlines),
            range: length < start ? nil : NSRange(location: start, length: length - start))
    }

    /// `words` are further ones it is found by.
    static func item(_ id: String, _ title: String, _ detail: String = "", _ mark: QuickSwitcher.Item.Mark = .none, words: String = "", isOn: Bool = false,
                     _ open: @escaping @MainActor () -> Void) -> QuickSwitcher.Item {
        QuickSwitcher.Item(id: id, title: title, detail: detail, mark: mark, text: title + " " + words, isOn: isOn, open: open)
    }
}

// MARK: How the tool works

extension AppCommand {
    /// What the row below the text chooses, for the keyboard.
    static func settings(_ context: ComposerContext) -> [AppCommand] {
        func change(_ edit: @escaping (inout SessionSettings) -> Void) -> @MainActor () -> Void { { var next = context.settings; edit(&next); context.change(next) } }
        let levels = PermissionLevel.allCases.filter { $0 != .full || context.allowsFullAccess || context.settings.level == .full }
        var commands = context.isManager ? [] : [
            AppCommand(name: "permissions", aliases: ["approvals"], detail: "How freely it works", argument: "[level]", yields: false,
                choices: { levels.map { level in item(level.rawValue, level.title, level.explanation(context.provider), .symbol(LevelMenu.symbol(level)), words: level.rawValue, isOn: level == context.settings.level, change { $0.level = level }) } },
                run: { .refused($0.isEmpty ? "Choose one from the list." : "The levels are " + levels.map(\.title).joined(separator: ", ") + ".") }),
            AppCommand(name: "plan", detail: "Looks and plans first, and changes nothing yet", argument: "[prompt]", yields: false) { prompt in
                change { $0.level = .plan }()
                return prompt.isEmpty ? .done : .prompt(prompt)
            }
        ]
        guard context.showsModel else { return commands }
        let models = context.models.filter { $0.id != "default" }, efforts = context.chosenModel?.efforts ?? []
        commands.append(AppCommand(name: "model", detail: "Which model it uses", argument: "[name]", yields: false, choices: {
            [item("default", "Default", "What \(context.provider.displayName) uses by itself", isOn: context.settings.model == nil, change { $0.model = nil; $0.effort = nil })]
                + models.map { model in item(model.id, model.name, model.detail, words: model.id, isOn: context.settings.model == model.id, change { $0.choose(model) }) }
        }, run: { _ in
            guard !models.isEmpty else { return .refused("\(context.provider.displayName) has not said which models it has yet.") }
            return context.provider == .codex ? .refused("Codex offers no such model.") : .toolDecides
        }))
        commands.append(AppCommand(name: "effort", detail: "How long it thinks", argument: "[level]", yields: false, choices: {
            efforts.isEmpty ? [] : [item("default", "Default", "What the model does by itself", isOn: context.settings.effort == nil, change { $0.effort = nil })]
                + efforts.map { effort in item(effort, SessionModelChoice.effortTitle(effort), words: effort, isOn: context.settings.effort == effort, change { $0.effort = effort }) }
        }, run: { _ in context.provider == .codex ? .refused("This model has no such choice.") : .toolDecides }))
        return commands
    }
}

// MARK: Where the owner is

extension AppCommand {
    /// Commands for a project, or a folder outside every project. `place` is
    /// nil on Home, where the project is only the one that is chosen.
    static func place(_ place: SidebarItem?, _ model: PortfolioModel, folder: String?, project: ProjectID?, tool: AgentProvider, open session: LiveSession? = nil) -> [AppCommand] {
        let workspace = model.workspace, name = project.map(model.projectName)
        var commands = [
            AppCommand(name: "resume", aliases: ["continue", "sessions"], detail: "Opens an earlier session" + (place == nil ? "" : name.map { " of " + $0 } ?? ""), argument: "[title]", yields: false,
                choices: { QuickSwitcher.sessions(model, in: place).filter { $0.id != session?.recordID } },
                run: { _ in .refused("No session matches." + (place == nil ? "" : " Command-K finds those of every project.")) }),
            AppCommand(name: "project", aliases: ["switch"], detail: "Goes to another project", argument: "[name]",
                choices: { QuickSwitcher.projects(model) }, run: { _ in .refused("No project matches.") }),
            AppCommand(name: "all", aliases: ["everywhere"], detail: "Says it to all projects: the Manager finds out which ones you mean", argument: "[what to do]") { command in
                model.commandAll(command).map(Outcome.refused) ?? .done
            }
        ]
        if let project, let name {
            commands.append(AppCommand(name: "task", aliases: ["todo"], detail: "Adds a task to \(name)", argument: "<what to do>") { title in
                let title = title.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                guard !title.isEmpty else { model.writeTask(in: project); return .done }
                workspace.change([.upsertTask(PlanningTask(projectID: project, title: title, status: .todo))])
                return workspace.error.map(Outcome.refused) ?? .told("Added to the tasks of \(name).")
            })
            commands.append(AppCommand(name: "tasks", detail: "Begins one of the tasks of \(name)", argument: "[title]", choices: {
                workspace.planning.tasks.filter { workspace.canonicalProjectID($0.projectID) == workspace.canonicalProjectID(project) && !$0.status.isFinished }.sorted(by: TaskOrder.isBefore).map { task in
                    item(task.id, ApplicationVisibleText.shown(task.title), task.status.displayName, .symbol("circle")) {
                        if let folder { model.show(model.center.begin(task, with: tool, in: folder)) }
                    }
                }
            }, run: { _ in .refused("\(name) has no such task. /task adds one.") }))
            commands.append(AppCommand(name: "next", detail: "Begins the next task of \(name)") { _ in
                guard let folder, let task = model.nextTask(in: project) else { return .refused("\(name) has no task that can begin now. /task adds one.") }
                model.show(model.center.begin(task, with: tool, in: folder))
                return .done
            })
        }
        commands.append(AppCommand(name: "later", aliases: ["schedule", "routine", "every"], detail: "Runs a prompt at another time, once or again and again", argument: "[prompt]") { prompt in
            guard workspace.isReady else { return .refused("The app is still starting.") }
            model.routines.editing = model.routines.draft(for: project, prompt)
            return .done
        })
        if let project, let name {
            let isPaused = model.center.isPaused(project)
            commands += [
                AppCommand(name: "remember", detail: "Something that every new session of \(name) should know", argument: "<one sentence>") { text in
                    guard !text.isEmpty else { model.show(project, .setup); return .done }
                    model.center.setUp(project) { $0.add(text) }
                    return .told("Every new session of \(name) gets this.")
                },
                AppCommand(name: "setup", aliases: ["instructions"], detail: "What sessions of \(name) are told and start with") { _ in model.show(project, .setup); return .done },
                AppCommand(name: "suggest", aliases: ["ideas"], detail: "A session looks at \(name) and proposes what to do next") { _ in
                    guard model.talks.suggest(in: project) != nil else { return .refused("Allow Project Control to run Codex and Claude Code first.") }
                    model.show(project)
                    return .done
                },
                AppCommand(name: "pause", detail: isPaused ? "Lets \(name) go on" : "Stops what works in \(name), and lets nothing begin there by itself") { _ in
                    isPaused ? model.routines.resume(project) : model.routines.pause(project)
                    return .told(isPaused ? "\(name) goes on." : "\(name) is paused. /pause lets it go on.")
                }
            ]
        }
        if let folder {
            commands.append(AppCommand(name: "open", aliases: ["terminal", "finder", "editor", "ide"], detail: "Opens the folder in another app", argument: "[app]",
                choices: { ([FolderApp.finder] + FolderApp.installed).map { app in item(app.id, app.name, "", .symbol(app.symbol)) { app.open(folder) } } },
                run: { _ in .refused("No such app is installed.") }))
            commands.append(AppCommand(name: "memory", detail: "Opens what \(ToolTag.shortName(tool)) should always know", argument: "[file]", choices: { InstructionFile.found(tool, in: folder).map { file in
                item(file.url.path, file.title, SortSessionsView.shortPath(file.url.path), .symbol("doc.text")) { file.open() }
            } }, run: { _ in .refused("There is no \(InstructionFile.name(tool)) here yet. /init writes one.") }))
        }
        if tool == .codex {
            commands.append(AppCommand(name: "init", detail: "Writes AGENTS.md: what a tool should know about this project", argument: "[what matters]") { more in
                .prompt("Write a file AGENTS.md for this folder, or improve the one that is there. It tells a coding agent what it cannot see at once: how to build, test and run it, how the code is laid out, and the conventions to keep to. Look at the files first. Keep it short and exact." + (more.isEmpty ? "" : "\n\n" + more))
            })
        }
        let counts = workspace.hasTokenCounter
        commands.append(AppCommand(name: "usage", aliases: ["status", "cost"], detail: counts ? "What was used, and what is left of your plans" : "What is left of your plans, on Home") { _ in
            model.open(counts ? .usage : .home)
            return .done
        })
        return commands
    }

    /// What can be done with a session. The page itself shows changes and asks
    /// for a name.
    static func session(_ session: LiveSession, _ model: PortfolioModel, showChanges: @escaping () -> Void, askName: @escaping () -> Void) -> [AppCommand] {
        let center = model.center, other = session.provider.other
        func isEmpty() -> Outcome? { session.rows.isEmpty ? .refused("Nothing was said here yet.") : nil }
        return [
            AppCommand(name: "new", detail: "Starts another session beside this one", argument: "[prompt]", yields: false) { prompt in
                let next = center.new(session.provider, in: session.folder, settings: center.copied(session.settings)), pictures = session.draft.pictures
                session.draft.pictures = []
                model.show(next)
                if prompt.isEmpty { next.draft.pictures = pictures } else { next.send(text: prompt, pictures: pictures) }
                return .done
            },
            AppCommand(name: "clear", aliases: ["reset"], detail: "Starts over with an empty memory. This session stays in the list") { _ in
                guard !session.isBusy else { return .refused("Something still runs here. Stop it first, or use /new.") }
                model.newSession(session.provider, in: session.folder)
                guard let next = model.openSession, next !== session else { return .done }
                next.draft.pictures += session.draft.pictures; session.draft.pictures = []
                if session.nativeID != nil { center.discard(session) }
                return .done
            },
            AppCommand(name: "diff", detail: "Shows the changed files") { _ in showChanges(); return .done },
            AppCommand(name: "copy", detail: "Copies the last answer") { _ in
                guard let answer = session.lastAnswer else { return .refused("There is no answer yet.") }
                CopyButton.copy(answer)
                return .told("The last answer is copied.")
            },
            AppCommand(name: "export", detail: "Saves the conversation as a Markdown file") { _ in isEmpty() ?? SessionExport.save(session) },
            AppCommand(name: "rename", aliases: ["name"], detail: "Gives this session another name", argument: "[name]", yields: false) { name in
                guard name.isEmpty else { session.rename(name); return .done }
                // Claude Code finds a name by itself.
                guard session.provider != .claude || session.nativeID == nil else { return .toolDecides }
                askName()
                return .done
            },
            AppCommand(name: "rewind", aliases: ["checkpoint", "undo"], detail: "Goes back to before a prompt, in a copy", argument: "[prompt]", yields: false, choices: {
                session.rows.reversed().compactMap { row -> QuickSwitcher.Item? in
                    guard case let .prompt(prompt) = row.content, prompt.delivery == .sent else { return nil }
                    let line = prompt.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "A picture"
                    return item(row.id, ReadableText.shown(String(line.prefix(200))), row.date.map { TimeText.ago($0) } ?? "", .symbol("arrow.uturn.backward")) { model.tryAgain(row.id, of: session) }
                }
            }, run: { _ in .refused("There is no such prompt to go back to.") }),
            AppCommand(name: "handoff", aliases: [other.rawValue], detail: "Goes on in \(other.displayName), with what was said so far") { _ in
                isEmpty() ?? { model.show(center.handOver(session)); return .done }()
            },
            AppCommand(name: "fork", aliases: ["branch"], detail: "Goes on in a copy. This session stays as it is", yields: false) { _ in
                guard let copy = center.copy(session) else { return .refused("Nothing was sent here yet.") }
                model.show(copy)
                return .done
            },
            AppCommand(name: "done", detail: "Marks the task of this session as done") { _ in
                guard let task = center.task(of: session) else { return .refused("This session was not begun from a task.") }
                return model.finish(task).map(Outcome.refused) ?? .told("“\(ApplicationVisibleText.shown(task.title))” is done.")
            },
            AppCommand(name: "stop", detail: "Stops what runs") { _ in session.interrupt() ? .done : .refused("Nothing runs here.") },
            AppCommand(name: "close", aliases: ["exit", "quit"], detail: "Puts this session away. It stays in the list") { _ in model.close(session); return .done }
        ]
    }

    /// On the page of the Manager: what can be done with that conversation, and
    /// what the app does for the project it is about.
    static func manager(_ talk: LiveSession, _ model: PortfolioModel, askName: @escaping () -> Void) -> [AppCommand] {
        guard let fleet = model.fleet, let managers = fleet.managers else { return [] }
        let project = talk.manages?.project, other: Set = ["resume", "init", "memory"]
        let shared = AppCommand.session(talk, model, showChanges: {}, askName: askName).filter { ["copy", "export", "stop"].contains($0.name) }
        let around = place(project.map(SidebarItem.project), model, folder: project.flatMap(fleet.folder), project: project, tool: talk.provider)
            .filter { !other.contains($0.name) && ($0.name != "all" || project != nil) }
        var own = [
            AppCommand(name: "new", aliases: ["clear", "reset"], detail: "Begins another conversation. This one stays, and can be opened again", argument: "[message]", yields: false) { words in
                let pictures = talk.draft.pictures
                talk.draft.pictures = []
                let next = managers.begin(about: project)
                if words.isEmpty { next.draft.pictures = pictures } else { next.send(text: words, pictures: pictures) }
                return .done
            },
            AppCommand(name: "resume", aliases: ["continue", "sessions"], detail: "Opens an earlier conversation", argument: "[title]", yields: false, choices: {
                managers.earlier(about: project).filter { $0.id != talk.manages?.conversation }.map { earlier in
                    item(earlier.id, earlier.title, "\(ToolTag.shortName(earlier.provider)) · \(TimeText.ago(earlier.usedAt))", .symbol(ToolTag.symbol(earlier.provider))) { managers.open(earlier) }
                }
            }, run: { _ in .refused("There is no other conversation of that name.") }),
            AppCommand(name: "rename", aliases: ["name"], detail: "Gives this conversation another name", argument: "[name]", yields: false) { name in
                guard !talk.isBlank else { return .refused("Nothing was said here yet.") }
                if name.isEmpty { askName() } else { talk.rename(name) }
                return .done
            },
            AppCommand(name: "tool", aliases: ["codex", "claude"], detail: "Which tool the Manager thinks with", argument: "[tool]", choices: {
                [AgentProvider.claude, .codex].map { tool in item(tool.rawValue, tool.displayName, "", .symbol(ToolTag.symbol(tool)), isOn: tool == talk.provider) { managers.use(tool, about: project) } }
            }, run: { _ in .refused("Choose Claude Code or Codex.") })
        ]
        if project == nil {
            own.append(AppCommand(name: "plans", aliases: ["goals"], detail: "Plans goals and tasks, and proposes changes that you pick from") { _ in model.showsPlans = true; return .done })
        }
        return own + shared + around
    }

    /// Which tool works on a command to all projects.
    static func tool(_ fleet: FleetCenter) -> AppCommand {
        AppCommand(name: "tool", aliases: ["codex", "claude"], detail: "Which tool does it", argument: "[tool]", choices: {
            FleetToolChip.choices.map { tool in
                item(tool?.rawValue ?? "own", FleetToolChip.title(tool), tool == nil ? FleetToolChip.ownDetail : "", .symbol(tool.map(ToolTag.symbol) ?? "square.on.square"), isOn: fleet.settings.tool == tool) {
                    fleet.change { $0.tool = tool }
                }
            }
        }, run: { _ in .refused("Choose Claude Code, Codex, or each project's own.") })
    }

    /// Where the next one runs. The same once more leads back to this Mac, or to
    /// the project's folder.
    static func places(_ model: PortfolioModel, _ desk: StartDesk) -> [AppCommand] {
        func choose(_ place: WorkPlace) -> Outcome {
            let next = desk.place == place ? WorkPlace.folder : place
            if desk.isForManager { model.fleet.choose(next, for: desk) } else { model.copies.choose(next, for: desk) }
            return .done
        }
        return [
            AppCommand(name: "cloud", aliases: ["web", "remote"], detail: desk.place == .cloud ? "Runs the next one on this Mac again" : "Runs the next one in the cloud") { _ in choose(.cloud) },
            AppCommand(name: "worktree", aliases: ["own-branch"], detail: desk.place == .copy ? "Runs the next one in the project's folder again" : "Gives the next one a branch and a folder of its own") { _ in choose(.copy) }
        ]
    }

    /// On Home and on a project's page: who does it.
    static func desk(_ desk: StartDesk) -> [AppCommand] {
        [AppCommand(name: "tool", aliases: ["codex", "claude", "manager"], detail: desk.project == nil ? "Which tool does it" : "Which tool does it, or the Manager", argument: "[tool]", choices: {
            (desk.project == nil ? [] : [item("manager", ToolChip.manager, ToolChip.managerDetail, .symbol("square.stack.3d.up"), words: "manager", isOn: desk.asksManager) { desk.choose(manager: true) }])
                + [[AgentProvider.claude], [.codex], [.claude, .codex]].map { tools in
                item(tools.map(\.rawValue).joined(separator: "+"), tools.count > 1 ? "Both, to compare" : tools[0].displayName, "", .symbol(tools.count > 1 ? "square.on.square" : ToolTag.symbol(tools[0])), words: "both", isOn: desk.shownTools == tools) { desk.choose(tools: tools) }
            }
        }, run: { _ in .refused("Choose Claude Code, Codex, or both.") })]
    }
}

/// The files in which the owner tells a tool what it should always know.
struct InstructionFile: Identifiable {
    let title: String
    let url: URL
    var id: String { url.path }

    static func name(_ tool: AgentProvider) -> String { tool == .codex ? "AGENTS.md" : "CLAUDE.md" }

    /// Those of a folder, and the one for every folder.
    static func found(_ tool: AgentProvider, in folder: String) -> [InstructionFile] {
        let folder = URL(fileURLWithPath: folder, isDirectory: true), home = FileManager.default.homeDirectoryForCurrentUser, name = name(tool)
        let places = tool == .codex ? [("This folder", folder.appendingPathComponent(name)), ("Every folder", home.appendingPathComponent(".codex/" + name))]
            : [("This folder", folder.appendingPathComponent(name)), ("This folder", folder.appendingPathComponent(".claude/" + name)),
               ("This folder, only for you", folder.appendingPathComponent("CLAUDE.local.md")), ("Every folder", home.appendingPathComponent(".claude/" + name))]
        return places.filter { FileManager.default.fileExists(atPath: $0.1.path) }.map { InstructionFile(title: $0.0, url: $0.1) }
    }

    /// Those inside a folder for both tools, under the names they have there.
    static func inside(_ folder: String) -> [InstructionFile] {
        ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md", "AGENTS.md"].map { InstructionFile(title: $0, url: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Always in an editor: a repository could give anything this name, and
    /// opening it must never start it.
    @MainActor func open() {
        let editor = FolderApp.first(.editor)?.identifier ?? "com.apple.TextEdit"
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: editor) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// A conversation as a document of its own, for the owner to keep.
@MainActor
enum SessionExport {
    static func save(_ session: LiveSession) -> AppCommand.Outcome {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = fileName(session.title)
        panel.message = "Saves what is loaded of this conversation."
        guard panel.runModal() == .OK, let url = panel.url else { return .done }
        do {
            try Data(markdown(title: session.title, provider: session.provider, folder: session.folder, rows: session.rows).utf8).write(to: url, options: .atomic)
            return .told("Saved as \(url.lastPathComponent).")
        } catch { return .refused("It could not be saved. " + error.localizedDescription) }
    }

    static func fileName(_ title: String) -> String {
        let name = title.map { $0.isLetter || $0.isNumber || " -_".contains($0) ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ")
        return (name.isEmpty ? "Session" : String(name.prefix(80))) + ".md"
    }

    static func markdown(title: String, provider: AgentProvider, folder: String, rows: [TimelineRow], date: Date = Date()) -> String {
        var parts = ["# " + ReadableText.shown(title), "\(provider.displayName), \(AgentSessionRecord.folderName(folder)), \(date.formatted(date: .long, time: .shortened))"], speaker = ""
        func say(_ who: String, _ text: String) {
            if speaker != who { parts.append("## " + who); speaker = who }
            parts.append(ReadableText.shown(text))
        }
        for row in rows {
            switch row.content {
            case let .prompt(prompt): speaker = ""; say("You", [prompt.text, prompt.attachments > 0 ? "(\(prompt.attachments == 1 ? "A picture" : "\(prompt.attachments) pictures"))" : ""].filter { !$0.isEmpty }.joined(separator: "\n\n"))
            case let .answer(text), let .proposal(text): say(ToolTag.shortName(provider), text)
            case let .steps(entries):
                let steps = entries.compactMap { if case let .step(step) = $0.content { "- " + StepText.now(step, folder: folder) } else { nil } }
                if !steps.isEmpty { say(ToolTag.shortName(provider), steps.joined(separator: "\n")) }
            case let .shell(run): if run.hasRun { say("You, in your shell", fenced("$ " + run.command + (run.output.isEmpty ? "" : "\n" + run.output))) }
            case let .notice(notice): parts.append("*" + ReadableText.shown(notice.text) + "*")
            case let .turnEnd(_, changes):
                if !changes.isEmpty { parts.append("Changed:\n" + changes.map { "- `\(SessionHandoff.relative($0.path, to: folder))` (+\($0.added) −\($0.removed))" }.joined(separator: "\n")) }
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// Longer than any row of the same sign inside it.
    private static func fenced(_ text: String) -> String {
        var longest = 0, length = 0
        for character in text { length = character == "`" ? length + 1 : 0; longest = max(longest, length) }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return fence + "\n" + text + "\n" + fence
    }
}
