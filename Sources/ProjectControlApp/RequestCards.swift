import AppKit
import ProjectControlCore
import SwiftUI

/// What a session waits for, with the way to answer it right here.
struct RequestCard: View {
    let session: LiveSession
    let request: SessionRequest
    /// Command-Y answers the first request on the page only.
    var hasKey = true
    /// Off where the plan can be read right above.
    var showsPlan = true

    var body: some View {
        Group {
            switch request.content {
            case let .permission(ask): PermissionCard(ask: ask, request: request, session: session, hasKey: hasKey)
            case let .questions(questions): QuestionsCard(questions: questions, request: request, session: session)
            case let .plan(plan):
                PlanCard(plan: showsPlan ? plan : nil, provider: session.provider,
                    start: { session.answer(request, .startPlan($0)) }, keepPlanning: { session.answer(request, .keepPlanning(message: $0)) })
            case let .link(message, address): LinkCard(message: message, address: address, request: request, session: session)
            case let .form(message, fields): FormCard(message: message, fields: fields, request: request, session: session)
            }
        }
        .disabled(session.answering.contains(request.id))
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.request-card")
    }
}

extension EnvironmentValues {
    /// The card stands in a page that does not scroll: where the window is too
    /// small for all of it, its middle scrolls and its buttons stay in sight.
    @Entry var asksFitWindow = false
}

/// The buttons of a card. They stand in one line; where that is too narrow they
/// go on in the next one, so that none is ever cut to "…": who cannot read an
/// answer cannot give it. A `Gap` parts the left side from the right one.
struct ActionRow: Layout {
    private static let space: CGFloat = 10, lineSpace: CGFloat = 8

    struct Line: Equatable { var left: [Int] = [], right: [Int] = [] }
    fileprivate struct IsGap: LayoutValueKey { static let defaultValue = false }

    /// Which views stand in which line. A gap has no width.
    static func lines(_ widths: [CGFloat?], in width: CGFloat) -> [Line] {
        let gap = widths.firstIndex(of: nil) ?? widths.count
        let left = Array(widths.indices.prefix(gap)), right = Array(widths.indices.dropFirst(gap + 1))
        func length(_ items: [Int]) -> CGFloat { items.reduce(0) { $0 + (widths[$1] ?? 0) } + space * CGFloat(max(0, items.count - 1)) }
        if length(left) + length(right) + (left.isEmpty || right.isEmpty ? 0 : 2 * space) <= width + 0.5 { return [Line(left: left, right: right)] }
        func wrapped(_ items: [Int]) -> [[Int]] {
            items.reduce(into: []) { lines, item in
                if let last = lines.last, length(last + [item]) <= width + 0.5 { lines[lines.count - 1].append(item) } else { lines.append([item]) }
            }
        }
        return wrapped(left).map { Line(left: $0) } + wrapped(right).map { Line(right: $0) }
    }

    /// Every view as wide as it wants to be, but not wider than the card.
    private func sizes(_ subviews: Subviews, in width: CGFloat) -> [CGSize?] {
        subviews.map { view in
            if view[IsGap.self] { return nil }
            let size = view.sizeThatFits(.unspecified)
            return size.width <= width ? size : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width ?? .infinity, sizes = sizes(subviews, in: limit), lines = Self.lines(sizes.map { $0?.width }, in: limit)
        let heights = lines.map { line in (line.left + line.right).compactMap { sizes[$0]?.height }.max() ?? 0 }
        let widths = sizes.compactMap { $0?.width }
        return CGSize(width: limit.isFinite ? limit : widths.reduce(0, +) + Self.space * CGFloat(widths.count),
            height: heights.reduce(0, +) + Self.lineSpace * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(subviews, in: bounds.width)
        var top = bounds.minY
        for line in Self.lines(sizes.map { $0?.width }, in: bounds.width) {
            let height = (line.left + line.right).compactMap { sizes[$0]?.height }.max() ?? 0
            func place(_ items: [Int], from start: CGFloat) {
                var x = start
                for item in items {
                    guard let size = sizes[item] else { continue }
                    subviews[item].place(at: CGPoint(x: x, y: top + height / 2), anchor: .leading, proposal: ProposedViewSize(size))
                    x += size.width + Self.space
                }
            }
            place(line.left, from: bounds.minX)
            place(line.right, from: bounds.maxX - line.right.reduce(-Self.space) { $0 + (sizes[$1]?.width ?? 0) + Self.space })
            top += height + Self.lineSpace
        }
    }
}

/// In an `ActionRow`: what comes before it stands on the left, the rest on the
/// right.
struct Gap: View {
    var body: some View { Color.clear.frame(width: 0, height: 0).layoutValue(key: ActionRow.IsGap.self, value: true).accessibilityHidden(true) }
}

/// The frame of everything that waits for the owner.
struct AskFrame<Content: View, Actions: View>: View {
    let title: String
    var detail: String?
    var symbol = "hand.raised.fill"
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @Environment(\.asksFitWindow) private var fitsWindow

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if fitsWindow { ScrollView { middle }.scrollBounceBehavior(.basedOnSize) } else { middle }
            ActionRow { actions }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: shape)
        .overlay { shape.strokeBorder(Palette.needsYou.opacity(0.6), lineWidth: 1.5) }
        .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: symbol).foregroundStyle(Palette.needsYou).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One line to answer in the owner's own words. Return sends it.
struct ReplyField: View {
    let prompt: String
    let send: (String) -> Void
    @State private var text = ""
    var body: some View {
        HStack(spacing: 8) {
            TextField(prompt, text: $text, axis: .vertical).textFieldStyle(.plain).lineLimit(1...4).onSubmit(submit)
                .accessibilityLabel(prompt)
            if !trimmed.isEmpty { Button("Send", action: submit).controlSize(.small) }
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line) }
    }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func submit() { guard !trimmed.isEmpty else { return }; send(trimmed); text = "" }
}

// MARK: - Permission

/// One action to allow or not. Everything that decides what it does is shown:
/// characters that would hide something are written out, and the complete
/// request is one click away.
private struct PermissionCard: View {
    let ask: PermissionAsk
    let request: SessionRequest
    let session: LiveSession
    let hasKey: Bool
    @State private var showsRequest = false

    static func title(_ ask: PermissionAsk) -> String {
        if ask.isUnclear { return "Allow something it does not name?" }
        return switch ask.kind {
        case .command: "Run this command?"
        case .read: "Read this file?"
        case .edit:
            ask.changes.count > 1 ? "Change these \(ask.changes.count) files?" : (ask.changes.first?.kind == .added ? "Write this file?" : (ask.changes.first?.kind == .deleted ? "Delete this file?" : "Change this file?"))
        case .search: "Search here?"
        case .web: "Go to this address?"
        case .agent: "Start an agent?"
        case .question, .other: "Allow \(ApplicationVisibleText.shown(ask.tool))?"
        }
    }

    private var detail: String? {
        let who = request.asker.map { "Asked by " + ReadableText.shown($0) + "." }
        let parts = [who, ask.note.map { ToolTag.shortName(session.provider) + " says: " + ReadableText.shown($0) }, ask.reason.map(ReadableText.shown)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    var body: some View {
        AskFrame(title: Self.title(ask), detail: detail) {
            if ask.isUnclear { Notice("\(session.provider.displayName) did not say what this does. Read the full request below, or say no.") }
            if ask.hidesCharacters { Notice("This request holds characters that do not show, or that turn text around. They are written out as \\u{…}.") }
            ForEach(ask.warnings, id: \.self) { warning in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou).accessibilityLabel("Warning")
                    Text(ApplicationVisibleText.shown(warning)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.font(.callout)
            }
            if ask.changes.isEmpty {
                if !ask.subject.isEmpty { subject }
            } else {
                ForEach(ask.changes) { change in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(ApplicationVisibleText.shown(SessionHandoff.relative(change.path, to: session.folder) + (change.movedTo.map { " → " + $0 } ?? "")))
                                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            ChangeCounts(added: change.counts.added, removed: change.counts.removed)
                        }
                        if !change.diff.isEmpty { DiffView(diff: change.diff, maximumHeight: ask.changes.count > 1 ? 180 : 260) }
                    }
                }
            }
            if let folder = ask.folder, folder != session.folder {
                Text("In " + ApplicationVisibleText.shown(folder)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if showsRequest || ask.isUnclear { OutputBlock(text: ask.fullRequest) }
            ReplyField(prompt: "Or say what to do instead") { session.answer(request, .deny(message: $0)) }
        } actions: { buttons }
    }

    private var subject: some View {
        ScrollView {
            Text(ApplicationVisibleText.shown(ask.subject)).font(.system(size: 12.5, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
        }
        .frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line) }
        .accessibilityLabel(ask.subject)
    }

    @ViewBuilder private var buttons: some View {
        if !ask.isUnclear { Button(showsRequest ? "Hide the full request" : "Show the full request") { showsRequest.toggle() }.buttonStyle(.link).font(.callout) }
        Gap()
        Button("Don't allow") { session.answer(request, .deny(message: "")) }
            .help("Refuses it and stops the turn").accessibilityIdentifier("project-control.request.deny")
        if !ask.standing.isEmpty, !ask.isUnclear {
            Menu("Always allow") {
                Section("Allows this now, and later without asking:") {
                    ForEach(ask.standing) { standing in
                        Button(ApplicationVisibleText.shown(standing.label).capitalizedFirst) { session.answer(request, .allowAlways(standing)) }
                    }
                }
            }.fixedSize().accessibilityIdentifier("project-control.request.always")
        }
        allow
    }

    @ViewBuilder private var allow: some View {
        let button = Button("Allow once") { session.answer(request, .allow) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.request.allow")
        if hasKey, ask.takesOneKey { button.keyboardShortcut("y").help("Allows this one time (Command-Y)") } else { button }
    }
}

// MARK: - Questions

private struct QuestionsCard: View {
    let questions: [SessionQuestion]
    let request: SessionRequest
    let session: LiveSession
    @State private var chosen: [String: [String]] = [:]
    @State private var own: [String: String] = [:]

    private func answer(_ question: SessionQuestion) -> [String] {
        let text = (own[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = chosen[question.id] ?? []
        return text.isEmpty ? labels : (question.allowsSeveral ? labels + [text] : [text])
    }
    private var isComplete: Bool { questions.allSatisfy { !answer($0).isEmpty } }

    var body: some View {
        AskFrame(title: questions.count == 1 ? ReadableText.shown(questions[0].text) : ToolTag.shortName(session.provider) + " has \(questions.count) questions",
                 detail: request.asker.map { "Asked by " + ReadableText.shown($0) + "." }, symbol: "questionmark.bubble.fill") {
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    if questions.count > 1 { Text(ReadableText.shown(question.text)).fontWeight(.medium).fixedSize(horizontal: false, vertical: true) }
                    if question.allowsSeveral { Text("Choose any that fit.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(question.options) { option in choice(option, of: question) }
                    if question.allowsOwnText { ownField(question) }
                }
            }
        } actions: {
            Gap()
            Button("Skip") { session.answer(request, .dismiss) }.help("Answers nothing and stops the turn")
            Button("Answer") { session.answer(request, .answers(Dictionary(questions.map { ($0.id, answer($0)) }, uniquingKeysWith: { first, _ in first }))) }
                .buttonStyle(.borderedProminent).disabled(!isComplete).keyboardShortcut("y").accessibilityIdentifier("project-control.request.answer")
        }
    }

    private func choice(_ option: SessionQuestion.Option, of question: SessionQuestion) -> some View {
        let isOn = chosen[question.id]?.contains(option.label) == true
        return Button { toggle(option.label, of: question) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: question.allowsSeveral ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReadableText.shown(option.label)).fontWeight(.medium)
                    if !option.detail.isEmpty { Text(ReadableText.shown(option.detail)).font(.callout).foregroundStyle(.secondary) }
                    if isOn, let preview = option.preview, !preview.isEmpty { OutputBlock(text: preview, isCommand: true).padding(.top, 4) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(RowButtonStyle())
        .background(isOn ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ label: String, of question: SessionQuestion) {
        if question.allowsSeveral {
            var labels = chosen[question.id] ?? []
            if let index = labels.firstIndex(of: label) { labels.remove(at: index) } else { labels.append(label) }
            // In the order they are offered.
            chosen[question.id] = question.options.map(\.label).filter(labels.contains)
        } else { chosen[question.id] = [label]; own[question.id] = "" }
    }

    @ViewBuilder private func ownField(_ question: SessionQuestion) -> some View {
        let text = Binding(get: { own[question.id] ?? "" }, set: { own[question.id] = $0; if !question.allowsSeveral, !$0.isEmpty { chosen[question.id] = [] } })
        let prompt = question.options.isEmpty ? "Your answer" : "Something else"
        Group {
            if question.isSecret { SecureField(prompt, text: text) } else { TextField(prompt, text: text, axis: .vertical).lineLimit(1...5) }
        }
        .textFieldStyle(.plain).padding(.horizontal, 11).padding(.vertical, 7)
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line) }
        .accessibilityLabel(prompt)
    }
}

// MARK: - Plan

/// A finished plan: start with it, or say what to change.
struct PlanCard: View {
    let plan: String?
    let provider: AgentProvider
    let start: (PermissionLevel) -> Void
    let keepPlanning: (String) -> Void

    private static let levels: [(level: PermissionLevel, title: String)] = [
        (.edit, "Start, edits allowed"), (.ask, "Start, ask before edits"), (.auto, "Start on auto")
    ]

    var body: some View {
        AskFrame(title: "Start with this plan?", symbol: "map.fill") {
            if let plan {
                ScrollView { AnswerText(text: plan, size: 13.5).padding(14) }
                    .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            ReplyField(prompt: "Or say what to change in the plan", send: keepPlanning)
        } actions: {
            Gap()
            ForEach(Self.levels.dropFirst(), id: \.level) { choice in
                Button(choice.title) { start(choice.level) }.help(choice.level.explanation(provider))
            }
            Button(Self.levels[0].title) { start(Self.levels[0].level) }.buttonStyle(.borderedProminent)
                .help(Self.levels[0].level.explanation(provider)).accessibilityIdentifier("project-control.request.start-plan")
        }
    }
}

// MARK: - Pages, forms, and trust

private struct LinkCard: View {
    let message: String
    let address: String
    let request: SessionRequest
    let session: LiveSession

    var body: some View {
        let url = URL(string: address).flatMap { ReadableText.isWebAddress($0) ? $0 : nil }
        AskFrame(title: (request.asker.map(ReadableText.shown) ?? "A server") + " asks you to open a page", detail: ReadableText.shown(message), symbol: "link") {
            Text(ApplicationVisibleText.shown(address)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if url == nil { Notice("This is no web address, so it is not opened.") }
        } actions: {
            Gap()
            Button("Not now") { session.answer(request, .dismiss) }
            Button("Open \(url?.host ?? "it")") {
                guard let url, NSWorkspace.shared.open(url) else { return }
                session.answer(request, .opened)
            }.buttonStyle(.borderedProminent).disabled(url == nil)
        }
    }
}

private struct FormCard: View {
    let message: String
    let fields: [SessionFormField]
    let request: SessionRequest
    let session: LiveSession
    @State private var texts: [String: String] = [:]
    @State private var truths: [String: Bool] = [:]

    private func value(_ field: SessionFormField) -> RuntimeJSON? {
        let text = (texts[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch field.kind {
        case .truth: return .bool(truths[field.id] ?? false)
        case .number: return Double(text.replacingOccurrences(of: ",", with: ".")).map { .number($0) }
        case .text, .choice: return text.isEmpty ? nil : .string(text)
        }
    }

    var body: some View {
        AskFrame(title: (request.asker.map(ReadableText.shown) ?? "A server") + " asks for details", detail: ReadableText.shown(message), symbol: "list.bullet.rectangle") {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    let label = ReadableText.shown(field.label) + (field.isRequired ? "" : " (optional)")
                    switch field.kind {
                    case .truth: Toggle(label, isOn: Binding(get: { truths[field.id] ?? false }, set: { truths[field.id] = $0 }))
                    case let .choice(options):
                        Picker(label, selection: Binding(get: { texts[field.id] ?? "" }, set: { texts[field.id] = $0 })) {
                            Text("Choose").tag("")
                            ForEach(options, id: \.self) { Text(ReadableText.shown($0)).tag($0) }
                        }.fixedSize()
                    case .text, .number:
                        Text(label)
                        TextField(label, text: Binding(get: { texts[field.id] ?? "" }, set: { texts[field.id] = $0 })).textFieldStyle(.roundedBorder).labelsHidden()
                    }
                    if !field.detail.isEmpty { Text(ReadableText.shown(field.detail)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        } actions: {
            Gap()
            Button("Don't answer") { session.answer(request, .dismiss) }
            Button("Send") { session.answer(request, .submit(Dictionary(fields.compactMap { field in value(field).map { (field.id, $0) } }, uniquingKeysWith: { first, _ in first }))) }
                .buttonStyle(.borderedProminent).disabled(fields.contains { $0.isRequired && value($0) == nil })
        }
    }
}

/// Asked once for each folder, before anything of it can run.
struct TrustCard: View {
    let session: LiveSession
    var body: some View {
        AskFrame(title: "Do you trust the files in this folder?",
                 detail: "A project can bring its own settings, hooks, and servers, and those run programs as soon as a session starts. Say yes only if you made this project or know where it comes from.",
                 symbol: "lock.shield.fill") {
            Text(ApplicationVisibleText.shown(session.folder)).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } actions: {
            Button("Back") { session.postponeTrust() }
            Gap()
            Button("Start without its settings") { session.decideTrust(false) }.help("Works in the folder, but nothing the project brings along is started")
            Button("Yes, I trust it") { session.decideTrust(true) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.trust.yes")
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.trust-card")
    }
}
