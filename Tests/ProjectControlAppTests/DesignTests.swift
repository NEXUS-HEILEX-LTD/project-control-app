import AppKit
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What the pages say and draw, decided without a window.
@Suite("How things read on the page")
@MainActor
struct DesignTests {
    private let calendar = Calendar.current
    /// Noon, so that a few hours earlier is still the same day.
    private var noon: Date { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())! }

    private func project(_ name: String, id: String? = nil) -> ProjectSnapshot {
        ProjectSnapshot(id: ProjectID(id ?? name), displayName: name, asOf: Date(), activity: .unknown, reportedDeliveryStage: .unknown,
            deliveryStage: .unknown, gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown, sessions: [], evidence: [], sourceStatuses: [],
            coverage: .complete, isStale: false, nextAction: nil, attentionItems: [])
    }
    private func session(_ activity: AgentSessionActivity) -> AgentSessionRecord {
        AgentSessionRecord(provider: .codex, nativeID: "thread-\(activity.rawValue)", title: "Work", folder: "/a", activity: activity, lastActivityAt: Date())
    }

    // MARK: Putting sessions in projects

    @Test("A click on a row turns only that row around, and Shift checks everything in between")
    func checklist() {
        let order = ["a", "b", "c", "d", "e"]
        func click(_ checked: Set<String>, _ row: String, after last: String? = nil, shift: Bool = false) -> Set<String> {
            SortSessionsView.checked(checked, clicking: row, after: last, in: order, withShift: shift)
        }
        #expect(click(["a", "c"], "d") == ["a", "c", "d"])
        #expect(click(["a", "c"], "c") == ["a"])
        #expect(click(["a"], "d", after: "b", shift: true) == ["a", "b", "c", "d"])
        #expect(click([], "b", after: "d", shift: true) == ["b", "c", "d"])
        // Without a row to reach from, Shift changes nothing about the click,
        // for example when a search has hidden the row clicked before.
        #expect(click(["b"], "b", after: "hidden", shift: true).isEmpty)
        #expect(click([], "e", shift: true) == ["e"])
        #expect(CheckMark.State(checked: 0, of: 0) == .none && CheckMark.State(checked: 2, of: 5) == .some && CheckMark.State(checked: 5, of: 5) == .all)
    }

    // MARK: The project mark

    @Test("Two letters tell projects apart, and “project” in front says nothing")
    func initials() {
        for (name, letters) in ["atlas-maps": "AM", "Atlas Maps": "AM", "lantern": "La", "project-x": "X", "Project Control": "Co", "project": "Pr",
                                "SunnyDays": "SD", "NASA": "NA", "x": "X", "2048 game": "2G", "Ærø notes": "ÆN", "": "?", "--": "?"] {
            #expect(Beacon.initials(of: name) == letters, "\(name)")
        }
        // The folder that tells two projects apart is not part of the name.
        #expect(Beacon.initials(of: "lantern (client)") == "La")
        #expect(Beacon.initials(of: " (draft)") == "Dr")
    }

    @Test("A project keeps its colour on every launch")
    func colours() {
        // Worked out apart from the app, with the published FNV-1a constants.
        for (seed, index) in ["a": 0, "b": 1, "g": 2, "d": 7, "project-1": 3, "project-2": 2] { #expect(Beacon.Tint.index(of: seed) == index, "\(seed)") }
        // Names that differ only at the end spread over the colours.
        #expect(Set((0..<40).map { Beacon.Tint.index(of: "project-\($0)") }).count == 8)
    }

    @Test("The mark shows the most urgent thing: a question, then a failure, then a result")
    func signals() {
        func signal(_ sessions: [AgentSessionActivity]) -> Beacon.Signal {
            let records = sessions.map(session)
            var item = ProjectToday(project: project("atlas"), repositories: [], sessions: records, openTasks: [], newCommitCount: 0)
            item.unseen = records.filter { $0.activity == .finished || $0.activity == .failed }
            return Beacon(item).signal
        }
        #expect(signal([]) == .none && signal([.working, .past]) == .none)
        #expect(signal([.finished]) == .finished)
        #expect(signal([.finished, .failed]) == .failed)
        #expect(signal([.finished, .failed, .needsAnswer]) == .needsYou)
    }

    // MARK: Words

    @Test("Times read like speech and count from the given moment")
    func times() {
        let now = noon
        func ago(_ seconds: TimeInterval) -> String { TimeText.ago(now.addingTimeInterval(-seconds), now: now) }
        #expect([ago(0), ago(59), ago(-30)] == ["just now", "just now", "just now"])
        #expect([ago(60), ago(3_599)] == ["1 min ago", "59 min ago"])
        #expect([ago(3_600), ago(3 * 3_600)] == ["1 hour ago", "3 hours ago"])
        #expect([ago(30 * 3_600), ago(4 * 86_400)] == ["yesterday", "4 days ago"])
        func due(_ days: Int) -> String { TimeText.due(calendar.date(byAdding: .day, value: days, to: now)!, now: now) }
        #expect([due(-9), due(-1), due(0), due(1)] == ["9 days late", "due yesterday", "due today", "due tomorrow"])
        // Within the week a weekday is enough; later it takes a date.
        let hasNumber = [due(3), due(40)].map { $0.contains(where: \.isNumber) }
        #expect(hasNumber == [false, true])
    }

    @Test("A Codex plan window has a name of its own")
    func planWindows() {
        #expect([nil, 45, 300, 1_440, 10_080].map(PlanMeter.title) == ["Used", "45-minute window", "5-hour window", "1-day window", "This week"])
    }

    @Test("No code reaches the Tokens page, and a count that never worked claims no numbers")
    func tokenProblems() {
        let errors: [TokenUsageError] = [.invalidEndpoint, .httpFailure, .invalidResponse, .unsupportedVersion, .incoherentScan,
            .incompletePagination, .boundsExceeded, .noScan, .trackingDisabled, .companionUnavailable]
        for code in errors.map(\.code) + ["token_transport_unavailable", "counter_reset_detected", "something_new"] {
            for text in [TokenText.problem(code, isStale: false), TokenText.problem(code, isStale: true), TokenText.remark(code)].compactMap({ $0 }) {
                #expect(!text.contains("_") && !text.contains("numbers"), "\(code): \(text)")
            }
        }
        // The first count still runs, or counting is off.
        #expect(TokenText.problem(nil, isStale: false) == nil)
        #expect(TokenText.problem(TokenUsageError.noScan.code, isStale: true) == nil)
        #expect(TokenText.problem(TokenUsageError.trackingDisabled.code, isStale: true) == nil)
        #expect(TokenText.problem(nil, isStale: true) != nil && TokenText.problem("something_new", isStale: false) != nil)
        // A restarted counter is worth knowing and is no failure.
        #expect(TokenText.problem("counter_reset_detected", isStale: false) == nil && TokenText.remark("counter_reset_detected") != nil)
        #expect(TokenText.short(1_640_000_000) == "1.64B" && TokenText.short(nil) == "Unknown")
    }

    // MARK: Charts

    @Test("Tokens add up per day, for all projects or one, with an entry for every quiet day")
    func tokenDays() {
        let now = noon
        func point(_ daysAgo: Int, _ delta: Int64?) -> TokenHistoryPoint {
            TokenHistoryPoint(observedAt: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, counters: TokenCounters(), deltaTokens: delta, isStale: false)
        }
        // A counter that went backwards or was read for the first time adds nothing.
        let days = TokenDays(["atlas": [point(0, 5), point(0, 7), point(2, 100), point(3, -40), point(4, nil), point(9, 1_000)], "harbor": [point(2, 1)]])
        #expect(days.last(7, key: nil, now: now).map(\.tokens) == [0, 0, 0, 0, 101, 0, 12])
        #expect(days.last(7, key: "harbor", now: now).map(\.tokens) == [0, 0, 0, 0, 1, 0, 0])
        #expect(days.last(3, key: "nobody", now: now).map(\.tokens) == [0, 0, 0])
        #expect(days.last(30, key: nil, now: now).reduce(0) { $0 + $1.tokens } == 1_113)
        #expect(days.last(7, key: nil, now: now).last?.day == calendar.startOfDay(for: now))
    }

    @Test("A day's square gets darker with what happened, and says it in words")
    func activitySquares() {
        #expect([0, 1, 2, 3, 5, 6, 10, 11, 400].map(ActivityStrip.step) == [0, 1, 1, 2, 2, 3, 3, 4, 4])
        #expect(ActivityStrip.describe(DayActivity(day: noon, commits: 1, sessions: 2)).hasSuffix(": 1 commit and 2 sessions"))
        #expect(ActivityStrip.describe(DayActivity(day: noon)).hasSuffix(": nothing"))
        #expect(ActivityStrip.spoken([DayActivity(day: noon, commits: 3), DayActivity(day: noon), DayActivity(day: noon, sessions: 1)])
            == "3 commits, active on 2 of the last 3 days")
        #expect(ActivityStrip.spoken([DayActivity(day: noon, commits: 1)]).hasPrefix("1 commit, "))
        #expect([0, 1, 2].map { $0.of("day") } == ["0 days", "1 day", "2 days"])
    }

    // MARK: The sidebar

    private func item(_ name: String, id: String? = nil, daysAgo: Double? = 1, sessions: [AgentSessionRecord] = [], tasks: Int = 0) -> ProjectToday {
        var item = ProjectToday(project: project(name, id: id), repositories: [], sessions: sessions,
            openTasks: (0..<tasks).map { PlanningTask(projectID: ProjectID(id ?? name), title: "Task \($0)") }, newCommitCount: 0,
            lastActivityAt: daysAgo.map { noon.addingTimeInterval(-$0 * 86_400) })
        item.unseen = sessions.filter { [.finished, .failed].contains($0.activity) }
        return item
    }
    private func task(_ title: String, _ activity: AgentSessionActivity, minutesAgo: Double = 0, folder: String = "/a") -> AgentSessionRecord {
        AgentSessionRecord(provider: .claude, nativeID: title, title: title, folder: folder, activity: activity, lastActivityAt: noon.addingTimeInterval(-minutesAgo * 60))
    }
    private func today(_ items: [ProjectToday], loose: [AgentSessionRecord] = []) -> PortfolioToday {
        var today = PortfolioToday()
        today.projects = items; today.unplaced = loose
        today.news = (items.flatMap(\.sessions) + loose).filter { [.finished, .failed].contains($0.activity) }
        for item in items { for session in item.sessions { today.projectBySession[session.id] = item.id } }
        return today
    }

    @Test("Each project is listed once: first those that wait, then those that work, and below the name stands the task")
    func sidebarGroups() {
        let atlas = item("atlas", sessions: [task("Fix the seams", .working), task("Old", .past)])
        let harbor = item("harbor", sessions: [task("Pilot list", .finished, minutesAgo: 5), task("Tide table", .working)])
        let river = item("river", sessions: [task("Bridge", .needsAnswer, minutesAgo: 50)]), quay = item("quay", sessions: [task("Crane", .failed, minutesAgo: 9)])
        let list = ProjectList(today([atlas, harbor, river, quay, item("lantern")], loose: [task("Notes", .working, folder: "/tmp/scratch"), task("Gone", .past, folder: "/tmp/old")]), now: noon)
        // A question comes before a failure, and that before a result.
        #expect(list.waiting.map(\.name) == ["river", "quay", "harbor"])
        // Sessions outside every project go by their folder.
        #expect(list.working.map(\.name) == ["atlas", "scratch"] && list.working[1].item == nil)
        #expect(list.quiet.map(\.name) == ["lantern"] && list.olderCount == 0)
        // What waits comes before what runs, and closed sessions are not named.
        #expect(list.waiting[2].tasks.map(\.title) == ["Pilot list", "Tide table"] && list.working[0].tasks.map(\.title) == ["Fix the seams"])
        #expect(list.waiting[2].spoken(as: "harbor") == "harbor; 1 finished: Pilot list; 1 working: Tide table")
        #expect(list.quiet[0].spoken(as: "lantern") == "lantern")
        // Whichever wrote last, projects that work keep their places.
        let busy = ["b", "a", "c"].enumerated().map { item($1, sessions: [task("In \($1)", .working, minutesAgo: Double($0))]) }
        #expect(ProjectList(today(busy), now: noon).working.map(\.name) == ["a", "b", "c"])
    }

    @Test("Quiet projects: the last one worked on first, pinned ones above, hidden ones away, and always the one on screen")
    func sidebarOrder() {
        // As the lists come: most recently active first.
        let items = [item("zebra", daysAgo: 1), item("atlas 10", daysAgo: 3), item("Atlas 9", daysAgo: 13), item("old", daysAgo: 15), item("planned", daysAgo: nil, tasks: 1), item("empty", daysAgo: nil)]
        func names(_ items: [ProjectToday], _ choices: CommandState = CommandState(), open: String? = nil, showsAll: Bool = false, order: ProjectList.Order = .activity) -> [String] {
            ProjectList(today(items), choices: choices, open: open.map { .project(ProjectID($0)) }, showsAll: showsAll, order: order, now: noon).quiet.map(\.name)
        }
        #expect(names(items) == ["zebra", "atlas 10", "Atlas 9", "planned"])
        #expect(ProjectList(today(items), now: noon).olderCount == 2)
        #expect(names(items, order: .name) == ["Atlas 9", "atlas 10", "planned", "zebra"])
        #expect(names(items, open: "old") == ["zebra", "atlas 10", "Atlas 9", "old", "planned"])
        #expect(names(items, showsAll: true) == items.map(\.project.displayName))

        var choices = CommandState()
        choices.setPinned(ProjectID("old"), true); choices.setPinned(ProjectID("planned"), true); choices.setHidden(ProjectID("zebra"), true)
        #expect(names(items, choices) == ["old", "planned", "atlas 10", "Atlas 9"])
        #expect(names(items, choices, open: "zebra") == ["old", "planned", "zebra", "atlas 10", "Atlas 9"])
        // Hiding a project never hides that it waits.
        let asking = item("zebra", sessions: [task("Stripes", .needsAnswer)])
        #expect(ProjectList(today([asking]), choices: choices, now: noon).waiting.map(\.name) == ["zebra"])

        // Two projects with one name keep their places, whichever is busier.
        let twins = [item("twin", id: "b", daysAgo: 1), item("twin", id: "a", daysAgo: 2)]
        for twins in [twins, twins.reversed()] {
            #expect(ProjectList(today(twins), order: .name, now: noon).quiet.map(\.id) == [.project(ProjectID("a")), .project(ProjectID("b"))])
        }
        // Nothing happened for weeks: some projects are better than none.
        let old = (0..<14).map { item("p\($0)", daysAgo: 60) }
        #expect(names(old).count == ProjectList.fewest && ProjectList(today(old), now: noon).olderCount == 4)
        // A folder outside every project is listed while its session is open.
        #expect(ProjectList(today([]), open: .folder("/tmp/scratch"), now: noon).quiet.map(\.name) == ["scratch"])
    }

    @Test("One key goes from project to project in the order of the sidebar, and around at the ends")
    func nextProject() {
        let list = ProjectList(today([item("atlas", sessions: [task("Seams", .working)]), item("river", sessions: [task("Bridge", .needsAnswer)]), item("quay")]), now: noon)
        func next(_ name: String?, _ step: Int = 1) -> SidebarItem? { list.next(to: name.map { .project(ProjectID($0)) } ?? .page(.home), by: step) }
        #expect([next(nil), next("river"), next("atlas"), next("quay")] == ["river", "atlas", "quay", "river"].map { .project(ProjectID($0)) })
        #expect([next(nil, -1), next("river", -1), next("quay", -1)] == ["quay", "quay", "atlas"].map { .project(ProjectID($0)) })
        #expect(ProjectList(today([]), now: noon).next(to: .page(.home), by: 1) == nil)
    }

    @Test("A project is called what its owner calls it, everywhere, until the name is taken away")
    func ownNames() {
        let workspace = WorkspaceModel()
        workspace.reportedProjects = [project("site", id: "a"), project("site", id: "b")]
        workspace.state.command.rename(ProjectID("a"), to: "  Shop\nsecond line ")
        #expect(workspace.projects.map(\.displayName) == ["Shop", "site"] && workspace.title(for: ProjectID("a")) == "Shop")
        // Read again, it keeps the name.
        workspace.reportedProjects = [project("site", id: "a")]
        #expect(workspace.title(for: ProjectID("a")) == "Shop")
        workspace.state.command.rename(ProjectID("a"), to: " ")
        #expect(workspace.title(for: ProjectID("a")) == "site" && workspace.state.command.projectNames.isEmpty)
    }

    @Test("Times in the sidebar take a few letters")
    func shortTimes() {
        func short(_ seconds: TimeInterval) -> String { TimeText.short(noon.addingTimeInterval(-seconds), now: noon) }
        #expect([short(-5), short(59), short(60), short(3_599)] == ["now", "now", "1m", "59m"])
        #expect([short(3_600), short(86_399), short(86_400), short(13 * 86_400)] == ["1h", "23h", "1d", "13d"])
        #expect([short(14 * 86_400), short(363 * 86_400), short(364 * 86_400), short(800 * 86_400)] == ["2w", "51w", "1y", "2y"])
    }

    @Test("Projects with one name are told apart wherever a name is shown")
    func twins() {
        let workspace = WorkspaceModel()
        func folder(_ id: String, _ path: String) -> PersistedWorkspaceIdentity {
            PersistedWorkspaceIdentity(id: WorkspaceID("w-" + id), projectID: ProjectID(id), currentPath: path, gitCommonDirectory: path + "/.git", repositoryFingerprints: [], lastSeenAt: Date())
        }
        workspace.reportedProjects = [project("site", id: "a"), project("site", id: "b"), project("atlas", id: "c")]
        #expect(workspace.title(for: ProjectID("a")) == "site")
        workspace.workspaces = [folder("a", "/code/client/site"), folder("b", "/code/archive/site"), folder("c", "/code/atlas")]
        #expect(["a", "b", "c"].map { workspace.title(for: ProjectID($0)) } == ["site (client)", "site (archive)", "atlas"])
        // Once one of them is gone, the name is enough again.
        workspace.reportedProjects.removeFirst()
        #expect(workspace.title(for: ProjectID("b")) == "site")
        #expect(workspace.title(for: nil) == "Portfolio")
    }

    // MARK: Room on the page

    @Test("Pages make room for scroll bars as soon as macOS shows them all the time, and take it back")
    func scrollBars() async {
        final class Mac { var room: CGFloat = 0 }
        let mac = Mac(), center = NotificationCenter(), bars = ScrollBars(center) { mac.room }
        #expect(bars.room == 0)
        for room: CGFloat in [17, 0] {
            await confirmation { drawnAgain in
                withObservationTracking { _ = bars.room } onChange: { drawnAgain() }
                mac.room = room
                center.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
                for _ in 0..<50 where bars.room != room { try? await Task.sleep(for: .milliseconds(10)) }
            }
            #expect(bars.room == room)
        }
    }

    // MARK: Other programs that rely on the interface

    /// The audit needs the whole desktop and runs rarely, so a page that no
    /// longer has what it looks for has to fail here.
    @Test("Every identifier the accessibility audit looks for exists in the app")
    func auditIdentifiers() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: repository.appendingPathComponent("Scripts/accessibility-audit.applescript"), encoding: .utf8)
        let folder = repository.appendingPathComponent("Sources/ProjectControlApp")
        let source = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        // `"project-control.agent-loop-revoke.\(index)"` covers every number.
        let fixed = Set(source.matches(of: #/"(project-control\.[\w.-]+)"/#).map { String($0.1) })
        let open = Set(source.matches(of: #/"(project-control\.[\w.-]+)\\\(/#).map { String($0.1) })
        let wanted = Set(script.matches(of: #/"(project-control\.[\w.-]+)"/#).map { String($0.1) })
        #expect(wanted.count > 40)
        for name in wanted.sorted() {
            let isThere = fixed.contains(name) || open.contains { name.hasPrefix($0) }
            #expect(isThere, "\(name)")
        }
    }
}
