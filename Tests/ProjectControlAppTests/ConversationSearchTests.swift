import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

@MainActor @Suite("Finding something in a conversation")
struct ConversationSearchTests {
    private func row(_ id: String, _ content: TimelineRow.Content) -> TimelineRow { TimelineRow(id: id, date: nil, content: content, isStreaming: false) }
    private func step(_ id: String, _ subject: String, output: String = "", diff: String = "") -> TimelineEntry {
        TimelineEntry(id: id, content: .step(TimelineStep(kind: .edit, tool: "Edit", subject: subject, status: .succeeded, output: output, changes: diff.isEmpty ? [] : [FileChange(path: subject, kind: .edited, diff: diff)])))
    }
    private var rows: [TimelineRow] {
        [row("prompt", .prompt(TimelinePrompt(text: "Why are there white lines?"))),
         row("steps", .steps([step("1", "/code/atlas/Tiles.swift", diff: "@@ -1 +1 @@\n+let overlap = 1"), step("2", "make test", output: "Résumé: 3 passed"), TimelineEntry(id: "3", content: .thinking("Half pixels, I think."))])),
         row("answer", .answer("The lines come from **half** `pixels`.")),
         row("shell", .shell(ShellRun(id: "r", command: "git log", output: "a1b2 Round the edges"))),
         row("notice", .notice(TimelineNotice("The memory was summarised", detail: "All about tiles"))),
         row("end", .turnEnd(TimelineTurnEnd(.finished), changes: [ChangedFile(path: "/code/atlas/Legend.swift", kind: .added, added: 1, removed: 0)]))]
    }

    @Test("Everything that can be read is looked through, also what is folded away")
    func matches() {
        func found(_ words: String) -> [String] { ConversationSearch.matches(words, in: rows, folder: "/code/atlas") }
        #expect(found("LINES") == ["prompt", "answer"] && found("tiles") == ["steps", "notice"])
        // Bold and code are only a look, so a phrase is found across them.
        #expect(found("from half pixels.") == ["answer"] && found("half pixels") == ["steps", "answer"])
        #expect(found("overlap = 1") == ["steps"] && found("resume") == ["steps"] && found("a1b2") == ["shell"] && found("Legend") == ["end"])
        #expect(found("white  lines").isEmpty && found("harbor").isEmpty)
    }

    @Test("What a row never shows is not found in it")
    func hidden() {
        let folder = "/code/atlas"
        func part(_ words: String, _ step: TimelineStep) -> ConversationSearch.Part? { ConversationSearch.part(of: step, words, folder) }
        // The folder the session works in is left out of every name.
        let change = FileChange(path: "/code/atlas/Tiles.swift", kind: .edited, diff: "@@ -1,2 +1,2 @@ func draw\n let a = 1\n-let b = 2\n+let c = 3\n")
        var edit = TimelineStep(kind: .edit, tool: "Edit", subject: change.path, status: .succeeded, output: "The file was updated", changes: [change])
        #expect(ConversationSearch.matches("code/atlas", in: rows, folder: folder).isEmpty)
        #expect(part("tiles", edit) == .line && part("let c", edit) == .change(change.id) && part("func draw", edit) == nil && part("+let", edit) == nil)
        // What an edit says of itself is there only when it did not work.
        #expect(part("updated", edit) == nil); edit.status = .failed; #expect(part("updated", edit) == .output)
        // Of several files the line names the first.
        edit.changes.append(FileChange(path: "/code/atlas/Old.swift", kind: .moved, diff: "", movedTo: "/code/atlas/New.swift"))
        #expect(part("tiles", edit) == .line && part("old.swift → new", edit) == .change(edit.changes[1].id) && part("1 more", edit) == .line)

        let long = TimelineStep(kind: .command, tool: "Bash", subject: "cat <<'END'\nhalf a pixel\nEND", note: "Writes it down", status: .succeeded)
        #expect(part("half a", long) == .subject && part("⏎", long) == nil && part("writes", long) == .note)
        let asked = TimelineStep(kind: .question, tool: "AskUserQuestion", subject: "Which one?\nAnd which colour?", status: .succeeded)
        #expect(part("colour", asked) == .subject && StepText.whole(asked, folder: folder) == asked.subject)
        let read = TimelineStep(kind: .read, tool: "Read", subject: "/code/atlas/" + String(repeating: "deep/", count: 30) + "a.txt", status: .succeeded)
        #expect(part("a.txt", read) == .subject && part("code/atlas", read) == nil)

        func answer(_ text: String, _ words: String) -> Bool { !ConversationSearch.matches(words, in: [row("a", .answer(text))], folder: folder).isEmpty }
        let text = "See [the *guide*](https://example.com/secret) first &amp; `run_it` now.\n\n| Name | Size |\n|---|---|\n| tile | 12 |\n\n```swift\nlet x = 1\n```"
        for words in ["see the guide first & run_it now", "NAME", "tile", "let x", "guide"] { #expect(answer(text, words), "\(words)") }
        for words in ["secret", "example.com", "|", "```", "amp;", "tile 12"] { #expect(!answer(text, words), "\(words)") }
        // Of a very long text only the end is there.
        let all = "beginning " + String(repeating: "word ", count: 40_000) + "ending"
        #expect(!answer(all, "beginning") && answer(all, "ending"))
        // A turn that ended well says nothing of its own.
        let end = [row("e", .turnEnd(TimelineTurnEnd(.finished, message: "all good"), changes: [])), row("f", .turnEnd(TimelineTurnEnd(.failed, message: "all bad"), changes: []))]
        #expect(ConversationSearch.matches("all", in: end, folder: folder) == ["f"])
    }

    /// The conversation as it is drawn, off the screen.
    @MainActor
    private final class Page {
        let session: LiveSession
        private let window: NSWindow
        init(_ session: LiveSession) {
            self.session = session
            window = NSWindow(contentRect: NSRect(x: 40_000, y: 40_000, width: 860, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true; window.collectionBehavior = [.transient, .ignoresCycle]
            window.appearance = NSAppearance(named: .aqua)
            window.contentViewController = NSHostingController(rootView: Transcript(session: session).frame(width: 860, height: 520))
            window.setFrameOrigin(NSPoint(x: 40_000, y: 40_000)); window.orderFrontRegardless()
        }
        func close() { window.orderOut(nil); window.contentViewController = nil; window.close() }

        /// Whether the words are marked in what can be seen right now. The row
        /// has the same colour, but far weaker.
        var isMarked: Bool {
            guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
            view.cacheDisplay(in: view.bounds, to: picture)
            guard let data = picture.bitmapData, picture.samplesPerPixel >= 3 else { return false }
            var count = 0
            for y in 0..<picture.pixelsHigh {
                for x in 0..<picture.pixelsWide {
                    let pixel = data + y * picture.bytesPerRow + x * picture.samplesPerPixel
                    if pixel[0] > 200, pixel[1] > 200, pixel[2] < 90 { count += 1 }
                }
            }
            return count > 60
        }
        func look(_ words: String) async -> [String] {
            session.search.words = words; session.search.open()
            await session.search.look(in: session.rows, folder: session.folder)
            return session.search.found
        }
        /// A Mac that has much to do takes a while to draw it.
        func waitUntilMarked() async -> Bool {
            let deadline = ContinuousClock.now + .seconds(60)
            var looks = 0
            while looks < 40 || ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)); if isMarked { return true }; looks += 1 }
            return false
        }
        /// What of the conversation can be seen, to say so where that is wrong.
        var place: String {
            func all(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all) }
            guard let page = window.contentView.flatMap({ all($0).first }) else { return "no page" }
            let seen = page.documentVisibleRect
            return "\(Int(seen.minY)) to \(Int(seen.maxY)) of \(Int(page.documentView?.frame.height ?? 0)) is seen"
        }
    }

    @Test("Every place that is found is shown, however long, folded or far back it is")
    func shown() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let session = place.model.center.new(.claude, in: place.atlas)
        func lines(_ word: String, _ count: Int, at place: Int) -> String { (1...count).map { $0 == place ? "here is \(word) in it" : "line \($0) of many" }.joined(separator: "\n") }
        func file(_ name: String) -> String { place.atlas + "/" + name }
        let hunk = "@@ -1,900 +1,900 @@\n" + (1...900).map { $0 == 700 ? "+let plum = 1" : " let a\($0) = 0" }.joined(separator: "\n")
        func edit(_ id: String, _ changes: [FileChange]) -> TimelineEntry { TimelineEntry(id: id, content: .step(TimelineStep(kind: .edit, tool: "Edit", subject: changes[0].path, status: .succeeded, changes: changes))) }
        func run(_ id: String, _ kind: TimelineStep.Kind, _ subject: String, _ output: String = "", note: String? = nil) -> TimelineEntry {
            TimelineEntry(id: id, content: .step(TimelineStep(kind: kind, tool: "Bash", subject: subject, note: note, status: .succeeded, output: output)))
        }
        func prompt(_ id: String, _ text: String) -> TimelineEntry { TimelineEntry(id: id, content: .prompt(TimelinePrompt(text: text))) }
        func answer(_ id: String, _ text: String) -> TimelineEntry { TimelineEntry(id: id, content: .answer(text)) }
        var entries = [prompt("p1", lines("apple", 200, at: 120)),
                       answer("a1", (1...90).map { $0 == 4 ? "Here is a [link to cherry](https://example.com)." : "Paragraph \($0) is about something else." }.joined(separator: "\n\n"))]
        // Many rows, so that the first ones are not there at once.
        for number in 0..<80 { entries += [prompt("q\(number)", "Next"), answer("b\(number)", "Fine.")] }
        entries += [prompt("p2", "Go on"),
            run("s1", .command, "make", lines("banana", 400, at: 9)), run("s2", .command, "printf 'one'\nprintf 'mango'"), edit("s3", [FileChange(path: file("A.swift"), kind: .edited, diff: hunk)]),
            edit("s4", [FileChange(path: file("B.swift"), kind: .edited, diff: "@@ -1 +1 @@\n-a\n+b"), FileChange(path: file("deep/Fig.swift"), kind: .edited, diff: "@@ -1 +1 @@\n-a\n+b")]),
            run("s5", .search, String(repeating: "x", count: 70) + "papaya" + String(repeating: "y", count: 70)), run("s6", .command, "make json", String(repeating: "{\"a\":0},", count: 3_000) + "\"lemon\"" + String(repeating: ",{\"a\":0}", count: 3_000)),
            TimelineEntry(id: "t1", content: .thinking(lines("walnut", 60, at: 30).replacingOccurrences(of: "\n", with: "\n\n"))), run("s7", .question, "Which one?\nWith quince?"), run("s8", .command, "ls", note: "Lists every olive"),
            TimelineEntry(id: "n1", content: .notice(TimelineNotice("The memory was summarised", detail: "All about dates"))),
            TimelineEntry(id: "e0", content: .turnEnd(TimelineTurnEnd(.failed, message: "Out of medlars"))), prompt("p5", String(repeating: "word ", count: 500) + "persimmon " + String(repeating: "word ", count: 250)),
            TimelineEntry(id: "r1", content: .shell(ShellRun(id: "r1", command: "seq 90000", root: place.atlas, folder: place.atlas, output: lines("ginger", 9_000, at: 40), status: .ended))),
            TimelineEntry(id: "r2", content: .shell(ShellRun(id: "r2", command: lines("pepper", 40, at: 33), root: place.atlas, folder: place.atlas, output: "ok", status: .ended)))]
        // The turn's own list of files comes from its edits.
        entries += (1...9).map { edit("f\($0)", [FileChange(path: file($0 == 9 ? "Raisin.swift" : "F\($0).swift"), kind: .edited, diff: "")]) }
        entries += [TimelineEntry(id: "e1", content: .turnEnd(TimelineTurnEnd(.finished))), prompt("p3", "Thanks"), answer("z", "Bye."), prompt("p4", "One more"), answer("z2", lines("nothing", 60, at: 0))]
        session.show(SessionTimeline(entries))
        let page = Page(session); defer { page.close() }
        #expect(!page.isMarked)
        for words in ["apple", "link to cherry", "banana", "mango", "plum = 1", "deep/fig", "papaya", "lemon", "walnut", "quince", "olive", "summarised", "dates", "medlar", "persimmon", "ginger", "pepper", "raisin"] {
            let found = await page.look(words)
            #expect(!found.isEmpty, "\(words) is not found")
            for _ in found { #expect(await page.waitUntilMarked(), "\(words) is found in \(session.search.current ?? "") and not shown: \(page.place)"); session.search.move(-1) }
        }
        await place.model.center.shutdown()
    }

    @Test("It begins at the end, goes up, and stays where it is while the session goes on")
    func moving() async {
        let search = ConversationSearch()
        search.words = "lines"
        func look(_ rows: [TimelineRow]) async { await search.look(in: rows, folder: "/code/atlas") }
        await look(rows)
        #expect(search.found.isEmpty, "Nothing is looked for while it is closed")
        search.open(); await look(rows)
        #expect(search.found == ["prompt", "answer"] && search.current == "answer")
        search.move(-1); #expect(search.current == "prompt")
        await look(rows + [row("new", .answer("More lines"))])
        #expect(search.current == "prompt" && search.found.count == 3)
        search.move(-1); #expect(search.current == "new")
        search.move(1); #expect(search.current == "prompt")
        // Other words begin at the end again.
        search.words = "  tiles "; await look(rows)
        #expect(search.current == "notice")
        search.words = "harbor"; await look(rows)
        #expect(search.current == nil && search.found.isEmpty)
        search.move(1)
        search.words = "tiles"; await look(rows); search.close()
        #expect(!search.isOpen && search.current == nil && search.words == "tiles")
    }

    @Test("The words are marked wherever they stand, and nothing else changes")
    func marking() {
        func marked(_ text: AttributedString, _ words: String?) -> [String] {
            let text = text.marking(words)
            return text.runs.filter { $0.backgroundColor != nil }.map { String(text[$0.range].characters) }
        }
        #expect(marked("Lines and more lines, líneS", "lines") == ["Lines", "lines", "líneS"])
        #expect(marked("aaa", "aa") == ["aa"] && marked("😀 b 😀", "😀") == ["😀", "😀"])
        for words in [nil, "", "x"] as [String?] { #expect(marked("Lines", words).isEmpty) }
        var bold = AttributedString("half pixels"); bold.inlinePresentationIntent = .stronglyEmphasized
        #expect(bold.marking("pixels").runs.allSatisfy { $0.inlinePresentationIntent == .stronglyEmphasized } && String(bold.marking("pixels").characters) == "half pixels")
    }

    @Test("Of a long text the lines around the words are shown")
    func excerpt() {
        let text = (1...100).map { "line \($0)" }.joined(separator: "\n")
        #expect(ConversationSearch.excerpt(text, "line 50", around: 2) == "…\nline 48\nline 49\nline 50\nline 51\nline 52\n…")
        #expect(ConversationSearch.excerpt(text, "LINE 1", around: 1) == "line 1\nline 2\n…" && ConversationSearch.excerpt(text, "line 100", around: 1) == "…\nline 99\nline 100")
        #expect(ConversationSearch.excerpt(text, "harbor") == nil && ConversationSearch.excerpt(text, nil) == nil && ConversationSearch.excerpt("a\nb", "b") == nil)
        // One line can be as long as a whole text.
        let long = String(repeating: "a", count: 5_000) + "Lemon" + String(repeating: "b", count: 5_000), part = ConversationSearch.excerpt(long + "\nnext", "lemon")
        #expect(part?.hasPrefix("…aaa") == true && part?.contains("aLemonb") == true && part?.hasSuffix("bbb…\nnext") == true && (part?.count ?? 0) < 700)
        #expect(ConversationSearch.excerpt("lemon" + long, "lemon")?.hasPrefix("lemonaaa") == true)
    }

    @Test("Command-F looks in what is open")
    func find() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let model = place.model
        await model.addApprovedRoots([place.root])
        await model.workspace.setEngineAccess(true)
        model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        model.open(.projects); model.find()
        #expect(model.searchCount == 1 && !model.showsSwitcher)
        model.open(.work); model.find()
        #expect(model.searchCount == 2)
        model.open(.home); model.find()
        #expect(model.showsSwitcher && model.searchCount == 2); model.showsSwitcher = false
        // A blank session has nothing to look through.
        model.newSession(.claude, in: place.atlas); model.find()
        let session = try #require(model.openSession)
        #expect(model.showsSwitcher && !session.search.isOpen); model.showsSwitcher = false
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished && !session.isWorking })
        model.find()
        #expect(session.search.isOpen && !model.showsSwitcher)
        await model.center.shutdown()
    }
}
