import Foundation

/// Where a session works.
public enum WorkPlace: String, Codable, CaseIterable, Sendable {
    /// In the project's folder on this Mac, with the files as they are.
    case folder
    /// On this Mac too, on a branch of its own in a folder of its own.
    case copy
    /// In the cloud of the tool, which goes on without this Mac.
    case cloud
}

/// Something lasting about a project that later sessions should know.
public struct ProjectNote: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var text: String
    public let date: Date
    /// The title of the session that wrote it. Nil: the owner did.
    public let source: String?
    /// The owner has not said yet whether it is kept.
    public var isProposed: Bool

    public init(id: String = UUID().uuidString.lowercased(), text: String, date: Date = Date(), source: String? = nil, isProposed: Bool = false) {
        self.id = id; self.text = text; self.date = date; self.source = source; self.isProposed = isProposed
    }
}

/// What the owner tells every session of a project, and how one starts there.
public struct ProjectContext: Codable, Equatable, Sendable {
    /// What macOS tells about the project while the app is in the background,
    /// where the owner has turned that on at all.
    public enum Notices: String, Codable, CaseIterable, Sendable { case everything, needsMe, nothing }

    /// The owner's own words for every new session.
    public var instructions = ""
    /// Oldest first.
    public private(set) var notes: [ProjectNote] = []
    /// Whether sessions may propose notes, and whether those are kept at once.
    public var takesNotes = true
    public var keepsNotes = false
    /// Whether sessions may propose what to do next.
    public var takesSteps = true
    /// Further folders whose files a session may read and change.
    public private(set) var folders: [String] = []
    /// What a new session starts with, where the owner chose something for this
    /// project: the tool, and by its name the model and the rest.
    public var tool: AgentProvider?
    public var settings: [String: SessionSettings] = [:]
    /// Never the cloud: that is chosen each time.
    public var place: WorkPlace? { didSet { if place == .cloud { place = nil } } }
    /// The project's command line speaks to its Manager and not to one session.
    public var asksManager = false
    /// Nothing starts here, and nothing goes on, until the owner says so.
    public var isPaused = false
    public var notices = Notices.everything
    /// Goes on by itself when a plan's limit opens again.
    public var goesOn = true
    /// Whether its sessions may ask other projects something, and be asked.
    public var talks = true
    /// Projects whose sessions may write here without asking the owner.
    public var friends: Set<String> = []

    public static let maximumInstructions = 16_000
    public static let maximumNote = 500
    static let maximumNotes = 200
    static let maximumFolders = 20

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case instructions, notes, takesNotes, keepsNotes, takesSteps, folders, tool, settings, place, asksManager, isPaused, notices, goesOn, talks, friends
    }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        notes = try container.decodeIfPresent([ProjectNote].self, forKey: .notes) ?? []
        takesNotes = try container.decodeIfPresent(Bool.self, forKey: .takesNotes) ?? true
        keepsNotes = try container.decodeIfPresent(Bool.self, forKey: .keepsNotes) ?? false
        takesSteps = try container.decodeIfPresent(Bool.self, forKey: .takesSteps) ?? true
        folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
        tool = try container.decodeIfPresent(AgentProvider.self, forKey: .tool)
        settings = try container.decodeIfPresent([String: SessionSettings].self, forKey: .settings) ?? [:]
        place = try container.decodeIfPresent(WorkPlace.self, forKey: .place)
        asksManager = try container.decodeIfPresent(Bool.self, forKey: .asksManager) ?? false
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        notices = try container.decodeIfPresent(Notices.self, forKey: .notices) ?? .everything
        goesOn = try container.decodeIfPresent(Bool.self, forKey: .goesOn) ?? true
        talks = try container.decodeIfPresent(Bool.self, forKey: .talks) ?? true
        friends = try container.decodeIfPresent(Set<String>.self, forKey: .friends) ?? []
    }

    public var kept: [ProjectNote] { notes.filter { !$0.isProposed } }
    public var proposed: [ProjectNote] { notes.filter(\.isProposed) }

    /// One line, with nothing hidden in it. Nil: it says nothing, or the project
    /// has it already.
    @discardableResult
    public mutating func add(_ text: String, from source: String? = nil, isProposed: Bool = false, now: Date = Date()) -> ProjectNote? {
        let text = FleetBrief.line(TerminalText.plain(text), Self.maximumNote)
        guard !text.isEmpty, !notes.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) else { return nil }
        // What the owner keeps is never dropped for room.
        guard notes.count < Self.maximumNotes || notes.contains(where: \.isProposed) else { return nil }
        if notes.count >= Self.maximumNotes, let oldest = notes.firstIndex(where: \.isProposed) { notes.remove(at: oldest) }
        let note = ProjectNote(text: text, date: now, source: source, isProposed: isProposed)
        notes.append(note)
        return note
    }
    public mutating func keep(_ id: String) { if let index = notes.firstIndex(where: { $0.id == id }) { notes[index].isProposed = false } }
    public mutating func forget(_ id: String) { notes.removeAll { $0.id == id } }
    public mutating func change(_ id: String, to text: String) {
        let text = FleetBrief.line(text, Self.maximumNote)
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        if text.isEmpty { notes.remove(at: index) } else { notes[index].text = text }
    }

    public mutating func add(folder: String) {
        guard !folders.contains(folder), folders.count < Self.maximumFolders else { return }
        folders.append(folder)
    }
    public mutating func remove(folder: String) { folders.removeAll { $0 == folder } }

    /// What its new sessions with a tool start with. Full access is given to one
    /// session, and never by a habit.
    public mutating func start(_ provider: AgentProvider, with settings: SessionSettings?) {
        var settings = settings
        if settings?.level == .full { settings?.level = .ask }
        self.settings[provider.rawValue] = settings
    }

    /// After a restore: what the owner allowed once and for all is asked about
    /// again, and only folders that count now are shared.
    mutating func forgetConsent(replacing current: ProjectContext?) {
        keepsNotes = false; friends = []
        folders.removeAll { current?.folders.contains($0) != true }
    }

    public var isEmpty: Bool { self == ProjectContext() }
}

/// What a session of a project is told beside the words of its prompts. The
/// owner can read all of it on the project's page.
public enum SessionBrief {
    /// Notes are the owner's memory and not a book.
    private static let maximumNotes = 12_000

    /// Nil: there is nothing to say. In the cloud it has no other folders of this
    /// Mac, and no way to write a line that only Project Control reads.
    public static func words(project name: String?, context: ProjectContext?, copy: WorkCopy? = nil, isInCloud: Bool = false) -> String? {
        var parts: [String] = []
        if let copy { parts.append(place(copy)) }
        let name = name.map { "“\(FleetBrief.line($0, 80))”" } ?? "this project"
        if let context {
            let own = context.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { parts.append("# What I want every session of \(name) to keep to\n\n" + own) }
            let notes = notes(context.kept)
            if !notes.isEmpty { parts.append("# Notes about \(name) from earlier sessions and from me\n\nThey were true when they were written. Where the files say something else, the files count.\n\n" + notes) }
            if isInCloud { return parts.isEmpty ? nil : parts.joined(separator: "\n\n") }
            if !context.folders.isEmpty { parts.append("# Other folders that belong to \(name)\n\n" + context.folders.map { "- \($0)" }.joined(separator: "\n")) }
            var lines: [String] = []
            if context.takesNotes {
                lines.append("- `NOTE: ` and one sentence, for something lasting that later sessions of this project should know and that its files do not say: a decision of mine, a wish, or a trap that cost you time. Only when there is something, and never a secret.")
            }
            if context.takesSteps {
                lines.append("- `NEXT: ` and a complete order to another session, for further work that you came across and that is not part of what I asked you. I decide whether it is done. Leave it out where there is nothing worth it.")
            }
            if context.talks {
                lines.append("- `ASK ` with the name of another project of mine, a colon and your message, when you need something from there. It reaches a session of that project if I agree, and the answer comes back to you as a message. Write for a reader who knows nothing of your work.")
            }
            if !lines.isEmpty { parts.append("# Lines that Project Control reads\n\nI work with you through Project Control, an app on my Mac. At the end of an answer you can write one of these, on a line of its own:\n" + lines.joined(separator: "\n")) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    static func place(_ copy: WorkCopy) -> String {
        let start = copy.startBranch.map { "`\(FleetBrief.line($0, 100))`" } ?? "the commit that was open"
        return """
        # Where you work

        This folder is a Git worktree of its own, made for you from the last commit of \(start). Others may work on the same project in other folders at the same time.
        - Stay in this folder and on the branch `\(copy.branch)`. Leave every other branch as it is, and do not push.
        - Commit each step that is finished. Where a sandbox keeps Git's own folder closed, do not ask me to open it: leave the changes in the files, and Project Control commits them when I take your work in.
        - Files that Git ignores are missing here, such as installed packages and build results. Install or build here what you need.
        """
    }

    private static func notes(_ notes: [ProjectNote]) -> String {
        var room = maximumNotes, lines: [String] = []
        // The newest count most, and stand last.
        for note in notes.reversed() {
            room -= note.text.count + 3
            guard room > 0 else { break }
            lines.insert("- " + note.text, at: 0)
        }
        return lines.joined(separator: "\n")
    }
}

/// Lines in a session's answer that are for this app.
public enum SessionLines {
    public struct Question: Equatable, Sendable {
        /// As the session wrote it.
        public let project: String
        public let text: String
    }
    private static let maximum = 3

    private static let starts = ["STATUS:", "NOTE:", "NEXT:", "ASK "]

    /// Without the marks of emphasis around a line, and without the number that a
    /// list gives it: "1. **NEXT:** …".
    private static func plain(_ line: String) -> String {
        let marks = CharacterSet(charactersIn: "*_-• `"), line = line.trimmingCharacters(in: marks)
        guard let number = line.prefixMatch(of: #/[0-9]{1,2}[.)]\s/#) else { return line }
        let rest = line[number.range.upperBound...].trimmingCharacters(in: marks)
        return starts.contains { rest.hasPrefix($0) } ? rest : line
    }

    /// Lines outside of code.
    private static func lines(_ answer: String) -> [String] {
        var isCode = false
        return answer.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { isCode.toggle(); return nil }
            return isCode ? nil : plain(line)
        }
    }

    private static func rest(_ line: String, after mark: String) -> String? {
        guard line.hasPrefix(mark) else { return nil }
        let rest = line.dropFirst(mark.count).trimmingCharacters(in: CharacterSet(charactersIn: "*_` "))
        return rest.isEmpty ? nil : rest
    }

    /// The answer without them, for a reader who is not this app.
    public static func without(_ answer: String) -> String {
        var isCode = false
        let kept = answer.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { isCode.toggle() }
            let plain = plain(line)
            return isCode || !starts.contains { plain.hasPrefix($0) }
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same words, with a gap before each of them. Markdown would join them
    /// with the line before.
    public static func apart(_ answer: String) -> String {
        guard starts.contains(where: answer.contains) else { return answer }
        var isCode = false, lines: [Substring] = []
        for line in answer.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") || text.hasPrefix("~~~") { isCode.toggle() }
            else if !isCode, let last = lines.last, last.contains(where: { !$0.isWhitespace }) {
                let plain = plain(text)
                if starts.contains(where: { plain.hasPrefix($0) }) { lines.append("") }
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    public static func notes(in answer: String) -> [String] {
        Array(lines(answer).compactMap { rest($0, after: "NOTE:") }.prefix(maximum))
    }

    /// What it proposes to do next.
    public static func steps(in answer: String) -> [String] { Array(lines(answer).compactMap { rest($0, after: "NEXT:") }.prefix(8)) }

    public static func questions(in answer: String) -> [Question] {
        Array(lines(answer).compactMap { line -> Question? in
            guard let rest = rest(line, after: "ASK "), let colon = rest.firstIndex(of: ":") else { return nil }
            let quotes = CharacterSet(charactersIn: "\"'“”‘’*_` ")
            let name = rest[..<colon].trimmingCharacters(in: quotes), text = rest[rest.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "*_` "))
            return name.isEmpty || name.count > 100 || text.isEmpty ? nil : Question(project: name, text: String(text.prefix(4_000)))
        }.prefix(maximum))
    }
}
