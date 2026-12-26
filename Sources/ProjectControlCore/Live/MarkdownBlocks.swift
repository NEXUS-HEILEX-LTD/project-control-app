import Foundation

/// One block of an answer: a paragraph, a list item, some code.
public struct MarkdownBlock: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case text(AttributedString)
        case heading(Int, AttributedString)
        case code(language: String?, String)
        case table(header: [AttributedString], rows: [[AttributedString]])
        case rule
    }
    public var id: Int
    public var content: Content
    /// How deep in lists it stands. 0 is outside of any.
    public var depth: Int
    /// "•" or "3." for the first block of a list item.
    public var marker: String?
    public var isQuote: Bool

    /// The blocks of `markdown`. Foundation's own parser reads it, so nothing
    /// in an answer can load a picture or run anything.
    public static func blocks(_ markdown: String) -> [MarkdownBlock] {
        let source = ReadableText.shown(markdown)
        guard let text = try? AttributedString(markdown: source, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else {
            return [MarkdownBlock(id: 0, content: .text(AttributedString(source)), depth: 0, isQuote: false)]
        }
        var builder = Builder()
        for run in text.runs { builder.add(AttributedString(text[run.range]), run.presentationIntent) }
        return builder.finish()
    }

    private struct Builder {
        var blocks: [MarkdownBlock] = []
        var identity: Int?
        var text = AttributedString()
        var intent: PresentationIntent?
        var markedItems = Set<Int>()
        var table: (identity: Int, header: [AttributedString], rows: [Int: [Int: AttributedString]])?

        mutating func add(_ piece: AttributedString, _ intent: PresentationIntent?) {
            if let intent, let grid = intent.components.first(where: { if case .table = $0.kind { true } else { false } }) {
                if table?.identity != grid.identity { flush(); flushTable(); table = (grid.identity, [], [:]) }
                addCell(piece, intent)
                return
            }
            flushTable()
            let new = intent?.components.first?.identity
            if new != identity || new == nil { flush(); identity = new; self.intent = intent }
            text += Builder.clean(piece)
        }

        private mutating func addCell(_ piece: AttributedString, _ intent: PresentationIntent) {
            var column = 0, row: Int?
            for component in intent.components {
                switch component.kind {
                case let .tableCell(index): column = index
                case let .tableRow(index): row = index
                default: break
                }
            }
            let piece = Builder.clean(piece)
            if let row { table?.rows[row, default: [:]][column, default: AttributedString()] += piece }
            else {
                while (table?.header.count ?? 0) <= column { table?.header.append(AttributedString()) }
                table?.header[column] += piece
            }
        }

        private mutating func flushTable() {
            guard let table else { return }
            self.table = nil
            let columns = max(table.header.count, (table.rows.values.flatMap(\.keys).max() ?? -1) + 1)
            let rows = table.rows.keys.sorted().map { row in (0..<columns).map { table.rows[row]?[$0] ?? AttributedString() } }
            append(.table(header: (0..<columns).map { $0 < table.header.count ? table.header[$0] : AttributedString() }, rows: rows), depth: 0, marker: nil, isQuote: false)
        }

        private mutating func flush() {
            defer { text = AttributedString(); intent = nil; identity = nil }
            guard !text.characters.isEmpty else { return }
            var depth = 0, isQuote = false, marker: String?, item: PresentationIntent.IntentType?, isOrdered: Bool?
            var content: MarkdownBlock.Content = .text(text)
            for component in intent?.components ?? [] {
                switch component.kind {
                case let .header(level): content = .heading(level, text)
                case let .codeBlock(language):
                    var code = String(text.characters)
                    if code.hasSuffix("\n") { code.removeLast() }
                    content = .code(language: language.flatMap { $0.isEmpty ? nil : $0 }, code)
                case .thematicBreak: content = .rule
                case .blockQuote: isQuote = true
                case .listItem: if item == nil { item = component }
                case .orderedList: depth += 1; if isOrdered == nil { isOrdered = true }
                case .unorderedList: depth += 1; if isOrdered == nil { isOrdered = false }
                default: break
                }
            }
            if let item, case let .listItem(ordinal) = item.kind, markedItems.insert(item.identity).inserted {
                marker = isOrdered == true ? "\(ordinal)." : "•"
            }
            append(content, depth: depth, marker: marker, isQuote: isQuote)
        }

        private mutating func append(_ content: MarkdownBlock.Content, depth: Int, marker: String?, isQuote: Bool) {
            blocks.append(MarkdownBlock(id: blocks.count, content: content, depth: depth, marker: marker, isQuote: isQuote))
        }

        mutating func finish() -> [MarkdownBlock] { flush(); flushTable(); return blocks }

        /// Keeps emphasis, code, and links that open a web page. The block's
        /// own attributes would confuse the text view.
        static func clean(_ piece: AttributedString) -> AttributedString {
            var piece = piece
            piece.presentationIntent = nil
            if let link = piece.runs.first?.link, !ReadableText.isWebAddress(link) { piece.link = nil }
            piece.imageURL = nil
            return piece
        }
    }
}

/// Text from outside, for reading, and for the owner to check before they send
/// it on. Written out is what makes a tool read something else than they see:
/// characters that turn the order of text around, and characters that show
/// nothing and shape nothing where they stand. Emoji, accents, and joined
/// letters stay as they are, unlike on a permission card, which shows every
/// character that is not visible.
public enum ReadableText {
    public static func shown(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isDeceptive($0) || isInvisible($0) }) else { return text }
        var result = String.UnicodeScalarView(), before: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if isDeceptive(scalar) || (isInvisible(scalar) && !shapes(scalar, before)) {
                result.append(contentsOf: ("\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}").unicodeScalars)
            } else { result.append(scalar) }
            before = scalar
        }
        return String(result)
    }

    private static func isDeceptive(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069, 0x2028, 0x2029: true
        case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F...0x9F: true
        // Tags and the rarer variation selectors can spell out whole
        // sentences that nobody sees.
        case 0xE0000...0xE0FFF, 0xFE00...0xFE0D, 0x3164, 0xFFA0: true
        default: false
        }
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xAD, 0x34F, 0x61C, 0x180E, 0x200B...0x200F, 0x2060...0x206F, 0xFE0E, 0xFE0F, 0xFEFF: true
        default: false
        }
    }

    /// Whether an invisible character does something to the one before it: it
    /// makes an emoji of a sign, joins two emoji, or joins or parts the
    /// letters of a script that needs it.
    private static func shapes(_ scalar: Unicode.Scalar, _ before: Unicode.Scalar?) -> Bool {
        guard let before else { return false }
        if scalar.value == 0xFE0E || scalar.value == 0xFE0F { return before.properties.isEmoji }
        guard !before.isASCII else { return false }
        switch before.properties.generalCategory {
        case .lowercaseLetter, .uppercaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark: return true
        default: return scalar.value == 0x200D && before.properties.isEmoji
        }
    }

    public static func isWebAddress(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false
    }
}
