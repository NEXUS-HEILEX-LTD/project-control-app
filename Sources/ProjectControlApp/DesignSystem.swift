import AppKit
import ProjectControlCore
import SwiftUI

/// Colours with one meaning each, the same on every page. Amber: it needs you.
/// Blue: it is running. Green: it finished. Red: it failed. A colour always
/// comes with a symbol or words, never alone.
enum Palette {
    static let canvas = Color(light: 0xF3F4F6, dark: 0x1A1B1D)
    static let panel = Color(light: 0xFFFFFF, dark: 0x27282B)
    static let well = Color(light: 0xF3F4F6, dark: 0x1F2022)
    static let line = Color.primary.opacity(0.08)
    static let hover = Color.primary.opacity(0.05)

    static let needsYou = Color(nsColor: .systemOrange)
    static let live = Color(nsColor: .systemBlue)
    static let done = Color(nsColor: .systemGreen)
    static let failed = Color(nsColor: .systemRed)

    /// The two tools in charts. Checked for colour-blind readers against both
    /// panel colours, and unlike every state colour above.
    static func tool(_ provider: AgentProvider) -> Color {
        provider == .codex ? Color(light: 0x00B894, dark: 0x00A888) : Color(light: 0x6A4CE2, dark: 0x9887EF)
    }

    /// How much happened on a day, in four steps of one hue. Step 0 is none.
    static func heat(_ step: Int) -> Color {
        switch step {
        case ...0: Color.primary.opacity(0.07)
        case 1: Color(light: 0x84B9F3, dark: 0x1757AC)
        case 2: Color(light: 0x338CED, dark: 0x2370CD)
        case 3: Color(light: 0x2370CD, dark: 0x338CED)
        default: Color(light: 0x0F4A96, dark: 0x84B9F3)
        }
    }
}

enum Metrics {
    /// Where macOS puts the window's title, so that a page starts under it.
    static let pageMargin: CGFloat = 20
    static let pageWidth: CGFloat = 1_320
    static let sectionSpacing: CGFloat = 28
    static let panelRadius: CGFloat = 12
    static let rowRadius: CGFloat = 8
    /// From this content width on, a page has a side column.
    static let sideColumnFrom: CGFloat = 860
    static let sideColumn: CGFloat = 272
    /// The room a scroll bar takes from a page when macOS always shows it.
    @MainActor static var scrollBar: CGFloat { ScrollBars.shared.room }
}

/// Whether scroll bars take room, as they do with a mouse. macOS knows only a
/// moment after the start, and it changes when a mouse comes or goes. Every
/// page that is on screen follows.
@Observable @MainActor
final class ScrollBars {
    static let shared = ScrollBars()
    private(set) var room: CGFloat

    init(_ center: NotificationCenter = .default, measure: @escaping @MainActor () -> CGFloat = ScrollBars.measured) {
        room = measure()
        _ = center.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.room = measure() }
        }
    }

    private static func measured() -> CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}

// MARK: - The project mark

/// A project's mark, the same in the sidebar, in lists, and on its page: its
/// initials, a ring that turns while a session works there, and a badge when
/// one needs the owner.
struct Beacon: View {
    enum Signal: Equatable { case none, needsYou, finished, failed }

    let name: String
    /// Decides the colour, so a project keeps it when it is renamed.
    let seed: String
    var size: CGFloat = 34
    var isLive = false
    var signal = Signal.none
    /// The colour behind the mark, for the gap around the badge.
    var surface = Palette.panel

    var body: some View {
        let tint = Tint.of(seed)
        ZStack {
            Circle().fill(tint.fill).padding(isLive ? size * 0.12 : 0)
            Text(Self.initials(of: name))
                .font(.system(size: size * (isLive ? 0.32 : 0.36), weight: .semibold, design: .rounded))
                .foregroundStyle(tint.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
            if isLive { LiveRing(width: max(1.5, size * 0.06)) }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) { SignalBadge(signal: signal, size: size, surface: surface) }
        .accessibilityHidden(true)
    }

    static func signal(_ activity: AgentSessionActivity) -> Signal {
        switch activity {
        case .needsAnswer: .needsYou
        case .finished: .finished
        case .failed: .failed
        case .working, .past: .none
        }
    }

    /// Two letters that tell projects apart. "Project" in front says nothing,
    /// so it is skipped when more follows.
    static func initials(of name: String) -> String {
        var words: [String] = [], current = ""
        // "site (client)" is the project "site"; the folder only tells it apart.
        let own = name.range(of: " (").map { name[..<$0.lowerBound] } ?? name[...]
        for character in own.isEmpty ? name[...] : own {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            // "SunnyDays" is two words; "NASA" is one.
            if character.isUppercase, let last = current.last, last.isLowercase { words.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        if words.count > 1, words[0].lowercased() == "project" { words.removeFirst() }
        guard let first = words.first else { return "?" }
        if words.count > 1 { return (String(first.prefix(1)) + String(words[1].prefix(1))).uppercased() }
        return first.prefix(1).uppercased() + first.dropFirst().prefix(1)
    }

    struct Tint {
        let fill: Color, ink: Color

        /// Eight hues of equal strength. Amber and red are left out: they mean
        /// something here. The letters reach a contrast above 5 to 1.
        private static let all: [Tint] = [
            Tint(fill: Color(light: 0xC9ECFF, dark: 0x134258), ink: Color(light: 0x006191, dark: 0x9ADFFF)),
            Tint(fill: Color(light: 0xF5DDF8, dark: 0x4C3250), ink: Color(light: 0x773C81, dark: 0xEFC2F6)),
            Tint(fill: Color(light: 0xCDF0DD, dark: 0x194733), ink: Color(light: 0x006C42, dark: 0xA1E6C3)),
            Tint(fill: Color(light: 0xE6E1FF, dark: 0x3E375B), ink: Color(light: 0x5B4897, dark: 0xD5CBFF)),
            Tint(fill: Color(light: 0xDFECCC, dark: 0x36431C), ink: Color(light: 0x486300, dark: 0xC7DFA1)),
            Tint(fill: Color(light: 0xD6E7FF, dark: 0x2B3D5E), ink: Color(light: 0x2F559D, dark: 0xB6D5FF)),
            Tint(fill: Color(light: 0xFFDBEA, dark: 0x552F42), ink: Color(light: 0x893562, dark: 0xFFBEDC)),
            Tint(fill: Color(light: 0xC5F0ED, dark: 0x004744), ink: Color(light: 0x006C67, dark: 0x8FE7E1)),
        ]

        static func of(_ seed: String) -> Tint { all[index(of: seed)] }

        static func index(of seed: String) -> Int {
            // FNV-1a: the same colour on every launch, unlike `hashValue`.
            let hash = seed.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
            // Both halves count, or names that differ only at the end look alike.
            return Int((hash >> 32 ^ hash & 0xFFFF_FFFF) % UInt64(all.count))
        }
    }
}

extension Beacon {
    init(_ item: ProjectToday, size: CGFloat = 34, surface: Color = Palette.panel) {
        let signal: Signal = item.needsAnswerCount > 0 ? .needsYou
            : (item.unseen.contains { $0.activity == .failed } ? .failed : (item.unseen.isEmpty ? .none : .finished))
        self.init(name: item.project.displayName, seed: item.project.id.rawValue, size: size, isLive: item.workingCount > 0, signal: signal, surface: surface)
    }

    /// The mark of the project a session belongs to, with that session's state.
    init(_ session: AgentSessionRecord, in project: ProjectSnapshot, size: CGFloat = 34, surface: Color = Palette.panel) {
        self.init(name: project.displayName, seed: project.id.rawValue, size: size, isLive: session.activity == .working,
            signal: Self.signal(session.activity), surface: surface)
    }
}

/// What a mark wants to say: a small disc at its edge, with a sign when there
/// is room for one.
struct SignalBadge: View {
    let signal: Beacon.Signal
    let size: CGFloat
    let surface: Color

    private var look: (color: Color, symbol: String)? {
        switch signal {
        case .none: nil
        case .needsYou: (Palette.needsYou, "exclamationmark")
        case .finished: (Palette.done, "checkmark")
        case .failed: (Palette.failed, "xmark")
        }
    }

    var body: some View {
        if let look {
            let diameter = max(8, size * 0.42)
            Circle().fill(look.color).frame(width: diameter, height: diameter)
                .overlay {
                    if size >= 24 {
                        Image(systemName: look.symbol).font(.system(size: diameter * 0.58, weight: .heavy)).foregroundStyle(.white)
                    }
                }
                .background(Circle().fill(surface).padding(-max(1.5, size * 0.05)))
                .offset(x: size * 0.08, y: size * 0.08)
        }
    }
}

/// The mark of a session that belongs to no project.
struct LooseMark: View {
    var size: CGFloat = 34
    var isLive = false
    var signal = Beacon.Signal.none
    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.07)).padding(isLive ? size * 0.12 : 0)
            Image(systemName: "text.bubble").font(.system(size: size * 0.38, weight: .medium)).foregroundStyle(.secondary)
            if isLive { LiveRing(width: max(1.5, size * 0.06)) }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) { SignalBadge(signal: signal, size: size, surface: Palette.panel) }
        .accessibilityHidden(true)
    }
}

/// A ring that turns while a session works. Core Animation turns it outside
/// this process, so it costs nothing while the app stays open all
/// day. It stands still when the owner asked macOS to reduce motion.
struct LiveRing: NSViewRepresentable {
    var width: CGFloat

    func makeNSView(context: Context) -> RingView { RingView(width: width) }
    func updateNSView(_ view: RingView, context: Context) {
        view.width = width
        view.isOnColour = context.environment.backgroundProminence == .increased
    }

    final class RingView: NSView {
        var width: CGFloat { didSet { if width != oldValue { needsLayout = true } } }
        /// Blue would not show on a selected row, which is blue itself.
        var isOnColour = false { didSet { if isOnColour != oldValue { colour() } } }
        private let track = CAShapeLayer(), arc = CAShapeLayer()

        init(width: CGFloat) {
            self.width = width
            super.init(frame: .zero)
            wantsLayer = true
            for shape in [track, arc] { shape.fillColor = nil; layer?.addSublayer(shape) }
            arc.lineCap = .round
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); colour(); turn() }

        override func layout() {
            super.layout()
            let circle = CGPath(ellipseIn: CGRect(origin: .zero, size: bounds.size).insetBy(dx: width / 2, dy: width / 2), transform: nil)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for shape in [track, arc] {
                shape.frame = bounds; shape.path = circle; shape.lineWidth = width
            }
            arc.strokeStart = 0; arc.strokeEnd = 0.3
            CATransaction.commit()
        }

        private func colour() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let color = isOnColour ? NSColor.white : .systemBlue
                track.strokeColor = color.withAlphaComponent(isOnColour ? 0.35 : 0.22).cgColor
                arc.strokeColor = color.cgColor
            }
        }

        private func turn() {
            guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, arc.animation(forKey: "turn") == nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0; turn.toValue = -2 * Double.pi
            turn.duration = 1.6; turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            arc.add(turn, forKey: "turn")
        }
    }
}

// MARK: - Page structure

/// The frame every page shares: a soft canvas, one column that never gets too
/// wide to read, and the same margins.
struct Page<Content: View>: View {
    var maximumWidth = Metrics.pageWidth
    /// Pages start at the leading edge. One that fills the window alone, with
    /// no sidebar beside it, stands in the middle.
    var isCentered = false
    /// Something new at the top. When it changes, the page goes there.
    var news: String?
    /// Receives the width the content has, to decide about a side column.
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        GeometryReader { proxy in
            // The scroll bar's room stays free on a page that does not scroll,
            // or pages would start at different places.
            let width = max(0, min(proxy.size.width - 2 * Metrics.pageMargin - Metrics.scrollBar, maximumWidth))
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) { content(width) }
                    .frame(width: width, alignment: .leading)
                    .padding(.top, 16).padding(.bottom, 36).padding(.horizontal, Metrics.pageMargin)
                    .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
            }
            .scrollPosition($position)
            .onChange(of: news) { if news != nil { withAnimation { position.scrollTo(edge: .top) } } }
        }
        .background(Palette.canvas)
    }
}

/// A titled group: the title sits on the canvas, its content in a panel.
struct GroupTitle<Accessory: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let count { Text(count.formatted()).font(.title3).foregroundStyle(.secondary).monospacedDigit() }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 2)
    }
}

extension GroupTitle where Accessory == EmptyView {
    init(_ title: String, count: Int? = nil) { self.init(title: title, count: count) { EmptyView() } }
}

struct PanelShape: ViewModifier {
    var radius = Metrics.panelRadius
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: shape)
            .overlay { shape.strokeBorder(Palette.line) }
    }
}

extension View {
    /// Puts the content on a panel above the canvas.
    func panel(padding: CGFloat = 0, radius: CGFloat = Metrics.panelRadius) -> some View {
        self.padding(padding).modifier(PanelShape(radius: radius))
    }
}

/// Lights a row up under the pointer.
struct HoverRow: ViewModifier {
    @State private var isHovered = false
    var isEnabled = true
    func body(content: Content) -> some View {
        content
            .background(isHovered && isEnabled ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// A row that is one button: no border, and a light under the pointer.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(HoverRow())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Rows on one panel, with a hairline between them.
struct PanelRows<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider().padding(.horizontal, 14) }
                    row.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
        }
        .labeledContentStyle(PanelLabeledStyle())
        .labelStyle(PanelLabelStyle())
        .panel()
    }
}

/// Signs of different widths, texts on one line.
struct PanelLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.icon.foregroundStyle(.secondary).frame(width: 20)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The label on the left, its value on the right.
struct PanelLabeledStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content.foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A titled panel of rows, with an optional sentence below it.
struct PanelSection<Accessory: View, Content: View>: View {
    let title: String
    var count: Int?
    var footer: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupTitle(title: title, count: count) { accessory }
            PanelRows { content }
            if let footer {
                Text(footer).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
            }
        }
    }
}

extension PanelSection where Accessory == EmptyView {
    init(_ title: String, count: Int? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, count: count, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

/// A few numbers side by side. They stay in the text colour: a number is not a
/// state.
struct FactStrip: View {
    struct Fact: Identifiable {
        let title: String, value: String, detail: String
        var id: String
    }
    let facts: [Fact]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(facts) { fact in
                if fact.id != facts.first?.id { Divider().padding(.vertical, 12) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(fact.title).font(.caption).foregroundStyle(.secondary)
                    Text(fact.value).font(.title2.weight(.semibold))
                    Text(fact.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(fact.id)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .panel()
    }
}

/// A choice with what it does, and its switch at the far end.
struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    let identifier: String

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityLabel(title).accessibilityHint(detail).accessibilityIdentifier(identifier)
        }
    }
}

// MARK: - Small parts

/// The name of a tool with its sign.
struct ToolTag: View {
    let provider: AgentProvider
    static func symbol(_ provider: AgentProvider) -> String { provider == .codex ? "hexagon" : "asterisk" }
    static func shortName(_ provider: AgentProvider) -> String { provider == .codex ? "Codex" : "Claude" }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: Self.symbol(provider)).font(.system(size: 9, weight: .bold))
            Text(Self.shortName(provider)).font(.caption)
        }
        .fixedSize().foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore).accessibilityLabel(provider.displayName)
    }
}

/// Something went wrong, needs a look, or is done, with what to do about it.
struct Notice<Action: View>: View {
    enum Kind { case warning, information, done }
    let text: String
    var kind = Kind.warning
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous))
    }

    private var symbol: String {
        switch kind { case .warning: "exclamationmark.triangle.fill"; case .information: "info.circle.fill"; case .done: "checkmark.circle.fill" }
    }
    private var color: Color { switch kind { case .warning: Palette.needsYou; case .information: Palette.live; case .done: Palette.done } }
}

extension Notice where Action == EmptyView {
    init(_ text: String, kind: Kind = .warning) { self.init(text: text, kind: kind) { EmptyView() } }
}

/// How much of a limit is used. The colour warns only near the end.
struct Meter: View {
    /// From 0 to 1.
    let share: Double
    private var color: Color { share >= 0.9 ? Palette.failed : (share >= 0.75 ? Palette.needsYou : Palette.live) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.18))
                if share > 0 { Capsule().fill(color).frame(width: max(6, proxy.size.width * min(1, share))) }
            }
        }
        .frame(height: 6).accessibilityHidden(true)
    }
}

/// One whole split between the two tools. The amounts stand beside it.
struct ToolSplitBar: View {
    let amounts: [(provider: AgentProvider, amount: Double)]
    var height: CGFloat = 8

    var body: some View {
        let shown = amounts.filter { $0.amount > 0 }, total = shown.reduce(0) { $0 + $1.amount }
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(shown, id: \.provider) { part in
                    Rectangle().fill(Palette.tool(part.provider))
                        .frame(width: max(3, (proxy.size.width - CGFloat(shown.count - 1) * 2) * part.amount / max(total, 1)))
                        .help("\(part.provider.displayName): \(Int((part.amount / max(total, 1) * 100).rounded()))%")
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height).accessibilityHidden(true)
    }
}

/// An empty place, and what will appear there.
struct QuietLine: View {
    let text: String
    var symbol = "checkmark.circle"
    var color = Color.secondary
    var body: some View {
        Label { Text(text).foregroundStyle(.secondary) } icon: { Image(systemName: symbol).foregroundStyle(color) }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Activity

/// What happened in a project, one square per day, the last one is today.
struct ActivityStrip: View {
    let days: [DayActivity]
    /// The day under the pointer, for the line that explains it.
    @Binding var hovered: DayActivity?

    static let cell: CGFloat = 12, gap: CGFloat = 3
    static func width(_ count: Int) -> CGFloat { CGFloat(count) * (cell + gap) - gap }
    static func step(_ total: Int) -> Int {
        switch total {
        case ...0: 0
        case 1...2: 1
        case 3...5: 2
        case 6...10: 3
        default: 4
        }
    }

    var body: some View {
        Canvas { context, _ in
            for (index, day) in days.enumerated() {
                let square = CGRect(x: CGFloat(index) * (Self.cell + Self.gap), y: 0, width: Self.cell, height: Self.cell)
                context.fill(Path(roundedRect: square, cornerRadius: 3, style: .continuous), with: .color(Palette.heat(Self.step(day.total))))
                if day.day == hovered?.day { context.stroke(Path(roundedRect: square.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3), with: .color(.primary)) }
            }
        }
        .frame(width: Self.width(days.count), height: Self.cell)
        .onContinuousHover { phase in
            switch phase {
            case let .active(point):
                let index = Int(point.x / (Self.cell + Self.gap))
                hovered = days.indices.contains(index) ? days[index] : nil
            case .ended: hovered = nil
            }
        }
        .accessibilityElement().accessibilityLabel(Self.spoken(days))
    }

    static func spoken(_ days: [DayActivity]) -> String {
        let commits = days.reduce(0) { $0 + $1.commits }, active = days.count { $0.total > 0 }
        return "\(commits.of("commit")), active on \(active) of the last \(days.count) days"
    }

    static func describe(_ day: DayActivity) -> String {
        let date = day.day.formatted(.dateTime.weekday(.wide).day().month())
        func count(_ number: Int, _ word: String) -> String? { number == 0 ? nil : "\(number) \(word)\(number == 1 ? "" : "s")" }
        let parts = [count(day.commits, "commit"), count(day.sessions, "session")].compactMap { $0 }
        return date + ": " + (parts.isEmpty ? "nothing" : parts.joined(separator: " and "))
    }
}

/// Short, plain times: "2 min ago", "yesterday", "3 weeks ago".
enum TimeText {
    /// For how long, or how long ago, where there is room for a few letters:
    /// "now", "5m", "3h", "2d", "6w".
    static func short(_ date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m"
        case ..<1_440: return "\(minutes / 60)h"
        case ..<20_160: return "\(minutes / 1_440)d"
        case ..<524_160: return "\(minutes / 10_080)w"
        default: return "\(minutes / 524_160)y"
        }
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400, Calendar.current.isDate(date, inSameDayAs: now) {
            let hours = Int(seconds / 3_600)
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        return now.formatted(Date.AnchoredRelativeFormatStyle(anchor: date, presentation: .named))
    }

    /// A time to come: "14:05", or with its day if that is not today.
    static func time(_ date: Date) -> String {
        date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.weekday(.wide).hour().minute())
    }

    static func due(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<(-1): return "\(-days) days late"
        case -1: return "due yesterday"
        case 0: return "due today"
        case 1: return "due tomorrow"
        case 2...6: return "due " + date.formatted(.dateTime.weekday(.wide))
        default: return "due " + date.formatted(.dateTime.day().month())
        }
    }
}
