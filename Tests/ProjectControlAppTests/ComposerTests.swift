import AppKit
import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

@Suite("The place to write, and the ways around")
@MainActor
struct ComposerTests {
    private func find(_ text: String, _ provider: AgentProvider = .claude) -> SuggestionQuery? {
        SuggestionQuery.find(in: text, caret: (text as NSString).length, provider: provider)
    }

    @Test("A slash offers commands at the start only, a dollar sign skills in Codex, an at sign files")
    func suggestions() {
        #expect(find("/com") == SuggestionQuery(kind: .command, text: "com", range: NSRange(location: 0, length: 4)))
        #expect(find("$ti", .codex)?.kind == .skill && find("$ti") == nil)
        #expect(find("Read @Sources/Ma")?.text == "Sources/Ma")
        // Counted the way the text view counts, also after an emoji.
        #expect(find("😀 @Ma")?.range == NSRange(location: 3, length: 3))
        #expect(find(" \n/com")?.range == NSRange(location: 2, length: 4))
        for text in ["", "plain", "go /com", "/usr/bin", "@Ma then", "50 $"] { #expect(find(text) == nil, "\(text)") }
        #expect(SuggestionQuery.find(in: "/compact now", caret: 4, provider: .claude)?.text == "com")
        #expect(SuggestionQuery.find(in: "/compact", caret: -1, provider: .claude) == nil)
        #expect(find("@" + String(repeating: "x", count: 400)) == nil)
    }

    @Test("Commands that begin with the word come first, then parts of names")
    func commandOrder() {
        let all = [SessionCommand(name: "preview", detail: ""), SessionCommand(name: "plugin:review", detail: ""), SessionCommand(name: "review", detail: ""),
                   SessionCommand(name: "compact", detail: ""), SessionCommand(name: "tidy", detail: "", skillPath: "/skills/tidy/SKILL.md")]
        func names(_ text: String, _ provider: AgentProvider = .codex) -> [String] { find(text, provider).map { SuggestionQuery.commands($0, in: all).map(\.name) } ?? [] }
        #expect(names("/review") == ["review", "plugin:review", "preview"])
        #expect(names("/") == ["compact", "plugin:review", "preview", "review"])
        #expect(names("$") == ["tidy"] && names("$x").isEmpty)
        #expect(Draft.skills(in: "Use $tidy now", of: all).map(\.name) == ["tidy"])
        #expect(Draft.skills(in: "$tidying /review", of: all).isEmpty)
    }

    @Test("What is pasted shows everything it holds")
    func pasting() {
        #expect(PromptTextView.pasted("a\r\nb\rc") == "a\nb\nc")
        #expect(PromptTextView.pasted("Sum it up\u{E0069}\u{200B}") == "Sum it up\\u{E0069}\\u{200B}")
        #expect(PromptTextView.pasted("👩‍💻 let x = 1\n\tprint(x)") == "👩‍💻 let x = 1\n\tprint(x)")
        // A repository chooses the names of its files.
        #expect(Composer.mention("Sources/Map.swift") == "@Sources/Map.swift" && Composer.mention("My notes.md") == "@\"My notes.md\"")
        #expect(Composer.mention("a\u{E0069}.md") == "@a\\u{E0069}.md")
    }

    @Test("Prompts that come back stand before what is being written, with their pictures")
    func putBack() {
        let draft = Draft(), picture = SessionPrompt.Picture(type: "image/png", data: Data([1]))
        draft.text = "third"
        draft.putBack([SessionPrompt(text: "first", pictures: [picture]), SessionPrompt(text: "second")])
        #expect(draft.text == "first\n\nsecond\n\nthird" && draft.pictures.map(\.prompt) == [picture])
        draft.putBack([])
        let prompt = draft.take(.later)
        #expect(prompt.text == "first\n\nsecond\n\nthird" && prompt.pictures == [picture] && prompt.timing == .later && draft.isEmpty)
    }

    @Test("Pictures are made small enough for the tools; anything else is refused")
    func pictures() throws {
        func png(_ width: Int, _ height: Int) throws -> Data {
            let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try #require(image.representation(using: .png, properties: [:]))
        }
        let small = try png(40, 20)
        #expect(PromptPicture.picture(from: small).map { $0.type == "image/png" && $0.data == small } == true)
        let large = try #require(PromptPicture.picture(from: try png(3_000, 300)))
        let read = try #require(NSBitmapImageRep(data: large.data))
        #expect(max(read.pixelsWide, read.pixelsHigh) == PromptPicture.maximumPixels && large.data.count <= PromptPicture.maximumBytes)
        #expect(PromptPicture.picture(from: Data("not a picture".utf8)) == nil)
        for (name, isPicture) in [("a.png", true), ("b.HEIC", true), ("c.svg", false), ("d.swift", false), ("e", false)] {
            #expect(PromptPicture.isPicture(URL(fileURLWithPath: "/tmp/\(name)")) == isPicture, "\(name)")
        }
    }

    @Test("A step says in plain words what is done and to what")
    func steps() {
        func step(_ kind: TimelineStep.Kind, _ subject: String, _ status: TimelineStep.Status = .succeeded, _ changes: [FileChange] = []) -> String {
            StepText.now(TimelineStep(kind: kind, tool: "Tool", subject: subject, status: status, changes: changes), folder: "/code/atlas")
        }
        #expect(step(.command, "make\nmake test", .running) == "Running make ⏎ make test")
        #expect(step(.command, "rm -rf ~\u{202E}", .declined) == "Not allowed: rm -rf ~\\u{202E}")
        #expect(step(.read, "/code/atlas/Sources/Map.swift") == "Read Sources/Map.swift")
        #expect(step(.search, "tiles in /code/atlas/Sources") == "Searched for tiles in Sources")
        #expect(step(.search, "tiles in /code/atlas") == "Searched for tiles")
        #expect(step(.other, "x", .stopped) == "Stopped: x")
        let files = ["/code/atlas/a.swift", "/code/atlas/b.swift"].map { FileChange(path: $0, kind: .added, diff: "") }
        #expect(step(.edit, "a.swift", .succeeded, files) == "Created a.swift and 1 more")
        #expect(step(.edit, "/etc/hosts", .running) == "Changing /etc/hosts")
    }

    @Test("Command-K finds by any words, and names that begin with the first one win")
    func switcher() {
        func item(_ title: String, _ text: String = "") -> QuickSwitcher.Item {
            QuickSwitcher.Item(id: title, title: title, detail: "", mark: .symbol("circle"), text: title + " " + text, open: {})
        }
        let items = [item("Cache map tiles", "atlas Codex"), item("Map colours", "atlas Claude Code"), item("Harbor", "Project")]
        func found(_ text: String) -> [String] { QuickSwitcher.matches(text, in: items).map(\.title) }
        #expect(found("") == ["Cache map tiles", "Map colours", "Harbor"])
        #expect(found("MAP") == ["Map colours", "Cache map tiles"])
        #expect(found("codex map") == ["Cache map tiles"] && found("atlas harbor").isEmpty)
        #expect(QuickSwitcher.matches("", in: (0..<90).map { item("\($0)") }).count == QuickSwitcher.limit)
    }
}
