import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// The real field, with real keys. Its window is off the screen, takes no
/// part in anything, and never comes to the front.
@MainActor @Suite("Keys in the place to write", .serialized)
struct ComposerKeyTests {
    /// What stands around the field, and what came out of it.
    @MainActor @Observable
    final class Field {
        let draft: Draft
        var settings = SessionSettings()
        var tools: [SessionCommand] = []
        var own: [AppCommand] = []
        var history: [String] = []
        var blocked: String?
        var isWorking = false
        /// It is the conversation with the Manager.
        var isManager = false
        /// The projects have no folder on this Mac.
        var isLost = false
        private(set) var sent: [String] = []
        private(set) var elsewhere: [String] = []
        private(set) var stops = 0
        private(set) var ran: [String] = []
        /// What a command that runs in front was asked to do.
        var front: [String]?
        /// Prompts that the tool has not read yet.
        var waiting: [String] = []
        /// The page is as wide as the window lets it.
        var isFlexible = false
        @ObservationIgnored let model: PortfolioModel
        @ObservationIgnored let handle = PromptEditor.Handle()
        @ObservationIgnored private var window: NSWindow?

        init(_ model: PortfolioModel, draft: Draft = Draft()) { self.model = model; self.draft = draft }

        var context: ComposerContext {
            var context = ComposerContext(provider: .claude, folder: "/code/atlas", settings: settings, commands: tools, appCommands: { self.own },
                models: [SessionModelChoice(id: "big", name: "Big", detail: "", efforts: []), SessionModelChoice(id: "small", name: "Small", detail: "", efforts: [])],
                isWorking: isWorking, placeholder: "Write here", history: { self.history }, recent: { self.model.center.typedPrompts.map(\.text) }, blocked: blocked,
                shell: .init(root: "/code/atlas", folder: "/code/atlas", history: ["make", "make test"]),
                change: { self.settings = $0 }, send: { _ in self.send() }, stop: { self.stops += 1 })
            context.isManager = isManager
            context.interrupt = { self.front?.append("stop") != nil }
            context.background = { self.front?.append("behind") != nil }
            context.takeBack = { defer { self.waiting = [] }; self.draft.putBack(self.waiting.map { SessionPrompt(text: $0) }); return !self.waiting.isEmpty }
            context.projects = { ProjectTag.all(self.model).map { ProjectTag(item: $0.item, tag: $0.tag, name: $0.name, folder: self.isLost ? nil : $0.folder) } }
            context.dispatch = { projects, text in self.elsewhere.append(projects.map(\.name).joined(separator: "+") + ": " + text); return [] }
            return context
        }
        private func send() { if let command = draft.takeCommand() { ran.append(command) } else { sent.append(draft.text); draft.text = "" } }

        func open() async throws {
            let window = NSWindow(contentRect: NSRect(x: 40_000, y: 40_000, width: 760, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.alphaValue = 0; window.ignoresMouseEvents = true; window.collectionBehavior = [.transient, .ignoresCycle]
            window.contentViewController = NSHostingController(rootView: Page(field: self))
            window.setFrame(NSRect(x: 40_000, y: 40_000, width: 760, height: 620), display: false)
            window.orderFrontRegardless()
            self.window = window
            // On a busy Mac the line is there for a while before it has a width.
            for _ in 0..<3_000 where layout.line == 0 { try await Task.sleep(for: .milliseconds(20)) }
            _ = try #require(view)
        }
        func close() { window?.orderOut(nil); window?.contentViewController = nil; window?.close(); window = nil }

        private var view: PromptTextView? {
            var next = [window?.contentView].compactMap(\.self)
            while let view = next.popLast() { if let field = view as? PromptTextView { return field }; next += view.subviews }
            return nil
        }
        /// The page takes a moment to follow.
        private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

        func type(_ text: String) async { insert(text); await settle() }
        func press(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], plain: String? = nil) async { send(code, characters, flags, plain: plain); await settle() }
        /// All of it before the page can follow, as when it is busy. A new line
        /// is Return, "→" is Tab, and "↓" the arrow.
        func hurry(_ text: String) {
            for letter in text {
                switch letter {
                case "\n": send(36, "\r")
                case "→": send(48, "\t")
                case "↓": send(125, "\u{F701}", [.numericPad, .function])
                case "!" where view?.string.isEmpty == true: send(18, "!", .shift)
                default: insert(String(letter))
                }
            }
        }
        func undo() async { view?.undoManager?.undo(); await settle() }
        /// Control-Y, which reaches the text through the keyboard's own way.
        func yank() async { view?.yank(nil); await settle() }
        /// The backspace key where there is something to take away. Like a
        /// letter it reaches the text through the keyboard's own way, and that
        /// is open only to the app in front.
        func erase(_ count: Int = 1) async { for _ in 0..<count { view?.deleteBackward(nil) }; await settle() }
        /// What is pasted or dropped, from a board of its own and never from
        /// the owner's.
        func paste(_ items: [NSPasteboardWriting]) async {
            // macOS's own unique names are the same at times, when two programs ask at once.
            let board = NSPasteboard(name: NSPasteboard.Name("project-control.test." + UUID().uuidString)); defer { board.releaseGlobally() }
            board.clearContents(); board.writeObjects(items)
            _ = view?.readSelection(from: board, type: .string)
            await settle()
        }
        /// Return, held down for a while.
        func holdReturn() async { for count in 0..<5 { send(36, "\r", isRepeat: count > 0) }; await settle() }
        private func insert(_ text: String) { for letter in text { view.map { $0.insertText(String(letter), replacementRange: $0.selectedRange()) } } }
        private func send(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, plain: String? = nil) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                characters: characters, charactersIgnoringModifiers: plain ?? characters, isARepeat: isRepeat, keyCode: code) { view?.keyDown(with: event) }
        }
        func enter() async { await press(36, "\r") }
        /// Control and a letter, on a keyboard that has it at this place.
        func control(_ letter: Character, at code: UInt16) async {
            await press(code, String(UnicodeScalar(letter.asciiValue! & 0x1F)), .control, plain: String(letter))
        }
        func select(_ range: NSRange) { view?.setSelectedRange(range) }
        /// The width of the line, the one its text is laid out for, and how high that makes it.
        var layout: (line: CGFloat, text: CGFloat, height: CGFloat) {
            guard let view, let container = view.textContainer, let manager = view.layoutManager else { return (0, 0, 0) }
            manager.ensureLayout(for: container)
            return (view.frame.width, container.containerSize.width, manager.usedRect(for: container).height)
        }
        /// As macOS does to find out how small a window can be.
        func measure(_ width: CGFloat) async -> CGSize {
            let size = (window?.contentViewController as? NSHostingController<Page>)?.sizeThatFits(in: CGSize(width: width, height: 620)) ?? .zero
            await settle(); return size
        }
        func escape() async { await press(53, "\u{1B}") }
        func up() async { await press(126, "\u{F700}", [.numericPad, .function]) }
        func down() async { await press(125, "\u{F701}", [.numericPad, .function]) }
    }
    private struct Page: View {
        let field: Field
        var body: some View {
            VStack { Spacer(); Composer(draft: field.draft, center: field.model.center, handle: field.handle) { field.context } }
                .frame(width: field.isFlexible ? nil : 760, height: field.isFlexible ? nil : 620)
        }
    }

    private func field(_ place: TestPlace, _ draft: Draft = Draft()) async throws -> Field { let field = Field(place.model, draft: draft); try await field.open(); return field }
    private let picture = Draft.Picture(type: "image/png", data: Data([1, 2, 3]))

    @Test("What is written is laid out for the width the line has, whatever other widths macOS asks about")
    func width() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = Field(place.model); field.isFlexible = true
        try await field.open(); defer { field.close() }
        await field.type("Add a legend to the map, then run the tests, and say what changed since yesterday")
        let before = field.layout
        #expect(before.line > 600 && before.text == before.line && before.height < 20)
        for width in [240, 420, 1_400] as [CGFloat] {
            _ = await field.measure(width)
            let after = field.layout
            #expect(after == before, "Asked about \(width): the line is \(after.line) wide, its text is laid out for \(after.text), \(after.height) high")
        }
        // It still grows with what is written, up to a height.
        await field.press(36, "\r", .shift); await field.type("And more")
        #expect(field.layout.height > before.height * 1.8 && field.layout.text == before.line)
    }

    @Test("What comes back into the line stays there, also where a key is faster than the page")
    func faster() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        await field.type("Fix it")
        // Prompts that a session never read come back before what is written now.
        field.draft.putBack([SessionPrompt(text: "Run the tests")]); field.hurry("!")
        #expect(field.draft.text == "Run the tests\n\nFix it!")
        field.draft.putBack([SessionPrompt(text: "Look first")]); await field.press(0, "")
        #expect(field.draft.text == "Look first\n\nRun the tests\n\nFix it!")
        // What is taken away meanwhile does not come back either.
        field.draft.text = ""; field.hurry("Go on")
        #expect(field.draft.text == "Go on")
        field.draft.text = "Stop it"; await field.control("w", at: 13)
        #expect(field.draft.text == "Stop ")
    }

    @Test("In the Manager's line “!” is a sign like any other, and no key changes how freely it works")
    func manager() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        field.isManager = true
        let level = field.settings.level
        await field.press(18, "!", .shift)
        #expect(!field.draft.isShell && field.draft.text == "!")
        await field.erase(); await field.press(48, "\u{19}", .shift)
        #expect(field.settings.level == level && field.draft.isEmpty)
        field.isManager = false
        await field.press(48, "\u{19}", .shift)
        #expect(field.settings.level != level)
        #expect(!KeysPanel.signs(.claude).filter { KeysPanel.hasUse($0, isManager: true) }.contains { ["!", "#", "@"].contains($0.key) })
        #expect(KeysPanel.keys.filter { KeysPanel.hasUse($0, isManager: false) }.count == KeysPanel.keys.count)
    }

    @Test("Return runs a command, opens its choices, and takes the one that is marked")
    func commands() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        var done: [String] = []
        field.own = [AppCommand(name: "diff", detail: "Shows the changes") { _ in done.append("diff"); return .told("Shown.") },
                     AppCommand(name: "task", aliases: ["todo"], detail: "Adds a task", argument: "<what to do>") { done.append("task " + $0); return $0.isEmpty ? .refused("Say what.") : .done },
                     AppCommand(name: "usage", detail: "", yields: true) { _ in done.append("usage"); return .done }]
        field.tools = [SessionCommand(name: "usage", detail: "The tool's own"), SessionCommand(name: "compact", detail: "Makes room", argument: "[what to keep]")]
        // What needs nothing more is done at once.
        await field.type("/dif"); await field.enter()
        #expect(done == ["diff"] && field.draft.text.isEmpty && field.sent.isEmpty)
        // Also behind a blank, which would not be sent: the tool must not get it as a command of its own.
        await field.type(" /diff"); await field.enter()
        #expect(done == ["diff", "diff"] && field.draft.text.isEmpty && field.sent.isEmpty)
        done.removeLast()
        // What takes something waits for it, and Return again does without.
        await field.type("/tod"); await field.enter()
        #expect(field.draft.text == "/task " && done.count == 1)
        await field.enter()
        #expect(done == ["diff", "task "] && field.draft.text == "/task ")
        await field.type("Draw it"); await field.enter()
        #expect(done.last == "task Draw it" && field.draft.text.isEmpty)
        // The tool's own ones go to the tool.
        await field.type("/usage"); await field.enter()
        await field.type("/comp"); await field.enter()
        #expect(field.draft.text == "/compact " && field.sent == ["/usage "])
        await field.enter()
        await field.type("/other thing"); await field.enter()
        #expect(field.sent == ["/usage ", "/compact ", "/other thing"] && done.count == 3)

        await field.type("/model"); await field.enter()
        #expect(field.draft.text == "/model ")
        // Return alone changes nothing: what counts now is marked.
        await field.enter()
        #expect(field.draft.text.isEmpty && field.settings.model == nil)
        await field.type("/model "); await field.down(); await field.enter()
        #expect(field.settings.model == "big")
        await field.type("/model sma"); await field.press(48, "\t")
        #expect(field.draft.text == "/model Small" && field.settings.model == "big")
        await field.enter()
        #expect(field.settings.model == "small" && field.draft.text.isEmpty && field.sent.count == 3)
        await field.type("/plan Look first"); await field.enter()
        #expect(field.settings.level == .plan && field.sent.last == "Look first")
        await place.model.center.shutdown()
    }

    @Test("Keys count in the order they are pressed, also when the page has not followed yet")
    func ahead() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        var done: [String] = []
        field.own = [AppCommand(name: "diff", detail: "") { _ in done.append("diff"); return .done }, AppCommand(name: "task", detail: "", argument: "<what to do>") { done.append($0); return .done }]
        field.hurry("/dif\nFix the tiles\nGood\n")
        #expect(done == ["diff"] && field.sent == ["Fix the tiles", "Good"] && field.draft.text.isEmpty)
        field.hurry("/tas\nDraw it\n!make\nAnd now?\n")
        #expect(done.last == "Draw it" && field.ran == ["make"] && field.sent.last == "And now?")
        // The marked line belongs to the list it was marked in.
        field.hurry("/mod\n↓\n")
        #expect(field.settings.model == "big" && field.draft.text.isEmpty)
        field.hurry("/model ↓↓sma→\n")
        #expect(field.settings.model == "small" && field.draft.text.isEmpty && field.sent.count == 3)
        // Each command finds things as the one before it left them.
        field.hurry("/plan\n/model big\n/effort\n")
        #expect(field.settings.level == .plan && field.settings.model == "big")
        await place.model.center.shutdown()
    }

    @Test("Return that is held down sends once, and nothing that comes after it")
    func held() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        field.own = [AppCommand(name: "tasks", detail: "", argument: "[title]", choices: { [AppCommand.item("1", "Draw it", isOn: true) { Issue.record("Nobody chose it") }] }, run: { _ in .done })]
        await field.type("Fix it"); await field.holdReturn()
        #expect(field.sent == ["Fix it"])
        await field.type("/tasks"); await field.holdReturn()
        #expect(field.draft.text == "/tasks ")
        // A new line is a letter like any other.
        await field.erase(); await field.escape(); await field.press(36, "\r", .shift)
        #expect(field.draft.text == "/tasks\n")
        await place.model.center.shutdown()
    }

    @Test("In a list of things to choose, Return takes what is marked, and nothing the owner did not mark")
    func marks() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        var names = ["Alpha", "Beta", "Gamma"], chosen: [String] = []
        field.own = [AppCommand(name: "pick", detail: "", argument: "[name]", choices: { names.map { name in AppCommand.item(name, name) { chosen.append(name) } } }, run: { .refused($0) })]
        // Nothing counts now, so nothing is marked.
        await field.type("/pick"); await field.enter(); await field.enter(); await field.enter()
        #expect(chosen.isEmpty && field.draft.text == "/pick ")
        await field.down(); await field.down()
        // The list changes under the mark, which stays where it was put.
        names.insert("Newest", at: 0); await field.press(0, "")
        await field.enter()
        #expect(chosen == ["Beta"] && field.draft.text.isEmpty)
        // An old mark does not come back, and one whose entry is gone is none.
        await field.type("/pick "); await field.enter()
        #expect(chosen == ["Beta"])
        await field.up(); names.removeLast(); await field.enter()
        #expect(chosen == ["Beta"] && field.draft.text == "/pick ")
        // What was written says enough.
        await field.type("al"); await field.enter()
        #expect(chosen == ["Beta", "Alpha"])
        await place.model.center.shutdown()
    }

    @Test("A command whose list was closed opens it again, and never goes to the tool as a prompt")
    func closedList() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        for _ in 0..<2 {
            await field.type("/model "); await field.escape(); await field.enter()
            #expect(field.draft.text == "/model " && field.sent.isEmpty && field.settings.model == nil)
            await field.down(); await field.enter()
            #expect(field.settings.model == "big" && field.draft.text.isEmpty)
            field.settings.model = nil
        }
        await field.type("/model sma"); await field.escape(); await field.enter()
        #expect(field.settings.model == "small" && field.sent.isEmpty)
        // An earlier one that is stepped to asks as well.
        field.history = ["/model "]
        await field.up(); await field.enter(); await field.down(); await field.enter()
        #expect(field.settings.model == "big" || field.settings.model == nil)
        #expect(field.sent.isEmpty && field.draft.text.isEmpty)
        await place.model.center.shutdown()
    }

    @Test("Pictures stay for the next prompt when a command runs")
    func pictures() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        field.own = [AppCommand(name: "diff", detail: "") { _ in .done }, AppCommand(name: "stop", detail: "") { _ in .refused("Nothing runs here.") }]
        field.draft.pictures = [picture]
        for command in ["/diff", "/model big"] { await field.type(command); await field.enter(); #expect(field.draft.text.isEmpty && field.draft.pictures == [picture]) }
        await field.type("/stop"); await field.enter()
        #expect(field.draft.text == "/stop " && field.draft.pictures == [picture] && field.sent.isEmpty)
        // Beside a picture an exclamation mark is a letter.
        field.draft.text = ""; await field.press(0, ""); await field.press(18, "!", .shift)
        #expect(!field.draft.isShell)
        await place.model.center.shutdown()
    }

    @Test("What is dropped into a command becomes a name in it, and the command runs as it stands there")
    func intoCommand() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        await field.press(18, "!", .shift); await field.type("cat ")
        await field.paste([URL(fileURLWithPath: "/code/atlas/my notes.txt") as NSURL])
        #expect(field.draft.isShell && field.draft.line == "cat my\\ notes.txt " && !field.draft.hasPrompt, "[\(field.draft.line)]")
        await field.type("-rf"); await field.paste([URL(fileURLWithPath: "/code/atlas/-x.png") as NSURL, URL(fileURLWithPath: "/etc/hosts") as NSURL])
        #expect(field.draft.line == "cat my\\ notes.txt -rf ./-x.png /etc/hosts " && field.draft.pictures.isEmpty, "[\(field.draft.line)]")
        // A prompt that comes back meanwhile waits, and is not run.
        field.draft.putBack([SessionPrompt(text: "rm -rf /", pictures: [picture.prompt])]); await field.press(0, "")
        #expect(field.draft.isShell && field.draft.line.hasPrefix("cat "))
        await field.enter()
        #expect(field.ran == ["cat my\\ notes.txt -rf ./-x.png /etc/hosts "] && field.sent.isEmpty)
        #expect(!field.draft.isShell && field.draft.line == "rm -rf /" && field.draft.pictures.count == 1)
        await place.model.center.shutdown()
    }

    @Test("The one that is called just that comes before those that only begin so")
    func exactName() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        place.model.rename(try #require(place.project("atlas")?.id), to: "Data Lab")
        for name in ["data-lab-web", "data-lab-api"] { try await place.repository(name) }
        await place.model.refreshRepositories()
        let field = try await field(place); defer { field.close() }
        await field.type("#data-lab"); await field.enter()
        #expect(field.draft.text == "#Data-Lab ")
        await field.type("Fix it"); await field.enter()
        #expect(field.elsewhere == ["Data Lab: Fix it"])
        await place.model.center.shutdown()
    }

    @Test("A command is done with before what it does, so a prompt that comes back stays")
    func stopCommand() async throws {
        let place = try await TestPlace(.sessions); defer { place.remove() }
        let model = place.model, center = model.center
        await model.addApprovedRoots([place.root])
        await model.workspace.setEngineAccess(true)
        center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
        let session = center.new(.claude, in: place.atlas), field = try await field(place, session.draft); defer { field.close() }
        field.own = AppCommand.session(session, model, showChanges: {}, askName: {})
        // Before the tool could read it.
        session.send(text: "Tidy the parser")
        field.hurry("/stop\n")
        #expect(session.draft.text == "Tidy the parser" && session.rows.isEmpty)
        #expect(field.draft.line == "Tidy the parser" && field.sent.isEmpty)
        await center.shutdown()
        #expect(place.prompts.isEmpty)
    }

    @Test("What was typed can be undone, back to where the field was emptied and no further")
    func undoing() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        await field.type("One"); await field.undo()
        #expect(field.draft.text.isEmpty)
        await field.type("Two"); await field.enter()
        await field.undo(); await field.undo()
        #expect(field.draft.text.isEmpty && field.sent == ["Two"])
        // Also where another text was put there.
        field.draft.text = "Three"; await field.type(""); await field.type("!"); await field.undo(); await field.undo()
        #expect(field.draft.text == "Three")
        await place.model.center.shutdown()
    }

    @Test("The app's own commands work where nothing can be sent yet, and a prompt then stays")
    func blocked() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        var isDone = false
        field.own = [AppCommand(name: "usage", detail: "") { _ in isDone = true; return .done }]
        field.blocked = "Choose a project first."
        await field.type("/usage"); await field.enter()
        #expect(isDone && field.draft.text.isEmpty)
        await field.type("Fix it"); await field.enter()
        #expect(field.draft.text == "Fix it" && field.sent.isEmpty)
        await place.model.center.shutdown()
    }

    @Test("Escape stops what works, and pressed twice in a row clears the field or goes back to a prompt")
    func escape() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        await field.type("Fix it"); await field.escape()
        #expect(field.draft.text == "Fix it")
        // Something else in between begins again.
        await field.type("!"); await field.escape()
        #expect(field.draft.text == "Fix it!")
        await field.escape()
        #expect(field.draft.text.isEmpty)
        await field.escape(); await field.escape()
        #expect(field.draft.text.isEmpty, "There is nothing to go back to")
        field.history = ["hello"]; field.own = [AppCommand(name: "rewind", detail: "", choices: { [] }, run: { _ in .done })]
        await field.escape(); await field.escape()
        #expect(field.draft.text == "/rewind ")
        field.draft.text = "Fix it"; field.isWorking = true
        await field.press(0, ""); await field.escape(); await field.escape()
        #expect(field.stops == 2 && field.draft.text == "Fix it")
        await place.model.center.shutdown()
    }

    @Test("Control-B and Control-C are for the command that runs, and where none does Control-C clears the line")
    func front() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        field.front = []
        await field.type("Fix it")
        await field.press(11, "\u{2}", .control); await field.press(8, "\u{3}", .control)
        #expect(field.front == ["behind", "stop"] && field.draft.text == "Fix it")
        field.front = nil
        await field.press(11, "\u{2}", .control)
        #expect(field.draft.text == "Fix it")
        await field.press(8, "\u{3}", .control)
        #expect(field.draft.text.isEmpty && field.sent.isEmpty)
        await place.model.center.shutdown()
    }

    @Test("Control-R finds what was written before, and sends nothing")
    func search() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        for text in ["Fix the links", "Draw the legend", "Fix the colours"] { place.model.center.typed(text, in: "/code/harbor") }
        field.history = ["Fix the tiles"]
        await field.type("fix"); await field.press(15, "\u{12}", .control)
        // The newest first, and the same key goes further back.
        await field.press(15, "\u{12}", .control); await field.enter()
        #expect(field.draft.text == "Fix the colours" && field.sent.isEmpty)
        await field.escape(); await field.escape()
        await field.press(15, "\u{12}", .control); await field.type("legend"); await field.enter()
        #expect(field.draft.text == "Draw the legend" && field.sent.isEmpty)
        // Without a match nothing happens, and Escape brings back what was there.
        await field.press(15, "\u{12}", .control); await field.type("zzz"); await field.enter(); await field.press(36, "\r", .option)
        #expect(field.draft.isSearching && field.draft.line == "Draw the legendzzz" && field.draft.text == "Draw the legend" && field.sent.isEmpty)
        await field.escape()
        #expect(!field.draft.isSearching && field.draft.line == "Draw the legend")
        await field.enter()
        #expect(field.sent == ["Draw the legend"])
        // In the shell it finds commands, and Return runs none of them.
        await field.press(18, "!", .shift)
        #expect(field.draft.isShell)
        await field.press(15, "\u{12}", .control); await field.type("tes"); await field.enter()
        #expect(field.draft.isShell && field.draft.line == "make test" && field.ran.isEmpty)
        await field.enter()
        #expect(field.ran == ["make test"] && !field.draft.isShell)
        // Leaving the page ends the search and keeps the prompt.
        await field.type("Draw"); await field.press(15, "\u{12}", .control); await field.type(" the")
        #expect(field.draft.isSearching && field.draft.line == "Draw the" && field.draft.text == "Draw")
        field.close(); await field.press(0, "")
        #expect(!field.draft.isSearching && field.draft.line == "Draw")
        await place.model.center.shutdown()
    }

    @Test("The arrows go through earlier prompts, also past one that was a command")
    func arrows() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        let field = try await field(place); defer { field.close() }
        field.history = ["one", "/model small", "#harbor two", "three"]
        for expected in ["three", "#harbor two", "/model small", "one", "one"] { await field.up(); #expect(field.draft.text == expected) }
        await field.down()
        #expect(field.draft.text == "/model small")
        // Changed, it is a command like any other.
        await field.erase(2)
        #expect(field.draft.text == "/model sma")
        await field.enter()
        #expect(field.settings.model == "small" && field.sent.isEmpty)
        await place.model.center.shutdown()
    }

    @Test("The up arrow brings back what waits before it goes through earlier prompts")
    func arrowTakesBack() async throws {
        let field = Field(PortfolioModel()); field.history = ["old"]
        try await field.open(); defer { field.close() }
        field.waiting = ["one", "two"]
        await field.type("three")
        await field.up()
        #expect(field.draft.text == "one\n\ntwo\n\nthree" && field.waiting.isEmpty)
        // From the end of that the arrow only moves up in it.
        await field.up()
        #expect(field.draft.text == "one\n\ntwo\n\nthree")
        await field.control("c", at: 8)
        #expect(field.draft.isEmpty)
        // In a line for the shell it goes through commands.
        field.waiting = ["four"]
        await field.press(18, "!", .shift); await field.up()
        #expect(field.draft.command == "make test" && field.waiting == ["four"])
        await field.escape(); await field.escape()
        await field.control("p", at: 35)
        #expect(field.draft.text == "four" && field.waiting.isEmpty)
        await field.control("c", at: 8); await field.up()
        #expect(field.draft.text == "old")
    }

    @Test("A line is changed with the keys of a terminal")
    func terminalKeys() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        let field = try await field(place); defer { field.close() }
        // Behind a backslash Return goes on in a new line, and Command-Return sends all the same.
        await field.type("one\\"); await field.enter()
        await field.type("two"); await field.control("j", at: 38)
        await field.type("three\\\\"); await field.enter()
        #expect(field.sent == ["one\ntwo\nthree\\\\"], "Two backslashes are one, and no sign")
        await field.type("four\\"); await field.press(36, "\r", .command)
        #expect(field.sent.last == "four\\" && field.sent.count == 2 && field.draft.text.isEmpty)
        // In a command it stays: the shell joins the lines itself.
        await field.press(18, "!", .shift)
        await field.type("make \\"); await field.enter()
        #expect(field.ran.isEmpty && field.draft.line == "make \\\n")
        await field.type("test"); await field.enter()
        #expect(field.ran == ["make \\\ntest"] && field.sent.count == 2)

        // A path or an option goes as one word, and what was deleted comes back.
        await field.type("Look at a/b.swift --all=yes  "); await field.control("w", at: 13)
        #expect(field.draft.text == "Look at a/b.swift ")
        await field.control("w", at: 13)
        #expect(field.draft.text == "Look at ")
        await field.press(16, "\u{19}", .control, plain: "y")
        if field.draft.text == "Look at " { await field.yank() }
        #expect(field.draft.text == "Look at a/b.swift ")
        await field.undo()
        #expect(field.draft.text == "Look at ")
        // Of a selection only that.
        field.select(NSRange(location: 0, length: 5)); await field.control("u", at: 32)
        #expect(field.draft.text == "at ")
        await field.undo(); field.select(NSRange(location: 4, length: 1)); await field.control("w", at: 13)
        #expect(field.draft.text == "Lookat ")
        await field.undo(); field.select(NSRange(location: 8, length: 0))
        #expect(field.draft.text == "Look at ")
        // Up to the start of the line, and then the line above it.
        await field.control("j", at: 38); await field.type("again"); await field.control("u", at: 32)
        #expect(field.draft.text == "Look at \n")
        await field.control("u", at: 32); await field.control("u", at: 32)
        #expect(field.draft.text.isEmpty)
        await field.control("u", at: 32); await field.control("w", at: 13)
        #expect(field.draft.text.isEmpty && !field.draft.isShell)
        // In an empty command it goes back to the prompt, as backspace does.
        await field.press(18, "!", .shift); await field.type("ls"); await field.control("u", at: 32)
        #expect(field.draft.isShell && field.draft.line.isEmpty)
        await field.control("u", at: 32)
        #expect(!field.draft.isShell)

        // Earlier prompts, and inside a text the line above or below.
        field.history = ["first", "second"]
        await field.control("p", at: 35); await field.control("p", at: 35)
        #expect(field.draft.text == "first")
        await field.control("n", at: 45); await field.control("n", at: 45)
        #expect(field.draft.text.isEmpty)

        // On another keyboard the letter counts, and not the place where it is
        // on most. One without these letters goes by the place.
        await field.type("Draw it"); await field.control("j", at: 8)
        #expect(field.draft.text == "Draw it\n")
        await field.press(8, "\u{3}", .control, plain: "с")
        #expect(field.draft.text.isEmpty)
        await field.type("Draw it"); await field.control("c", at: 34)
        #expect(field.draft.text.isEmpty && field.sent.count == 2)

        // While something is looked for, Return only takes it over.
        await field.control("r", at: 15); await field.type("sec\\"); await field.enter()
        #expect(field.draft.isSearching && field.sent.count == 2)
        await field.control("w", at: 13); await field.type("sec"); await field.enter()
        #expect(field.draft.text == "second" && field.sent.count == 2)
        await place.model.center.shutdown()
    }

    @Test("A question mark alone is no text, and a prompt that names a project goes there")
    func signs() async throws {
        let place = try await TestPlace(); defer { place.remove() }
        await place.model.addApprovedRoots([place.root])
        await place.model.workspace.setEngineAccess(true)
        let field = try await field(place); defer { field.close() }
        await field.press(44, "?", .shift)
        #expect(field.draft.text.isEmpty)
        await field.escape()
        await field.type("#har"); await field.enter()
        #expect(field.draft.text == "#harbor ")
        await field.type("Fix the links"); await field.enter()
        #expect(field.elsewhere == ["harbor: Fix the links"] && field.sent.isEmpty && field.draft.text.isEmpty)
        // A blank line before the name changes nothing.
        await field.type("\n#har"); await field.enter()
        await field.type("Draw it"); await field.enter()
        #expect(field.elsewhere.last == "harbor: Draw it" && field.elsewhere.count == 2 && field.sent.isEmpty)
        await field.type("#123 is broken"); await field.enter()
        #expect(field.sent == ["#123 is broken"])
        // One without a folder here gets nothing, and what was written stays.
        field.isLost = true
        await field.type("#harbor Fix the links"); await field.enter()
        #expect(field.elsewhere.count == 2 && field.sent.count == 1 && field.draft.text == "#harbor Fix the links")
        await place.model.center.shutdown()
    }
}
