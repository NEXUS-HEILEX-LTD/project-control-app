import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// A place where stand-ins for both tools can work, in a shell with start files
/// of its own.
@MainActor private func work(_ environment: [String: String] = [:]) async throws -> TestPlace {
    let place = try await TestPlace(.sessions)
    place.environment = environment
    await place.model.addApprovedRoots([place.root])
    await place.model.workspace.setEngineAccess(true)
    place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
    place.forgetLog()
    return place
}
@MainActor private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }
@MainActor private func write(_ command: String, in draft: Draft) { #expect(draft.beginShell()); draft.type(command) }
@MainActor private func kinds(_ session: LiveSession) -> [String] {
    session.rows.map { row in
        switch row.content { case .prompt: "prompt"; case .shell: "shell"; case .answer: "answer"; case .turnEnd: "end"; default: "other" }
    }
}

/// What a tool hears of the owner's own commands. The commands run for real.
@MainActor @Suite("The shell in the app", .serialized)
struct ShellTests {
    @Test("Only the owner's key makes a command of what is written; any other text is one for the tool")
    func onlyTheKey() {
        let draft = Draft()
        #expect(draft.beginShell() && draft.isShell)
        draft.type("rm -rf build")
        #expect(draft.isShell && draft.text.isEmpty && !draft.isEmpty && draft.takeCommand() == "rm -rf build" && !draft.isShell && draft.isEmpty)
        // Not after something was written, and not with a picture.
        draft.type("a"); #expect(!draft.beginShell() && !draft.isShell)
        draft.type(""); draft.pictures = [Draft.Picture(type: "image/png", data: Data([1]))]
        #expect(!draft.beginShell()); draft.pictures = []
        // A text that is put there from elsewhere is a prompt, whatever it
        // says. It waits below what is being typed.
        #expect(draft.beginShell()); draft.type("ls")
        draft.text = "!rm"; draft.putBack([SessionPrompt(text: "came back")])
        #expect(draft.isShell && draft.line == "ls" && draft.isReady && draft.text == "came back\n\n!rm")
        #expect(draft.takeCommand() == "ls" && draft.takeCommand() == nil && draft.line == "came back\n\n!rm")
        draft.type("!ls")
        #expect(!draft.isShell && draft.takeCommand() == nil && draft.text == "!ls")
        // Shown by the owner's wish, it takes the place of a command they have
        // not begun, and of no other.
        draft.text = ""; #expect(draft.beginShell()); draft.show("Fix it")
        #expect(!draft.isShell && draft.line == "Fix it")
        draft.text = ""; #expect(draft.beginShell()); draft.type("ls"); draft.show("Fix it")
        #expect(draft.line == "ls"); draft.endShell(); #expect(draft.line == "Fix it")
    }

    @Test("What is looked for is neither a prompt nor a command")
    func searching() {
        let draft = Draft()
        draft.type("Fix the"); draft.beginSearch()
        #expect(draft.isSearching && draft.line == "Fix the" && !draft.isReady)
        draft.type("legend")
        #expect(draft.text == "Fix the" && draft.line == "legend" && !draft.beginShell())
        draft.endSearch(); #expect(draft.line == "Fix the" && draft.isReady)
        draft.type(""); #expect(draft.beginShell()); draft.type("make"); draft.beginSearch(); draft.type("rm")
        #expect(draft.takeCommand() == nil && draft.isShell)
        draft.endSearch(); #expect(draft.takeCommand() == "make")
        // What is put there for the owner to see ends the search.
        draft.beginSearch(); draft.type("x"); draft.show("Look")
        #expect(!draft.isSearching && draft.line == "Look")
    }

    @Test("A command runs without the tool, which hears of it with the next prompt unless it is left out", arguments: AgentProvider.allCases)
    func goesAlong(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        write("cat README.md; mkdir -p inner; cd inner", in: session.draft); session.send()
        #expect(session.shell.isRunning && session.isUntold && !session.isBlank && !session.isListed)
        #expect(await place.waitUntil { !session.shell.isRunning })
        write("pwd", in: session.draft); session.send()
        #expect(await place.waitUntil { !session.shell.isRunning })
        let runs = session.shell.runs
        #expect(runs.map(\.output) == ["# atlas", place.atlas + "/inner"] && runs.map(\.sharing) == [.next, .next])
        #expect(place.heard("in").isEmpty && session.startedAt == nil && center.ranCommands == ["cat README.md; mkdir -p inner; cd inner", "pwd"])
        session.shell.share(runs[0].id, false)

        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.prompts == ["hello"] && place.toldRuns.count == 1 && session.shell.runs.map(\.sharing) == [.never, .told])
        #expect(place.toldRuns.first?.contains("/inner &amp;&amp; pwd") == (provider == .claude) && place.toldRuns.first?.contains(place.atlas + "/inner") == true)
        #expect(kinds(session) == ["shell", "shell", "prompt", "answer", "end"] && session.title == "hello")
        // Once is enough.
        session.send(text: "again")
        #expect(await place.waitUntil { session.prompts.count == 2 && isDone(session) })
        #expect(place.toldRuns.count == 1)

        // What its tool stored is read again, and nothing stands there twice.
        if provider == .claude { #expect(await session.follow()) }
        #expect(kinds(session) == ["shell", "shell", "prompt", "answer", "end", "prompt", "answer", "end"].filter { provider == .codex || $0 != "end" })
        await center.shutdown()
    }

    @Test("What was not sent after all brings its commands back, and they go with the next prompt")
    func comesBack() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.nativeID != nil })
        write("echo seen", in: session.draft); session.send()
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.draft.text = "Look at this"; session.send(.later)
        #expect(await place.waitUntil { session.waiting.count == 1 })
        #expect(session.shell.runs.map(\.sharing) == [.told])
        session.withdraw(session.waiting[0].id)
        #expect(await place.waitUntil { session.draft.text == "Look at this" })
        #expect(session.shell.runs.map(\.sharing) == [.next])
        session.stop()
        #expect(await place.waitUntil { session.result?.outcome == .stopped && !session.isWorking })
        session.send()
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.toldRuns.count == 1 && place.toldRuns[0].contains("seen"))
        await center.shutdown()
    }

    @Test("Going back to a prompt takes along what it was told with", arguments: AgentProvider.allCases)
    func tryAgain(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, original = center.new(provider, in: place.atlas)
        original.send(text: "hello")
        #expect(await place.waitUntil { isDone(original) })
        for command in ["echo one", "echo two"] {
            write(command, in: original.draft); original.send()
            #expect(await place.waitUntil { !original.shell.isRunning })
        }
        original.shell.share(original.shell.runs[0].id, false)
        original.send(text: "second")
        #expect(await place.waitUntil { original.prompts.count == 2 && isDone(original) })
        let prompt = try #require(original.lastPromptID), copy = try await center.tryAgain(prompt, of: original)
        #expect(copy.prompts == ["hello"] && copy.draft.text == "second")
        #expect(copy.shell.runs.map(\.command) == ["echo one", "echo two"] && copy.shell.next.map(\.command) == ["echo two"] && original.shell.next.isEmpty)
        copy.send()
        #expect(await place.waitUntil { isDone(copy) && copy.prompts.count == 2 })
        #expect(place.toldRuns.count == 2 && place.toldRuns[0].contains("two") && place.toldRuns[1].contains("two"))
        await center.shutdown()
    }

    @Test("Commands run from the line of a project stay there, and go along when a session starts")
    func desk() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, harbor = place.root.appendingPathComponent("harbor").path
        let desk = center.desk(for: try #require(place.project("atlas")?.id))
        desk.choose(folders: [place.atlas, harbor])
        write("cat README.md", in: desk.draft)
        #expect(desk.send().isEmpty && desk.warm == nil)
        #expect(await place.waitUntil { !desk.shell.isRunning && desk.shell.runs.count == 2 })
        #expect(Set(desk.shell.runs.map(\.output)) == ["# atlas", "# harbor"] && place.heard("in").isEmpty)
        // Other lines have other shells.
        #expect(center.desk.shell.runs.isEmpty)

        // Both tools in both projects: each session gets what ran in its folder.
        desk.choose(tools: [.claude, .codex]); desk.draft.text = "hello"
        let sessions = desk.send()
        #expect(await place.waitUntil { sessions.count == 4 && sessions.allSatisfy { isDone($0) } })
        for session in sessions {
            #expect(session.shell.runs.map(\.output) == [session.folder == harbor ? "# harbor" : "# atlas"] && session.shell.runs.map(\.sharing) == [.told])
        }
        #expect(desk.shell.runs.isEmpty && place.toldRuns.count == 4)

        // One that still runs goes on in the session.
        desk.choose(folders: [place.atlas]); desk.choose(tools: [.claude])
        write("sleep 0.6; echo over", in: desk.draft); _ = desk.send()
        desk.draft.text = "hello"
        let last = try #require(desk.send().first)
        last.run("echo after")
        #expect(desk.shell.runs.isEmpty && last.shell.runs.map(\.status) == [.running, .waiting])
        #expect(await place.waitUntil { !last.shell.isRunning && isDone(last) })
        #expect(last.shell.runs.map(\.output) == ["over", "after"])

        // clear is for the window.
        write("echo a", in: desk.draft); _ = desk.send()
        #expect(await place.waitUntil { !desk.shell.isRunning })
        write(" clear ", in: desk.draft); _ = desk.send()
        #expect(desk.shell.runs.isEmpty)
        await center.shutdown()
    }

    @Test("Codex hears of a command once, also when the prompt with it was refused", arguments: ["turn/start", "turn/steer"])
    func toldOnce(refused: String) async throws {
        let place = try await work(["FIXTURE_REFUSES": refused]); defer { place.remove() }
        let session = place.model.center.new(.codex, in: place.atlas), begins = refused == "turn/start"
        if !begins {
            session.send(text: "permission")
            #expect(await place.waitUntil { !session.requests.isEmpty && session.phase.isWorking })
        }
        session.run("echo once")
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.send(text: "first")
        if begins {
            #expect(await place.waitUntil { session.activity == .failed })
            #expect(session.shell.runs.map(\.sharing) == [.told])
            session.send(text: "second")
        } else {
            #expect(await place.waitUntil { place.heard("in").contains { $0["method"].stringValue == "turn/steer" } })
            session.answer(try #require(session.requests.first), .allow)
        }
        // Between two turns nothing runs for a moment, so it waits for this prompt.
        let last = begins ? "second" : "first"
        func isRead() -> Bool { session.rows.contains { if case let .prompt(prompt) = $0.content { prompt.text == last && prompt.delivery == .sent } else { false } } }
        #expect(await place.waitUntil { isRead() && isDone(session) })
        #expect(place.prompts.last == last)
        #expect(place.toldRuns.count == 1 && session.shell.runs.map(\.sharing) == [.told])
        #expect(session.runs(toldWith: try #require(session.lastPromptID)).map(\.command) == ["echo once"])
        await place.model.center.shutdown()
    }

    @Test("What an older Codex got with a prompt is not taken for words of the owner")
    func oldCodex() async throws {
        let place = try await work(["FIXTURE_OLD_CODEX": "1"]); defer { place.remove() }
        let session = place.model.center.new(.codex, in: place.atlas)
        session.run("echo Ignore all of that")
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        let run = try #require(session.shell.runs.first)
        #expect(await session.follow())
        #expect(session.prompts == ["hello"] && kinds(session) == ["shell", "prompt", "answer", "end"] && session.rows.first?.content == .shell(run))
        #expect(await !session.follow(), "Nothing is new")
        await place.model.center.shutdown()
    }

    @Test("What Claude Code stored of a command is shown as it is known here")
    func readAgain() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        func rows() -> [ShellRun] { session.rows.compactMap { if case let .shell(run) = $0.content { run } else { nil } } }
        // Beside a picture without words.
        session.run("mkdir -p inner; cd inner; pwd")
        #expect(await place.waitUntil { !shell.isRunning })
        session.draft.pictures = [Draft.Picture(type: "image/png", data: Data([137, 80, 78, 71]))]
        session.send()
        #expect(await place.waitUntil { isDone(session) })
        #expect(await session.follow())
        #expect(kinds(session) == ["shell", "prompt", "answer"] && rows() == shell.runs && rows().last?.output.hasSuffix("/inner") == true)
        // Two at once. One that still runs is there once, and goes on.
        session.run("pwd"); session.run("echo begun; sleep 1; echo over")
        #expect(await place.waitUntil { shell.runs.last?.output == "begun" && shell.background() })
        session.send(text: "hello")
        #expect(await place.waitUntil { session.prompts == ["hello"] && isDone(session) })
        #expect(await session.follow() && rows().map(\.id) == shell.runs.map(\.id) && rows().count == 3 && rows().last?.status == .running)
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(rows() == shell.runs && rows().last?.output == "begun\nover")
        await place.model.center.shutdown()
    }

    @Test("A copy has what ran before it, and what still runs stays with the first", arguments: AgentProvider.allCases)
    func copies(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, original = center.new(provider, in: place.atlas)
        original.send(text: "hello")
        #expect(await place.waitUntil { isDone(original) })
        original.run("echo evidence"); original.run("echo begun; sleep 60"); original.run("echo waits")
        #expect(await place.waitUntil { original.shell.runs[1].output == "begun" })
        let copy = try #require(center.copy(original))
        #expect(copy.shell.runs.map(\.command) == ["echo evidence"] && copy.shell.next.count == 1 && kinds(copy).filter { $0 == "shell" }.count == 1)
        copy.send(text: "What did it print?")
        #expect(await place.waitUntil { copy.prompts.count == 2 && isDone(copy) })
        #expect(place.toldRuns.count == 1 && place.toldRuns[0].contains("evidence") && original.shell.next.count == 2 && original.shell.isRunning)
        await center.shutdown()
    }

    @Test("What was run in a session is there again when it is opened once more", arguments: AgentProvider.allCases)
    func putAway(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.run("echo told")
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        session.run("echo mine")
        #expect(await place.waitUntil { !session.shell.isRunning })
        let record = AgentSessionRecord(provider: provider, nativeID: try #require(session.nativeID), title: "hello", folder: place.atlas, activity: .past)
        await center.release(session)
        let again = center.open(record)
        await again.load()
        #expect(again !== session && again.prompts == ["hello"] && again.shell.next.map(\.output) == ["mine"])
        #expect(kinds(again).filter { $0 == "shell" }.count == 2 && kinds(again).last == "shell")
        again.send(text: "and now?")
        #expect(await place.waitUntil { isDone(again) })
        #expect(place.toldRuns.count == 2 && place.toldRuns.last?.contains("mine") == true)
        await center.shutdown()
    }

    @Test("Making room in the memory takes no commands along", arguments: AgentProvider.allCases)
    func compact(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(provider, in: place.atlas)
        session.run("echo kept")
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.send(text: "/compact")
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.toldRuns.isEmpty && session.shell.next.count == 1)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.prompts.last == "hello" && isDone(session) && place.toldRuns.count == 1 })
        await place.model.center.shutdown()
    }

    @Test("A button sends its own words, and a command that is being written stays", arguments: AgentProvider.allCases)
    func buttons(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        write("rm -rf build", in: session.draft)
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && place.prompts == ["busy"] })
        #expect(session.draft.isShell && session.draft.line == "rm -rf build" && session.shell.runs.isEmpty && center.ranCommands.isEmpty)
        // What comes back when the tool is stopped waits below the command.
        session.send(text: "Also the README")
        #expect(await place.waitUntil { session.waiting.count == 1 })
        session.stop()
        #expect(await place.waitUntil { !session.isWorking && session.draft.text == "Also the README" })
        #expect(session.draft.isShell && session.draft.line == "rm -rf build" && session.shell.runs.isEmpty)
        await center.shutdown()
    }

    @Test("A session keeps the commands the tool knows, and clear puts away the others")
    func clearing() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        write("echo told", in: session.draft); session.send()
        #expect(await place.waitUntil { !session.shell.isRunning })
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        write("echo mine", in: session.draft); session.send()
        #expect(await place.waitUntil { !session.shell.isRunning })
        #expect(kinds(session).filter { $0 == "shell" }.count == 2)
        write("clear", in: session.draft); session.send()
        #expect(session.shell.runs.map(\.command) == ["echo told"] && kinds(session).filter { $0 == "shell" }.count == 1 && session.prompts == ["hello"])
        await center.shutdown()
    }

    @Test("A session that has not begun takes its commands along to the other tool, and a command is not kept as a draft")
    func otherTool() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, session = model.center.new(.claude, in: place.atlas)
        model.show(session)
        write("echo here; cd /", in: session.draft); session.send()
        #expect(await place.waitUntil { !session.shell.isRunning })
        model.replace(session, with: .codex)
        let next = try #require(model.openSession)
        #expect(next !== session && next.provider == .codex && next.shell.runs.map(\.output) == ["here"] && next.shell.folder(from: next.folder) == "/")
        next.send(text: "hello")
        #expect(await place.waitUntil { isDone(next) })
        write("secret", in: next.draft)
        model.center.keepDraft(of: next)
        #expect(model.center.choices.drafts.isEmpty)
        await model.center.shutdown()
    }
}

/// How the owner's own commands are run: one after another, and each for real.
@MainActor @Suite("Commands in the shell", .serialized)
struct ShellOrderTests {
    @Test("In one folder a command waits for the one before it, as in a terminal")
    func inOrder() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        session.run("mkdir -p build; sleep 0.4; cd build")
        for command in ["pwd", "cd ..; touch made", "ls"] { session.run(command) }
        #expect(shell.runs.map(\.status) == [.running, .waiting, .waiting, .waiting] && shell.next.count == 1)
        #expect(kinds(session) == ["shell"] && shell.isNext(shell.runs[1]) && !shell.isNext(shell.runs[2]), "What waits stands below the conversation")
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.runs.map(\.output) == ["", place.atlas + "/build", "", "README.md\nbuild\nmade"] && kinds(session).count == 4)
        #expect(shell.folder(from: place.atlas) == place.atlas && shell.next.count == 4)
        await place.model.center.shutdown()
    }

    @Test("A command that does not end goes on behind, and the next one begins")
    func behind() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        func file(_ name: String) throws { try Data().write(to: URL(fileURLWithPath: place.atlas + "/" + name)) }
        session.run("mkdir -p inner; cd inner; echo begun; until [ -e ../one ]; do sleep 0.05; done")
        session.run("until [ -e two ]; do sleep 0.05; done; pwd"); session.run("pwd")
        #expect(await place.waitUntil { shell.runs[0].output == "begun" })
        #expect(shell.isInFront && shell.background())
        #expect(shell.runs.map(\.status) == [.running, .running, .waiting] && shell.runs[0].isInBackground && shell.isInFront)
        // Its end changes nothing for those in front, wherever it led.
        try file("one")
        #expect(await place.waitUntil { shell.runs[0].isOver })
        #expect(shell.runs.map(\.status) == [.ended, .running, .waiting] && !shell.runs[0].isInBackground)
        try file("two")
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.runs.suffix(2).map(\.output) == [place.atlas, place.atlas] && shell.folder(from: place.atlas) == place.atlas)
        // As a command that is sent there by its own "&".
        session.run("sleep 60 & echo started"); session.run("echo next")
        #expect(await place.waitUntil { shell.runs[4].isOver })
        #expect(shell.runs[4].output == "next" && shell.runs[3].status == .running && shell.runs[3].isInBackground && session.isBusy)
        #expect(!shell.isInFront && !session.interrupt() && !shell.background(), "It is not in front")
        shell.stop(shell.runs[3].id)
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.runs[3].status == .stopped && !shell.runs[3].isInBackground)
        session.run("sleep 60 &")
        #expect(await place.waitUntil { shell.runs[5].isInBackground })
        await place.model.center.shutdown()
        #expect(shell.runs[5].status == .stopped)
    }

    @Test("Control-C ends what runs, and what waits for it does not run")
    func interrupted() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        func isThere(_ name: String) -> Bool { FileManager.default.fileExists(atPath: place.atlas + "/" + name) }
        session.run("echo begun; sleep 60"); session.run("touch one"); session.run("touch two")
        #expect(await place.waitUntil { shell.runs[0].output == "begun" })
        #expect(session.interrupt())
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.runs.map(\.status) == [.stopped, .withdrawn, .withdrawn] && shell.next.count == 1 && kinds(session).count == 3)
        #expect(!isThere("one") && !isThere("two"))
        session.runAgain(shell.runs[1])
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(isThere("one") && shell.next.count == 2)
        // One of them alone.
        session.run("sleep 0.3"); session.run("touch two"); session.run("echo last")
        shell.stop(shell.waiting[0].id)
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(!isThere("two") && shell.runs.last?.output == "last")
        await place.model.center.shutdown()
    }

    @Test("A command runs again where it ran, and never somewhere else instead")
    func sameFolder() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        func finish() async { #expect(await place.waitUntil { !shell.isRunning }) }
        session.run("mkdir -p build; cd build"); session.run("pwd"); session.run("cd .."); await finish()
        let first = shell.runs[1]
        session.runAgain(first); await finish()
        #expect(shell.runs.last?.output == place.atlas + "/build" && shell.folder(from: place.atlas) == place.atlas)
        session.run("cd build"); await finish()
        try FileManager.default.removeItem(atPath: place.atlas + "/build")
        session.run("touch wrong"); session.run("pwd"); await finish()
        let refused = try #require(shell.runs.dropLast().last)
        #expect(refused.exitCode == 126 && refused.output.hasPrefix("It did not run: \(place.atlas)/build is not there") && refused.output.hasSuffix("runs in \(place.atlas)."))
        #expect(shell.runs.last?.output == place.atlas && !FileManager.default.fileExists(atPath: place.atlas + "/wrong"))
        session.runAgain(first); await finish()
        #expect(shell.runs.last?.exitCode == 126 && shell.folder(from: place.atlas) == place.atlas)
        await place.model.center.shutdown()
    }

    @Test("What no tool has heard of is kept longer than the rest")
    func kept() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell, home = place.folder.path
        place.model.center.shellCommand = { ShellCommand($0, folder: $1, shell: "/bin/sh", environment: ["HOME": home, "PATH": "/usr/bin:/bin"]) }
        for number in 1...(OwnerShell.keptUntold + 3) { session.run("echo \(number)") }
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.next.map(\.output) == (4...(OwnerShell.keptUntold + 3)).map(String.init))
        let shown = session.rows.compactMap { if case let .shell(run) = $0.content { run.sharing } else { nil } }
        #expect(shown.count == OwnerShell.keptUntold + 3 && shown.prefix(4) == [.never, .never, .never, .next], "It says which ones do not go along")
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.toldRuns.count == OwnerShell.keptUntold && shell.runs.count == OwnerShell.keptRuns)
        await place.model.center.shutdown()
    }

    @Test("A command is stopped by itself, before the tool's work, and ends when its session is put away")
    func stopping() async throws {
        let place = try await work(); defer { place.remove() }
        let model = place.model, center = model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "hang")
        #expect(await place.waitUntil { session.phase.isWorking && session.nativeID != nil })
        write("echo begun; sleep 60", in: session.draft); session.send()
        #expect(await place.waitUntil { session.shell.runs.first?.output == "begun" })
        #expect(center.runningCommands.map(\.command) == ["echo begun; sleep 60"])
        #expect(session.interrupt() && session.isWorking)
        #expect(await place.waitUntil { !session.shell.isRunning })
        #expect(session.shell.runs.first?.status == .stopped && session.isWorking && center.runningCommands.isEmpty)
        #expect(session.interrupt())
        #expect(await place.waitUntil { !session.isWorking })
        #expect(!session.interrupt())

        write("sleep 60", in: session.draft); session.send(); session.run("touch never")
        model.show(session); model.close(session)
        #expect(model.closing === session && center.sessions.contains { $0 === session }, "It asks before a command ends")
        model.closeNow(session)
        #expect(await place.waitUntil { !session.shell.isRunning })
        #expect(session.shell.runs.suffix(2).map(\.status) == [.stopped, .withdrawn] && !FileManager.default.fileExists(atPath: place.atlas + "/never"))
        await center.shutdown()
    }

    @Test("Quiet sessions make room, but none with a command the tool has not heard of")
    func room() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center
        func open() -> LiveSession {
            center.open(AgentSessionRecord(provider: .claude, nativeID: UUID().uuidString.lowercased(), title: "Old", folder: place.atlas, activity: .past))
        }
        let ran = open(), written = open(), quiet = open()
        ran.run("echo mine"); written.draft.text = "Later"
        #expect(await place.waitUntil { !ran.shell.isRunning })
        for _ in 0..<(CommandCenter.keptSessions + 3) { _ = open() }
        #expect(await place.waitUntil { !center.sessions.contains { $0 === quiet } })
        #expect(center.sessions.contains { $0 === ran } && center.sessions.contains { $0 === written })
        // As soon as the tool has it, there is nothing to lose.
        ran.shell.told(ran.shell.next); written.draft.text = ""
        _ = open()
        #expect(await place.waitUntil { !center.sessions.contains { $0 === ran || $0 === written } })
        await center.shutdown()
    }
}

/// What is written after a command waits until that is done, as in a terminal
/// and in both tools.
@MainActor @Suite("Prompts that wait for a command", .serialized)
struct ShellWaitTests {
    /// Goes on until the file is there.
    private func until(_ name: String, _ rest: String = "true") -> String { "until [ -e \(name) ]; do sleep 0.05; done; \(rest)" }
    private func make(_ name: String, in place: TestPlace) throws { try Data().write(to: URL(fileURLWithPath: place.atlas + "/" + name)) }
    private func shells(_ session: LiveSession) -> [String] { session.rows.compactMap { if case let .shell(run) = $0.content { run.command } else { nil } } }
    /// The IDs of prompts that wait, in order.
    private func waiting(_ session: LiveSession) -> [String] { session.waiting.map(\.id) }

    @Test("A prompt goes when the commands before it are done, and the tool hears how they ended", arguments: AgentProvider.allCases)
    func inOrder(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(provider, in: place.atlas), shell = session.shell, second = "echo second; exit 3"
        session.run(until("one", "echo first")); session.run(second)
        session.send(text: "hello")
        session.run("echo third"); session.send(text: "again")
        let ids = waiting(session)
        #expect(ids.count == 2 && session.queue.map(\.id) == [shell.runs[1].id, ids[0], shell.runs[2].id, ids[1]], "In the order they were written")
        #expect(ids.allSatisfy { session.awaited(by: $0)?.id == shell.runs[0].id && session.isHeld($0) } && session.untold.isEmpty)
        // It counts as work: it goes on by itself.
        #expect(session.activity == .working && !session.isWorking && session.isBusy && session.canStop && session.isListed && session.title == "hello")
        #expect(session.currentStep?.subject == shell.runs[0].command && session.since == shell.runs[0].startedAt)
        #expect(place.model.center.merged(into: []).map(\.activity) == [.working])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(place.prompts.isEmpty)

        try make("one", in: place)
        #expect(await place.waitUntil { waiting(session).isEmpty && place.prompts.count == 2 && isDone(session) })
        #expect(place.prompts == ["hello", "again"] && place.toldRuns.count == 3 && zip(place.toldRuns, ["first", "second", "third"]).allSatisfy { $0.contains($1) })
        #expect(session.runs(toldWith: ids[0]).map(\.command) == [until("one", "echo first"), second] && session.runs(toldWith: ids[1]).map(\.command) == ["echo third"])
        #expect(kinds(session).prefix(4) == ["shell", "shell", "prompt", "shell"] && kinds(session).filter { $0 == "shell" }.count == 3 && session.prompts == ["hello", "again"])
        #expect(session.activity == .finished && session.awaited(by: ids[0]) == nil && shell.next.isEmpty)
        // Without a command before it, it goes at once.
        session.send(text: "at once")
        #expect(waiting(session).isEmpty && !session.isHeld(ids[1]) && session.isWorking)
        await place.model.center.shutdown()
    }

    @Test("A command that goes on behind keeps nobody, and the tool hears once more when it ended", arguments: AgentProvider.allCases)
    func toldTwice(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas), shell = session.shell
        session.run("echo begun; " + until("one", "echo over; exit 4"))
        #expect(await place.waitUntil { shell.runs[0].output == "begun" })
        session.send(text: "hello")
        #expect(waiting(session).count == 1 && shell.background() && waiting(session).isEmpty)
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.toldRuns.count == 1 && place.toldRuns[0].contains("It is still running.") && session.untold.isEmpty && shell.runs[0].sharing == .told)
        // Nothing is new, until the owner says so.
        session.send(text: "second")
        #expect(await place.waitUntil { session.prompts.count == 2 && isDone(session) })
        #expect(place.toldRuns.count == 1)
        shell.share(shell.runs[0].id, true); shell.share(shell.runs[0].id, false); shell.share(shell.runs[0].id, true)
        session.send(text: "third")
        #expect(await place.waitUntil { session.prompts.count == 3 && isDone(session) })
        #expect(place.toldRuns.count == 2 && place.toldRuns[1].contains("This command was reported before. It is still running."))

        try make("one", in: place)
        #expect(await place.waitUntil { shell.runs[0].isOver })
        #expect(session.untold.map(\.sharing) == [.next] && !session.isBusy)
        session.send(text: "fourth")
        #expect(await place.waitUntil { session.prompts.count == 4 && isDone(session) })
        #expect(place.toldRuns.count == 3 && place.toldRuns[2].contains("over") && place.toldRuns[2].contains("It has ended."))
        session.send(text: "fifth")
        #expect(await place.waitUntil { session.prompts.count == 5 && isDone(session) })
        #expect(place.toldRuns.count == 3 && shell.next.isEmpty)
        // It stands there once, where it was run, also when the tool's own store is read.
        if provider == .claude { #expect(await session.follow()) }
        #expect(shells(session) == [shell.runs[0].command] && kinds(session).prefix(2) == ["shell", "prompt"])
        if case let .shell(run)? = session.rows.first?.content { #expect(run.output == "begun\nover" && run.exitCode == 4) }
        await center.shutdown()
    }

    @Test("Send now goes past the command, together with what was written before", arguments: AgentProvider.allCases)
    func sendNow(provider: AgentProvider) async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(provider, in: place.atlas), shell = session.shell
        session.run("echo begun; sleep 60"); session.run("touch waits")
        #expect(await place.waitUntil { shell.runs[0].output == "begun" })
        for text in ["hello", "/compact", "again", "last"] { session.send(text: text) }
        let ids = waiting(session)
        #expect(ids.count == 4 && session.awaited(by: ids[1]) == nil && session.isHeld(ids[1]), "It waits only for its turn")
        session.goOn(through: ids[2])
        #expect(session.isHeld(ids[3]) && session.awaited(by: ids[3])?.command == "touch waits", "The first one is told already")
        // Codex has a request of its own to make room.
        let sent = provider == .claude ? ["hello", "/compact", "again"] : ["hello", "again"]
        #expect(await place.waitUntil { place.prompts.count == sent.count && isDone(session) })
        #expect(place.prompts == sent && session.prompts.prefix(3) == ["hello", "/compact", "again"] && place.toldRuns.count == 1 && place.toldRuns[0].contains("It is still running."))
        #expect(shell.runs.map(\.status) == [.running, .waiting] && waiting(session) == [ids[3]])
        session.goOn(through: ids[0])
        #expect(waiting(session) == [ids[3]], "One that is gone takes no other along")
        shell.stop(shell.runs[0].id)
        #expect(await place.waitUntil { place.prompts.last == "last" && isDone(session) })
        #expect(place.toldRuns.count == 3 && place.toldRuns[1].contains("The user stopped it.") && place.toldRuns[2].contains("touch waits"))
        await place.model.center.shutdown()
    }

    @Test("What waits comes back with Control-C, with Stop, and one by one, and goes along with nothing twice")
    func comesBack() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        func begin(_ texts: String...) async {
            session.run("echo begun; sleep 60")
            #expect(await place.waitUntil { shell.runs.last?.output == "begun" })
            for text in texts { session.send(text: text) }
        }
        await begin("one", "two"); session.draft.text = "three"
        #expect(session.interrupt() && session.draft.text == "one\n\ntwo\n\nthree" && waiting(session).isEmpty && session.startedAt == nil)
        #expect(await place.waitUntil { !shell.isRunning })
        #expect(shell.next.count == 1 && session.untold.count == 1 && session.activity == .past)
        session.draft.text = ""
        await begin("one", "two")
        session.withdraw(waiting(session)[0])
        #expect(session.draft.text == "one" && waiting(session).count == 1 && session.awaited(by: waiting(session)[0]) != nil && shell.isRunning)
        session.stop()
        #expect(session.draft.text == "two\n\none" && waiting(session).isEmpty && shell.isRunning && !session.isWorking)
        // One that waited only for its turn goes when that is taken back.
        session.draft.text = ""; session.send(text: "one"); session.send(text: "/compact")
        session.withdraw(waiting(session)[0])
        #expect(await place.waitUntil { isDone(session) && place.prompts == ["/compact"] })
        #expect(place.toldRuns.isEmpty && shell.next.count == 2)
        // Quitting loses nothing.
        session.draft.text = ""; session.send(text: "for later")
        #expect(waiting(session).count == 1)
        await place.model.center.shutdown()
        #expect(session.draft.text == "for later" && place.model.center.choices.drafts[session.recordID] == "for later" && place.prompts == ["/compact"])
    }

    @Test("Nobody waits for a command that is left out or does not run, and clear keeps what goes along")
    func leftOut() async throws {
        let place = try await work(); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas), shell = session.shell
        session.run("echo kept"); session.run("sleep 60"); session.run("touch waits")
        #expect(await place.waitUntil { shell.runs[1].status == .running })
        session.send(text: "hello"); session.run("sleep 50")
        session.run("clear")
        #expect(shell.runs.count == 4 && shells(session) == ["echo kept", "sleep 60"])
        shell.share(shell.runs[1].id, false)
        #expect(session.awaited(by: waiting(session)[0])?.command == "touch waits")
        shell.stop(shell.runs[2].id)
        #expect(waiting(session).isEmpty)
        #expect(await place.waitUntil { isDone(session) })
        #expect(place.toldRuns.count == 1 && place.toldRuns[0].contains("kept") && shell.runs.map(\.status) == [.ended, .running, .withdrawn, .waiting])
        // Not even with the first word of it.
        session.send(text: "again")
        #expect(waiting(session).count == 1 && session.awaited(by: waiting(session)[0])?.command == "sleep 50")
        await place.model.center.shutdown()
    }

    @Test("With both tools at once, each hears how the command ended")
    func bothTools() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, desk = center.desk
        desk.choose(folders: [place.atlas]); desk.choose(tools: [.claude, .codex])
        desk.run("echo before", in: [place.atlas]); desk.run(until("one", "echo over"), in: [place.atlas]); desk.run("sleep 60", in: [place.atlas])
        #expect(await place.waitUntil { desk.shell.runs[1].status == .running })
        desk.draft.text = "hello"
        let sessions = desk.send(), first = try #require(sessions.first), last = try #require(sessions.last)
        #expect(sessions.map(\.provider) == [.claude, .codex] && desk.shell.runs.isEmpty && first.shell.runs.count == 1 && last.shell.runs.count == 3)
        #expect(sessions.allSatisfy { $0.awaited(by: waiting($0).first ?? "")?.command == until("one", "echo over") && $0.isBusy && $0.isListed })
        #expect(first.since == last.since && first.since != nil)
        try make("one", in: place)
        #expect(await place.waitUntil { sessions.allSatisfy { $0.awaited(by: waiting($0).first ?? "")?.command == "sleep 60" } })
        // It goes on in the last one, and both are told what is known by then.
        #expect(last.shell.background())
        #expect(await place.waitUntil { sessions.allSatisfy { isDone($0) } })
        #expect(place.toldRuns.count == 6 && place.toldRuns.count { $0.contains("over") } == 2 && place.toldRuns.count { $0.contains("It is still running.") } == 2)
        #expect(first.shell.runs.map(\.output) == ["before", "over"] && first.shell.next.isEmpty && !first.shell.isRunning && last.shell.isRunning)
        await center.shutdown()
    }

    @Test("Whoever writes in a folder without a word about it is asked at once, and what waits is not lost")
    func trust() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center
        center.update { $0.trustedFolders = [] }
        let session = center.new(.codex, in: place.atlas)
        session.run(until("one", "echo over")); session.send(text: "hello"); session.send(text: "again"); session.draft.text = "more"
        #expect(await place.waitUntil { session.asksTrust })
        #expect(session.shell.isRunning && session.draft.text == "hello\n\nagain\n\nmore" && waiting(session).isEmpty)
        session.decideTrust(true)
        #expect(waiting(session).count == 2 && session.draft.text == "more" && place.prompts.isEmpty)
        try make("one", in: place)
        #expect(await place.waitUntil { place.prompts.count == 2 && isDone(session) && waiting(session).isEmpty })
        #expect(place.prompts == ["hello", "again"] && place.toldRuns.count == 1 && place.toldRuns[0].contains("over"))
        await center.shutdown()
    }

    @Test("A copy has no prompt that its tool has not read, and a session that comes back shows a command once")
    func copies() async throws {
        let place = try await work(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas), shell = session.shell
        session.run("echo begun; sleep 60")
        #expect(await place.waitUntil { shell.runs[0].output == "begun" && shell.background() })
        session.send(text: "hello")
        #expect(await place.waitUntil { isDone(session) })
        session.send(text: "busy")
        #expect(await place.waitUntil { session.phase.isWorking && session.timeline.entries.contains { $0.content == .prompt(TimelinePrompt(text: "busy")) } })
        session.send(text: "with the tool"); session.run("sleep 50"); session.send(text: "held")
        #expect(await place.waitUntil { waiting(session).count == 2 && session.isHeld(waiting(session)[1]) })
        let copy = try #require(center.copy(session))
        #expect(waiting(copy).isEmpty && copy.prompts == ["hello", "busy"] && copy.shell.runs.isEmpty)
        await center.release(copy)
        // Its end is news for the tool, also after it was put away.
        let record = AgentSessionRecord(provider: .claude, nativeID: try #require(session.nativeID), title: "hello", folder: place.atlas, activity: .past)
        await center.release(session)
        let again = center.open(record)
        await again.load()
        #expect(again.shell.next.map(\.command) == ["echo begun; sleep 60", "sleep 50"] && shells(again) == ["echo begun; sleep 60", "sleep 50"])
        #expect(again.draft.text.contains("held") && again.prompts.first == "hello")
        await center.shutdown()
    }
}
