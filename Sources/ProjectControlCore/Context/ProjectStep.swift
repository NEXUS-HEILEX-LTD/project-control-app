import Foundation

/// Something that a session proposes to do next. Nothing begins until the owner
/// says so, and then a session gets these words.
public struct ProjectStep: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let project: ProjectID
    public let text: String
    /// The session that proposes it.
    public let from: SessionAddress
    public let date: Date

    public static let maximumText = 1_000

    public init(id: String = "step-" + UUID().uuidString.lowercased(), project: ProjectID, text: String, from: SessionAddress, date: Date = Date()) {
        self.id = id; self.project = project; self.from = from; self.date = date
        // The owner starts what they read, so nothing in it is invisible.
        self.text = String(ApprovalDisplay.visible(TerminalText.plain(text)).text.prefix(Self.maximumText))
    }

    /// Its beginning, as the title of a task.
    public var title: String { FleetBrief.line(text, 120) }

    /// What a session is asked when the owner wants to know what comes next.
    public static let question = """
    Look at this project as it is now: what it is for, how far it is, what is unfinished or broken, and what the last commits did. Read what you need, and change nothing. Then tell me in at most five sentences where it stands, and propose up to five next steps, the most useful first. Write each on a line of its own at the end of your answer, as a complete order to a session that knows nothing of this conversation: `NEXT: ` and what to do. Where something is worth doing again and again, such as every Monday, say so in its line.
    """
}
