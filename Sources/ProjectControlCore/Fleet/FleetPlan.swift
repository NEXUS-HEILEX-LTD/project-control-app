import Foundation

/// What one session does for a command: the part of a project, or one of several
/// pieces of it that can be worked on at the same time.
public struct WorkPiece: Hashable, Sendable {
    public let project: ProjectID
    /// From 1 on.
    public let number: Int
    public init(_ project: ProjectID, _ number: Int = 1) { self.project = project; self.number = number }
}

/// How the Manager divides a command: what it says to the owner, what every
/// chosen project is told, and which projects it leaves out and why. Nothing of
/// it happens before it is started.
public struct FleetPlan: Equatable, Sendable {
    public struct Work: Equatable, Identifiable, Sendable {
        public var project: ProjectID
        /// Which piece of the project's part it is.
        public var number: Int
        public var name: String
        public var folder: String
        /// What is to be done there, in a few words.
        public var title: String
        /// What is special about this project.
        public var detail: String
        /// The tool the owner named for it.
        public var tool: AgentProvider?
        /// The session to go on with, instead of a new one.
        public var session: AgentSessionRecord?
        public var id: WorkPiece { WorkPiece(project, number) }

        public init(project: ProjectID, number: Int = 1, name: String, folder: String, title: String, detail: String = "", tool: AgentProvider? = nil, session: AgentSessionRecord? = nil) {
            self.project = project; self.number = number; self.name = name; self.folder = folder; self.title = title; self.detail = detail
            self.tool = tool; self.session = session
        }
    }

    public struct Left: Codable, Equatable, Identifiable, Sendable {
        public var project: ProjectID
        public var name: String
        public var reason: String
        public var id: ProjectID { project }
        public init(project: ProjectID, name: String, reason: String) { self.project = project; self.name = name; self.reason = reason }
    }

    /// In the owner's own words.
    public var command: String
    /// The project they gave it to. Nil: all of them.
    public var project: ProjectID?
    public var answer: String
    public var instruction: String
    public var work: [Work]
    public var stop: [AgentSessionRecord]
    public var left: [Left]
    /// Where the owner said that it should run. Nil: they said nothing of it.
    public var place: WorkPlace?

    public init(command: String, project: ProjectID? = nil, answer: String, instruction: String = "", work: [Work] = [], stop: [AgentSessionRecord] = [], left: [Left] = [], place: WorkPlace? = nil) {
        self.command = command; self.project = project; self.answer = answer; self.instruction = instruction; self.work = work; self.stop = stop; self.left = left; self.place = place
    }

    /// So many sessions one project gets at most.
    public static let maximumPieces = 12

    /// The owner only asked something.
    public var isAnswer: Bool { work.isEmpty && stop.isEmpty }

    static let unreadable = AgentRuntimeError.protocolFailure("The Manager answered in a form that cannot be used. Send the command once more.")

    /// Reads what the Manager wrote in its conversation. Without a block it is
    /// an answer, and nothing is to be done.
    public init(_ answer: ManagerAnswer, command: String, brief: FleetBrief) throws {
        if let value = try answer.value() { self = try FleetPlan(value, command: command, brief: brief); return }
        self.init(command: command, project: brief.isForOne ? brief.order.first.flatMap { brief.projects[$0]?.today.id } : nil, answer: Self.text(answer.shown, 4_000))
    }

    /// Reads the Manager's answer. It may be wrong in parts: a project or a
    /// session that is not in the brief is dropped, and so is a piece that is
    /// there already. A project it says nothing about is listed as left out.
    /// Words that hide something are written out, because the owner decides by
    /// them.
    public init(_ value: RuntimeJSON, command: String, brief: FleetBrief) throws {
        guard let rows = value["work"].arrayValue, let said = value["answer"].stringValue else { throw Self.unreadable }
        self.command = command
        project = brief.isForOne ? brief.order.first.flatMap { brief.projects[$0]?.today.id } : nil
        answer = Self.text(said, 4_000)
        instruction = Self.text(value["instruction"].stringValue, 6_000)
        place = switch value["where"].stringValue { case "cloud": .cloud; case "branches": .copy; case "mac": .folder; default: nil }
        var taken = Set<ProjectID>(), pieces: [ProjectID: [Work]] = [:]
        work = rows.compactMap { row in
            guard let project = row["project"].stringValue.flatMap({ brief.projects[$0] }) else { return nil }
            let known = row["session"].stringValue.flatMap { brief.sessions[$0] }, before = pieces[project.today.id] ?? []
            // One session takes one piece.
            let session = known?.project == project.today.id && !before.contains { $0.session?.id == known?.record.id } ? known?.record : nil
            let title = Self.title(row["title"].stringValue)
            let work = Work(project: project.today.id, number: before.count + 1, name: project.name, folder: project.folder, title: title.isEmpty ? Self.title(command) : title,
                detail: Self.text(row["detail"].stringValue, 3_000),
                tool: session?.provider ?? row["tool"].stringValue.flatMap(AgentProvider.init(rawValue:)), session: session)
            guard before.count < Self.maximumPieces, !before.contains(where: { $0.title.caseInsensitiveCompare(work.title) == .orderedSame }) else { return nil }
            taken.insert(project.today.id)
            pieces[project.today.id, default: []].append(work)
            return work
        }
        var stopped = Set<String>()
        stop = (value["stop"].arrayValue ?? []).compactMap { $0.stringValue.flatMap { brief.sessions[$0]?.record } }
            .filter { [.working, .needsAnswer].contains($0.activity) && stopped.insert($0.id).inserted }
        left = (value["left"].arrayValue ?? []).compactMap { row in
            guard let project = row["project"].stringValue.flatMap({ brief.projects[$0] }), taken.insert(project.today.id).inserted else { return nil }
            return Left(project: project.today.id, name: project.name, reason: FleetBrief.line(row["reason"].stringValue ?? "", 300))
        }
        guard !work.isEmpty, !brief.isForOne else { return }
        left += brief.order.compactMap { brief.projects[$0] }.filter { !taken.contains($0.today.id) }
            .map { Left(project: $0.today.id, name: $0.name, reason: "The Manager said nothing about it.") }
    }

    /// Takes in a project that was left out. What the others are told goes to
    /// it as well.
    public mutating func include(_ project: ProjectID, folder: String) {
        guard let index = left.firstIndex(where: { $0.project == project }), !work.contains(where: { $0.project == project }) else { return }
        work.append(Work(project: project, name: left.remove(at: index).name, folder: folder, title: Self.title(command)))
    }

    private static func text(_ value: String?, _ length: Int) -> String {
        let text = ReadableText.shown((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        return text.count > length ? text.prefix(length) + "…" : text
    }

    /// A tool reads some signs at the start of a prompt as a command of its
    /// own, so a title begins with a letter or a number.
    private static func title(_ value: String?) -> String {
        FleetBrief.line(String((value ?? "").drop { !$0.isLetter && !$0.isNumber }), 90)
    }

    // MARK: What a session is told

    private static let commandLines = (all: "My command to all my projects: “", one: "My command for this project: “")
    /// Whether a prompt was written here. Its first lines say what it is about,
    /// and the rest is the same in every project.
    public static func wrote(_ prompt: String) -> Bool {
        prompt.split(separator: "\n", maxSplits: 2).dropFirst().first.map { $0.hasPrefix(commandLines.all) || $0.hasPrefix(commandLines.one) } ?? false
    }
    /// The other pieces of a project's part.
    public func others(than work: Work) -> [Work] { self.work.filter { $0.project == work.project && $0.number != work.number } }

    /// The whole first prompt of one project's session: the owner's own words,
    /// what the Manager made of them, and the rules that always hold. In the
    /// cloud others are added: there its commits say how far it is.
    public func prompt(for work: Work, inCloud: Bool = false) -> String {
        let others = others(than: work).map { "\n- " + $0.title }.joined()
        let meaning = "\nWhat it means" + (project == nil ? " for each project" : "") + ", as the Manager of Project Control understood it:\n\(instruction)\n"
        return """
        \(work.title)

        \(project == nil ? Self.commandLines.all : Self.commandLines.one)\(command)”
        \(instruction.isEmpty ? "" : meaning)\(work.detail.isEmpty ? "" : "\nAbout \(project == nil && others.isEmpty ? "this project" : "your piece of it"):\n\(work.detail)\n")\(others.isEmpty ? "" : "\nOther sessions do the rest of it in this project. Leave that to them:\(others)\n")
        How to work:
        - Work only in this \(inCloud ? "repository" : "folder") and only on this. Read the project's own notes, its open tasks, and its last commits first.
        - See \(project == nil ? "whether my command is meant for this project at all, and " : "")what of it is done already. If nothing is left to do, change nothing and say so.
        - Then go on until all of it is done. Decide small questions yourself and tell me what you decided. Check your work with what the project has for that.
        - What reaches beyond this \(inCloud ? "repository is for me to decide: do not send or buy anything" : "folder is for me to decide: do not push, publish, deploy, send, or buy anything"), and delete nothing that cannot be brought back, unless my command says so. Prepare it and tell me what is left.\(inCloud ? "" : "\n\n" + WorkReport.rule)
        """
    }
}

/// How far a session says it is, on the last line of its answer.
public struct WorkReport: Equatable, Sendable {
    public enum State: String, Sendable { case done = "DONE", goOn = "GO ON", needsOwner = "NEEDS ME" }
    public var state: State
    /// What it adds in a few words.
    public var words: String
    public init(_ state: State, _ words: String = "") { self.state = state; self.words = words }

    static let rule = """
    End every answer with one last line that says how far you are, and add a few words about it. It is one of these three:
    STATUS: DONE - all of it is done and checked, or nothing was left to do
    STATUS: GO ON - there is more that you can do without me, and I answer “Go on”
    STATUS: NEEDS ME - you cannot go on without me, and your answer says what you need
    """
    private static let reminder = "End your answer with the STATUS line again: DONE, GO ON, or NEEDS ME, and a few words."
    /// What goes out between two turns.
    public static let goOn = "Go on. " + reminder
    public static let howFar = "How far are you with my command? Do now what is left and what you can do without me. " + reminder
    public static let resume = "Go on where you stopped. " + reminder
    /// Whether a prompt is one of these. They ask for nothing new.
    public static func isOwn(_ prompt: String) -> Bool { [goOn, howFar, resume].contains(prompt) }

    /// The same without its last words, where others are added.
    public static func short(_ prompt: String) -> String { prompt.hasSuffix(" " + reminder) ? String(prompt.dropLast(reminder.count + 1)) : prompt }

    public static func read(_ answer: String) -> WorkReport? { found(in: answer)?.report }

    /// The answer without that line, where its words are shown anyway.
    public static func rest(of answer: String) -> String {
        var rest = answer
        if let line = found(in: answer)?.line { rest.removeSubrange(line.startIndex..<line.endIndex) }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The last line of its kind counts. A session that only repeats the three
    /// choices has said nothing.
    private static func found(in answer: String) -> (report: WorkReport, line: Substring)? {
        for line in answer.split(whereSeparator: \.isNewline).suffix(12).reversed() {
            let plain = line.filter { !"*_`".contains($0) }.drop { !$0.isLetter }
            guard plain.uppercased().hasPrefix("STATUS") else { continue }
            let rest = plain.dropFirst(6).drop { $0.isWhitespace || $0 == ":" }, upper = rest.uppercased()
            let named = [State.done, .goOn, .needsOwner].filter { upper.contains($0.rawValue) }
            guard let state = named.first(where: { upper.hasPrefix($0.rawValue) }), named.count < 3 else { return nil }
            let words = rest.dropFirst(state.rawValue.count).drop { $0.isWhitespace || "-–—:.,;".contains($0) }
            return (WorkReport(state, FleetBrief.line(String(words), 240)), line)
        }
        return nil
    }
}
