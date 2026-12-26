import Foundation

/// One conversation with the Manager. What was said in it lies in the tool's own
/// store. Here stands how it is found again, and what the app itself said in it.
public struct ManagerConversation: Codable, Equatable, Identifiable, Sendable {
    /// A line of the app's own, such as that a project is done. It comes from
    /// the reports of the sessions, and no model wrote it.
    public struct Line: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case done, needsOwner, failed, over, note
            /// Words of the owner that the app itself carried out.
            case owner
        }
        public let id: String
        public var date: Date
        public var kind: Kind
        /// For the owner.
        public var text: String
        /// The same for the Manager, where that has to be said in other words.
        public var told: String?
        /// What it is about, so that a click can open it.
        public var mission: String?
        public var project: ProjectID?
        public var number: Int?

        public init(id: String = UUID().uuidString.lowercased(), date: Date = Date(), _ kind: Kind, _ text: String, told: String? = nil, mission: String? = nil, piece: WorkPiece? = nil) {
            self.id = id; self.date = date; self.kind = kind; self.text = text; self.told = told; self.mission = mission; project = piece?.project; number = piece?.number
        }
        public var piece: WorkPiece? { project.map { WorkPiece($0, number ?? 1) } }
        public var entry: TimelineEntry {
            let level: TimelineNotice.Level = switch kind { case .needsOwner: .warning; case .failed: .failure; case .done, .over, .note, .owner: .information }
            return TimelineEntry(id: id, date: date, content: kind == .owner ? .prompt(TimelinePrompt(text: text)) : .notice(TimelineNotice(text, level: level)))
        }
    }

    public let id: String
    /// The project it is about. Nil: all of them.
    public var project: ProjectID?
    public var provider: AgentProvider
    /// Its ID in the tool, once it has one.
    public var session: String?
    public var title: String
    public var startedAt: Date
    /// When the owner wrote in it last. What came after is news to the Manager.
    public var usedAt: Date
    public var lines: [Line]
    /// Folders that it could read and that the owner did not trust then. As long
    /// as there are any, no plan of it starts without the owner.
    public var strangers: [String]
    /// Tokens that it has used so far.
    public var use: SessionUse?
    /// The plan that waits there for the owner. Nil: none.
    public var plan: String?

    static let maximumLines = 200

    public init(id: String = UUID().uuidString.lowercased(), project: ProjectID? = nil, provider: AgentProvider, session: String? = nil, title: String = "",
                startedAt: Date = Date(), usedAt: Date? = nil, lines: [Line] = [], strangers: [String] = []) {
        self.id = id; self.project = project; self.provider = provider; self.session = session; self.title = title
        self.startedAt = startedAt; self.usedAt = usedAt ?? startedAt; self.lines = lines; self.strangers = strangers
    }

    /// Says something, or says it anew where it stands already.
    public mutating func say(_ line: Line) {
        if let place = lines.firstIndex(where: { $0.id == line.id }) { lines[place] = line } else { lines.append(line) }
        if lines.count > Self.maximumLines { lines.removeFirst(lines.count - Self.maximumLines) }
    }

    /// What the Manager has not heard of yet.
    public var news: [String] { lines.filter { $0.date > usedAt }.map { "\($0.date.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false))): \($0.told ?? $0.text)" } }
}
