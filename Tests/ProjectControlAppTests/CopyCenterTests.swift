import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Sessions on this Mac that each work on a branch and in a folder of their own:
/// how they begin, what the owner sees of their work, and how it comes into the
/// project.
@Suite("Sessions with a branch of their own", .timeLimit(.minutes(10)))
@MainActor
struct CopyCenterTests {
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }

    /// Writes into the line of a project, with a branch of its own chosen, and
    /// waits until the session is done.
    private func begin(_ place: TestPlace, _ text: String, in name: String = "atlas", with tool: AgentProvider = .claude) async throws -> (session: LiveSession, copy: WorkCopy) {
        let copies = place.model.copies!, center = place.model.center, desk = center.desk(for: place.project(name)?.id), before = Set(copies.state.copies.map(\.id))
        desk.offer([place.root.appendingPathComponent(name).path]); desk.choose(tools: [tool])
        copies.choose(.copy, for: desk)
        desk.draft.text = text
        #expect(copies.send(desk) && desk.draft.isEmpty)
        try #require(await place.waitUntil { copies.making.isEmpty && copies.state.copies.contains { !before.contains($0.id) } })
        let copy = try #require(copies.state.copies.first { !before.contains($0.id) })
        try #require(await place.waitUntil { copies.sessions(in: copy).first.map(isDone) ?? false })
        await copies.look(copy.id)
        return (copies.sessions(in: copy)[0], try #require(copies.state[copy.id]))
    }

    @Test("A prompt gets a branch and a folder of its own, its session is told so, and it belongs to its project", arguments: AgentProvider.allCases)
    func beginning(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, copies = model.copies!, center = model.center, atlas = try #require(place.project("atlas")).id, desk = center.desk(for: atlas)
        desk.offer([place.atlas]); desk.draft.text = "half a thought"; desk.keepWarm()
        #expect(desk.warm != nil && desk.place == .folder)
        copies.choose(.copy, for: desk)
        #expect(desk.warm == nil && desk.place == .copy && copies.isChosen(for: desk))
        await copies.renewChecks(for: desk)
        #expect(copies.checks[place.atlas]?.canRun == true && copies.checks[place.atlas]?.place.start.contains("last commit of “main”") == true)

        center.update { $0.change(atlas) { $0.instructions = "Use tabs" } }
        let (session, copy) = try await begin(place, "commit map", with: tool)
        #expect(session.folder == copy.folder && session.provider == tool && copy.session == session.nativeID && copy.branch.hasPrefix(tool.rawValue + "/commit-map-"))
        #expect(copy.root.hasPrefix(copies.home.path) && copy.origin == place.atlas && model.openSession === session)
        #expect(try String(contentsOfFile: copy.folder + "/map.txt", encoding: .utf8) == "by map\n" && !FileManager.default.fileExists(atPath: place.atlas + "/map.txt"))
        // It is one of the project's sessions, though its folder lies elsewhere.
        #expect(model.sessions.project(in: session.folder)?.id == atlas && center.origin(of: session.folder) == place.atlas)
        #expect(await place.waitUntil { place.project("atlas")?.sessions.contains { $0.nativeID == session.nativeID } == true })
        // What it is told beside the prompt.
        let hello = place.heard("in").compactMap { ($0["request"]["appendSystemPrompt"].stringValue ?? $0["params"]["developerInstructions"].stringValue) }.first { $0.contains(copy.branch) }
        let told = try #require(hello)
        #expect(told.contains("Stay in this folder") && told.contains("on the branch `\(copy.branch)`") && told.contains("“atlas”") && told.contains("Use tabs"))
        #expect(place.sent == ["commit map"])

        let work = try #require(copies.sight(copy.id).work)
        #expect(work.count == 1 && work.files.map(\.path) == ["map.txt"] && work.uncommitted == 0 && work.target == "main" && !work.isHome && copies.hasOpenWork(copy))
        #expect(copies.words(about: AgentSessionRecord(provider: tool, nativeID: session.nativeID ?? "", title: "", folder: session.folder, activity: .past))?.contains("1 commit, 1 file not taken in yet") == true)
        // The project works like this from now on, until the owner chooses again.
        #expect(copies.usualPlace(in: place.atlas) == .copy && desk.place == .copy && copies.usualPlace(in: place.root.appendingPathComponent("harbor").path) == .folder)
        copies.choose(.folder, for: desk)
        desk.draft.text = "hello"
        #expect(!copies.send(desk) && desk.send().count == 1 && copies.usualPlace(in: place.atlas) == .folder)
        await center.shutdown()

        // After a restart it is all there, and its work is read again.
        let next = place.restart()
        try await next.open(place.store)
        #expect(next.copies.state[copy.id]?.session == session.nativeID)
        #expect(await place.waitUntil { next.copies.sight(copy.id).work?.count == 1 })
        await next.center.shutdown()
    }

    @Test("Its work goes into the project when the owner says so, its folder goes, and it can go on later")
    func home() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let model = place.model, copies = model.copies!, center = model.center
        let (session, copy) = try await begin(place, "commit map")
        copies.askToTakeIn(copy.id)
        #expect(await place.waitUntil { copies.takingIn != nil })
        #expect(copies.takingIn?.needsAuthor == false && copies.takingIn?.title == "commit map" && copies.takingIn?.work.count == 1)
        copies.takingIn = nil
        #expect(await copies.takeIn(copy.id, "", asOne: false))
        #expect(try await place.git(["log", "--format=%an: %s"], in: "atlas") == "Tests: Add map\nTests: fixture")
        #expect(copies.sight(copy.id).work?.isHome == true && copies.sight(copy.id).done == "It is in “main” now. Nothing was pushed." && !copies.hasOpenWork(copy))
        #expect(copies.state[copy.id]?.homeBranch == "main" && copies.state[copy.id]?.homeTip != nil)
        #expect(copies.words(about: AgentSessionRecord(provider: .claude, nativeID: session.nativeID ?? "", title: "", folder: session.folder, activity: .past))?.hasSuffix("all of it is in main") == true)

        // The folder goes, and the owner still reads the conversation.
        model.show(session)
        #expect(await copies.putAway(copy.id, .tidies))
        #expect(!FileManager.default.fileExists(atPath: copy.root) && copies.state[copy.id]?.isThere == false)
        #expect(try await place.git(["branch", "--format=%(refname:short)"], in: "atlas") == "main")
        let again = try #require(model.openSession)
        #expect(again !== session && again.nativeID == session.nativeID && again.folder == copy.folder)
        #expect(await copies.restore(copy.id))
        #expect(try String(contentsOfFile: copy.folder + "/map.txt", encoding: .utf8) == "by map\n")
        // What is not committed goes in as a commit of the owner's.
        again.send(text: "write key")
        #expect(await place.waitUntil { isDone(again) })
        await copies.look(copy.id)
        #expect(copies.sight(copy.id).work?.uncommitted == 1 && copies.state[copy.id].map(copies.hasOpenWork) == true)
        #expect(await copies.takeIn(copy.id, "Add the key", asOne: true))
        #expect(try await place.git(["log", "-1", "--format=%an: %s"], in: "atlas") == "Ada Lovelace: Add the key")
        #expect(try await place.git(["status", "--porcelain"], in: "atlas").isEmpty)
        await center.shutdown()
    }

    @Test("Where both changed the same places nothing is changed, and its session gets to solve it")
    func conflicts() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let copies = place.model.copies!
        let (session, copy) = try await begin(place, "commit map")
        try Data("mine\n".utf8).write(to: URL(fileURLWithPath: place.atlas + "/map.txt"))
        // A file of the owner's that is in the way is never written over.
        #expect(await !copies.takeIn(copy.id, "", asOne: false))
        #expect(try String(contentsOfFile: place.atlas + "/map.txt", encoding: .utf8) == "mine\n")
        guard case .refused? = copies.sight(copy.id).problem else { return #expect(Bool(false), "\(String(describing: copies.sight(copy.id).problem))") }
        for arguments in [["add", "."], ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-q", "-m", "Mine"]] { try await place.git(arguments, in: "atlas") }
        #expect(await !copies.takeIn(copy.id, "Draw the map anew", asOne: false))
        guard case let .conflicts(files, target)? = copies.sight(copy.id).problem else { return #expect(Bool(false), "\(String(describing: copies.sight(copy.id).problem))") }
        #expect(files == ["map.txt"] && target == "main")
        #expect(try await place.git(["log", "-1", "--format=%s"], in: "atlas") == "Mine")
        #expect(try await place.git(["status", "--porcelain"], in: "atlas").isEmpty)
        try draw("copy-conflict", SessionPage(model: place.model, session: session))
        // What the commit was to say is not lost.
        copies.askToTakeIn(copy.id)
        #expect(await place.waitUntil { copies.takingIn != nil })
        #expect(copies.takingIn?.title == "Draw the map anew")
        copies.takingIn = nil
        #expect(await copies.solve(with: target, session))
        #expect(copies.sight(copy.id).problem == nil)
        #expect(await place.waitUntil { isDone(session) && place.sent.count == 2 })
        #expect(place.sent[1].contains("- map.txt: both changes are marked in it") && place.sent[1].contains("`main`"))
        #expect(try await place.git(["rev-parse", "--abbrev-ref", "HEAD"], at: copy.root) == copy.branch)
        #expect(await copies.takeIn(copy.id, "Draw the map anew", asOne: false))
        #expect(try String(contentsOfFile: place.atlas + "/map.txt", encoding: .utf8) == "by both\n")
        #expect(try await place.git(["log", "-1", "--format=%an: %s|%b"], in: "atlas").hasPrefix("Ada Lovelace: Merge branch 'main' into \(copy.branch)|Draw the map anew"))

        // Where both fit after all, its session has nothing to do.
        for arguments in [["add", "."], ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-q", "--allow-empty", "-m", "Later"]] { try await place.git(arguments, in: "atlas") }
        #expect(await copies.solve(with: "main", session))
        #expect(copies.sight(copy.id).done?.contains("nothing was left to solve") == true && place.sent.count == 2)
        await place.model.center.shutdown()
    }

    @Test("Another branch that is open in the project hides nothing, and work that the owner has undone stays")
    func otherBranch() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let copies = place.model.copies!, center = place.model.center
        let (session, copy) = try await begin(place, "commit map")
        let record = AgentSessionRecord(provider: .claude, nativeID: session.nativeID ?? "", title: "", folder: session.folder, activity: .past)
        #expect(await copies.takeIn(copy.id, "", into: "main", asOne: false))
        try await place.git(["switch", "-q", "-c", "other", "HEAD~1"], in: "atlas")
        await copies.look(copy.id)
        #expect(copies.sight(copy.id).work.map { $0.home == "main" && $0.target == "other" } == true && copies.words(about: record)?.hasSuffix("all of it is in main") == true)
        session.send(text: "commit key")
        #expect(await place.waitUntil { isDone(session) && place.sent.count == 2 })
        // The window said another branch than the one that is open now.
        #expect(await !copies.takeIn(copy.id, "", into: "main", asOne: false))
        #expect(copies.sight(copy.id).problem?.localizedDescription.contains("has “other” open now") == true && !FileManager.default.fileExists(atPath: place.atlas + "/key.txt"))
        #expect(await copies.takeIn(copy.id, "", into: "other", asOne: false))
        #expect(["map.txt", "key.txt"].allSatisfy { FileManager.default.fileExists(atPath: place.atlas + "/" + $0) })
        // The owner takes it back in both, so it is only here now.
        for arguments in [["reset", "-q", "--hard", copy.startCommit], ["branch", "-q", "-f", "main", copy.startCommit]] { try await place.git(arguments, in: "atlas") }
        for session in center.sessions { await center.release(session) }
        await copies.tidy(now: Date().addingTimeInterval(8 * 86_400))
        #expect(copies.state[copy.id].map { $0.isThere && copies.hasOpenWork($0) } == true && FileManager.default.fileExists(atPath: copy.root + "/key.txt"))
        await center.shutdown()
    }

    @Test("Git asks who made a commit, once, and work is thrown away only when the owner says so")
    func author() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let copies = place.model.copies!, center = place.model.center
        let (session, copy) = try await begin(place, "write map")
        #expect(await !copies.takeIn(copy.id, "Add the map", asOne: false))
        #expect(copies.sight(copy.id).problem == .needsAuthor)
        copies.askToTakeIn(copy.id)
        #expect(await place.waitUntil { copies.takingIn?.needsAuthor == true })
        try draw("copy-sheet", TakeInSheet(request: try #require(copies.takingIn), copies: copies), size: CGSize(width: 520, height: 420))
        copies.takingIn = nil
        copies.sign(as: GitAuthor(name: "Ada Lovelace", email: "ada@example.invalid"))
        #expect(await copies.takeIn(copy.id, "Add the map", asOne: false))
        #expect(try await place.git(["log", "-1", "--format=%an <%ae>: %s"], in: "atlas") == "Ada Lovelace <ada@example.invalid>: Add the map")
        #expect(center.choices.copies.author?.isUsable == true)

        // While it works, nobody takes its folder away.
        session.send(text: "hang")
        #expect(await place.waitUntil { session.isWorking })
        #expect(await !copies.putAway(copy.id, .throwsAway))
        #expect(copies.sight(copy.id).problem?.localizedDescription.contains("works on this branch now") == true && FileManager.default.fileExists(atPath: copy.root))
        session.stop()
        #expect(await place.waitUntil { !session.isWorking })
        session.send(text: "commit more")
        #expect(await place.waitUntil { isDone(session) })
        await copies.look(copy.id)
        // Nothing that only this branch has goes by itself: the branch stays.
        #expect(await copies.putAway(copy.id, .tidies))
        #expect(!FileManager.default.fileExists(atPath: copy.root))
        #expect(try await place.git(["log", "-1", "--format=%s", copy.ownBranch], in: "atlas") == "Add more")
        #expect(await copies.restore(copy.id))
        #expect(await copies.putAway(copy.id, .throwsAway))
        #expect(!FileManager.default.fileExists(atPath: copy.root))
        #expect(try await place.git(["branch", "--format=%(refname:short)"], in: "atlas") == "main")
        #expect(try await place.git(["log", "--format=%s"], in: "atlas") == "Add the map\nfixture")
        await center.shutdown()
    }

    @Test("What cannot have a branch says why, and the words come back")
    func refused() async throws {
        let place = try await TestPlace.fleet(trusted: false); defer { place.remove() }
        let model = place.model, copies = model.copies!, center = model.center, atlas = try #require(place.project("atlas")).id, desk = center.desk(for: atlas)
        desk.offer([place.atlas])
        copies.choose(.copy, for: desk)
        await copies.renewChecks(for: desk)
        #expect(copies.checks[place.atlas]?.fix == .trust)
        #expect(copies.context(ComposerContext(provider: .claude, settings: SessionSettings(), placeholder: "", change: { _ in }, send: { _ in }), for: desk).blocked?.contains("trust") == true)
        try draw("copy-line-trust", PromptLine(model: model, project: atlas).padding(24), size: CGSize(width: 820, height: 260))
        desk.draft.text = "Fix it"
        #expect(copies.send(desk))
        #expect(await place.waitUntil { copies.refusals[ObjectIdentifier(desk)] != nil })
        #expect(desk.draft.text == "Fix it" && center.sessions.isEmpty && copies.state.copies.isEmpty && copies.usualPlace(in: place.atlas) == .folder)
        center.decideTrust(place.atlas, true)
        await copies.renewChecks(for: desk)
        #expect(copies.checks[place.atlas]?.canRun == true)
        copies.refusals = [:]
        try draw("copy-line", PromptLine(model: model, project: atlas).padding(24), size: CGSize(width: 820, height: 260))
        await center.shutdown()
    }

    @Test("Its page shows how much is there while it works, when it is done, and when its folder is gone")
    func pages() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let model = place.model, copies = model.copies!, center = model.center
        let (session, copy) = try await begin(place, "commit map")
        for name in ["guide", "keys", "legend"] { session.send(text: "commit \(name)"); #expect(await place.waitUntil { isDone(session) }) }
        session.send(text: "write notes")
        #expect(await place.waitUntil { isDone(session) })
        await copies.look(copy.id)
        #expect(copies.sight(copy.id).work.map { ($0.count, $0.uncommitted) } ?? (0, 0) == (4, 1))
        try draw("copy-open", SessionPage(model: model, session: session))
        copies.askToTakeIn(copy.id)
        #expect(await place.waitUntil { copies.takingIn != nil })
        try draw("copy-sheet-many", TakeInSheet(request: try #require(copies.takingIn), copies: copies), size: CGSize(width: 520, height: 520))
        copies.takingIn = nil
        session.send(text: "hang")
        #expect(await place.waitUntil { session.isWorking })
        try draw("copy-working", SessionPage(model: model, session: session))
        session.stop()
        #expect(await place.waitUntil { !session.isWorking })
        #expect(await copies.takeIn(copy.id, "Add the notes", asOne: false))
        try draw("copy-home", SessionPage(model: model, session: session))
        model.show(session)
        #expect(await copies.putAway(copy.id, .tidies))
        let rest = try #require(model.openSession)
        await rest.load()
        #expect(!rest.rows.isEmpty)
        try draw("copy-gone", SessionPage(model: model, session: rest))
        await center.shutdown()
    }

    @Test("Folders whose work is in the project go after a week without use, and all others stay")
    func tidying() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let model = place.model, copies = model.copies!, center = model.center
        let (_, taken) = try await begin(place, "commit map"), (_, open) = try await begin(place, "commit guide"), (_, empty) = try await begin(place, "hello")
        #expect(await copies.takeIn(taken.id, "", asOne: false))
        let later = Date().addingTimeInterval(8 * 86_400)
        // As long as a session of it is open here, a folder stays.
        await copies.tidy(now: later)
        #expect(!copies.state.copies.contains { !$0.isThere })
        for session in center.sessions { await center.release(session) }
        await copies.tidy(now: Date().addingTimeInterval(6 * 86_400))
        #expect(!copies.state.copies.contains { !$0.isThere })
        await copies.tidy(now: later)
        #expect(copies.state[taken.id]?.isThere == false && copies.state[empty.id]?.isThere == false && copies.state[open.id]?.isThere == true)
        #expect(FileManager.default.fileExists(atPath: open.root) && !FileManager.default.fileExists(atPath: taken.root))
        await center.shutdown()
    }

    // MARK: The Manager of one project

    @Test("The Manager of one project divides the work, and each piece gets a branch of its own")
    func pieces() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        try place.introduce()
        let model = place.model, copies = model.copies!, center = model.center, fleet = model.fleet!, atlas = try #require(place.project("atlas")).id, desk = center.desk(for: atlas)
        desk.offer([place.atlas])
        desk.choose(manager: true)
        #expect(desk.asksManager && desk.isForManager && !desk.isForAll && !center.desk.asksManager)
        center.update { $0.change(atlas) { $0.instructions = "Use tabs"; $0.add("The owner likes blue") } }
        desk.draft.text = "How many are open?"
        #expect(desk.send().isEmpty && desk.draft.isEmpty)
        #expect(await place.waitUntil { fleet.orders(about: atlas).first?.step == .planned })
        let asked = try #require(place.heard("asked").first)["projects"].arrayValue ?? [], facts = try #require(asked.first)
        #expect(fleet.orders(about: atlas)[0].plan?.isAnswer == true && asked.count == 1)
        let notes = facts["notes"].arrayValue ?? []
        #expect(facts["instructions"].stringValue == "Use tabs" && notes.map(\.stringValue) == ["The owner likes blue"])
        let snapshot = try #require(place.project("atlas")).project

        desk.draft.text = "map: commit; guide: write; legend: ask"
        #expect(desk.send().isEmpty)
        #expect(await place.waitUntil { fleet.orders(about: atlas).first?.plan?.work.count == 3 })
        let order = fleet.orders(about: atlas)[0]
        // Three at once in one folder would wait for each other.
        #expect(order.place == .copy && order.plan?.work.map(\.title) == ["map", "guide", "legend"] && order.plan?.project == atlas)
        #expect(await place.waitUntil { fleet[order: order.id].map { now in !now.chosen.contains { fleet.place(of: $0, in: now) == .looking } } ?? false })
        try draw("manager-plan", ProjectPage(model: model, project: snapshot))
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions.first.map { $0.count(.done) == 2 && $0.count(.needsOwner) == 1 } ?? false })
        let mission = fleet.missions[0]
        #expect(mission.project == atlas && mission.projects == 1)
        #expect(mission.items.map(\.id.number) == [1, 2, 3] && Set(mission.items.map(\.folder)).count == 3)
        #expect(mission.items.allSatisfy { $0.folder.hasPrefix(copies.home.path) && $0.hasOwnBranch } && copies.copies(of: atlas).count == 3)
        #expect(place.sent.allSatisfy { $0.contains("My command for this project: “map: commit; guide: write; legend: ask”") && $0.contains("Other sessions do the rest of it") })
        // Nothing of it is in the project yet, and Home shows the command there.
        #expect(try await place.git(["log", "--format=%s"], in: "atlas") == "fixture")
        let harbor = try #require(place.project("harbor")).id
        #expect(fleet.shown(about: atlas).count == 1 && fleet.shown(about: harbor).isEmpty)
        for copy in copies.state.copies { await copies.look(copy.id) }
        try draw("manager-mission", ProjectPage(model: model, project: snapshot))
        try draw("manager-home", HomeView(model: model))
        #expect(copies.state.copies.count { copies.hasOpenWork($0) } == 2)

        // A session that is there goes on with its own words.
        let first = try #require(mission.items.first).session
        desk.draft.text = "Go on with that session"
        #expect(desk.send().isEmpty)
        #expect(await place.waitUntil { fleet.orders(about: atlas).first?.plan != nil })
        #expect(fleet.orders(about: atlas)[0].plan?.work.first?.session != nil && first != nil)
        // A tool that is chosen gets the next prompt itself.
        desk.choose(tools: [.codex])
        #expect(!desk.asksManager && !desk.isForManager && desk.shownTools == [.codex])
        await center.shutdown()
    }

    @Test("One command to all projects can give each a branch of its own, and one without Git works in its folder")
    func forAll() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, copies = model.copies!, fleet = model.fleet!, desk = model.center.desk
        #expect(desk.isForAll)
        fleet.choose(.copy, for: desk)
        #expect(fleet.settings.place == .copy && desk.place == .copy)
        desk.draft.text = "atlas: commit; harbor: write"
        #expect(desk.send().isEmpty)
        #expect(await place.waitUntil { fleet.orders.first?.step == .planned })
        let order = fleet.orders[0]
        #expect(order.place == .copy)
        fleet.start(order.id)
        #expect(await place.waitUntil { fleet.missions.first?.isOver == true })
        #expect(copies.state.copies.count == 2 && Set(copies.state.copies.map(\.origin)) == [place.atlas, place.root.appendingPathComponent("harbor").path])
        #expect(!FileManager.default.fileExists(atPath: place.atlas + "/a.txt") && fleet.missions[0].count(.done) == 2)
        // A stopped piece that never began leaves nothing behind.
        await model.center.shutdown()
    }
}

@MainActor
extension TestPlace {
    /// Git knows who the owner is, as on most Macs.
    func introduce() throws {
        let home = folder.appendingPathComponent("git-home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("[user]\n\tname = Ada Lovelace\n\temail = ada@example.invalid\n".utf8).write(to: home.appendingPathComponent(".gitconfig"))
        environment["HOME"] = home.path
    }
}
