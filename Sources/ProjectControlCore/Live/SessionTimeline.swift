import Foundation
import Synchronization

/// One entry of a session as the owner reads it: what they asked, what the
/// tool said, and what it did. Codex and Claude Code are shown through the
/// same entries.
public struct TimelineEntry: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case prompt(TimelinePrompt)
        /// Markdown.
        case answer(String)
        case thinking(String)
        case step(TimelineStep)
        /// A command the owner ran in their own shell.
        case shell(ShellRun)
        /// A plan the tool proposed. Markdown.
        case proposal(String)
        case notice(TimelineNotice)
        case turnEnd(TimelineTurnEnd)
    }

    public let id: String
    public var date: Date?
    public var content: Content
    /// Whether text is still being added.
    public var isStreaming: Bool

    public init(id: String, date: Date? = nil, content: Content, isStreaming: Bool = false) {
        self.id = id; self.date = date; self.content = content; self.isStreaming = isStreaming
    }
}

/// Something the owner sent.
public struct TimelinePrompt: Equatable, Sendable {
    public enum Delivery: Equatable, Sendable {
        /// On its way to the tool.
        case sending
        /// The tool has it and reads it at its next step or turn.
        case waiting
        case sent
        /// It never reached the tool. The reason is in plain words.
        case failed(String)
    }
    public var text: String
    public var attachments: Int
    public var delivery: Delivery
    public init(text: String, attachments: Int = 0, delivery: Delivery = .sent) {
        self.text = text; self.attachments = attachments; self.delivery = delivery
    }
}

/// One thing the tool did: ran a command, changed a file, searched.
public struct TimelineStep: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case command, read, edit, search, web, agent, question, other
    }
    public enum Status: String, Sendable { case running, succeeded, failed, declined, stopped }

    public var kind: Kind
    /// The tool's own name for it.
    public var tool: String
    /// The command, file, pattern, address, or task.
    public var subject: String
    /// What the tool says it does. Never verified.
    public var note: String?
    public var status: Status
    public var output: String
    public var changes: [FileChange]
    public var exitCode: Int?
    public var startedAt: Date?
    public var endedAt: Date?
    /// Steps an agent took for this one, and the newest of them.
    public var innerSteps: Int
    public var innerLatest: String?

    public init(kind: Kind, tool: String, subject: String, note: String? = nil, status: Status = .running,
                output: String = "", changes: [FileChange] = [], exitCode: Int? = nil,
                startedAt: Date? = nil, endedAt: Date? = nil, innerSteps: Int = 0, innerLatest: String? = nil) {
        self.kind = kind; self.tool = tool; self.subject = subject; self.note = note; self.status = status
        self.output = output; self.changes = changes; self.exitCode = exitCode
        self.startedAt = startedAt; self.endedAt = endedAt
        self.innerSteps = innerSteps; self.innerLatest = innerLatest
    }

    /// Output kept for one step. The end is what matters most.
    public static let maximumOutputBytes = 262_144

    mutating func appendOutput(_ text: String) {
        output += text
        // Cutting costs a copy, so it happens only once well past the limit.
        if output.utf8.count > Self.maximumOutputBytes * 2 {
            output = RuntimeState.truncated(output, toBytes: Self.maximumOutputBytes) ?? output
        }
    }
}

public struct FileChange: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case added, edited, deleted, moved }
    public var path: String
    public var kind: Kind
    /// Hunks in unified form, without file headers. May be empty.
    public var diff: String
    public var movedTo: String?
    public var id: String { path + "\u{0}" + (movedTo ?? "") }
    public init(path: String, kind: Kind, diff: String, movedTo: String? = nil) {
        self.path = path; self.kind = kind; self.diff = diff; self.movedTo = movedTo
    }

    public var counts: (added: Int, removed: Int) { DiffText.counts(diff) }
}

public struct TimelineNotice: Equatable, Sendable {
    public enum Level: String, Sendable { case information, warning, failure }
    public var text: String
    public var level: Level
    /// Longer text to unfold, such as the output of a slash command. Markdown.
    public var detail: String?
    public init(_ text: String, level: Level = .information, detail: String? = nil) {
        self.text = text; self.level = level; self.detail = detail
    }
}

/// The end of one turn.
public struct TimelineTurnEnd: Equatable, Sendable {
    public enum Outcome: String, Sendable { case finished, stopped, failed }
    public var outcome: Outcome
    public var seconds: Double?
    public var message: String?
    public init(_ outcome: Outcome, seconds: Double? = nil, message: String? = nil) {
        self.outcome = outcome; self.seconds = seconds; self.message = message
    }
}

/// One item of the to-do list a tool keeps while it works.
public struct SessionPlanItem: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable { case open, active, done }
    public var id: String
    public var text: String
    public var status: Status
    public init(id: String, text: String, status: Status) { self.id = id; self.text = text; self.status = status }
}

/// Work a session does beside its turn, such as a server it started.
public struct SessionBackgroundTask: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// How full the session's memory is.
public struct SessionContextUse: Equatable, Sendable {
    public var tokens: Int
    public var window: Int?
    public init(tokens: Int, window: Int?) { self.tokens = tokens; self.window = window }
    public var share: Double? {
        guard let window, window > 0 else { return nil }
        return min(1, max(0, Double(tokens) / Double(window)))
    }
}

/// A `/` command or skill the session offers.
public struct SessionCommand: Equatable, Sendable, Identifiable {
    public var name: String
    public var detail: String
    /// What may follow the name.
    public var argument: String
    /// For a Codex skill, the file it lives in.
    public var skillPath: String?
    /// Other names it listens to.
    public var aliases: [String]
    public var id: String { (skillPath == nil ? "/" : "$") + name }
    public init(name: String, detail: String, argument: String = "", skillPath: String? = nil, aliases: [String] = []) {
        self.name = name; self.detail = detail; self.argument = argument; self.skillPath = skillPath; self.aliases = aliases
    }
}

public enum SessionPhase: Equatable, Sendable {
    /// Nothing runs. A prompt starts the next turn.
    case idle
    /// The tool is being started.
    case starting
    case working(since: Date)
    /// Working, and in plain words on something other than the task itself:
    /// making room, waiting for a limit, trying again.
    case holding(since: Date, reason: String)

    public var isWorking: Bool {
        switch self {
        case .idle, .starting: false
        case .working, .holding: true
        }
    }
    public var since: Date? {
        switch self {
        case .idle, .starting: nil
        case let .working(since), let .holding(since, _): since
        }
    }
}

/// What a connection tells about its session.
public enum SessionUpdate: Equatable, Sendable {
    /// Adds an entry at the end, or replaces the entry with this ID.
    case entry(TimelineEntry)
    /// The tool read this prompt. What came of it may be there already: it is
    /// named by its first entry.
    case read(TimelineEntry, before: String?)
    /// Adds text to an answer, to thinking, or to a step's output.
    case text(id: String, String)
    case remove(id: String)
    /// The conversation starts anew, as after `/clear`.
    case cleared
    case request(SessionRequest)
    case requestGone(id: String)
    case phase(SessionPhase)
    case plan([SessionPlanItem])
    case background([SessionBackgroundTask])
    case identity(String)
    case title(String)
    case model(String)
    case effort(String)
    case level(PermissionLevel)
    case commands([SessionCommand])
    case models([SessionModelChoice])
    case context(SessionContextUse)
    case used(SessionUseReport)
    case limits([AgentPlanLimit])
    /// The tool has not read these and will not. They leave the conversation and
    /// go back to the owner, and nothing sends them again.
    case returned([SessionPrompt])
    /// The turn broke off because the sign-in was not taken. What waited behind
    /// it was not sent and comes back in the same way.
    case signedOut([SessionPrompt])
    /// The tool has these commands of the owner, by their IDs, whatever becomes
    /// of the prompt they went along with.
    case told([String])
    /// The connection closed. A message says why, when it was not asked to.
    case closed(message: String?)

    static func read(_ prompt: TimelinePrompt, id: String, at date: Date?, before first: String? = nil) -> SessionUpdate {
        var prompt = prompt
        prompt.delivery = .sent
        return .read(TimelineEntry(id: id, date: date, content: .prompt(prompt)), before: first)
    }

    /// The entry it brings.
    public var newEntry: TimelineEntry? {
        switch self { case let .entry(entry), let .read(entry, _): entry; default: nil }
    }
}

/// The entries of one session in order.
public struct SessionTimeline: Equatable, Sendable {
    public private(set) var entries: [TimelineEntry] = []
    private var index: [String: Int] = [:]
    /// Whether older entries exist that were not loaded.
    public var hasEarlier = false
    /// The first entry that is not as it was at `mark`.
    private var changedFrom = 0
    private var mark = 0
    private static let marks = Mutex(0)

    public init() {}
    public init(_ entries: [TimelineEntry], hasEarlier: Bool = false) {
        self.hasEarlier = hasEarlier
        for entry in entries { set(entry) }
    }

    public subscript(id: String) -> TimelineEntry? { index[id].map { entries[$0] } }

    /// Two are the same when they say the same, whoever looked at them.
    public static func == (left: SessionTimeline, right: SessionTimeline) -> Bool {
        left.hasEarlier == right.hasEarlier && left.entries == right.entries
    }

    /// The first entry that changed since `known`, which a call before gave out,
    /// and the mark for the next call. All before it is as it was then, so what
    /// was made of that is still good. For any other mark it is the first one.
    public mutating func changes(since known: Int?) -> (first: Int, mark: Int) {
        let first = known == mark && mark > 0 ? min(changedFrom, entries.count) : 0
        mark = Self.marks.withLock { $0 += 1; return $0 }
        changedFrom = entries.count
        return (first, mark)
    }
    private mutating func touch(_ position: Int) { changedFrom = min(changedFrom, position) }

    /// Applies an update that concerns entries. Returns whether that is all: what
    /// goes back to the owner has to stand where they wrote it as well.
    @discardableResult
    public mutating func apply(_ update: SessionUpdate) -> Bool {
        switch update {
        case let .entry(entry): set(entry)
        case let .read(entry, first): read(entry, before: first)
        case let .text(id, text): append(text, to: id)
        case let .remove(id): remove(id)
        case .cleared: entries.removeAll(); index.removeAll(); hasEarlier = false; touch(0)
        case let .returned(prompts), let .signedOut(prompts):
            for prompt in prompts { remove(prompt.id) }
            return false
        default: return false
        }
        return true
    }

    private mutating func set(_ entry: TimelineEntry) {
        if let position = index[entry.id] {
            var entry = entry
            entry.date = entries[position].date ?? entry.date
            entries[position] = entry
            touch(position)
        } else {
            index[entry.id] = entries.count
            touch(entries.count)
            entries.append(entry)
        }
    }

    /// A prompt stands where the tool read it: behind all that was said and done
    /// before, and before what came of it. A command that the owner ran after
    /// they wrote the prompt stays behind it.
    private mutating func read(_ entry: TimelineEntry, before first: String?) {
        func isDone(_ entry: TimelineEntry) -> Bool {
            switch entry.content { case .shell: false; case let .prompt(prompt): prompt.delivery == .sent; default: true }
        }
        let end = first.flatMap { index[$0] } ?? entries.count
        if let position = index[entry.id], position < end, !entries[(position + 1)..<end].contains(where: isDone) { return set(entry) }
        remove(entry.id)
        let place = first.flatMap { index[$0] } ?? entries.count
        var entry = entry
        if place < entries.count, let date = entries[place].date { entry.date = min(entry.date ?? date, date) }
        entries.insert(entry, at: place)
        for later in place..<entries.count { index[entries[later].id] = later }
        touch(place)
    }

    private mutating func append(_ text: String, to id: String) {
        guard let position = index[id] else { return }
        touch(position)
        switch entries[position].content {
        case let .answer(old): entries[position].content = .answer(old + text)
        case let .thinking(old): entries[position].content = .thinking(old + text)
        case let .proposal(old): entries[position].content = .proposal(old + text)
        case var .step(step):
            step.appendOutput(text)
            entries[position].content = .step(step)
        case .prompt, .shell, .notice, .turnEnd: break
        }
    }

    /// Puts something the tool's own store does not know where its time
    /// belongs, or changes it where it stands.
    public mutating func place(_ entry: TimelineEntry) {
        guard index[entry.id] == nil, let date = entry.date else { return set(entry) }
        let position = entries.firstIndex { ($0.date ?? .distantPast) > date } ?? entries.count
        entries.insert(entry, at: position)
        for later in position..<entries.count { index[entries[later].id] = later }
        touch(position)
    }

    /// Shows something as it is known here where the tool's own store has it
    /// under another name.
    public mutating func replace(_ id: String, with entry: TimelineEntry) {
        guard id != entry.id, index[id] != nil else { return }
        remove(entry.id)
        guard let position = index.removeValue(forKey: id) else { return }
        var entry = entry
        entry.date = entries[position].date ?? entry.date
        index[entry.id] = position; entries[position] = entry
        touch(position)
    }

    /// Puts these behind all others, in the order they have. A command that the
    /// owner ran after one of them stays behind it.
    public mutating func putLast(_ ids: Set<String>) {
        guard !ids.isEmpty, let first = entries.firstIndex(where: { ids.contains($0.id) }) else { return }
        func goes(_ entry: TimelineEntry) -> Bool { if case .shell = entry.content { true } else { ids.contains(entry.id) } }
        let tail = entries[first...]
        guard !tail.allSatisfy(goes) else { return }
        self = SessionTimeline(entries[..<first] + tail.filter { !goes($0) } + tail.filter(goes), hasEarlier: hasEarlier)
    }

    private mutating func remove(_ id: String) {
        guard let position = index.removeValue(forKey: id) else { return }
        entries.remove(at: position)
        for later in position..<entries.count { index[entries[later].id] = later }
        touch(position)
    }

    /// Puts older entries before the loaded ones. What was read may go on up to
    /// now; from the first entry that is here already, the ones here count. The
    /// tools' stores know some of them by other names.
    public mutating func prepend(_ earlier: [TimelineEntry], hasEarlier: Bool) {
        let older = earlier.prefix { index[$0.id] == nil }
        self = SessionTimeline(older + entries, hasEarlier: hasEarlier)
    }

    /// What stood before this entry.
    public func before(_ id: String) -> SessionTimeline {
        guard let position = index[id] else { return self }
        return SessionTimeline(Array(entries[..<position]), hasEarlier: hasEarlier)
    }

    /// Nothing can still run once the tool is gone.
    public mutating func settle(at date: Date = Date()) {
        touch(0)
        for position in entries.indices {
            entries[position].isStreaming = false
            if case var .step(step) = entries[position].content, step.status == .running {
                step.status = .stopped; step.endedAt = date
                entries[position].content = .step(step)
            }
        }
    }

    public var lastAnswer: String? {
        for entry in entries.reversed() {
            if case let .answer(text) = entry.content, !text.isEmpty { return text }
        }
        return nil
    }

    /// Whether a prompt is on its way to the tool, or waits there.
    public var isAwaitingRead: Bool {
        entries.contains { if case let .prompt(prompt) = $0.content { prompt.delivery == .sending || prompt.delivery == .waiting } else { false } }
    }

    /// What the owner sent, oldest first.
    public var prompts: [String] {
        entries.compactMap { if case let .prompt(prompt) = $0.content, !prompt.text.isEmpty { prompt.text } else { nil } }
    }
}
