import Foundation

/// One project as Project Control knows it, for a command to all of them.
public struct FleetProject: Equatable, Sendable {
    public var today: ProjectToday
    /// What it is called on screen.
    public var name: String
    /// Where its sessions run.
    public var folder: String
    public var goal: String
    /// The names at the top of its folder.
    public var files: [String]
    /// Where the folder really lies, if the Manager may look into it.
    public var reads: String?
    /// Whether the Manager gets the words that others may have written in it:
    /// commits and file names.
    public var showsWords: Bool
    /// What the owner tells every session of it, and what they want to be known.
    public var instructions: String
    public var notes: [String]
    /// What is known about the work of its sessions, by their ID in the lists.
    public var work: [String: String]

    public init(today: ProjectToday, name: String, folder: String, goal: String = "", files: [String] = [], showsWords: Bool = true, instructions: String = "", notes: [String] = [], work: [String: String] = [:], reads: String? = nil) {
        self.today = today; self.name = name; self.folder = folder; self.goal = goal; self.files = files; self.showsWords = showsWords; self.reads = reads
        self.instructions = instructions; self.notes = notes; self.work = work
    }

    /// The names at the top of a folder, without those that say nothing about
    /// the project.
    public static func files(in folder: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { !$0.hasPrefix(".") && !["node_modules", "DerivedData", "Pods", "venv", "__pycache__"].contains($0) }.sorted()
    }

    /// How many folders lie beside the projects, in the folders that the owner
    /// added, and hold none. They may think of one as a project all the same.
    public static func strays(in roots: [String], beside folders: [String]) -> Int {
        let known = folders.map { FolderTrust.canonical($0) + "/" }
        return Set(roots.map(FolderTrust.canonical)).reduce(0) { count, root in
            let places = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: .skipsHiddenFiles)) ?? []
            return count + places.count { place in
                guard let values = try? place.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]), values.isDirectory == true, values.isPackage != true else { return false }
                let path = root + "/" + place.lastPathComponent + "/"
                return !known.contains { $0.hasPrefix(path) || path.hasPrefix($0) }
            }
        }
    }
}

/// What was asked before, for words like "again" or "the others".
public struct FleetTalk: Codable, Equatable, Sendable {
    public var command: String
    public var answer: String
    public var date: Date
    /// The project it was about. Nil: all of them.
    public var project: ProjectID?
    public init(command: String, answer: String, date: Date, project: ProjectID? = nil) { self.command = command; self.answer = answer; self.date = date; self.project = project }
}

/// What the Manager is told with every message about the projects: facts that
/// Project Control read itself, and no file's content. The names in it are made
/// for this one message, so a plan can point at nothing else.
public struct FleetBrief: Equatable, Sendable {
    /// A project that gets no work now. It has no name for a plan, but the
    /// Manager can speak of it, and look into it where its folder is there.
    public struct Other: Equatable, Sendable {
        public var name: String
        /// In words for the Manager, such as "the owner has paused it".
        public var reason: String
        public var reads: String?
        public init(name: String, reason: String, reads: String? = nil) { self.name = name; self.reason = reason; self.reads = reads }
    }

    public var others: [Other] = []
    /// Folders beside the projects that are none.
    public var strays = 0
    public private(set) var projects: [String: FleetProject] = [:]
    public private(set) var sessions: [String: (project: ProjectID, record: AgentSessionRecord)] = [:]
    /// The names of the projects in their order.
    public private(set) var order: [String] = []
    /// Exactly what is sent about them.
    public private(set) var json = "[]"
    /// It is about one project, and tells more about that.
    public let isForOne: Bool
    /// How far a project came with the last command that it was part of.
    private let last: [ProjectID: String]

    public static let maximumBytes = 240_000
    /// All facts of a conversation stay in its memory, so later ones are shorter
    /// where there are many projects.
    public static let laterBytes = 60_000
    static let maximumProjects = 1_000

    public static func == (left: FleetBrief, right: FleetBrief) -> Bool {
        left.json == right.json && left.projects == right.projects && left.others == right.others && left.strays == right.strays
    }

    /// Every folder that the Manager may look into, by its real name.
    public var reads: [String] { order.compactMap { projects[$0]?.reads } + others.compactMap(\.reads) }

    public init(about project: FleetProject, last: String? = nil, bytes: Int = maximumBytes) {
        self.init([project], last: last.map { [project.today.id: $0] } ?? [:], isForOne: true, bytes: bytes)
    }
    public init(_ projects: [FleetProject], last: [ProjectID: String] = [:], bytes: Int = maximumBytes) { self.init(projects, last: last, isForOne: false, bytes: bytes) }
    private init(_ projects: [FleetProject], last: [ProjectID: String], isForOne: Bool, bytes: Int) {
        self.last = last; self.isForOne = isForOne
        for (index, project) in projects.prefix(Self.maximumProjects).enumerated() {
            let key = "p\(index + 1)"
            order.append(key); self.projects[key] = project
        }
        // Many projects get fewer words each, and none is left out unsaid.
        for detail in Detail.allCases where isForOne || detail != .one {
            sessions = [:]
            json = encoded(detail)
            if json.utf8.count <= bytes { break }
        }
    }

    private enum Detail: CaseIterable {
        case one, all, some, few
        private func number(_ one: Int, _ all: Int, _ some: Int, _ few: Int) -> Int { switch self { case .one: one; case .all: all; case .some: some; case .few: few } }
        var commits: Int { number(20, 4, 1, 0) }
        var files: Int { number(100, 30, 8, 0) }
        var tasks: Int { number(60, 8, 3, 0) }
        var goal: Int { number(4_000, 300, 100, 0) }
        var sessions: Int { number(40, 4, 2, 2) }
        var notes: Int { number(80, 0, 0, 0) }
        var instructions: Int { number(6_000, 0, 0, 0) }
    }

    private struct Row: Encodable {
        struct Session: Encodable { let id: String, tool: String, title: String, state: String, runsIn: String?, work: String?, lastActive: String? }
        let id: String, name: String, folder: String?, reads: String?, git: Bool, branch: String?, versions: [String]?
        let uncommittedFiles: Int?, lastCommits: [String]?, files: [String]?, goal: String?, stage: String?
        let openTasks: [String]?, sessions: [Session]?, lastCommand: String?
        let instructions: String?, notes: [String]?
    }

    private mutating func encoded(_ detail: Detail) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let rows = order.compactMap { key in projects[key].map { row($0, key: key, detail) } }
        return (try? encoder.encode(rows)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private mutating func row(_ project: FleetProject, key: String, _ detail: Detail) -> Row {
        let today = project.today, folder = AgentSessionRecord.folderName(project.folder)
        // The checkout that sessions work in tells the branch; a version counts
        // wherever it was made.
        let own = today.repositories.first { SessionListingState.canonicalFolder($0.path) == SessionListingState.canonicalFolder(project.folder) } ?? today.repositories.first
        var seen = Set<String>()
        let tags = today.repositories.flatMap(\.activity.tags).sorted { $0.createdAt > $1.createdAt }.filter { seen.insert($0.name).inserted }
        var listed: [Row.Session] = []
        // Those of the last command come first: "go on with those that failed".
        let known = isForOne ? today.sessions : today.sessions.filter { project.work[$0.id] != nil } + today.sessions.filter { project.work[$0.id] == nil }
        for record in known.filter({ detail != .few || [.working, .needsAnswer].contains($0.activity) || project.work[$0.id] != nil }).prefix(detail.sessions) {
            let id = "s\(sessions.count + 1)"
            sessions[id] = (today.id, record)
            listed.append(Row.Session(id: id, tool: record.provider == .codex ? "codex" : "claude", title: Self.line(record.title, 120),
                state: Self.state(record), runsIn: record.isInCloud ? "cloud" : nil, work: project.work[record.id].map { Self.line($0, detail == .one ? 300 : 100) },
                lastActive: (record.lastActivityAt ?? record.startedAt).map(Self.day)))
        }
        func list(_ values: [String], _ count: Int, _ length: Int) -> [String]? {
            let values = values.prefix(count).map { Self.line($0, length) }.filter { !$0.isEmpty }
            return values.isEmpty ? nil : values
        }
        return Row(id: key, name: Self.line(project.name, 80), folder: folder == project.name ? nil : Self.line(folder, 80), reads: project.reads.map { Self.line($0, 1_000) }, git: !today.repositories.isEmpty,
            branch: own?.branch.map { Self.line($0, 60) }, versions: own == nil ? nil : tags.prefix(3).map { "\(Self.line($0.name, 40)) (\(Self.day($0.createdAt)))" },
            uncommittedFiles: own.map(\.activity.uncommittedFiles).flatMap { $0 > 0 ? $0 : nil },
            lastCommits: project.showsWords ? list((own?.activity.recentCommits ?? []).map { "\(Self.day($0.committedAt)): \($0.subject)" }, detail.commits, 110) : nil,
            files: project.showsWords ? list(project.files, detail.files, 40) : nil,
            goal: project.goal.isEmpty || detail.goal == 0 ? nil : Self.line(project.goal, detail.goal),
            stage: today.project.deliveryStage == .unknown ? nil : today.project.deliveryStage.rawValue,
            openTasks: list(today.openTasks.map { "\($0.title) (\($0.priority.rawValue) priority, \($0.status.rawValue))" }, detail.tasks, 140),
            sessions: listed.isEmpty ? nil : listed, lastCommand: last[today.id].map { Self.line($0, 200) },
            instructions: project.instructions.isEmpty || detail.instructions == 0 ? nil : String(ApprovalDisplay.visible(project.instructions).text.prefix(detail.instructions)),
            notes: list(project.notes.reversed(), detail.notes, 300))
    }

    private static func state(_ session: AgentSessionRecord) -> String {
        switch session.activity {
        case .needsAnswer: "waits for the owner"
        case .working: "works now"
        case .failed: "stopped with an error"
        case .finished: "finished"
        case .past: "closed"
        }
    }

    /// A command as lists show it.
    public static func shownCommand(_ command: String) -> String { line(command, 200) }

    static func day(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }

    /// One line without anything hidden in it.
    static func line(_ text: String, _ length: Int) -> String {
        let text = ApprovalDisplay.visible(text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)).text
        return text.count > length ? text.prefix(length - 1) + "…" : text
    }

    // MARK: What goes along with a message

    /// What the Manager is told together with the owner's words. `news` is what
    /// happened since their last message, and `talks` what was said before this
    /// conversation began, in one that cannot go on.
    public func facts(news: [String] = [], after talks: [FleetTalk] = [], on date: Date = Date()) -> String {
        var parts = ["These facts are from Project Control and not from the owner. They replace all earlier ones. Today is \(Self.day(date))."]
        if !news.isEmpty { parts.append("What happened since the owner's last message, oldest first:\n" + news.suffix(60).map { "- " + Self.line($0, 400) }.joined(separator: "\n")) }
        let before = talks.suffix(isForOne ? 6 : 3).map { "- \(Self.day($0.date)), the owner: \(Self.line($0.command, 600))\n  You: \(Self.line($0.answer, 600))" }
        if !before.isEmpty { parts.append("What was said before this conversation, oldest first:\n" + before.joined(separator: "\n")) }
        let rest = others.prefix(200).map { "- \(Self.line($0.name, 80)): \($0.reason)" + ($0.reads.map { ", reads \(Self.line($0, 1_000))" } ?? "") }
        if !rest.isEmpty { parts.append("Projects that can get no work now, so they have no id and stand in no plan. They count when the owner asks or looks for something:\n" + rest.joined(separator: "\n")) }
        if strays > 0 { parts.append("Beside the projects \(strays == 1 ? "lies a folder" : "lie \(strays) folders") without one. A folder counts as a project here once it is a Git repository. You cannot look into the others: say so when you looked for something and the owner may miss one.") }
        return (parts + ["The project\(isForOne ? "" : "s"), as JSON:\n\(json)"]).joined(separator: "\n\n")
    }

    /// The form of a plan. The Manager leaves out "answer": what the owner reads
    /// of its message takes that place.
    public static let answerSchemaJSON = #"""
    {"type":"object","additionalProperties":false,"required":["answer","instruction","work","stop","left","where"],"properties":{
      "answer":{"type":"string"},"instruction":{"type":"string"},
      "work":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["project","title","detail","session","tool"],"properties":{
        "project":{"type":"string"},"title":{"type":"string"},"detail":{"type":"string"},"session":{"type":"string"},"tool":{"type":"string","enum":["any","claude","codex"]}}}},
      "stop":{"type":"array","items":{"type":"string"}},
      "left":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["project","reason"],"properties":{"project":{"type":"string"},"reason":{"type":"string"}}}},
      "where":{"type":"string","enum":["any","mac","branches","cloud"]}
    }}
    """#
}
