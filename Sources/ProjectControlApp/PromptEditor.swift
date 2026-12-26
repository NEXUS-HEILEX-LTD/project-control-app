import AppKit
import ImageIO
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// The text field prompts are written in. It grows with the text, sends with
/// Return, and takes pictures and files by pasting or dropping them.
struct PromptEditor: NSViewRepresentable {
    enum Key: Equatable {
        case send(SessionPrompt.Timing), escape, tab, backTab, up, down
        /// Return behind a backslash, which goes on in a new line.
        case goOn
        /// "!" in an empty field.
        case shell
        /// The backspace key in an empty field.
        case deleteBack
        /// Control-C.
        case interrupt
        /// Control-B.
        case background
        /// Control-R.
        case search
        /// "?" in an empty field.
        case help
    }

    /// Reaches the text view from outside: to focus it, or to replace a word.
    @MainActor
    final class Handle {
        fileprivate weak var view: PromptTextView?
        func focus() {
            guard let view, let window = view.window, window.firstResponder !== view else { return }
            window.makeFirstResponder(view)
        }
        /// Where the next letter goes.
        var caret: Int { view.map { NSMaxRange($0.selectedRange()) } ?? 0 }
        func toEnd() { view.map { $0.setSelectedRange(NSRange(location: ($0.string as NSString).length, length: 0)) } }
        /// Shows a text that did not come from its own keys. What an input
        /// method was composing is in it as far as it got.
        func show(_ text: String) {
            guard let view, view.string != text else { return }
            if view.hasMarkedText() { view.inputContext?.discardMarkedText(); view.unmarkText() }
            view.string = text
            view.changes.removeAllActions()
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            view.scrollRangeToVisible(view.selectedRange())
        }
        /// Goes through the text view, so that it can be undone.
        func replace(_ range: NSRange, with text: String) {
            guard let view, NSMaxRange(range) <= (view.string as NSString).length else { return }
            view.insertText(text, replacementRange: range)
        }
        var hasFocus: Bool { view.map { $0.window?.firstResponder === $0 } ?? false }
    }

    @Binding var text: String
    @Binding var caret: Int
    var handle: Handle
    var label: String
    /// A command, in the type that code is written in.
    var isCode = false
    var minimumHeight: CGFloat = 22
    var maximumHeight: CGFloat = 260
    /// Returns whether the key did something.
    var press: (Key) -> Bool
    var attach: (NSPasteboard) -> Bool

    static let font = NSFont.systemFont(ofSize: 14), codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = PromptTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.isRichText = false; view.importsGraphics = false; view.allowsUndo = true
        view.font = Self.font; view.textColor = .labelColor; view.drawsBackground = false
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true; view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // Prompts hold code: nothing may be changed while typing.
        view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false; view.isAutomaticSpellingCorrectionEnabled = false
        view.setAccessibilityLabel(label)
        view.setAccessibilityIdentifier("project-control.composer.input")
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder; scroll.scrollerStyle = .overlay
        handle.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? PromptTextView else { return }
        handle.view = view
        view.press = press; view.attach = attach
        view.follow = { [weak coordinator = context.coordinator, handle] in if let coordinator { handle.show(coordinator.parent.text) } }
        view.setAccessibilityLabel(label)
        let font = isCode ? Self.codeFont : Self.font
        if view.font != font { view.font = font }
        handle.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let view = scroll.documentView as? PromptTextView, let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: min(maximumHeight, max(minimumHeight, ceil(view.height(in: width)))))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        init(_ parent: PromptEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            if parent.text != view.string { parent.text = view.string }
            tell(view)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            tell(view)
        }
        private func tell(_ view: NSTextView) {
            // With a selection there is no word being written.
            let range = view.selectedRange(), caret = range.length == 0 ? range.location : -1
            if parent.caret != caret { parent.caret = caret }
        }
    }
}

final class PromptTextView: NSTextView {
    var press: (PromptEditor.Key) -> Bool = { _ in false }
    var attach: (NSPasteboard) -> Bool = { _ in false }
    /// Shows what was put into the line since the page was last drawn, such as
    /// a prompt that came back. Otherwise the next key would undo it.
    var follow: () -> Void = {}
    /// What can be undone here, apart from the window's. It ends where the text
    /// is replaced, as when it was sent: the changes before that no longer fit.
    let changes = UndoManager()
    override var undoManager: UndoManager? { changes }

    /// How high the text is in this width. macOS also asks for widths that the
    /// line never gets, such as for the smallest window. Those are measured
    /// beside it, so that its own text stays laid out for the width it has.
    func height(in width: CGFloat) -> CGFloat {
        guard let own = textContainer, let manager = layoutManager else { return 0 }
        let inset = textContainerInset.height * 2
        if own.containerSize.width == width {
            manager.ensureLayout(for: own)
            return manager.usedRect(for: own).height + inset
        }
        // More than this is higher than the line ever gets.
        let part = NSTextStorage(string: String(string.prefix(max(400, Int(width) * 6))), attributes: font.map { [.font: $0] } ?? [:])
        let beside = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = own.lineFragmentPadding
        beside.addTextContainer(container); part.addLayoutManager(beside)
        beside.ensureLayout(for: container)
        return beside.usedRect(for: container).height + inset
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        guard !hasMarkedText() else { return super.insertText(text, replacementRange: replacementRange) }
        let before = string
        follow()
        // The place that was meant is one in the text from before.
        super.insertText(text, replacementRange: string == before ? replacementRange : selectedRange())
    }

    override func keyDown(with event: NSEvent) {
        follow()
        // While an input method composes a word, every key belongs to it.
        guard !hasMarkedText() else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.shift, .option, .command, .control])
        // Return held down too long must not take what comes after it as well.
        if event.isARepeat, event.keyCode == 36 || event.keyCode == 76, !flags.contains(.shift) { return }
        if flags == .control, let letter = Self.letter(event), control(letter) { return }
        switch (event.keyCode, flags) {
        case (36, []) where isBehindBackslash, (76, []) where isBehindBackslash: if press(.goOn) || press(.send(.next)) { return }
        case (36, []), (76, []), (36, .command), (76, .command): if press(.send(.next)) { return }
        case (36, .option), (76, .option): if press(.send(.later)) { return }
        case (36, _), (76, _): return insertText("\n", replacementRange: selectedRange())
        case (53, []): if press(.escape) { return }
        case (48, []):
            if !press(.tab) { window?.selectNextKeyView(self) }
            return
        case (48, .shift): if press(.backTab) { return }
        case (51, []) where string.isEmpty: if press(.deleteBack) { return }
        // Only a key that is pressed: a text that is pasted is never a command.
        case _ where string.isEmpty && event.characters == "!" && flags.isDisjoint(with: [.command, .control]): if press(.shell) { return }
        case _ where string.isEmpty && event.characters == "?" && flags.isDisjoint(with: [.command, .control]): if press(.help) { return }
        case (126, _) where flags.subtracting(.numericPad).isEmpty: if isOnFirstLine, press(.up) { return }
        case (125, _) where flags.subtracting(.numericPad).isEmpty: if isOnLastLine, press(.down) { return }
        default: break
        }
        super.keyDown(with: event)
    }

    /// The letter on the key, and where the layout has other ones, the place it
    /// has on most keyboards.
    private static func letter(_ event: NSEvent) -> Character? {
        if let typed = event.charactersIgnoringModifiers?.lowercased().first, typed.isASCII, typed.isLetter { return typed }
        return [8: "c", 11: "b", 15: "r", 35: "p", 45: "n", 38: "j", 32: "u", 13: "w"][event.keyCode]
    }

    /// Control and a letter, as in a terminal. The text view itself knows
    /// others, such as Control-A, -E and -K, and Control-Y for what was deleted.
    /// Returns whether the key did something.
    private func control(_ letter: Character) -> Bool {
        switch letter {
        case "c": return press(.interrupt)
        // Where nothing runs it goes back a letter, as everywhere on a Mac.
        case "b": return press(.background)
        case "r": return press(.search)
        case "p": return isOnFirstLine && press(.up)
        case "n": return isOnLastLine && press(.down)
        case "j": insertText("\n", replacementRange: selectedRange())
        case "u":
            guard !string.isEmpty else { return press(.deleteBack) }
            // Again at the start of a line: the one above it.
            if selectedRange().length == 0, isAtLineStart { deleteBackward(nil) } else { deleteToBeginningOfParagraph(nil) }
        case "w": deleteWord()
        default: return false
        }
        return true
    }

    /// Back to the blank before it, so that a path or an option goes as one.
    private func deleteWord() {
        let end = selectedRange(), text = string as NSString
        guard end.length == 0 else { return deleteBackward(nil) }
        func isBlank(_ index: Int) -> Bool { Unicode.Scalar(text.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false }
        var start = end.location
        while start > 0, isBlank(start - 1) { start -= 1 }
        while start > 0, !isBlank(start - 1) { start -= 1 }
        guard start < end.location else { return }
        setMark(nil); setSelectedRange(NSRange(location: start, length: 0)); deleteToMark(nil)
    }

    /// Two of them stand for a backslash.
    private var isBehindBackslash: Bool {
        let caret = selectedRange(), text = string as NSString
        guard caret.length == 0 else { return false }
        var count = 0
        while count < caret.location, text.character(at: caret.location - 1 - count) == 0x5C { count += 1 }
        return count % 2 == 1
    }
    private var isAtLineStart: Bool { let caret = selectedRange().location; return caret == 0 || (string as NSString).character(at: caret - 1) == 0x0A }
    private var isOnFirstLine: Bool { !(string as NSString).substring(to: selectedRange().location).contains("\n") }
    private var isOnLastLine: Bool { !(string as NSString).substring(from: NSMaxRange(selectedRange())).contains("\n") }

    // Pasting and dropping both come through here.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.fileURL, .png, .tiff, .string] }
    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if attach(board) { return true }
        guard let text = board.string(forType: .string) else { return false }
        insertText(Self.pasted(text), replacementRange: selectedRange())
        return true
    }
    override func paste(_ sender: Any?) { _ = readSelection(from: .general, type: .string) }
    /// A web page can hide words for a tool in what is copied from it. In the
    /// prompt they show.
    static func pasted(_ text: String) -> String {
        ReadableText.shown(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
    }
}

/// Pictures are made small enough for the tools before they are sent.
enum PromptPicture {
    static let maximumPixels = 2_000
    static let maximumBytes = 3_500_000
    static let maximumFileBytes = 60_000_000
    static let types: [UTType: String] = [.png: "image/png", .jpeg: "image/jpeg", .gif: "image/gif", .webP: "image/webp"]

    static func picture(from data: Data) -> Draft.Picture? {
        guard data.count <= maximumFileBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int, let height = values[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if data.count <= maximumBytes, max(width, height) <= maximumPixels,
           let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }), let name = types[type] {
            return Draft.Picture(type: name, data: data)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Screens and drawings stay sharp as PNG; a photo needs JPEG to fit.
        for type in [UTType.png, .jpeg] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            if CGImageDestinationFinalize(destination), output.length <= maximumBytes, let name = types[type] {
                return Draft.Picture(type: name, data: output as Data)
            }
        }
        return nil
    }

    static func isPicture(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension).map { $0.conforms(to: .image) && $0 != .svg } ?? false
    }
}

/// The word being written that asks for a suggestion: a command after `/`, a
/// skill after `$`, a file after `@`, a project after `#`. What follows a
/// command that offers choices is one as well.
struct SuggestionQuery: Equatable {
    enum Kind { case command, skill, file, project, argument }
    var kind: Kind
    var text: String
    /// The word with its sign, in the text view's own counting.
    var range: NSRange

    static func find(in text: String, caret: Int, provider: AgentProvider) -> SuggestionQuery? {
        let whole = text as NSString
        guard caret > 0, caret <= whole.length else { return nil }
        var start = caret
        while start > 0 {
            guard let scalar = Unicode.Scalar(whole.character(at: start - 1)) else { start -= 1; continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { break }
            start -= 1
            if caret - start > 300 { return nil }
        }
        let word = whole.substring(with: NSRange(location: start, length: caret - start))
        guard let sign = word.first else { return nil }
        let rest = String(word.dropFirst())
        let kind: Kind
        switch sign {
        // Only what is written first, and a path such as /usr/bin is none.
        case "/" where !rest.contains("/") && whole.substring(to: start).allSatisfy(\.isWhitespace): kind = .command
        case "$" where provider == .codex: kind = .skill
        case "@": kind = .file
        // Only at the start: elsewhere it is a number, a colour or a heading.
        case "#" where whole.substring(to: start).split(whereSeparator: \.isWhitespace).allSatisfy({ $0.hasPrefix("#") }): kind = .project
        default: return nil
        }
        return SuggestionQuery(kind: kind, text: rest, range: NSRange(location: start, length: caret - start))
    }

    static func commands(_ query: SuggestionQuery, in all: [SessionCommand]) -> [SessionCommand] {
        let word = query.text.lowercased()
        let offered = all.filter { query.kind == .skill ? $0.skillPath != nil : $0.skillPath == nil }
        guard !word.isEmpty else { return offered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        func rank(_ command: SessionCommand) -> Int? {
            let name = command.name.lowercased(), others = command.aliases.map { $0.lowercased() }
            if name == word { return 0 }
            if others.contains(word) { return 1 }
            if name.hasPrefix(word) { return 2 }
            // "plugin:review" is found by "review" as well.
            if name.split(whereSeparator: { ":-_".contains($0) }).contains(where: { $0.hasPrefix(word) }) { return 3 }
            if others.contains(where: { $0.hasPrefix(word) }) { return 4 }
            return name.contains(word) ? 5 : nil
        }
        let ranked: [(rank: Int, command: SessionCommand)] = offered.compactMap { command in
            rank(command).map { (rank: $0, command: command) }
        }
        return ranked.sorted { left, right in
            left.rank != right.rank ? left.rank < right.rank : left.command.name.count < right.command.name.count
        }.map(\.command)
    }
}
