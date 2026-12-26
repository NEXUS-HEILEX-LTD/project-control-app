import Foundation

/// One command of the owner at work in many projects: what has not begun, which
/// session works on what, and how far each of them is. It is stored in the
/// encrypted checkpoint, so that a restart loses nothing; what the sessions
/// said stays with their tools.
public struct Mission: Codable, Equatable, Identifiable, Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        /// Where new sessions work on this Mac. The cloud is chosen for each
        /// command, and is no setting.
        public var place: WorkPlace { didSet { if place == .cloud { place = .folder } } }
        /// How much its sessions may do without asking. Full access is given to
        /// one session by a choice of its own, and never to many at once.
        public var level: PermissionLevel { didSet { if level == .full { level = .auto } } }
        /// Prompts that may go out for one project before the owner looks at it.
        public var rounds: Int
        /// Sessions at the same time. Nil: as many as this Mac has room for.
        public var parallel: Int?
        /// Starts what the Manager planned without showing it first.
        public var startsAtOnce: Bool
        /// The tool for all of them. Nil: the one each project used last.
        public var tool: AgentProvider?
        /// The model the Manager plans with, by the name of its tool. Without one
        /// it is what the tool uses by itself.
        public var managerModels: [String: String] = [:]
        /// The tool that the Manager itself is a session of. Nil: the owner's
        /// first choice.
        public var manager: AgentProvider?

        public init(level: PermissionLevel = .auto, rounds: Int = 10, parallel: Int? = nil, startsAtOnce: Bool = false, tool: AgentProvider? = nil, place: WorkPlace = .folder) {
            self.level = level == .full ? .auto : level; self.rounds = max(1, rounds); self.parallel = parallel; self.startsAtOnce = startsAtOnce
            self.tool = tool; self.place = place == .cloud ? .folder : place
        }

        private enum CodingKeys: String, CodingKey { case level, rounds, parallel, startsAtOnce, tool, place, managerModels, manager }
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(level: try container.decodeIfPresent(PermissionLevel.self, forKey: .level) ?? .auto,
                rounds: try container.decodeIfPresent(Int.self, forKey: .rounds) ?? 10,
                parallel: try container.decodeIfPresent(Int.self, forKey: .parallel),
                startsAtOnce: try container.decodeIfPresent(Bool.self, forKey: .startsAtOnce) ?? false,
                tool: try container.decodeIfPresent(AgentProvider.self, forKey: .tool),
                place: try container.decodeIfPresent(WorkPlace.self, forKey: .place) ?? .folder)
            managerModels = try container.decodeIfPresent([String: String].self, forKey: .managerModels) ?? [:]
            manager = try container.decodeIfPresent(AgentProvider.self, forKey: .manager)
        }
    }

    /// The part of one project, or one of several pieces of it.
    public struct Item: Codable, Equatable, Identifiable, Sendable {
        public enum State: String, Codable, Sendable, CaseIterable {
            /// `prompt` goes out as soon as there is room, and not before
            /// `notBefore`.
            case waiting
            case working, needsOwner, done, failed, stopped
        }
        public var project: ProjectID
        /// Which piece of the project's part it is, where there are several.
        public private(set) var number: Int?
        public var name: String
        /// Where its session works on this Mac.
        public var folder: String
        /// It works on a branch of its own. Once that is made, `folder` is the
        /// one that belongs to it.
        public var ownBranch: Bool?
        public var provider: AgentProvider
        /// The owner named the tool, or an earlier session goes on, so the
        /// other tool never gets it.
        public var keepsTool: Bool
        /// It works on the computers of the tool's maker instead of this Mac.
        /// `session` is then this app's own name for it.
        public var isInCloud: Bool
        public var title: String
        /// What goes out next, or did and was not read yet.
        public var prompt: String?
        /// The tool's own ID of the session that works on it.
        public var session: String?
        public var state = State.waiting
        /// How far it is in its session's own words, or why it does not go on.
        public var words = ""
        /// Why it has to wait although its time has come.
        public var hold: String?
        /// Prompts that went out since the owner last had a say in it.
        public var rounds = 0
        /// Turns in a row that brought nothing, and that failed.
        public var idle = 0
        public var failures = 0
        public var notBefore: Date?
        public var id: WorkPiece { WorkPiece(project, number ?? 1) }

        public init(project: ProjectID, number: Int = 1, name: String, folder: String, provider: AgentProvider, keepsTool: Bool = false, isInCloud: Bool = false, hasOwnBranch: Bool = false,
                    title: String, prompt: String, session: String? = nil) {
            self.project = project; self.number = number > 1 ? number : nil; self.name = name; self.folder = folder; self.provider = provider; self.keepsTool = keepsTool
            self.isInCloud = isInCloud; ownBranch = hasOwnBranch ? true : nil; self.title = title; self.prompt = prompt; self.session = session
        }

        public var hasOwnBranch: Bool { ownBranch == true }

        /// Whether it moves by itself, now or later.
        public var isOpen: Bool { state == .waiting || state == .working }
        /// Nobody here knows whether its last words arrived.
        public var isUnsure: Bool { state == .needsOwner && prompt != nil }
        /// Whether a session has read the first prompt.
        public var hasBegun: Bool { session != nil || rounds > 0 }
    }

    /// How a turn of one of its sessions ended.
    public struct Ending: Sendable {
        public var end: TimelineTurnEnd
        public var report: WorkReport?
        /// Whether the turn ran or changed anything.
        public var didWork: Bool
        /// Whether the owner wrote the prompt it answers.
        public var isOwners: Bool
        /// When the plan of the tool opens again, if its limit ended the turn.
        public var reopensAt: Date?
        /// It would end like that again.
        public var isFinal: Bool
        public init(_ end: TimelineTurnEnd, report: WorkReport? = nil, didWork: Bool = true, isOwners: Bool = false, reopensAt: Date? = nil, isFinal: Bool = false) {
            self.end = end; self.report = report; self.didWork = didWork; self.isOwners = isOwners; self.reopensAt = reopensAt; self.isFinal = isFinal
        }
    }

    public var id: String
    public var command: String
    /// The project that the command was given to. Nil: all of them.
    public private(set) var project: ProjectID?
    /// What the Manager said to it.
    public var answer: String
    /// The projects it does not cover, and why.
    public var left: [FleetPlan.Left]
    public var startedAt: Date
    /// When nothing moved by itself any more.
    public var endedAt: Date?
    /// Nothing new goes out until the owner says so. What runs goes on.
    public var isPaused: Bool
    /// The owner has put it away. What came of it is still known.
    public var isClosed: Bool
    public var settings: Settings
    public var items: [Item]
    /// The conversation with the Manager that it came from. What becomes of it
    /// is said there.
    public var conversation: String?

    public init(id: String = UUID().uuidString.lowercased(), command: String, project: ProjectID? = nil, answer: String = "", left: [FleetPlan.Left] = [], startedAt: Date = Date(),
                settings: Settings = Settings(), items: [Item]) {
        self.id = id; self.command = command; self.project = project; self.answer = answer; self.left = left; self.startedAt = startedAt; self.settings = settings; self.items = items
        isPaused = false; isClosed = false
    }

    public subscript(piece: WorkPiece) -> Item? { items.first { $0.id == piece } }
    /// How many projects it is about.
    public var projects: Int { Set(items.map(\.project)).count }
    public func count(_ state: Item.State) -> Int { items.count { $0.state == state } }
    public var isOver: Bool { !items.contains(where: \.isOpen) }

    /// The retries after a turn that failed, and the pause before each.
    static let pauses: [TimeInterval] = [20, 120]
    /// A little after the plan opens, so that not everybody comes at once.
    static let afterLimit: TimeInterval = 60

    private mutating func change(_ piece: WorkPiece, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == piece }) else { return }
        change(&items[index])
    }

    // MARK: What happens to it

    /// Its prompt went out.
    public mutating func sent(_ piece: WorkPiece) {
        change(piece) { $0.state = .working; $0.rounds += 1; $0.notBefore = nil; $0.words = ""; $0.hold = nil }
        endedAt = nil
    }

    /// Its branch is made, and this is the folder that belongs to it.
    public mutating func moved(_ piece: WorkPiece, to folder: String) { change(piece) { $0.folder = folder } }

    /// The tool calls its session by this name.
    public mutating func identified(_ piece: WorkPiece, as session: String) { change(piece) { $0.session = session } }

    /// The tool has read what was sent, so that never goes out again.
    public mutating func arrived(_ piece: WorkPiece) { change(piece) { if $0.session != nil { $0.prompt = nil } } }

    /// The tool did not take what was sent, or gave it back unread. That goes
    /// out again: at once where only a sign-in is missing, and otherwise twice
    /// and each time later.
    public mutating func returned(_ piece: WorkPiece, _ prompt: String, _ reason: String? = nil, now: Date = Date()) {
        change(piece) { item in
            guard item.state == .working else { return }
            item.prompt = prompt; item.rounds = max(0, item.rounds - 1)
            guard let reason else { item.state = .waiting; return }
            Self.tryAgain(&item, prompt, FleetBrief.line(reason, 240), now)
        }
        if isOver, endedAt == nil { endedAt = now }
    }

    private static func tryAgain(_ item: inout Item, _ prompt: String, _ reason: String, _ now: Date) {
        item.words = reason
        guard item.failures < pauses.count else { item.state = .failed; return }
        item.state = .waiting; item.prompt = prompt; item.notBefore = now.addingTimeInterval(pauses[item.failures])
        item.failures += 1
    }

    /// The owner wrote something in its session: it goes on from there, and the
    /// rounds count anew.
    public mutating func ownerWrote(_ piece: WorkPiece) {
        change(piece) { item in
            guard item.state != .done else { return }
            item.state = .working; item.rounds = 1; item.idle = 0; item.failures = 0; item.prompt = nil; item.words = ""; item.notBefore = nil; item.hold = nil
        }
        if !isOver { endedAt = nil }
    }

    /// A turn is over. What follows is in the item: another prompt that waits
    /// for its time, or a state that waits for the owner.
    public mutating func ended(_ piece: WorkPiece, _ ending: Ending, now: Date = Date()) {
        let most = settings.rounds
        change(piece) { item in
            guard item.state == .working else { return }
            func goOn(_ prompt: String, _ words: String = "", notBefore: Date? = nil) {
                item.state = .waiting; item.prompt = prompt; item.words = words; item.notBefore = notBefore
            }
            func ask(_ words: String) { item.state = .needsOwner; item.words = words }
            switch ending.end.outcome {
            case .stopped: item.state = .stopped
            case .failed:
                // What the tool has not read yet goes out as it was.
                let next = item.prompt ?? WorkReport.resume
                if ending.isFinal { item.state = .failed; item.words = FleetBrief.line(ending.end.message ?? "", 240) }
                else if let reopens = ending.reopensAt {
                    goOn(next, "The plan of \(item.provider.displayName) has reached its limit", notBefore: max(reopens, now).addingTimeInterval(Self.afterLimit))
                } else { Self.tryAgain(&item, next, FleetBrief.line(ending.end.message ?? "It ended with an error.", 240), now) }
            case .finished:
                item.failures = 0
                guard let report = ending.report else {
                    // The owner talks with it, so it is theirs to go on.
                    if ending.isOwners { return ask("") }
                    item.idle += 1
                    return item.idle > 1 || item.rounds >= most ? ask("It does not say how far it is") : goOn(WorkReport.howFar)
                }
                switch report.state {
                case .done: item.state = .done; item.words = report.words
                case .needsOwner: ask(report.words)
                case .goOn:
                    item.idle = ending.didWork ? 0 : item.idle + 1
                    if item.idle > 1 { ask("It says that it goes on, but it did nothing") }
                    else if item.rounds >= most { ask("It could go on after \(most) round\(most == 1 ? "" : "s")" + (report.words.isEmpty ? "" : ": " + report.words)) }
                    else { goOn(WorkReport.goOn, report.words) }
                }
            }
        }
        if isOver, endedAt == nil { endedAt = now }
    }

    /// The owner ends its part, or all of it. Where it had asked them
    /// something, it is still said what that was.
    public mutating func stop(_ piece: WorkPiece? = nil, now: Date = Date()) {
        for index in items.indices where items[index].isOpen || items[index].state == .needsOwner {
            guard piece == nil || items[index].id == piece else { continue }
            // Words that perhaps arrived never go out again by themselves.
            if items[index].isOpen { items[index].words = "" } else { items[index].prompt = nil }
            items[index].state = .stopped; items[index].notBefore = nil; items[index].hold = nil
        }
        if isOver, endedAt == nil { endedAt = now }
    }

    /// The owner lets it go on, whatever ended it: one piece, or all that is not
    /// done. `except` stays as it is.
    public mutating func goOn(_ piece: WorkPiece? = nil, except: Set<WorkPiece> = []) {
        isPaused = false; isClosed = false
        for index in items.indices where items[index].state != .done && (piece == nil || items[index].id == piece) && !except.contains(items[index].id) {
            items[index].notBefore = nil
            guard !items[index].isOpen else { continue }
            if items[index].prompt == nil { items[index].prompt = items[index].state == .needsOwner ? WorkReport.goOn : WorkReport.resume }
            items[index].state = .waiting; items[index].words = ""; items[index].idle = 0; items[index].failures = 0
            items[index].rounds = items[index].session == nil ? 0 : 1
        }
        if !isOver { endedAt = nil }
    }

    /// The owner had let go of one that went on in the cloud, and wants to know
    /// again how far it is. Nothing goes out for that.
    public mutating func follow(_ piece: WorkPiece) {
        change(piece) { $0.state = .working; $0.prompt = nil; $0.words = ""; $0.hold = nil; $0.notBefore = nil }
        endedAt = nil
    }

    /// The other tool takes over what has not begun. In the cloud it never
    /// does: another maker would get the project.
    public mutating func move(_ piece: WorkPiece, to provider: AgentProvider) {
        change(piece) { if !$0.keepsTool, !$0.hasBegun, !$0.isInCloud { $0.provider = provider } }
    }

    public mutating func wait(_ piece: WorkPiece, _ reason: String?) {
        change(piece) { if $0.state == .waiting, $0.hold != reason { $0.hold = reason } }
    }

    /// The app was closed, or runs the tools no more. Nothing new goes out by
    /// itself after that. What works in the cloud needs neither.
    public mutating func interrupted() {
        guard !isOver else { return }
        isPaused = true
        for index in items.indices where items[index].state == .working && !(items[index].isInCloud && items[index].session != nil) {
            items[index].state = .waiting; items[index].prompt = items[index].prompt ?? WorkReport.resume
        }
    }

    /// How it stands in one line: "12 done, 2 need you".
    public var summary: String {
        let parts: [(Item.State, String, String)] = [(.working, "works", "work"), (.waiting, "waits", "wait"), (.needsOwner, "needs you", "need you"),
            (.done, "is done", "are done"), (.failed, "failed", "failed"), (.stopped, "was stopped", "were stopped")]
        return parts.compactMap { state, one, many in
            let count = count(state)
            return count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }.joined(separator: ", ")
    }
}
