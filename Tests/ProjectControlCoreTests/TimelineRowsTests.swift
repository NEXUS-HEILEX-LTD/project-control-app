import Foundation
import Testing
@testable import ProjectControlCore

@Suite("How a session is laid out, and what is handed over")
struct TimelineRowsTests {
    private func prompt(_ id: String, _ text: String, _ delivery: TimelinePrompt.Delivery = .sent) -> TimelineEntry {
        TimelineEntry(id: id, content: .prompt(TimelinePrompt(text: text, delivery: delivery)))
    }
    private func step(_ id: String, _ kind: TimelineStep.Kind = .command, _ status: TimelineStep.Status = .succeeded, _ changes: [FileChange] = []) -> TimelineEntry {
        TimelineEntry(id: id, content: .step(TimelineStep(kind: kind, tool: "T", subject: id, status: status, changes: changes)))
    }
    private func timeline(_ entries: [TimelineEntry]) -> SessionTimeline {
        var timeline = SessionTimeline()
        for entry in entries { timeline.apply(.entry(entry)) }
        return timeline
    }

    @Test("Steps in a row fold into one, empty thoughts are left out, and prompts that wait stand at the end")
    func folding() {
        let (rows, waiting) = TimelineLayout.rows(of: timeline([
            prompt("p1", "Go"), TimelineEntry(id: "t1", content: .thinking("")), step("s1"), TimelineEntry(id: "t2", content: .thinking("Hm")), step("s2"),
            TimelineEntry(id: "a1", content: .answer("")), TimelineEntry(id: "a2", content: .answer("Done")), prompt("p2", "Later", .waiting), step("s3", .command, .running),
        ]))
        #expect(rows.map(\.id) == ["p1", "steps/s1", "a2", "steps/s3"])
        #expect(waiting.map(\.id) == ["p2"])
        guard case let .steps(folded) = rows[1].content else { Issue.record("No steps"); return }
        #expect(folded.map(\.id) == ["s1", "t2", "s2"])
        // The row keeps its name while more steps come, so an unfolded one stays so.
        let more = TimelineLayout.rows(of: timeline([step("s3", .command, .succeeded), step("s4")])).rows
        #expect(more.map(\.id) == ["steps/s3"])
    }

    @Test("The end of a turn names each file it changed once, with all its lines")
    func changedFiles() {
        func change(_ path: String, _ kind: FileChange.Kind, _ diff: String, movedTo: String? = nil) -> FileChange { FileChange(path: path, kind: kind, diff: diff, movedTo: movedTo) }
        let first = TimelineEntry(id: "e1", content: .turnEnd(TimelineTurnEnd(.finished))), second = TimelineEntry(id: "e2", content: .turnEnd(TimelineTurnEnd(.finished)))
        let rows = TimelineLayout.rows(of: timeline([
            step("s1", .edit, .succeeded, [change("a.swift", .added, "@@ -0,0 +1,2 @@\n+one\n+two\n"), change("old.swift", .moved, "", movedTo: "new.swift")]),
            step("s2", .edit, .succeeded, [change("a.swift", .edited, "@@ -1,1 +1,1 @@\n-one\n+uno\n")]),
            step("s3", .edit, .declined, [change("never.swift", .edited, "@@ -1,1 +1,1 @@\n-x\n+y\n")]), first,
            step("s4", .edit, .succeeded, [change("a.swift", .deleted, "@@ -1,2 +0,0 @@\n-uno\n-two\n")]), second,
        ])).rows
        let ends = rows.compactMap { row -> [ChangedFile]? in if case let .turnEnd(_, changes) = row.content { changes } else { nil } }
        #expect(ends == [
            [ChangedFile(path: "a.swift", kind: .added, added: 3, removed: 1), ChangedFile(path: "new.swift", kind: .moved, added: 0, removed: 0)],
            [ChangedFile(path: "a.swift", kind: .deleted, added: 0, removed: 2)],
        ])
    }

    @Test("Laid out again and again while it changes, it is always the same as laid out once", arguments: 0..<8)
    func piecemeal(seed: Int) {
        var random = SeededRandom(seed: UInt64(seed + 1)), layout = TimelineLayout(), other = TimelineLayout(), timeline = SessionTimeline(), count = 0
        func entry() -> TimelineEntry {
            count += 1
            let id = "e\(count)", date = Date(timeIntervalSince1970: Double(count))
            func made(_ content: TimelineEntry.Content) -> TimelineEntry { TimelineEntry(id: id, date: date, content: content, isStreaming: random.next() % 5 == 0) }
            switch random.next() % 12 {
            case 0: return made(.prompt(TimelinePrompt(text: id, delivery: [.sent, .waiting, .sending].randomElement(using: &random)!)))
            case 1: return made(.answer(random.next() % 4 == 0 ? "" : id))
            case 2: return made(.thinking(random.next() % 2 == 0 ? "" : id))
            case 3: return made(.turnEnd(TimelineTurnEnd(.finished)))
            case 4: return made(.notice(TimelineNotice(id)))
            case 5: return made(.proposal(id))
            default:
                let change = FileChange(path: "file\(random.next() % 3)", kind: .edited, diff: "@@ -1,1 +1,1 @@\n-x\n+y\n")
                return made(.step(TimelineStep(kind: .edit, tool: "T", subject: id, status: random.next() % 3 == 0 ? .running : .succeeded, changes: [change])))
            }
        }
        for _ in 0..<600 {
            for _ in 0...(random.next() % 3) {
                let known = timeline.entries.randomElement(using: &random)?.id ?? "none"
                switch random.next() % 24 {
                case 0: timeline.apply(.remove(id: known))
                case 1: timeline.apply(.read(entry(), before: random.next() % 2 == 0 ? known : nil))
                case 2: timeline.apply(.text(id: known, "more"))
                case 3: timeline.place(entry())
                case 4: timeline.replace(known, with: entry())
                case 5: timeline.putLast([known])
                case 6 where random.next() % 8 == 0: timeline.settle(at: Date(timeIntervalSince1970: 0))
                case 7 where random.next() % 20 == 0: timeline.apply(.cleared)
                case 8 where random.next() % 8 == 0: timeline.prepend([entry(), entry()], hasEarlier: true)
                case 9: var same = timeline[known] ?? entry(); same.isStreaming.toggle(); timeline.apply(.entry(same))
                default: timeline.apply(.entry(entry()))
                }
            }
            // A copy looked at by somebody else changes nothing for this one.
            if random.next() % 10 == 0 { var copy = timeline; _ = other.rows(of: &copy); if random.next() % 2 == 0 { timeline = copy } }
            let whole = TimelineLayout.rows(of: timeline), again = layout.rows(of: &timeline)
            #expect(again.rows == whole.rows && again.waiting == whole.waiting)
            if again.rows != whole.rows { return }
        }
        #expect(count > 500)
    }

    @Test("The other tool gets the owner's words, the last answer, what is open, and the files, and nothing else")
    func handoff() {
        let text = SessionHandoff.text(title: "Map tiles", from: .claude, timeline: timeline([
            prompt("p1", "Cache the tiles"), TimelineEntry(id: "t", content: .thinking("secret thoughts")), step("make release"),
            step("s2", .edit, .succeeded, [FileChange(path: "/code/atlas/Sources/Cache.swift", kind: .added, diff: "@@ -0,0 +1,1 @@\n+x\n")]),
            TimelineEntry(id: "a", content: .answer("They are cached now.")), TimelineEntry(id: "e", content: .turnEnd(TimelineTurnEnd(.finished))),
            prompt("p2", "Add a limit", .waiting),
        ]), plan: [SessionPlanItem(id: "1", text: "Write it", status: .done), SessionPlanItem(id: "2", text: "Test it", status: .open)], folder: "/code/atlas")
        #expect(text.hasPrefix("This continues work that was started with Claude Code: Map tiles."))
        for part in ["- Cache the tiles", "They are cached now.", "- Test it", "- Sources/Cache.swift", "Look at the files as they are now"] { #expect(text.contains(part)) }
        for part in ["secret thoughts", "make release", "Write it", "/code/atlas/"] { #expect(!text.contains(part)) }

        let long = SessionHandoff.text(title: "Long", from: .codex, timeline: timeline((0..<40).map { prompt("p\($0)", String(repeating: "word ", count: 400)) }), plan: [], folder: "/")
        #expect(long.count <= SessionHandoff.maximumCharacters + 2)
    }

    @Test("Paths are named from the session's folder, also when that was opened through a link")
    func relativePaths() throws {
        #expect(SessionHandoff.relative("/code/atlas/a/b.swift", to: "/code/atlas") == "a/b.swift")
        #expect(SessionHandoff.relative("/code/atlas", to: "/code/atlas") == ".")
        #expect(SessionHandoff.relative("/code/atlas-old/a", to: "/code/atlas") == "/code/atlas-old/a")
        #expect(SessionHandoff.relative("a/b.swift", to: "/code/atlas") == "a/b.swift")
        #expect(SessionHandoff.relative("/etc/hosts", to: "/") == "etc/hosts")

        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("rows-" + UUID().uuidString)
        let real = base.appendingPathComponent("real"), link = base.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        // Foundation leaves /private out of a path that `realpath` writes with it.
        let resolved = try #require(realpath(real.path, nil)); defer { free(resolved) }
        #expect(SessionHandoff.relative(String(cString: resolved) + "/x.txt", to: link.path) == "x.txt")
    }
}

/// The same numbers in every run, so that a failure comes back.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
