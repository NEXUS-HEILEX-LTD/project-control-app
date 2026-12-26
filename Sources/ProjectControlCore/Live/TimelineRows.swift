import Darwin
import Foundation
import Synchronization

/// How the entries of a session are laid out for reading. Steps that follow
/// one another fold into one row, and the end of a turn names every file the
/// turn changed.
public struct TimelineRow: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case prompt(TimelinePrompt)
        case answer(String)
        /// Steps and what the tool thought between them.
        case steps([TimelineEntry])
        case shell(ShellRun)
        case proposal(String)
        case notice(TimelineNotice)
        case turnEnd(TimelineTurnEnd, changes: [ChangedFile])
    }
    public let id: String
    public var date: Date?
    public var content: Content
    public var isStreaming: Bool
}

/// What a turn did to one file, all its changes together.
public struct ChangedFile: Equatable, Sendable, Identifiable {
    public var path: String
    public var kind: FileChange.Kind
    public var added: Int
    public var removed: Int
    public var id: String { path }
    public init(path: String, kind: FileChange.Kind, added: Int, removed: Int) {
        self.path = path; self.kind = kind; self.added = added; self.removed = removed
    }
}

/// Builds the rows again and again while a session runs. A conversation grows
/// long and changes at its end, so it goes on from the last place that is still
/// as it was, and remembers the numbers of changes that are done.
public struct TimelineLayout: Sendable {
    /// Where it can go on: between two rows, with what was known there.
    private struct Place: Sendable { var entry: Int, rows: Int, waiting: Int, changes: [ChangedFile] }
    private var counted: [String: [ChangedFile]] = [:]
    private var rows: [TimelineRow] = [], waiting: [TimelineEntry] = [], places: [Place] = []
    private var mark: Int?
    /// Entries between two places, at least.
    private static let distance = 24
    public init() {}

    /// The rows, and the prompts the tool has not read yet, which belong at
    /// the end whatever happens meanwhile.
    public mutating func rows(of timeline: inout SessionTimeline) -> (rows: [TimelineRow], waiting: [TimelineEntry]) {
        let changes = timeline.changes(since: mark)
        mark = changes.mark
        layOut(timeline.entries, from: changes.first)
        return (rows, waiting)
    }

    /// All of it at once, for one look.
    public static func rows(of timeline: SessionTimeline) -> (rows: [TimelineRow], waiting: [TimelineEntry]) {
        var layout = TimelineLayout()
        layout.layOut(timeline.entries, from: 0)
        return (layout.rows, layout.waiting)
    }

    private mutating func layOut(_ entries: [TimelineEntry], from first: Int) {
        while let place = places.last, place.entry > first { places.removeLast() }
        let start = places.last ?? Place(entry: 0, rows: 0, waiting: 0, changes: [])
        rows.removeSubrange(start.rows...); waiting.removeSubrange(start.waiting...)
        var steps: [TimelineEntry] = [], changes = start.changes
        func close(_ steps: inout [TimelineEntry]) -> TimelineRow? {
            guard let first = steps.first else { return nil }
            defer { steps = [] }
            return TimelineRow(id: "steps/" + first.id, date: first.date, content: .steps(steps), isStreaming: steps.contains(where: \.isStreaming))
        }
        for index in start.entry..<entries.count {
            let entry = entries[index]
            if steps.isEmpty, index >= (places.last?.entry ?? 0) + Self.distance {
                places.append(Place(entry: index, rows: rows.count, waiting: waiting.count, changes: changes))
            }
            func row(_ content: TimelineRow.Content) -> TimelineRow {
                TimelineRow(id: entry.id, date: entry.date, content: content, isStreaming: entry.isStreaming)
            }
            switch entry.content {
            case let .step(step):
                steps.append(entry)
                if step.status == .succeeded { changes = Self.joined(changes, files(entry.id, step)) }
                continue
            case let .thinking(text):
                // The tools often hide it; an empty line says nothing.
                if !text.isEmpty || entry.isStreaming { steps.append(entry) }
                continue
            case let .prompt(prompt):
                if prompt.delivery == .waiting { waiting.append(entry); continue }
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.prompt(prompt)))
            case let .answer(text):
                if text.isEmpty { continue }
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.answer(text)))
            case let .shell(run):
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.shell(run)))
            case let .proposal(text):
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.proposal(text)))
            case let .notice(notice):
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.notice(notice)))
            case let .turnEnd(end):
                if let done = close(&steps) { rows.append(done) }
                rows.append(row(.turnEnd(end, changes: changes)))
                changes = []
            }
        }
        if let done = close(&steps) { rows.append(done) }
    }

    private mutating func files(_ id: String, _ step: TimelineStep) -> [ChangedFile] {
        guard !step.changes.isEmpty else { return [] }
        if let known = counted[id] { return known }
        let files = step.changes.map { change in
            let counts = change.counts
            return ChangedFile(path: change.movedTo ?? change.path, kind: change.kind, added: counts.added, removed: counts.removed)
        }
        counted[id] = files
        return files
    }

    private static func joined(_ known: [ChangedFile], _ new: [ChangedFile]) -> [ChangedFile] {
        var files = known
        for file in new {
            guard let index = files.firstIndex(where: { $0.path == file.path }) else { files.append(file); continue }
            files[index].added += file.added; files[index].removed += file.removed
            // A file made and then edited in one turn is still a new one.
            if file.kind == .deleted || files[index].kind != .added { files[index].kind = file.kind }
        }
        return files
    }
}

/// What a session hands to the other tool: the owner's words, the last
/// answers, and what changed. The owner reads it before it is sent, so it
/// holds nothing that they could not see.
public enum SessionHandoff {
    static let maximumCharacters = 12_000

    public static func text(title: String, from provider: AgentProvider, timeline: SessionTimeline, plan: [SessionPlanItem], folder: String) -> String {
        let rows = TimelineLayout.rows(of: timeline).rows
        var prompts: [String] = [], changed: [ChangedFile] = []
        for row in rows {
            switch row.content {
            case let .prompt(prompt) where !prompt.text.isEmpty: prompts.append(prompt.text)
            case let .turnEnd(_, changes): for file in changes where !changed.contains(where: { $0.path == file.path }) { changed.append(file) }
            default: break
            }
        }
        var parts = ["This continues work that was started with \(provider.displayName): \(title)."]
        if !prompts.isEmpty {
            parts.append("What I asked for, oldest first:\n" + prompts.suffix(12).map { "- " + short($0, 900) }.joined(separator: "\n"))
        }
        if let answer = timeline.lastAnswer { parts.append("The last answer:\n" + short(answer, 4_000)) }
        let open = plan.filter { $0.status != .done }
        if !open.isEmpty { parts.append("Still open:\n" + open.prefix(40).map { "- " + $0.text }.joined(separator: "\n")) }
        if !changed.isEmpty {
            parts.append("Files changed so far:\n" + changed.prefix(60).map { "- " + relative($0.path, to: folder) }.joined(separator: "\n"))
        }
        parts.append("Look at the files as they are now before you go on.")
        return short(ReadableText.shown(parts.joined(separator: "\n\n")), maximumCharacters)
    }

    private static func short(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + " …"
    }

    /// A path as seen from the session's folder, which itself is ".".
    public static func relative(_ path: String, to folder: String) -> String {
        guard path.hasPrefix("/") else { return path }
        // The tools name files by where a folder really is, also when it was
        // opened through a link.
        for folder in [folder, RealFolder.path(of: folder)] {
            if path == folder { return "." }
            if path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") { return String(path.dropFirst(folder.count).drop { $0 == "/" }) }
        }
        return path
    }
}

/// Where folders really are. Asked for each line on a page, so it is
/// remembered.
private enum RealFolder {
    private static let known = Mutex<[String: String]>([:])
    static func path(of folder: String) -> String {
        if let path = known.withLock({ $0[folder] }) { return path }
        var path = folder
        if let real = realpath(folder, nil) { path = String(cString: real); free(real) }
        known.withLock { if $0.count > 500 { $0 = [:] }; $0[folder] = path }
        return path
    }
}
