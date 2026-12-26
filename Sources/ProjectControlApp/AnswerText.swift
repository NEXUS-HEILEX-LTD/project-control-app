import AppKit
import ProjectControlCore
import SwiftUI

/// An answer, a plan, or any other Markdown text. It loads no pictures and
/// opens nothing but web pages, and those only on a click.
struct AnswerText: View {
    let text: String
    var size: CGFloat = 14

    /// Laying out one very long text freezes the window; the end is kept.
    nonisolated static let shownBytes = 120_000
    nonisolated static func shown(_ text: String) -> String { SessionLines.apart(text.utf8.count > shownBytes ? String(text.suffix(shownBytes / 2)) : text) }
    @Environment(\.searched) private var searched

    var body: some View {
        let blocks = MarkdownBlock.blocks(Self.shown(text)), found = searched.flatMap { words in blocks.first { ConversationSearch.isIn($0, words) }?.id }
        VStack(alignment: .leading, spacing: 10) {
            if text.utf8.count > Self.shownBytes {
                HStack {
                    Text("This is the end of a very long text.").foregroundStyle(.secondary)
                    CopyButton(text: text, title: "Copy all of it")
                }.font(.callout)
            }
            ForEach(blocks) { block in BlockView(block: block, size: size).equatable().modifier(FoundPlace(isHere: block.id == found)) }
        }
    }
}

private struct BlockView: View, Equatable {
    let block: MarkdownBlock
    let size: CGFloat
    @Environment(\.searched) private var searched

    nonisolated static func == (left: BlockView, right: BlockView) -> Bool { left.block == right.block && left.size == right.size }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if block.depth > 0 {
                Text(block.marker ?? "").font(.system(size: size)).foregroundStyle(.secondary).monospacedDigit()
                    .frame(width: CGFloat(block.depth) * 18 + 4, alignment: .trailing).padding(.trailing, 8)
                    .accessibilityHidden(true)
            }
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, block.isQuote ? 14 : 0)
        .overlay(alignment: .leading) {
            if block.isQuote { Capsule().fill(Color.primary.opacity(0.15)).frame(width: 3) }
        }
        .foregroundStyle(block.isQuote ? .secondary : .primary)
    }

    @ViewBuilder private var content: some View {
        switch block.content {
        case let .text(text):
            Text(Self.styled(text, size: size).marking(searched)).font(.system(size: size)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            Text(text.marking(searched)).font(.system(size: level == 1 ? size + 6 : (level == 2 ? size + 3 : size + 1), weight: .semibold)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(.top, block.id == 0 ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case let .code(language, code): CodeBlock(code: code, language: language)
        case let .table(header, rows): table(header, rows)
        case .rule: Divider().padding(.vertical, 6)
        }
    }

    /// Code inside a sentence gets its own type and ground.
    private static func styled(_ text: AttributedString, size: CGFloat) -> AttributedString {
        var text = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].font = .system(size: size - 1, design: .monospaced)
            text[run.range].backgroundColor = Color.primary.opacity(0.07)
        }
        return text
    }

    private func table(_ header: [AttributedString], _ rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow { ForEach(header.indices, id: \.self) { Text(header[$0].marking(searched)).fontWeight(.semibold) } }
                ForEach(rows.indices, id: \.self) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow { ForEach(rows[row].indices, id: \.self) { Text(Self.styled(rows[row][$0], size: size).marking(searched)).frame(maxWidth: 360, alignment: .leading) } }
                }
            }
            .font(.system(size: size - 0.5)).textSelection(.enabled).padding(12)
        }
        .scrollIndicators(.automatic).fixedSize(horizontal: false, vertical: true)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line) }
    }
}

/// Code with its language and a way to copy it.
struct CodeBlock: View {
    let code: String
    var language: String?
    @State private var isHovered = false
    @Environment(\.searched) private var searched

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language { Text(ApplicationVisibleText.shown(language)).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 8) }
            ScrollView(.horizontal) {
                Text(AttributedString(code).marking(searched)).font(.system(size: 12.5, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                    .fixedSize().padding(.horizontal, 14).padding(.top, language == nil ? 11 : 5).padding(.bottom, 11)
            }
            .scrollIndicators(.automatic).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line) }
        .overlay(alignment: .topTrailing) { if isHovered { CopyButton(text: code).padding(6) } }
        .onHover { isHovered = $0 }
        .contextMenu { Button("Copy") { CopyButton.copy(code) } }
    }
}

struct CopyButton: View {
    let text: String
    var title: String?
    @State private var isDone = false

    /// What is copied is what can be read here.
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ReadableText.shown(text), forType: .string)
    }

    var body: some View {
        Button {
            Self.copy(text)
            isDone = true
            Task { try? await Task.sleep(for: .seconds(1.5)); isDone = false }
        } label: {
            if let title { Text(isDone ? "Copied" : title) }
            else {
                Image(systemName: isDone ? "checkmark" : "square.on.square").font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 20).background(Palette.panel, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain).help("Copy").accessibilityLabel(isDone ? "Copied" : "Copy")
    }
}

/// The lines of a change, with their numbers.
struct DiffView: View {
    let diff: String
    var maximumHeight: CGFloat = 420
    @State private var limit = 400
    @State private var position = ScrollPosition()
    /// The line that was found.
    @State private var goal: Int?
    @Environment(\.searched) private var searched

    var body: some View {
        let lines = DiffText.lines(diff, limit: limit + 1)
        let width = CGFloat(String(max(lines.last { $0.new != nil }?.new ?? 0, lines.last { $0.old != nil }?.old ?? 0)).count) * 7.5 + 8
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.prefix(limit)) { line in row(line, width) }
                if lines.count > limit {
                    Button("Show more lines") { limit *= 4 }.buttonStyle(.link).padding(10)
                }
            }.scrollTargetLayout()
        }
        .scrollPosition($position)
        .task(id: searched) {
            goal = searched.flatMap { ConversationSearch.line(in: diff, $0) }
            if let goal, goal >= limit { limit = goal + 100 }
        }
        // Only what is there can be gone to.
        .onChange(of: goal.flatMap { $0 < limit ? $0 : nil }) { _, line in if let line { position.scrollTo(id: line, anchor: .center) } }
        .frame(maxHeight: min(maximumHeight, CGFloat(lines.count) * 18 + 8))
        .font(.system(size: 11.5, design: .monospaced))
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.line) }
        .accessibilityElement(children: .contain).accessibilityLabel("Changed lines")
    }

    @ViewBuilder private func row(_ line: DiffText.Line, _ width: CGFloat) -> some View {
        if line.kind == .hunk {
            if line.id > 0 { Text("⋯").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12).padding(.vertical, 2).accessibilityHidden(true) }
        } else {
            let color = line.kind == .added ? Palette.done : (line.kind == .removed ? Palette.failed : Color.clear)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text((line.new ?? line.old).map(String.init) ?? "").foregroundStyle(.tertiary).frame(width: width, alignment: .trailing).padding(.trailing, 8)
                Text(line.kind == .added ? "+" : (line.kind == .removed ? "−" : " ")).foregroundStyle(color == .clear ? AnyShapeStyle(.secondary) : AnyShapeStyle(color)).frame(width: 14, alignment: .leading)
                Text(AttributedString(ApplicationVisibleText.shown(line.text.isEmpty ? " " : line.text)).marking(searched)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 1.5)
            .background(color.opacity(line.kind == .context ? 0 : 0.11))
            .accessibilityElement(children: .combine)
            .accessibilityLabel((line.kind == .added ? "Added: " : (line.kind == .removed ? "Removed: " : "")) + line.text)
        }
    }
}

/// "+12 −3"
struct ChangeCounts: View {
    let added: Int, removed: Int
    var body: some View {
        HStack(spacing: 5) {
            if added > 0 || removed == 0 { Text("+\(added)").foregroundStyle(Palette.done) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(Palette.failed) }
        }
        .font(.system(size: 11.5, weight: .medium)).monospacedDigit().fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel("\(added) lines added, \(removed) removed")
    }
}
