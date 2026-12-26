import AppKit
import Observation
import ProjectControlCore
import SwiftUI

/// Command-F in a session: where something was said, done or printed. It
/// begins at the end, because that is where the owner is.
@MainActor @Observable
final class ConversationSearch {
    private(set) var isOpen = false
    /// Goes up when the field should take the keyboard.
    private(set) var focusCount = 0
    var words = ""
    /// Rows that hold the words, by their IDs, the oldest first.
    private(set) var found: [String] = []
    /// The one that is shown.
    private(set) var current: String?

    func open() { isOpen = true; focusCount += 1 }
    func close() { isOpen = false; current = nil; found = [] }

    func look(in rows: [TimelineRow], folder: String) async {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, !words.isEmpty else { found = []; current = nil; return }
        let ids = await Self.look(words, in: rows, folder: folder)
        guard !Task.isCancelled, isOpen else { return }
        found = ids
        if current.map(ids.contains) != true { current = ids.last }
    }

    /// Up is earlier. Around at the ends.
    func move(_ step: Int) {
        guard !found.isEmpty else { return }
        let index = current.flatMap(found.firstIndex) ?? 0
        current = found[(index + step + found.count) % found.count]
    }

    /// Beside the window's own work, and only for as long as it is wanted.
    @concurrent private nonisolated static func look(_ words: String, in rows: [TimelineRow], folder: String) async -> [String] { matches(words, in: rows, folder: folder) }

    nonisolated static func matches(_ words: String, in rows: [TimelineRow], folder: String) -> [String] {
        rows.compactMap { row in !Task.isCancelled && isIn(row, words, folder) ? row.id : nil }
    }

    nonisolated static func holds(_ text: String, _ words: String) -> Bool { text.range(of: words, options: options) != nil }
    private nonisolated static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    // MARK: What a row can show

    /// Only what can be read counts, also where it is folded away: every place
    /// that is found can be shown.
    private nonisolated static func isIn(_ row: TimelineRow, _ words: String, _ folder: String) -> Bool {
        switch row.content {
        case let .prompt(prompt): holds(prompt.text, words)
        case let .answer(text), let .proposal(text): isIn(markdown: text, words)
        case let .steps(entries): entries.contains { isIn($0, words, folder) }
        case let .shell(run): holds(run.command, words) || holds(run.output, words)
        case let .notice(notice): holds(notice.text, words) || isIn(markdown: notice.detail ?? "", words)
        case let .turnEnd(end, changes): end.outcome == .failed && holds(end.message ?? "", words) || file(in: changes, words, folder) != nil
        }
    }

    nonisolated static func isIn(_ entry: TimelineEntry, _ words: String, _ folder: String) -> Bool {
        switch entry.content {
        case let .step(step): part(of: step, words, folder) != nil
        case let .thinking(text): isIn(markdown: text, words)
        default: false
        }
    }

    nonisolated static func file(in changes: [ChangedFile], _ words: String, _ folder: String) -> Int? {
        changes.firstIndex { holds(SessionHandoff.relative($0.path, to: folder), words) }
    }

    /// Where in a step the words stand first: in its line, or in what a click on
    /// it shows.
    enum Part: Equatable { case line, note, subject, change(FileChange.ID), output }

    nonisolated static func part(of step: TimelineStep, _ words: String, _ folder: String) -> Part? {
        // A long line is cut in the middle, but shown whole below.
        if let whole = StepText.whole(step, folder: folder) { if holds(whole, words) { return .subject } }
        else if holds(StepText.subject(step, folder: folder), words) { return .line }
        if let note = step.note, holds(note, words) { return .note }
        if let change = step.changes.first(where: { change in
            StepText.name(of: change, in: step, folder: folder).map { holds($0, words) } == true || line(in: change.diff, words) != nil
        }) { return .change(change.id) }
        return StepText.showsOutput(step) && holds(step.output, words) ? .output : nil
    }

    /// The line of a change, as `DiffText` counts them.
    nonisolated static func line(in diff: String, _ words: String) -> Int? {
        guard holds(diff, words) else { return nil }
        return DiffText.lines(diff).first { $0.kind != .hunk && holds($0.text, words) }?.id
    }

    /// A text in Markdown is read without its signs, and without the address
    /// behind a link.
    private nonisolated static func isIn(markdown: String, _ words: String) -> Bool {
        let text = AnswerText.shown(markdown)
        // Reading it takes time, so first: could it hold them at all?
        let bare = without(text), isPossible = text.contains("&") || without(words).split(whereSeparator: \.isWhitespace).allSatisfy { holds(bare, String($0)) }
        return isPossible && MarkdownBlock.blocks(text).contains { isIn($0, words) }
    }
    private nonisolated static func without(_ text: String) -> String { text.filter { !"*_`\\".contains($0) } }

    nonisolated static func isIn(_ block: MarkdownBlock, _ words: String) -> Bool {
        func holds(_ text: AttributedString) -> Bool { Self.holds(String(text.characters), words) }
        return switch block.content {
        case let .text(text), let .heading(_, text): holds(text)
        case let .code(_, code): Self.holds(code, words)
        case let .table(header, rows): header.contains(where: holds) || rows.contains { $0.contains(where: holds) }
        case .rule: false
        }
    }

    // MARK: Showing it

    /// A line longer than this is cut around the words.
    nonisolated static let longestLine = 600

    /// The lines around the first place that holds the words, where a text is
    /// too long to be shown whole.
    nonisolated static func excerpt(_ text: String, _ words: String?, around count: Int = 6) -> String? {
        guard let words else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > count * 2 + 1 || lines.contains(where: { $0.utf8.count > longestLine }), let place = lines.firstIndex(where: { holds(String($0), words) }) else { return nil }
        let range = max(0, place - count)..<min(lines.count, place + count + 1)
        return (range.lowerBound > 0 ? "…\n" : "") + range.map { cut(lines[$0], around: words) }.joined(separator: "\n") + (range.upperBound < lines.count ? "\n…" : "")
    }

    private nonisolated static func cut(_ line: Substring, around words: String) -> String {
        guard line.count > longestLine else { return String(line) }
        let place = line.range(of: words, options: options)?.lowerBound ?? line.startIndex
        let start = line.index(place, offsetBy: -longestLine / 2, limitedBy: line.startIndex) ?? line.startIndex
        let end = line.index(start, offsetBy: longestLine, limitedBy: line.endIndex) ?? line.endIndex
        return (start > line.startIndex ? "…" : "") + line[start..<end] + (end < line.endIndex ? "…" : "")
    }

    /// The part of the row that the page goes to. There is one at a time.
    nonisolated static let place = "found"
}

extension EnvironmentValues {
    /// The words that were looked for, in the row that is shown for them.
    @Entry var searched: String?
    /// The first place that holds them is in here.
    @Entry var holdsPlace = true
    @Entry var foundPlaces: FoundPlaces?
}

/// Whether the place the page goes to has been drawn: before that, nothing can
/// go there.
@MainActor final class FoundPlaces {
    fileprivate(set) var count = 0
    var isDrawn: Bool { count > 0 }
}

/// Marks the place the page goes to when something is found.
struct FoundPlace: ViewModifier {
    let isHere: Bool
    @Environment(\.holdsPlace) private var holdsPlace
    @Environment(\.foundPlaces) private var places
    func body(content: Content) -> some View {
        content.background {
            if isHere, holdsPlace {
                Color.clear.id(ConversationSearch.place).accessibilityHidden(true)
                    .onAppear { places?.count += 1 }.onDisappear { places?.count -= 1 }
            }
        }
    }
}

extension AttributedString {
    /// The words that were looked for, as macOS marks what it found.
    func marking(_ words: String?) -> AttributedString {
        guard let words, !words.isEmpty else { return self }
        var text = self, start = text.startIndex
        while start < text.endIndex, let place = text[start...].range(of: words, options: [.caseInsensitive, .diacriticInsensitive]), !place.isEmpty {
            text[place].backgroundColor = Color(nsColor: .findHighlightColor); text[place].foregroundColor = .black
            start = place.upperBound
        }
        return text
    }
}

/// The field, how many were found, and the way from one to the next.
struct SearchBar: View {
    let session: LiveSession
    /// Gives the keyboard back to the prompt.
    let close: () -> Void
    @FocusState private var isFocused: Bool
    private struct Work: Equatable { var words: String, rows: Int }

    var body: some View {
        @Bindable var search = session.search
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Find in this conversation", text: $search.words).textFieldStyle(.plain).focused($isFocused).frame(width: 190)
                    .onSubmit { search.move(-1); isFocused = true }
                    .onKeyPress(.upArrow) { search.move(-1); return .handled }
                    .onKeyPress(.downArrow) { search.move(1); return .handled }
                    .onKeyPress(.escape) { close(); return .handled }
                    .accessibilityIdentifier("project-control.find.words")
                Text(count).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 52, alignment: .trailing)
                button("chevron.up", "Earlier (Return or Command-G)") { search.move(-1) }.disabled(search.found.count < 2)
                button("chevron.down", "Later (Shift-Command-G)") { search.move(1) }.disabled(search.found.count < 2)
                button("xmark", "Close (Escape)", close)
            }
            if session.hasEarlier, !search.words.isEmpty, search.current == search.found.first {
                Button(session.history == .loading ? "Reading…" : "Look further back") { Task { await session.loadEarlier() } }
                    .buttonStyle(.link).font(.callout).disabled(session.history == .loading).padding(.leading, 20)
            }
        }
        .padding(.leading, 11).padding(.trailing, 6).padding(.vertical, 7)
        .background(Palette.panel, in: shape).overlay { shape.strokeBorder(Color.primary.opacity(0.14)) }
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
        .onAppear { isFocused = true }
        .onChange(of: search.focusCount) { isFocused = true }
        .task(id: Work(words: search.words, rows: session.rows.count)) { await search.look(in: session.rows, folder: session.folder) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.find")
    }

    private var count: String {
        let search = session.search
        guard !search.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        guard let place = search.current.flatMap(search.found.firstIndex) else { return "None" }
        return "\(place + 1) of \(search.found.count)"
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 22).contentShape(Rectangle()) }
            .buttonStyle(ComposerButtonStyle()).help(help).accessibilityLabel(help)
    }
}
