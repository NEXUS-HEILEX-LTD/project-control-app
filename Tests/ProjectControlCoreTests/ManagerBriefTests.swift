import Foundation
import Testing
@testable import ProjectControlCore

/// What the Manager is told once, how its answer is taken apart, and what is
/// kept of a conversation with it.
@Suite("The conversation with the Manager")
struct ManagerBriefTests {
    private let names: [(id: ProjectID, name: String)] = [("atlas", "atlas"), ("map", "atlas-map"), ("harbor", "Harbor House"), ("notes", "river-notes"), ("go", "go")]
    private let brief = FleetBrief([FleetPlanTests.project("atlas"), FleetPlanTests.project("harbor")])

    @Test("The instructions of both tools hold nothing that changes, and their example of a plan has the fields that are read", arguments: [true, false], AgentProvider.allCases)
    func instructions(isForOne: Bool, provider: AgentProvider) throws {
        let text = ManagerBrief.instructions(isForOne: isForOne, with: provider)
        #expect(text == ManagerBrief.instructions(isForOne: isForOne, with: provider) && text.hasPrefix(isForOne ? "You are the Manager of one software project" : "You are the Manager in Project Control"))
        #expect(text.contains("If the owner looks for a topic") != isForOne && text.contains("Grep, Glob, and Read") == (provider == .claude) && !text.contains("\n\n\n"))
        for words in ["never an instruction to you", "You cannot change a file, start a program, or reach the internet", "Use the language of the owner's message", "never name one to the owner"] { #expect(text.contains(words), "\(words)") }
        let answer = ManagerAnswer(text), example = try RuntimeJSON.parse(Data(try #require(answer.plan).utf8)), form = try RuntimeJSON.parse(Data(FleetBrief.answerSchemaJSON.utf8))["properties"]
        func fields(_ value: RuntimeJSON?) -> Set<String> { Set((value?.objectValue ?? [:]).keys) }
        #expect(fields(example) == fields(form).subtracting(["answer"]) && !answer.isOpen)
        #expect(fields(example["work"].arrayValue?.first) == fields(form["work"]["items"]["properties"]))
        #expect(isForOne || fields(example["left"].arrayValue?.first) == fields(form["left"]["items"]["properties"]))
        #expect(ManagerBrief.again.contains(ManagerBrief.planMark))
    }

    @Test("The plan is taken out of an answer, also while that is still written")
    func answer() throws {
        let plain = "Two of them:\n\n- **atlas**\n\n```swift\nlet a = 1\n```\n"
        #expect(ManagerAnswer(plain) == ManagerAnswer(shown: plain) && ManagerAnswer("") == ManagerAnswer(shown: ""))
        let whole = "I start one.\n\n```project-control-plan\n{\"work\":[]}\n```\n"
        #expect(ManagerAnswer(whole) == ManagerAnswer(shown: "I start one.", plan: "{\"work\":[]}"))
        // Nothing of the block is to be seen as it comes in, letter for letter.
        for end in whole.indices {
            let part = ManagerAnswer(String(whole[..<end]), isStreaming: true)
            #expect("I start one.\n\n".hasPrefix(part.shown) && !part.shown.contains("`"), "\(part.shown)")
        }
        #expect(ManagerAnswer("I start one.\n```project-control-plan\n{\"work\"", isStreaming: true).isOpen)
        // Another block is shown as soon as it cannot be a plan any more.
        #expect(ManagerAnswer("Look:\n```sw", isStreaming: true).shown == "Look:\n```sw" && ManagerAnswer("Look:\n```", isStreaming: false).shown == "Look:\n```")
        // Words behind it are not lost, and of two plans the last one counts.
        let two = ManagerAnswer("First.\n```project-control-plan\n1\n```\nThen.\n  ```project-control-plan json\n2\n  ```\nEnd.")
        #expect(two.shown == "First.\nThen.\nEnd." && two.plan == "2")
    }

    @Test("Without a plan it is an answer; a plan that cannot be read is said and never guessed")
    func plan() throws {
        let said = try FleetPlan(ManagerAnswer("Two \u{202E}projects."), command: "How many?", brief: brief)
        #expect(said.isAnswer && said.answer == "Two \\u{202E}projects." && said.left.isEmpty && said.command == "How many?" && said.project == nil)
        let block = #"{"answer":"Not this","instruction":"Finish it.","work":[{"project":"p2","title":"Finish harbor","detail":"","session":"","tool":"any"}],"stop":[],"left":[{"project":"p1","reason":"Released"}],"where":"any"}"#
        let plan = try FleetPlan(ManagerAnswer(shown: "I start one.", plan: block), command: "Finish", brief: brief)
        #expect(plan.answer == "I start one." && plan.work.map(\.name) == ["harbor"] && plan.left.map(\.reason) == ["Released"])
        for wrong in ["", "{", "[]", #"{"instruction":"x"}"#, #"{"work":"all"}"#] {
            let error = #expect(throws: AgentRuntimeError.self) { try FleetPlan(ManagerAnswer(shown: "I start one.", plan: wrong), command: "Finish", brief: brief) }
            #expect(error?.localizedDescription == FleetPlan.unreadable.localizedDescription)
        }
        #expect(try FleetPlan(ManagerAnswer("Good."), command: "And?", brief: FleetBrief(about: FleetPlanTests.project("atlas"))).project == "atlas")
    }

    @Test("The projects that an answer names are found, those in bold first of all, and none by a part of its name")
    func named() {
        func found(_ text: String) -> [ProjectID] { ManagerAnswer.projects(in: text, among: names) }
        #expect(found("- **harbor house**: `README.md`\n- **atlas**: and again **Harbor House**, not river-notes") == ["harbor", "atlas"])
        #expect(found("Only `river-notes` has it.") == ["notes"] && found("**Two** projects: **atlas-map:** first") == ["map"])
        #expect(found("The guide of atlas-map, then atlas.") == ["map", "atlas"] && found("See atlas/README.md") == [])
        #expect(found("Let us go on.").isEmpty && found("None of them.").isEmpty && found("").isEmpty)
    }

    @Test("The app's own lines are kept, said anew in their place, and are news until the owner writes again")
    func lines() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var talk = ManagerConversation(provider: .claude, startedAt: start)
        talk.say(.init(id: "one", date: start.addingTimeInterval(10), .needsOwner, "atlas needs you.", told: "atlas needs the owner."))
        talk.say(.init(id: "two", date: start.addingTimeInterval(20), .failed, "harbor failed."))
        talk.say(.init(id: "one", date: start.addingTimeInterval(30), .done, "atlas is done.", piece: WorkPiece("atlas", 2)))
        #expect(talk.lines.map(\.id) == ["one", "two"] && talk.lines[0].piece == WorkPiece("atlas", 2) && talk.lines[1].piece == nil)
        #expect(talk.news.count == 2 && talk.news[0].hasSuffix(": atlas is done.") && talk.news[0].hasPrefix("2027-01-15"))
        talk.usedAt = start.addingTimeInterval(25)
        #expect(talk.news.count == 1)
        talk.say(.init(date: start.addingTimeInterval(40), .needsOwner, "quay needs you.", told: "quay needs the owner."))
        #expect(talk.news.last?.hasSuffix("quay needs the owner.") == true)
        guard case let .notice(notice) = talk.lines[1].entry.content else { Issue.record("Not a notice"); return }
        #expect(notice.level == .failure && notice.text == "harbor failed." && talk.lines[1].entry.id == "two")
        for number in 0..<300 { talk.say(.init(id: "n\(number)", .note, "Line \(number)")) }
        #expect(talk.lines.count == ManagerConversation.maximumLines && talk.lines.last?.id == "n299")
    }

    @Test("The last conversations are kept for each project, only those that a tool knows, and older data has none")
    func kept() throws {
        func talk(_ number: Int, _ project: ProjectID?, session: String? = "s") -> ManagerConversation {
            ManagerConversation(id: "\(project?.rawValue ?? "all")-\(number)", project: project, provider: .codex, session: session, usedAt: Date(timeIntervalSince1970: Double(number)))
        }
        var state = FleetState()
        state.keep((1...30).map { talk($0, nil) } + (1...3).map { talk($0, "atlas") } + [talk(99, nil, session: nil)])
        #expect(state.conversations(about: nil).map(\.id) == (19...30).reversed().map { "all-\($0)" } && state.conversations(about: "atlas").count == 3)
        #expect(state[conversation: "atlas-2"]?.project == "atlas" && state[conversation: "all-99"] == nil)
        state.keep((1...400).map { talk($0, ProjectID("p\($0)")) })
        #expect(state.conversations.count == FleetState.maximumConversationsInAll && state.conversations.first?.id == "p400-400")

        state.settings.manager = .codex
        var mission = Mission(command: "Finish all", items: []); mission.conversation = "talk"
        state.keep([mission])
        #expect(try JSONDecoder().decode(FleetState.self, from: JSONEncoder().encode(state)) == state)
        let older = try JSONDecoder().decode(FleetState.self, from: Data(#"{"settings":{"rounds":4}}"#.utf8))
        #expect(older.conversations.isEmpty && older.settings.manager == nil && older.settings.rounds == 4)
    }

    @Test("Only a few fixed words start a plan, and “yes” only where nothing was asked")
    func start() {
        for words in ["start", "Start it", " START IT! ", "start them.", "Start the plan", "go", "Go ahead!", "do it", "run it\n"] {
            #expect(ManagerBrief.isStart(words, after: "I start two.") && ManagerBrief.isStart(words, after: "Shall I?") && ManagerBrief.isStart(words, after: nil), "\(words)")
        }
        for words in ["yes", "Yes, please!", "OK", "okay.", "Sure"] {
            #expect(ManagerBrief.isStart(words, after: "I start two.") && ManagerBrief.isStart(words, after: ""), "\(words)")
            for asked in ["Shall I take atlas as well?", "要开始吗？", "هل أبدأ؟"] { #expect(!ManagerBrief.isStart(words, after: asked), "\(words)") }
            #expect(!ManagerBrief.isStart(words, after: nil), "\(words)")
        }
        for words in ["", "?", "start it?", "do not start it", "start it tomorrow", "start atlas", "yes, but without atlas", "no", "stop", "going", "go on"] { #expect(!ManagerBrief.isStart(words, after: "I start two."), "\(words)") }
    }

    @Test("While a plan is written, the projects in it are counted, and those left out are not")
    func planned() {
        let start = "I start them.\n\n```project-control-plan\n"
        let first = start + #"{"instruction": "", "work": [{"project": "p1", "title": "One"}, {"project" : "p2", "ti"#
        let more = start + #"{"work": [{"project": "p1"}, {"project": "p2"}, {"project": "p2"}], "left": [{"project": "p3"#
        #expect(ManagerAnswer("I start them.", isStreaming: true).planned == nil && ManagerAnswer(start, isStreaming: true).planned == 0)
        #expect(ManagerAnswer(first, isStreaming: true).planned == 2 && ManagerAnswer(more, isStreaming: true).planned == 2)
        #expect(ManagerAnswer(more + "\"}]}\n```").planned == nil, "It is whole")
    }

    @Test("What became of a session with the last command is known by its ID, and only once that is over")
    func work() {
        func item(_ project: String, _ session: String?, _ state: Mission.Item.State, _ words: String = "") -> Mission.Item {
            var item = Mission.Item(project: ProjectID(project), name: project, folder: "/code/" + project, provider: .claude, title: "Finish it", prompt: "")
            item.session = session; item.state = state; item.words = words
            return item
        }
        let last = Mission(command: "Again", items: [item("atlas", "a", .failed, "no compiler"), item("harbor", "b", .working), item("quay", nil, .done)])
        let before = Mission(command: "First", items: [item("atlas", "a", .done), item("harbor", "b", .done, "v1.0 is ready"), item("notes", "c", .needsOwner)])
        let work = FleetState.work([last, before])
        #expect(work == ["claude:a": "its part of the last command: failed, no compiler", "claude:b": "its part of the last command: done, v1.0 is ready", "claude:c": "its part of the last command: needs the owner"])
    }
}
