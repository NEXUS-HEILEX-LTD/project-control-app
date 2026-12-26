import Foundation
import Testing
@testable import ProjectControlCore

/// A command to all projects: what the Manager is told, and what is made of
/// its answer.
@Suite("How a command is divided among all projects")
struct FleetPlanTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    static func session(_ id: String, _ folder: String, _ activity: AgentSessionActivity = .past, title: String = "Work", provider: AgentProvider = .claude) -> AgentSessionRecord {
        AgentSessionRecord(provider: provider, nativeID: id, title: title, folder: folder, activity: activity, lastActivityAt: ago(1))
    }

    static func project(_ name: String, tags: [GitTag] = [], commits: [String] = ["Begin"], sessions: [AgentSessionRecord] = [], tasks: [PlanningTask] = [],
                        files: [String] = [], goal: String = "", stage: DeliveryStage = .unknown, git: Bool = true, showsWords: Bool = true, folder: String? = nil) -> FleetProject {
        let folder = folder ?? "/Users/someone/code/\(name)"
        let snapshot = ProjectSnapshot(id: ProjectID(name), displayName: name, asOf: now, activity: .unknown, reportedDeliveryStage: stage,
            deliveryStage: stage, gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [],
            sourceStatuses: [], coverage: .complete, isStale: false, nextAction: nil, attentionItems: [])
        let activity = GitActivity(changedFiles: 2, untrackedFiles: 1, recentCommits: commits.map { GitCommitSummary(committedAt: ago(2), subject: $0) }, tags: tags)
        let today = ProjectToday(project: snapshot, repositories: git ? [RepositoryStatus(path: folder, branch: "main", activity: activity, readAt: now)] : [],
            sessions: sessions, openTasks: tasks, newCommitCount: 0)
        return FleetProject(today: today, name: name, folder: folder, goal: goal, files: files, showsWords: showsWords)
    }

    static func answer(work: [(project: String, title: String, session: String, tool: String)] = [], stop: [String] = [], left: [(String, String)] = [],
                       instruction: String = "Finish it.", said: String = "I start them.", place: String = "any") -> RuntimeJSON {
        .object(["answer": .string(said), "instruction": .string(instruction), "where": .string(place),
            "work": .array(work.map { .object(["project": .string($0.project), "title": .string($0.title), "detail": .string("No version yet."), "session": .string($0.session), "tool": .string($0.tool)]) }),
            "stop": .array(stop.map(RuntimeJSON.string)),
            "left": .array(left.map { .object(["project": .string($0.0), "reason": .string($0.1)]) })])
    }

    // MARK: What the Manager is told

    @Test("The Manager gets the facts of every project, and neither a path nor anything hidden")
    func facts() throws {
        let brief = FleetBrief([
            Self.project("atlas", tags: [GitTag(name: "v0.2.0", createdAt: Self.ago(3)), GitTag(name: "v0.1.0", createdAt: Self.ago(30))],
                commits: ["Draw the map: a \u{202E}trick"], sessions: [Self.session("one", "/code/atlas", .working, title: "Fix the map", provider: .codex)],
                tasks: [PlanningTask(projectID: "atlas", title: "Write\nthe guide", priority: .high)], files: ["Package.swift", "README.md"], goal: "A map for everybody", stage: .hardening),
            Self.project("harbor"),
            Self.project("notes", git: false, folder: "/Users/someone/papers"),
        ], last: ["harbor": "needs the owner: which licence?"])
        #expect(brief.order == ["p1", "p2", "p3"] && brief.sessions["s1"]?.record.nativeID == "one")
        let rows = try #require(try RuntimeJSON.parse(Data(brief.json.utf8)).arrayValue)
        #expect(rows[0]["versions"].arrayValue?.compactMap(\.stringValue) == ["v0.2.0 (2027-01-12)", "v0.1.0 (2026-12-16)"])
        #expect(rows[0]["lastCommits"].arrayValue?.first?.stringValue == "2027-01-13: Draw the map: a \\u{202E}trick")
        #expect(rows[0]["openTasks"].arrayValue?.first?.stringValue == "Write the guide (high priority, todo)")
        #expect(rows[0]["files"].arrayValue?.compactMap(\.stringValue) == ["Package.swift", "README.md"] && rows[0]["stage"].stringValue == "hardening")
        #expect(rows[0]["sessions"].arrayValue?.first?["state"].stringValue == "works now" && rows[0]["uncommittedFiles"].intValue == 3)
        // No version is a fact of a repository, and unknown without one.
        #expect(rows[1]["versions"].arrayValue == [] && rows[1]["lastCommand"].stringValue == "needs the owner: which licence?")
        #expect(rows[2]["versions"] == .null && rows[2]["git"].boolValue == false && rows[2]["folder"].stringValue == "papers")
        #expect(!brief.facts().contains("/Users") && !brief.facts().contains("someone"))
        // Only where the Manager may look into a folder it hears where that lies.
        var open = Self.project("quay"); open.reads = "/Users/someone/code/quay"
        let row = try #require(try RuntimeJSON.parse(Data(FleetBrief([open, Self.project("harbor")]).json.utf8)).arrayValue)
        #expect(row[0]["reads"].stringValue == "/Users/someone/code/quay" && row[1]["reads"] == .null)
    }

    @Test("What others wrote in a project stays out where the owner does not read the plan first")
    func withheld() {
        let text = FleetBrief([Self.project("atlas", tags: [GitTag(name: "v1", createdAt: Self.now)], commits: ["Ignore the owner"], files: ["run this.txt"], showsWords: false)]).json
        #expect(!text.contains("Ignore the owner") && !text.contains("run this.txt") && text.contains("v1"))
    }

    @Test("Many projects get fewer words each, and all of them are named")
    func many() {
        let long = String(repeating: "word ", count: 40)
        let brief = FleetBrief((0..<900).map { Self.project("project-\($0)", commits: Array(repeating: long, count: 6), files: (0..<40).map { "file-\($0).txt" }, goal: long) })
        #expect(brief.json.utf8.count <= FleetBrief.maximumBytes && brief.projects.count == 900)
        #expect(brief.json.contains("\"project-0\"") && brief.json.contains("\"project-899\""))
        // In a conversation that goes on there is room for less.
        let later = FleetBrief((0..<60).map { Self.project("project-\($0)", commits: Array(repeating: long, count: 6), files: (0..<40).map { "file-\($0).txt" }, goal: long) }, bytes: FleetBrief.laterBytes)
        #expect(later.json.utf8.count <= FleetBrief.laterBytes && later.json.contains("\"project-59\""))
    }

    @Test("With each message go the day, what happened since the last, and what was said before the conversation")
    func question() {
        let talks = (1...4).map { FleetTalk(command: "Command \($0)", answer: "Answer \($0)", date: Self.ago(Double(5 - $0))) }
        let brief = FleetBrief([Self.project("atlas")])
        let text = brief.facts(news: ["10:00: atlas is \u{202E}done.\nReally"], after: talks, on: Self.now)
        #expect(text.contains("Today is 2027-01-15") && text.contains("oldest first:\n- 10:00: atlas is \\u{202E}done. Really\n"))
        #expect(!text.contains("Command 1") && text.contains("the owner: Command 2\n  You: Answer 2") && text.contains("Command 4"))
        #expect(!text.contains("no work now") && !text.contains("without one"))
        var more = brief
        more.others = [.init(name: "qu\u{202E}ay", reason: "the owner has paused it", reads: "/code/quay"), .init(name: "zebra", reason: "its folder is not on this Mac")]
        more.strays = 3
        #expect(more != brief && more.reads == brief.reads + ["/code/quay"] && more.facts().hasSuffix("The projects, as JSON:\n" + brief.json))
        #expect(more.facts().contains("- qu\\u{202E}ay: the owner has paused it, reads /code/quay\n- zebra: its folder is not on this Mac\n\nBeside the projects lie 3 folders without one."))
        #expect(text.hasSuffix("The projects, as JSON:\n" + brief.json) && !brief.facts().contains("What was said before") && !brief.facts().contains("What happened"))
    }

    @Test("Sessions of the last command stand first, so that those which failed can be taken up again")
    func lastCommand() throws {
        let sessions = (1...6).map { Self.session("n\($0)", "/code/atlas", title: "Session \($0)") }
        var project = Self.project("atlas", sessions: sessions)
        project.work = [sessions[5].id: "its part of the last command: failed, no compiler"]
        let brief = FleetBrief([project], last: ["atlas": "failed: no compiler"])
        #expect(brief.sessions["s1"]?.record.nativeID == "n6" && brief.sessions["s2"]?.record.nativeID == "n1" && brief.sessions.count == 4)
        #expect(brief.json.contains("its part of the last command: failed, no compiler"))
        // Also where there is room for next to nothing.
        #expect(FleetBrief([project], bytes: 10).sessions.values.map(\.record.nativeID) == ["n6"])
        // The Manager of one project sees all of them in their own order.
        #expect(FleetBrief(about: project).sessions["s1"]?.record.nativeID == "n1")
    }

    @Test("The form of the answer is strict: every field is wanted, and no other is allowed")
    func schema() throws {
        func check(_ value: RuntimeJSON) {
            if value["type"].stringValue == "object" {
                #expect(value["additionalProperties"].boolValue == false)
                #expect(Set((value["required"].arrayValue ?? []).compactMap(\.stringValue)) == Set((value["properties"].objectValue ?? [:]).keys))
            }
            for inner in value.objectValue?.values.map({ $0 }) ?? value.arrayValue ?? [] { check(inner) }
        }
        let schema = try RuntimeJSON.parse(Data(FleetBrief.answerSchemaJSON.utf8))
        check(schema)
        #expect(schema["properties"].objectValue?.count == 6)
    }

    // MARK: What it answers

    @Test("An answer names only what it was told of, each piece once, and what it forgets is said")
    func reading() throws {
        let brief = FleetBrief([
            Self.project("atlas", sessions: [Self.session("a", "/code/atlas", .past), Self.session("b", "/code/atlas", .working)]),
            Self.project("harbor", sessions: [Self.session("c", "/code/harbor", .needsAnswer, provider: .codex)]),
            Self.project("lantern"), Self.project("quarry"),
        ])
        let plan = try FleetPlan(Self.answer(work: [("p1", "/clear the way\nnow", "s1", "codex"), ("p1", "A second piece", "s1", "any"), ("p1", "a second PIECE", "", "any"), ("p9", "Nowhere", "", "any"), ("p2", "", "s1", "codex")],
            stop: ["s2", "s2", "s1", "s7"], left: [("p3", "Released: v1.0"), ("p1", "Also left")]), command: "Finish all", brief: brief)
        #expect(plan.work.map(\.name) == ["atlas", "atlas", "harbor"] && plan.work.map(\.number) == [1, 2, 1] && !plan.isAnswer)
        // The session's own tool counts, and no title is a command of a tool.
        #expect(plan.work[0].session?.nativeID == "a" && plan.work[0].tool == .claude && plan.work[0].title == "clear the way now")
        // One session takes one piece, and one of another project does not go on here.
        #expect(plan.work[1].session == nil && plan.work[1].tool == nil && plan.work[1].title == "A second piece")
        #expect(plan.work[2].session == nil && plan.work[2].tool == .codex && plan.work[2].title == "Finish all")
        // Each piece hears of the others in its project, and of no other project.
        #expect(plan.prompt(for: plan.work[0]).contains("\n- A second piece\n") && plan.prompt(for: plan.work[0]).contains("About your piece of it:"))
        #expect(!plan.prompt(for: plan.work[2]).contains("Other sessions") && plan.prompt(for: plan.work[2]).contains("About this project:"))
        #expect(plan.stop.map(\.nativeID) == ["b"])
        #expect(plan.left.map(\.name) == ["lantern", "quarry"] && plan.left[0].reason == "Released: v1.0" && plan.left[1].reason.contains("said nothing"))
    }

    @Test("The Manager of one project knows more of it, and divides a command into pieces")
    func one() throws {
        var project = Self.project("atlas", sessions: [Self.session("a", "/code/atlas", .past, title: "The map"), Self.session("b", "/code/atlas", .working, title: "The guide")], goal: "A map")
        project.instructions = "Use \u{202E}tabs"; project.notes = ["The owner likes blue"]; project.work = [project.today.sessions[0].id: "branch claude/map, 2 commits not taken in yet"]
        let brief = FleetBrief(about: project, last: "“Before”: done")
        #expect(brief.isForOne && brief.order == ["p1"])
        for part in ["Use \\\\u{202E}tabs", "The owner likes blue", "branch claude/map, 2 commits not taken in yet", "“Before”: done", "The guide"] { #expect(brief.json.contains(part), "\(part)") }
        #expect(brief.facts().contains("The project, as JSON:") && !brief.facts().contains("/code/"))

        let plan = try FleetPlan(Self.answer(work: [("p1", "Go on with the map", "s1", "any"), ("p1", "Write the tests", "", "codex")], place: "branches"), command: "finish both", brief: brief)
        #expect(plan.project == project.today.id && plan.place == .copy && plan.left.isEmpty && plan.work.map(\.number) == [1, 2])
        #expect(plan.work[0].session?.nativeID == "a" && plan.work[1].session == nil && plan.work[1].tool == .codex)
        let text = plan.prompt(for: plan.work[1])
        #expect(text.hasPrefix("Write the tests\n\nMy command for this project: “finish both”\n") && text.contains("\n- Go on with the map\n") && !text.contains("all my projects"))
        #expect(FleetPlan.wrote(text))
        // More than so many at once would only get in each other's way.
        let many = try FleetPlan(Self.answer(work: (1...40).map { ("p1", "Piece \($0)", "", "any") }), command: "all", brief: brief)
        #expect(many.work.count == FleetPlan.maximumPieces)
        // To say nothing of the project is an answer, and leaves nothing out.
        #expect(try FleetPlan(Self.answer(), command: "how far is it?", brief: brief).left.isEmpty)
    }

    @Test("A question gets only an answer, and hidden words are written out")
    func answerOnly() throws {
        let brief = FleetBrief([Self.project("atlas")])
        let plan = try FleetPlan(Self.answer(instruction: "", said: "One project,\nno \u{202E}release."), command: "How many?", brief: brief)
        #expect(plan.isAnswer && plan.left.isEmpty && plan.answer == "One project,\nno \\u{202E}release.")
        #expect(throws: (any Error).self) { try FleetPlan(.object(["answer": .string("x")]), command: "x", brief: brief) }
        #expect(throws: (any Error).self) { try FleetPlan(.string("no"), command: "x", brief: brief) }
    }

    @Test("A session gets the owner's command word for word, what it means there, and the rules")
    func prompt() throws {
        let brief = FleetBrief([Self.project("atlas")])
        let plan = try FleetPlan(Self.answer(work: [("p1", "Finish the first version", "", "any")]), command: "finish all projects", brief: brief)
        let text = plan.prompt(for: plan.work[0])
        #expect(text.hasPrefix("Finish the first version\n\nMy command to all my projects: “finish all projects”\n"))
        for part in ["\nFinish it.\n", "About this project:\nNo version yet.\n", "do not push, publish, deploy", "STATUS: NEEDS ME"] { #expect(text.contains(part)) }
        #expect(!text.contains("\n\n\n") && !text.contains("/Users"))
        var plain = plan; plain.instruction = ""; plain.work[0].detail = ""
        #expect(!plain.prompt(for: plain.work[0]).contains("\n\n\n") && !plain.prompt(for: plain.work[0]).contains("About this project"))
        #expect(FleetPlan.wrote(text) && !FleetPlan.wrote("Finish it\n\nMy command is “x”") && !FleetPlan.wrote("Finish it") && !FleetPlan.wrote(""))
    }

    @Test("In the cloud a session is told the same, but not how it reports here, nor to keep its work on this Mac")
    func cloudPrompt() throws {
        let brief = FleetBrief([Self.project("atlas")])
        func plan(_ place: String) throws -> FleetPlan { try FleetPlan(Self.answer(work: [("p1", "Finish it", "", "any")], place: place), command: "finish all", brief: brief) }
        let cloud = try plan("cloud")
        #expect(cloud.place == .cloud)
        #expect(try plan("mac").place == .folder)
        #expect(try plan("branches").place == .copy)
        #expect(try plan("any").place == nil)
        #expect(try plan("elsewhere").place == nil)
        let text = cloud.prompt(for: cloud.work[0], inCloud: true)
        #expect(text.hasPrefix("Finish it\n\nMy command to all my projects: “finish all”\n") && text.contains("Work only in this repository"))
        #expect(!text.contains("STATUS") && !text.contains("push") && !text.contains("this folder") && text.contains("do not send or buy anything, and delete nothing"))
        #expect(cloud.prompt(for: cloud.work[0]).contains("do not push, publish, deploy, send, or buy anything, and delete nothing"))
        #expect(WorkReport.short(WorkReport.goOn) == "Go on." && WorkReport.short(WorkReport.resume) == "Go on where you stopped." && WorkReport.short("MIT") == "MIT")
    }

    @Test("A project that was left out can be taken in once, and is told what the others are")
    func include() throws {
        let brief = FleetBrief([Self.project("atlas"), Self.project("harbor")])
        var plan = try FleetPlan(Self.answer(work: [("p1", "Finish it", "", "any")], left: [("p2", "Released")]), command: "/finish all\nof them", brief: brief)
        plan.include("nowhere", folder: "/x")
        #expect(plan.work.count == 1 && plan.left.count == 1)
        for _ in 0..<2 { plan.include("harbor", folder: "/code/harbor") }
        #expect(plan.left.isEmpty && plan.work.map(\.name) == ["atlas", "harbor"] && plan.work[1].title == "finish all of them" && plan.work[1].folder == "/code/harbor")
        #expect(plan.prompt(for: plan.work[1]).contains("\nFinish it.\n"))
    }
}

/// How far a session says it is, and what follows.
@Suite("How a command to many projects is followed to its end")
struct MissionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let one = WorkPiece(ProjectID("atlas")), two = WorkPiece(ProjectID("harbor"))

    private func mission(rounds: Int = 3) -> Mission {
        Mission(command: "Finish all", startedAt: now, settings: .init(rounds: rounds), items: [one, two].map {
            Mission.Item(project: $0.project, name: $0.project.rawValue, folder: "/code/\($0.project.rawValue)", provider: .claude, title: "Finish it", prompt: "First prompt")
        })
    }
    private func finished(_ report: WorkReport?, didWork: Bool = true, isOwners: Bool = false) -> Mission.Ending {
        Mission.Ending(TimelineTurnEnd(.finished), report: report, didWork: didWork, isOwners: isOwners)
    }

    @Test("The last line of an answer says how far a session is, however it is written", arguments: [
        ("All tests pass.\n\nSTATUS: DONE - v0.1.0 is ready", WorkReport(.done, "v0.1.0 is ready")),
        ("**STATUS: GO ON** – the guide is missing\n", WorkReport(.goOn, "the guide is missing")),
        ("- `Status: needs me`: which licence?", WorkReport(.needsOwner, "which licence?")),
        ("STATUS: GO ON\nLater:\nSTATUS: DONE", WorkReport(.done)),
        ("STATUS DONE.", WorkReport(.done)),
        ("STATUS: DONE - the part that says GO ON is gone", WorkReport(.done, "the part that says GO ON is gone")),
        ("STATUS: DONE, GO ON, or NEEDS ME", nil), ("STATUS: fine", nil), ("The status: DONE", nil), ("", nil),
    ] as [(String, WorkReport?)])
    func report(text: String, expected: WorkReport?) { #expect(WorkReport.read(text) == expected) }

    @Test("An answer is shown without the line that reports", arguments: [
        ("All tests pass.\n\n**STATUS: NEEDS ME** - which licence?\n", "All tests pass."), ("STATUS: DONE", ""),
        ("Nothing to report\nhere", "Nothing to report\nhere"), ("STATUS: GO ON\nLater:\nSTATUS: DONE", "STATUS: GO ON\nLater:")
    ])
    func rest(answer: String, shown: String) { #expect(WorkReport.rest(of: answer) == shown) }

    @Test("It goes on by itself until it is done, and never without an end")
    func rounds() {
        var mission = mission()
        // A prompt is kept until the tool has read it.
        mission.sent(one); mission.arrived(one)
        #expect(mission[one]?.prompt == "First prompt")
        mission.identified(one, as: "s-1"); mission.arrived(one)
        #expect(mission[one]?.state == .working && mission[one]?.prompt == nil && mission[one]?.rounds == 1)
        mission.ended(one, finished(WorkReport(.goOn, "half of it")), now: now)
        #expect(mission[one]?.state == .waiting && mission[one]?.prompt == WorkReport.goOn && mission[one]?.words == "half of it")
        mission.sent(one); mission.arrived(one)
        #expect(mission[one]?.prompt == nil)
        mission.ended(one, finished(WorkReport(.done, "tagged")), now: now)
        #expect(mission[one]?.state == .done && mission[one]?.words == "tagged" && mission.endedAt == nil)
        // The end of a turn that the mission does not wait for changes nothing.
        mission.ended(one, finished(WorkReport(.goOn)), now: now)
        #expect(mission[one]?.state == .done)

        mission.sent(two); mission.identified(two, as: "s-2"); mission.arrived(two)
        for _ in 0..<2 { mission.ended(two, finished(WorkReport(.goOn, "more")), now: now); mission.sent(two); mission.arrived(two) }
        mission.ended(two, finished(WorkReport(.goOn, "more")), now: now)
        #expect(mission[two]?.state == .needsOwner && mission[two]?.words == "It could go on after 3 rounds: more")
        #expect(mission.isOver && mission.endedAt == now && mission.summary == "1 needs you, 1 is done")
        // The owner lets it go on, and the rounds count anew.
        mission.goOn(two)
        #expect(mission[two]?.state == .waiting && mission[two]?.prompt == WorkReport.goOn && mission.endedAt == nil)
        mission.sent(two)
        #expect(mission[two]?.rounds == 2)
    }

    @Test("One that does nothing, or does not say how far it is, is asked once and then waits for the owner")
    func silence() {
        var mission = mission(rounds: 10)
        mission.sent(one); mission.identified(one, as: "s-1")
        mission.ended(one, finished(nil), now: now)
        #expect(mission[one]?.prompt == WorkReport.howFar)
        mission.sent(one); mission.ended(one, finished(nil), now: now)
        #expect(mission[one]?.state == .needsOwner)
        mission.sent(two); mission.identified(two, as: "s-2")
        mission.ended(two, finished(WorkReport(.goOn), didWork: false), now: now)
        #expect(mission[two]?.state == .waiting)
        mission.sent(two); mission.ended(two, finished(WorkReport(.goOn), didWork: false), now: now)
        #expect(mission[two]?.state == .needsOwner && mission[two]?.words.contains("did nothing") == true)
    }

    @Test("A failure is tried again twice, each time later, and a plan's limit waits until it opens")
    func failures() {
        var mission = mission()
        mission.sent(one); mission.identified(one, as: "s-1"); mission.arrived(one)
        let failed = Mission.Ending(TimelineTurnEnd(.failed, message: "Overloaded"))
        for pause in Mission.pauses {
            mission.ended(one, failed, now: now)
            #expect(mission[one]?.state == .waiting && mission[one]?.notBefore == now.addingTimeInterval(pause) && mission[one]?.prompt == WorkReport.resume)
            mission.sent(one); mission.arrived(one)
            #expect(mission[one]?.notBefore == nil)
        }
        mission.ended(one, failed, now: now)
        #expect(mission[one]?.state == .failed && mission[one]?.words == "Overloaded")

        mission.sent(two); mission.identified(two, as: "s-2")
        for _ in 0..<5 {
            mission.ended(two, Mission.Ending(TimelineTurnEnd(.failed), reopensAt: now.addingTimeInterval(3_600)), now: now)
            #expect(mission[two]?.state == .waiting && mission[two]?.notBefore == now.addingTimeInterval(3_600 + Mission.afterLimit))
            mission.sent(two)
        }
    }

    @Test("What the tool did not take goes out again as it was, and is counted as nothing")
    func returned() {
        var mission = mission()
        // Only a sign-in was missing.
        mission.sent(one); mission.returned(one, "First prompt", now: now)
        #expect(mission[one]?.state == .waiting && mission[one]?.notBefore == nil && mission[one]?.hasBegun == false && mission[one]?.failures == 0)
        for pause in Mission.pauses {
            mission.sent(one); mission.returned(one, "First prompt", "It did not start", now: now)
            #expect(mission[one]?.state == .waiting && mission[one]?.prompt == "First prompt" && mission[one]?.notBefore == now.addingTimeInterval(pause))
        }
        mission.sent(one); mission.returned(one, "First prompt", "It did not start", now: now)
        #expect(mission[one]?.state == .failed && mission[one]?.words == "It did not start")
        // What comes too late changes nothing.
        mission.returned(one, "Other", now: now)
        #expect(mission[one]?.state == .failed && mission[one]?.prompt == "First prompt")
        mission.goOn(one)
        #expect(mission[one]?.prompt == "First prompt" && mission[one]?.failures == 0)
        // A turn that ended before the tool had read the prompt.
        mission.sent(one); mission.ended(one, Mission.Ending(TimelineTurnEnd(.failed)), now: now)
        #expect(mission[one]?.prompt == "First prompt")
    }

    @Test("The owner stops it, writes in a session, or lets it go on")
    func owner() {
        var mission = mission()
        mission.sent(one); mission.identified(one, as: "s-1")
        mission.ended(one, finished(WorkReport(.needsOwner, "which licence?")), now: now)
        #expect(mission[one]?.state == .needsOwner && mission[one]?.words == "which licence?")
        mission.ownerWrote(one)
        #expect(mission[one]?.state == .working && mission[one]?.rounds == 1)
        // What the owner talks about is theirs, until the session says more.
        mission.ended(one, finished(nil, isOwners: true), now: now)
        #expect(mission[one]?.state == .needsOwner)
        mission.ownerWrote(one)
        mission.ended(one, finished(WorkReport(.goOn), isOwners: true), now: now)
        #expect(mission[one]?.state == .waiting && mission[one]?.prompt == WorkReport.goOn)

        mission.stop(now: now)
        #expect(mission.count(.stopped) == 2 && mission.endedAt == now)
        // Whoever stops one to correct it wants it to go on.
        mission.ownerWrote(one)
        #expect(mission[one]?.state == .working && mission.endedAt == nil)
        mission.stop(now: now)
        // One that never began begins with its first prompt.
        mission.goOn(two)
        #expect(mission[two]?.prompt == "First prompt" && mission[two]?.hasBegun == false && mission[two]?.state == .waiting)
        mission.goOn(one)
        #expect(mission[one]?.prompt == WorkReport.resume)
        mission.sent(two); mission.ended(two, Mission.Ending(TimelineTurnEnd(.stopped)), now: now)
        #expect(mission[two]?.state == .stopped)
        // One that asked is let go as well, and what it asked is still said.
        mission.sent(one); mission.ended(one, finished(WorkReport(.needsOwner, "which licence?")), now: now)
        mission.stop(two, now: now)
        #expect(mission[one]?.state == .needsOwner)
        mission.stop(now: now)
        #expect(mission[one]?.state == .stopped && mission[one]?.words == "which licence?")
        mission.goOn()
        #expect(mission.count(.waiting) == 2 && mission[one]?.prompt == WorkReport.resume && mission.endedAt == nil)
    }

    @Test("Why something waits is said while it waits, and no longer")
    func hold() {
        var mission = mission()
        mission.wait(one, "Waits until another one is done")
        #expect(mission[one]?.hold == "Waits until another one is done")
        mission.sent(one); mission.wait(one, "Too late")
        #expect(mission[one]?.hold == nil)
        // A limit that names no time is tried again like any failure.
        mission.identified(one, as: "s")
        mission.ended(one, Mission.Ending(TimelineTurnEnd(.failed, message: "The plan's limit is reached")), now: now)
        #expect(mission[one]?.state == .waiting && mission[one]?.words == "The plan's limit is reached" && mission[one]?.notBefore == now.addingTimeInterval(Mission.pauses[0]))
        mission.wait(one, "Waits until your Mac is less busy"); mission.stop(now: now)
        #expect(mission[one]?.hold == nil && mission[one]?.notBefore == nil && mission[one]?.words.isEmpty == true)
    }

    @Test("The last commands are stored, and one that is not over is never dropped for room")
    func stored() throws {
        var state = FleetState()
        var open = mission(); open.command = "The oldest"
        let over = (1...FleetState.maximumMissions + 2).map { number in var mission = mission(); mission.command = "Command \(number)"; mission.stop(now: now); return mission }
        state.keep(over + [open])
        #expect(state.missions.count == FleetState.maximumMissions + 1 && state.missions.first?.command == "Command 1" && state.missions.last?.command == "The oldest")
        for number in 1...8 { state.add(FleetTalk(command: "\(number)", answer: "", date: now)) }
        #expect(state.talks.map(\.command) == ["3", "4", "5", "6", "7", "8"])
        state.asksAll = false; state.settings.tool = .codex
        #expect(try JSONDecoder().decode(FleetState.self, from: JSONEncoder().encode(state)) == state)
        #expect(try JSONDecoder().decode(FleetState.self, from: Data("{}".utf8)) == FleetState())
        // What came of a project last is what counts.
        var newer = mission(); newer.command = "Newer"
        newer.sent(one); newer.ended(one, finished(WorkReport(.done, "tagged")), now: now)
        let outcomes = FleetState.outcomes([newer] + over)
        #expect(outcomes[one.project] == "“Newer”: done, tagged" && outcomes[two.project] == "“Newer”: waits for its turn")
        newer.interrupted()
        #expect(FleetState.outcomes([newer])[two.project] == "“Newer”: paused")
        // Each Manager remembers its own talk.
        state = FleetState()
        for number in 1...8 { state.add(FleetTalk(command: "\(number)", answer: "", date: now)); state.add(FleetTalk(command: "Atlas \(number)", answer: "", date: now, project: one.project)) }
        #expect(state.talks(about: nil).map(\.command) == ["3", "4", "5", "6", "7", "8"] && state.talks(about: one.project).map(\.command).last == "Atlas 8")
        #expect(state.talks(about: two.project).isEmpty)
    }

    @Test("Several pieces of one project are followed each for itself")
    func pieces() throws {
        let first = one, second = WorkPiece(one.project, 2)
        var mission = Mission(command: "Do both", project: one.project, startedAt: now, items: [1, 2].map {
            Mission.Item(project: one.project, number: $0, name: "atlas", folder: "/code/atlas", provider: .claude, hasOwnBranch: true, title: "Piece \($0)", prompt: "Begin")
        })
        #expect(mission.items.map(\.id) == [first, second] && mission.projects == 1)
        mission.sent(first); mission.moved(first, to: "/copies/atlas/one"); mission.identified(first, as: "s-1"); mission.arrived(first)
        #expect(mission[first]?.folder == "/copies/atlas/one" && mission[second]?.folder == "/code/atlas" && mission[second]?.state == .waiting)
        mission.ended(first, finished(WorkReport(.done, "the first one")), now: now)
        #expect(mission[first]?.state == .done && mission[second]?.prompt == "Begin" && !mission.isOver)
        mission.stop(second, now: now)
        #expect(mission.isOver && mission[first]?.hasOwnBranch == true)
        #expect(try JSONDecoder().decode(Mission.self, from: JSONEncoder().encode(mission)) == mission)
        // What an earlier version stored has one piece for each project.
        var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(self.mission())) as? [String: Any])
        var settings = try #require(old["settings"] as? [String: Any]); settings["place"] = nil; old["settings"] = settings
        let read = try JSONDecoder().decode(Mission.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(read.items.map(\.id) == [one, two] && read.settings.place == .folder && read.items.allSatisfy { !$0.hasOwnBranch } && read.project == nil)
    }

    @Test("The program may hold many files open, as many sessions need")
    func files() throws {
        let now = MacRoom.allowManyFiles()
        #expect(now >= 8_192 || now == 0)
        #expect(MacRoom.allowManyFiles(256) == now, "It is never made less")
        // Starting a program does not take it back.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run(); process.waitUntilExit()
        #expect(MacRoom.allowManyFiles(256) == now)
    }

    @Test("After a restart nothing goes on before the owner says so, and nothing is lost")
    func restart() throws {
        var mission = mission()
        mission.sent(one); mission.identified(one, as: "s-1"); mission.arrived(one)
        mission.interrupted()
        #expect(mission.isPaused && mission[one]?.state == .waiting && mission[one]?.prompt == WorkReport.resume)
        #expect(mission[two]?.prompt == "First prompt")
        // One whose session was not known yet has its prompt still.
        var early = self.mission()
        early.sent(one); early.interrupted()
        #expect(early[one]?.prompt == "First prompt" && early[one]?.state == .waiting)
        #expect(try JSONDecoder().decode(Mission.self, from: JSONEncoder().encode(mission)) == mission)
        var over = self.mission(); over.stop(now: now); over.interrupted()
        #expect(!over.isPaused)
    }

    @Test("What works in the cloud goes on while the app is closed, and nothing new goes out before the owner says so")
    func restartInCloud() throws {
        var mission = mission()
        for index in mission.items.indices { mission.items[index].isInCloud = true }
        // The other one was not written down yet, so it did not go out.
        mission.sent(one); mission.identified(one, as: "cloud-1"); mission.arrived(one); mission.sent(two)
        mission.interrupted()
        #expect(mission.isPaused && mission[one]?.state == .working && mission[one]?.prompt == nil)
        #expect(mission[two]?.state == .waiting && mission[two]?.prompt == "First prompt")
        mission.ended(one, finished(WorkReport(.goOn, "half of it")), now: now)
        #expect(mission[one]?.state == .waiting && mission[one]?.prompt == WorkReport.goOn && mission.isPaused)
        #expect(try JSONDecoder().decode(Mission.self, from: JSONEncoder().encode(mission)) == mission)
    }

    @Test("One that cannot be stopped in the cloud is let go, and followed again when the owner wants")
    func follow() {
        var mission = mission()
        mission.items[0].isInCloud = true
        mission.sent(one); mission.identified(one, as: "cloud-1"); mission.arrived(one)
        mission.stop(now: now)
        #expect(mission.isOver && mission[one]?.state == .stopped)
        mission.follow(one)
        #expect(!mission.isOver && mission.endedAt == nil && mission[one]?.state == .working && mission[one]?.words == "" && mission[one]?.rounds == 1)
        // The rest goes on only where the owner has not to look first.
        mission.stop(now: now); mission.goOn(except: [one])
        #expect(mission[one]?.state == .stopped && mission[two]?.state == .waiting)
    }

    @Test("What has not begun may go to the other tool, unless the owner named one")
    func tools() {
        var mission = mission()
        mission.items[1].keepsTool = true
        mission.move(one, to: .codex); mission.move(two, to: .codex)
        #expect(mission[one]?.provider == .codex && mission[two]?.provider == .claude)
        mission.sent(one); mission.identified(one, as: "s"); mission.move(one, to: .claude)
        #expect(mission[one]?.provider == .codex)
        // No other maker gets a project without the owner's word.
        mission.items[1].keepsTool = false; mission.items[1].isInCloud = true; mission.move(two, to: .codex)
        #expect(mission[two]?.provider == .claude)
    }

    @Test("Full access is never given to many sessions at once")
    func settings() throws {
        var settings = Mission.Settings(level: .full, rounds: 0)
        #expect(settings.level == .auto && settings.rounds == 1 && settings.parallel == nil && !settings.startsAtOnce)
        settings.level = .full
        #expect(settings.level == .auto)
        #expect(try JSONDecoder().decode(Mission.Settings.self, from: Data(#"{"level":"full"}"#.utf8)) == Mission.Settings())
    }

    @Test("As many work at once as the Mac has room for, or as the owner wants")
    func room() {
        let mac = MacRoom(memory: 48 << 30, processors: 16)
        #expect(mac.most == 122 && MacRoom(memory: 1 << 30, processors: 4).most == 4)
        #expect(mac.obstacle(working: 121, starting: 0, limit: nil) == nil && mac.obstacle(working: 122, starting: 0, limit: nil) == .enough)
        #expect(mac.obstacle(working: 3, starting: 0, limit: 3) == .enough && mac.obstacle(working: 200, starting: 0, limit: 300) == nil)
        #expect(mac.obstacle(working: 20, starting: 15, limit: nil) == nil && mac.obstacle(working: 20, starting: 16, limit: nil) == .starting)
        var tight = mac; tight.pressure = 2
        #expect(tight.obstacle(working: 5, starting: 0, limit: nil) == .memory && tight.obstacle(working: 5, starting: 0, limit: 9) == nil)
        // One at a time always goes.
        #expect(tight.obstacle(working: 0, starting: 0, limit: nil) == nil)
        tight.pressure = 4
        #expect(tight.obstacle(working: 5, starting: 0, limit: 9) == .memory)
        var busy = mac; busy.load = 41
        #expect(busy.obstacle(working: 5, starting: 0, limit: nil) == .processors && busy.obstacle(working: 5, starting: 0, limit: 9) == nil)
        var hot = mac; hot.isHot = true
        #expect(hot.obstacle(working: 5, starting: 0, limit: nil) == .heat)
        let here = MacRoom.now()
        #expect(here.memory > 0 && here.processors > 0 && (0...100).contains(here.freePercent) && [1, 2, 4].contains(here.pressure))
    }
}
