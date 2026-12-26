import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What the app itself does when it is typed after a slash, and prompts that
/// name the project they are for.
@MainActor @Suite("The app's own commands", .serialized)
struct AppCommandTests {
    private func work() async throws -> TestPlace {
        let place = try await TestPlace(.sessions)
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        place.model.workspace.updateSessions { $0.isEnabled = true }
        place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        return place
    }
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }
    private func run(_ text: String, _ all: [AppCommand]) -> AppCommand.Outcome? { AppCommand.typed(text, in: all, taken: []).map { $0.command.perform($0.argument) } }
    private func titles(_ name: String, _ all: [AppCommand]) -> [String] { all.first { $0.name == name }?.choices?().map(\.title) ?? [] }

    @Test("A name counts at the start only, an alias only where the tool has no such command")
    func names() {
        let all = [AppCommand(name: "close", aliases: ["exit", "review"], detail: "", argument: "[when]") { .told($0) }]
        #expect(run("/close", all) == .told("") && run("/CLOSE  now \n", all) == .told("now") && run("/exit", all) == .told(""))
        // What takes nothing drops nothing either.
        let stop = [AppCommand(name: "stop", detail: "") { _ in .done }]
        #expect(run("/stop", stop) == .done && run("/stop after the tests", stop) == .refused("/stop takes nothing after it."))
        for text in ["close", "go /close", "/clos", "/closed", "", "/", " "] { #expect(run(text, all) == nil, "\(text)") }
        // Blanks before it are not sent either.
        #expect(run(" \n/close now", all) == .told("now") && AppCommand.typed(" \n/close a", in: all, taken: [])?.range == NSRange(location: 9, length: 1))
        #expect(AppCommand.typed("/review", in: all, taken: ["review"]) == nil && AppCommand.typed("/close", in: all, taken: ["close"]) != nil)
        // Counted the way the text view counts.
        #expect(AppCommand.typed("/close", in: all, taken: [])?.range == nil)
        #expect(AppCommand.typed("/close ", in: all, taken: [])?.range == NSRange(location: 7, length: 0))
        #expect(AppCommand.typed("/close 😀 a", in: all, taken: [])?.range == NSRange(location: 7, length: 4))
    }

    @Test("What follows the name chooses only what is meant beyond doubt")
    func choices() {
        var opened: [String] = [], names = ["Opus", "Opus plan", "Sonnet"]
        let all = [AppCommand(name: "model", detail: "", choices: { names.enumerated().map { index, name in AppCommand.item("\(index)", name, words: "claude-" + name) { opened.append(name) } } }, run: { .refused($0) })]
        #expect(run("/model son", all) == .done && run("/model  claude-opus  PLAN", all) == .done && run("/model opus", all) == .done)
        #expect(opened == ["Sonnet", "Opus plan", "Opus"])
        // Several match, or nothing was said: that is a question.
        #expect(run("/model op", all) == .asks && run("/model claude", all) == .asks && run("/model", all) == .asks)
        names.append("Opus"); #expect(run("/model opus", all) == .asks)
        #expect(run("/model haiku", all) == .refused("haiku") && opened.count == 3)
        names = []; #expect(run("/model", all) == .refused(""))
    }

    @Test("How the tool works is chosen by a word, and full access only where it is allowed")
    func settings() {
        var settings = SessionSettings()
        let models = [SessionModelChoice(id: "big", name: "Big", detail: "", efforts: ["low", "high"], isDefault: true), SessionModelChoice(id: "small", name: "Small", detail: "", efforts: ["low"])]
        func all(_ provider: AgentProvider = .codex, full: Bool = false) -> [AppCommand] {
            var context = ComposerContext(provider: provider, settings: settings, placeholder: "", change: { settings = $0 }, send: { _ in })
            context.models = models; context.allowsFullAccess = full
            return AppCommand.settings(context)
        }
        #expect(run("/effort high", all()) == .done && settings.effort == "high")
        // The other model does not think that long.
        #expect(run("/model small", all()) == .done && settings.model == "small" && settings.effort == nil)
        #expect(titles("effort", all()) == ["Default", "Low"] && titles("model", all()) == ["Default", "Big", "Small"])
        #expect(all().first { $0.name == "model" }?.choices?().filter(\.isOn).map(\.id) == ["small"])
        #expect(run("/model default", all()) == .done && settings.model == nil)
        // Claude Code may know models that are not in the list. Codex would
        // read the line as a prompt.
        #expect(run("/model other-1", all(.claude)) == .toolDecides && run("/effort max", all(.claude)) == .toolDecides)
        for text in ["/model other-1", "/effort max"] { if case .refused? = run(text, all()) { continue }; Issue.record("\(text)") }

        #expect(run("/permissions auto", all()) == .done && settings.level == .auto)
        #expect(run("/approvals full", all()) != .done && settings.level == .auto)
        #expect(run("/permissions full", all(full: true)) == .done && settings.level == .full)
        #expect(run("/plan", all()) == .done && settings.level == .plan)
        settings.level = .ask
        #expect(run("/plan Tidy the map", all()) == .prompt("Tidy the map") && settings.level == .plan)
    }

    @Test("From a project: its sessions, its tasks, and the way to others")
    func place() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")?.id), harbor = try #require(place.project("harbor")?.id)
        let first = center.new(.claude, in: place.atlas, title: "First"), second = center.new(.codex, in: place.atlas, title: "Second")
        let other = center.new(.codex, in: place.root.appendingPathComponent("harbor").path, title: "Other")
        for session in [first, second, other] { session.send(text: "hello") }
        #expect(await place.waitUntil { [first, second, other].allSatisfy { isDone($0) } })
        func all(_ tool: AgentProvider = .codex, open: LiveSession? = nil) -> [AppCommand] {
            AppCommand.place(.project(atlas), model, folder: place.atlas, project: atlas, tool: tool, open: open)
        }
        #expect(Set(titles("resume", all())) == ["First", "Second"] && titles("resume", all(open: first)) == ["Second"])
        for session in [first, second] {
            center.update { $0.pinned = [session.recordID] }
            #expect(titles("resume", all()).first == session.title)
        }
        #expect(run("/continue second", all()) == .done && model.openSession === second)
        guard case .refused? = run("/resume Other", all()) else { Issue.record("A session of another project is not among them"); return }
        // From Home it is.
        #expect(run("/resume Other", AppCommand.place(nil, model, folder: nil, project: nil, tool: .codex)) == .done && model.openSession === other)
        #expect(run("/project har", all()) == .done && model.place == .project(harbor))

        #expect(run("/task  Draw the legend\nand more", all()) == .told("Added to the tasks of atlas."))
        #expect(model.workspace.planning.tasks.map(\.title) == ["Draw the legend"])
        model.workspace.change([.upsertTask(PlanningTask(projectID: atlas, title: "Old", status: .done))])
        #expect(titles("tasks", all()) == ["Draw the legend"], "What is done is not begun again")
        #expect(run("/tasks legend", all(.claude)) == .done)
        let begun = try #require(model.openSession)
        #expect(begun.provider == .claude && begun.folder == place.atlas && !begun.draft.isEmpty)
        #expect(run("/task", all()) == .done && model.writtenTask?.projectID == atlas)
        // From the menu it is for the project the owner is in.
        model.show(harbor); model.writeTask()
        #expect(model.writtenTask?.projectID == harbor)

        // What a tool should always know is read only when it is asked for.
        #expect(!titles("memory", all()).contains("This folder"))
        try Data("Be brief.".utf8).write(to: place.root.appendingPathComponent("atlas/AGENTS.md"))
        #expect(titles("memory", all()).first == "This folder" && !titles("memory", all(.claude)).contains("This folder"))
        #expect(InstructionFile.inside(place.atlas).map(\.title) == ["AGENTS.md"])
        guard case let .prompt(text)? = run("/init Only the tests", all()) else { Issue.record("Codex has no such command of its own"); return }
        #expect(text.contains("AGENTS.md") && text.hasSuffix("Only the tests") && !all(.claude).contains { $0.name == "init" })
        #expect(titles("open", all()).first == "Finder" && !AppCommand.place(nil, model, folder: nil, project: nil, tool: .codex).contains { ["open", "memory", "task"].contains($0.name) })
        #expect(run("/status", all()) == .done && model.selection == .usage && model.openSession == nil)
        await center.shutdown()
    }

    @Test("A build without the token companion has no page for tokens, and nothing leads to one")
    func withoutTokens() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let model = place.model, workspace = model.workspace, counted = TokenUsageSnapshot(scanID: 1, capturedAt: Date(), health: TokenUsageHealth(status: "ok"))
        func usage() -> AppCommand.Outcome? { run("/usage", AppCommand.place(nil, model, folder: nil, project: nil, tool: .codex)) }
        func names() -> [String] { QuickSwitcher.items(model).map(\.title) }
        // Its records may come from a build that has one.
        workspace.state.tokens = TokenTrackingState(isEnabled: true, snapshot: counted)
        #expect(model.pages == PortfolioSection.allCases && names().contains("Tokens") && usage() == .done && model.selection == .usage)
        #expect(workspace.usageSnapshot != nil)

        workspace.hasTokenCounter = false
        #expect(model.pages == PortfolioSection.allCases.filter { $0 != .usage } && !names().contains("Tokens") && names().contains("Manager"))
        #expect(usage() == .done && model.selection == .home && workspace.usageSnapshot == nil && workspace.assignedUsage.isEmpty)
        let before = workspace.state
        await workspace.refreshUsage()
        #expect(workspace.state == before, "Nothing tries to count, and nothing is lost")
        // The other pages keep their keys.
        #expect([PortfolioSection.home, .work, .manager].map(PortfolioSection.key) == [1, 3, 5])
        await workspace.shutdown()
    }

    @Test("What can be done with a session", arguments: AgentProvider.allCases)
    func session(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, session = center.new(provider, in: place.atlas)
        var shown: [String] = []
        func all(_ session: LiveSession) -> [AppCommand] { AppCommand.session(session, model, showChanges: { shown.append("changes") }, askName: { shown.append("name") }) }
        func isRefused(_ outcome: AppCommand.Outcome?) -> Bool { if case .refused? = outcome { true } else { false } }
        // Nothing was said yet, so there is nothing to take along.
        for name in ["copy", "export", "fork", "handoff", "rewind", "stop"] { #expect(isRefused(run("/" + name, all(session))), "\(name)") }

        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        session.send(text: "hang")
        #expect(await place.waitUntil { session.phase.isWorking })
        #expect(isRefused(run("/clear", all(session))) && run("/stop", all(session)) == .done)
        #expect(await place.waitUntil { !session.isWorking })
        // Nor while something goes on behind: it would end.
        session.receive(.background([SessionBackgroundTask(id: "b", title: "A server")]))
        #expect(session.isBusy && isRefused(run("/clear", all(session))) && center.sessions.contains { $0 === session })
        session.receive(.background([]))
        #expect(run("/diff", all(session)) == .done && run("/rename", all(session)) == (provider == .claude ? .toolDecides : .done))
        #expect(shown == (provider == .claude ? ["changes"] : ["changes", "name"]))
        #expect(run("/name Tiles", all(session)) == .done && session.title == "Tiles")

        // What the tool never read is no place to go back to.
        let lost = center.new(provider, in: place.atlas)
        var timeline = SessionTimeline()
        for (text, delivery) in [("Read", TimelinePrompt.Delivery.sent), ("Lost", .failed("No"))] {
            _ = timeline.apply(.entry(TimelineEntry(id: text, date: Date(), content: .prompt(TimelinePrompt(text: text, delivery: delivery)))))
        }
        lost.show(timeline)
        #expect(titles("rewind", all(lost)) == ["Read"])
        await center.release(lost)

        model.show(session)
        #expect(titles("rewind", all(session)) == ["hang", "hello"])
        #expect(run("/undo hang", all(session)) == .done)
        #expect(await place.waitUntil { model.openSession !== session })
        #expect(model.openSession?.draft.text == "hang" && model.openSession?.prompts == ["hello"])
        #expect(run("/branch", all(session)) == .done && model.openSession?.title == "Tiles (copy)")
        #expect(run(provider == .codex ? "/claude" : "/codex", all(session)) == .done)
        #expect(model.openSession?.provider != provider && model.openSession?.draft.text.contains("hello") == true)

        // A new one works as this one does, but full access is never handed on.
        center.setFullAccess(true); session.setLevel(.full)
        session.draft.pictures = [Draft.Picture(type: "image/png", data: Data([137, 80, 78, 71]))]
        #expect(run("/new Look around", all(session)) == .done && session.draft.pictures.isEmpty)
        let next = try #require(model.openSession)
        #expect(next !== session && next.provider == provider && next.folder == session.folder && next.settings.level == .ask)
        #expect(await place.waitUntil { isDone(next) })
        #expect(next.prompts == ["Look around"] && next.draft.isEmpty)
        #expect(next.rows.contains { if case let .prompt(prompt) = $0.content { prompt.attachments == 1 } else { false } })
        let atlas = try #require(place.project("atlas")?.id)
        #expect(run("/quit", all(next)) == .done && model.place == .project(atlas))
        #expect(await place.waitUntil { !center.sessions.contains { $0 === next } })
        #expect(run("/reset", all(session)) == .done && model.openSession?.isBlank == true && model.openSession !== session)
        #expect(await place.waitUntil { !center.sessions.contains { $0 === session } })
        await center.shutdown()
    }

    @Test("A task that is done leads to the next one that can begin")
    func tasks() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")?.id), harbor = try #require(place.project("harbor")?.id)
        func all(_ session: LiveSession) -> [AppCommand] {
            AppCommand.place(.project(atlas), model, folder: place.atlas, project: atlas, tool: .claude) + AppCommand.session(session, model, showChanges: {}, askName: {})
        }
        func isRefused(_ outcome: AppCommand.Outcome?) -> Bool { if case .refused? = outcome { true } else { false } }
        let loose = center.new(.claude, in: place.atlas)
        #expect(isRefused(run("/next", all(loose))) && isRefused(run("/done", all(loose))))
        var urgent = PlanningTask(projectID: atlas, title: "Urgent", status: .todo); urgent.priority = .high
        var blocked = PlanningTask(projectID: atlas, title: "Blocked", status: .todo); blocked.priority = .critical; blocked.dependencyTaskIDs = [urgent.id]
        model.workspace.change([.upsertTask(PlanningTask(projectID: atlas, title: "Later", status: .todo)), .upsertTask(urgent), .upsertTask(PlanningTask(projectID: atlas, title: "Idea", status: .backlog)),
                                .upsertTask(PlanningTask(projectID: harbor, title: "Elsewhere", status: .todo))])
        model.workspace.change([.upsertTask(blocked)])
        #expect(model.nextTask(in: atlas)?.title == "Urgent" && run("/next", all(loose)) == .done)
        let first = try #require(model.openSession)
        #expect(first.title == "Urgent" && center.task(of: first)?.status == .todo && !first.draft.isEmpty)
        // One that is typed in already is not offered twice.
        #expect(model.nextTask(in: atlas)?.title == "Later")
        first.draft.text = "hello"; first.send()
        #expect(await place.waitUntil { isDone(first) && center.task(of: first)?.status == .review })
        #expect(run("/done", all(first)) == .told("“Urgent” is done.") && center.task(of: first)?.status == .done)
        // Now nothing stands in the way of the most urgent one any more.
        #expect(model.nextTask(in: atlas)?.title == "Blocked" && model.nextTask(in: harbor)?.title == "Elsewhere")
        await center.shutdown()
    }

    @Test("Two projects never share a tag, and only whole names at the start count")
    func tags() async throws {
        let ids = ["a", "b", "c", "d"].map { ProjectID(rawValue: $0) }
        #expect(ProjectTag.tags([(ids[3], "sunny days"), (ids[1], "Atlas"), (ids[0], "atlas"), (ids[2], "Sunny  Days")]) == [ids[0]: "atlas", ids[1]: "Atlas-2", ids[2]: "Sunny-Days", ids[3]: "sunny-days-2"])
        let place = try await work(); defer { place.remove() }
        let known = ProjectTag.all(place.model)
        func split(_ text: String) -> ([String], String) { let split = ProjectTag.split(text, known: known); return (split.projects.map(\.name), split.rest) }
        #expect(split("#harbor Fix the links\n#atlas") == (["harbor"], "Fix the links\n#atlas"))
        #expect(split("#Harbor #atlas #harbor  Fix it") == (["harbor", "atlas"], "Fix it") && split("#atlas") == (["atlas"], ""))
        for text in ["#harbo Fix", "#123 is broken", "# Title", "Fix #harbor", "#", ""] { #expect(split(text) == ([], text), "\(text)") }
        await place.model.center.shutdown()
    }

    @Test("A prompt that names projects goes to each of them, and the owner stays where they are")
    func dispatch() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, projects = ["harbor", "atlas"].compactMap { place.project($0)?.id }
        var settings = SessionSettings(); settings.level = .full
        model.open(.usage); center.setFullAccess(true)
        let started = model.dispatch("Fix the links", [], to: projects, with: .codex, settings)
        #expect(started.map(\.folder) == ["harbor", "atlas"].map { place.root.appendingPathComponent($0).path } && started.allSatisfy { $0.settings.level == .ask && $0.provider == .codex })
        #expect(model.openSession == nil && model.selection == .usage)
        #expect(await place.waitUntil { started.allSatisfy { isDone($0) } })
        #expect(place.prompts == ["Fix the links", "Fix the links"] && center.typedPrompts.map(\.text) == ["Fix the links", "Fix the links"])
        // A name alone goes to the project.
        #expect(model.dispatch("", [], to: projects, with: .codex, settings).isEmpty && model.place == .project(projects[0]))
        // From the line of a project the choices go along, but not full access.
        let desk = center.desk(for: projects[1])
        settings.effort = "low"
        desk.choose(folders: [place.atlas]); desk.choose(tools: [.codex]); desk.change(settings)
        #expect(desk.settings(.codex).level == .full)
        desk.go(to: [started[0].folder])
        #expect(desk.folders == [started[0].folder] && desk.settings(.codex).level == .ask && desk.settings(.codex).effort == "low")
        await center.shutdown()
    }

    @Test("What was typed is remembered once for each folder, up to a number, and is stored nowhere")
    func typed() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center
        for text in ["one", "two", " one ", "", "\n"] { center.typed(text, in: "/a") }
        center.typed("one", in: "/b")
        #expect(center.typedPrompts.map(\.text) == ["two", "one", "one"] && center.typedPrompts.map(\.folder) == ["/a", "/a", "/b"])
        for number in 0..<250 { center.typed("prompt \(number)", in: "/a") }
        #expect(center.typedPrompts.count == 200 && center.typedPrompts.last?.text == "prompt 249")
        #expect(!String(decoding: try JSONEncoder().encode(place.model.workspace.state), as: UTF8.self).contains("prompt 249"))
        await center.shutdown()
    }

    @Test("A saved conversation says who said what, and shows what is hidden in it")
    func export() {
        let rows = [
            TimelineRow(id: "1", date: nil, content: .prompt(TimelinePrompt(text: "Fix it\u{202E}", attachments: 2)), isStreaming: false),
            TimelineRow(id: "2", date: nil, content: .steps([TimelineEntry(id: "s", content: .step(TimelineStep(kind: .read, tool: "Read", subject: "/code/atlas/a.swift", status: .succeeded)))]), isStreaming: false),
            TimelineRow(id: "3", date: nil, content: .answer("Done."), isStreaming: false),
            TimelineRow(id: "4", date: nil, content: .shell(ShellRun(id: "r", command: "cat a.md", root: "/code/atlas", folder: "/code/atlas", output: "```\ntext\n```", status: .ended)), isStreaming: false),
            TimelineRow(id: "5", date: nil, content: .shell(ShellRun(id: "w", command: "echo never", root: "/code/atlas", status: .withdrawn)), isStreaming: false)
        ]
        let text = SessionExport.markdown(title: "Tiles", provider: .claude, folder: "/code/atlas", rows: rows, date: Date(timeIntervalSince1970: 0))
        #expect(text.hasPrefix("# Tiles\n\nClaude Code, atlas, ") && !text.contains("never"), "What did not run is not told")
        #expect(text.contains("## You\n\nFix it\\u{202E}\n\n(2 pictures)\n\n## Claude\n\n- Read a.swift\n\nDone.\n\n## You, in your shell\n\n````\n$ cat a.md\n```\ntext\n```\n````\n"))
        #expect(SessionExport.fileName("a/b: \"c\"\n") == "a b c.md" && SessionExport.fileName("../..") == "Session.md" && SessionExport.fileName(String(repeating: "x", count: 300)).count == 83)
    }

    @Test("A number sign offers projects at the start, and commands are found by their other names")
    func suggestions() {
        func find(_ text: String) -> SuggestionQuery? { SuggestionQuery.find(in: text, caret: (text as NSString).length, provider: .claude) }
        #expect(find("#ha") == SuggestionQuery(kind: .project, text: "ha", range: NSRange(location: 0, length: 3)))
        #expect(find("#harbor #at")?.range == NSRange(location: 8, length: 3))
        for text in ["Fix #12", "#harbor Fix #at", "# "] { #expect(find(text) == nil, "\(text)") }
        let all = [SessionCommand(name: "rename", detail: "", aliases: ["name"]), SessionCommand(name: "rewind", detail: "", aliases: ["undo", "checkpoint"]),
                   SessionCommand(name: "new", detail: ""), SessionCommand(name: "check", detail: "")]
        func names(_ text: String) -> [String] { find(text).map { SuggestionQuery.commands($0, in: all).map(\.name) } ?? [] }
        #expect(names("/undo") == ["rewind"] && names("/check") == ["check", "rewind"] && names("/name") == ["rename"] && names("/ne") == ["new"])
    }
}
