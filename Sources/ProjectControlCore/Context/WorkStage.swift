import Foundation

/// How far the work of a session is, for the overview of a project.
public enum WorkStage: Int, CaseIterable, Sendable, Identifiable {
    /// There is something to look at that is not taken in yet.
    case review
    /// It cannot go on without the owner, or it did not work.
    case waiting
    case working
    /// GitHub takes it in by itself as soon as nothing stands in the way.
    case landing
    /// It is at rest, and nothing waits.
    case idle
    /// Nothing more is to be done.
    case resolved

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .review: "Ready for review"
        case .waiting: "Waiting on you"
        case .working: "Working"
        case .landing: "Landing"
        case .idle: "Idle"
        case .resolved: "Resolved"
        }
    }

    /// Without a sign for this long, work that nobody waits for is over.
    public static let rest: TimeInterval = 7 * 86_400

    /// `hasOpenWork`: its branch has something that is not in the project's.
    /// `takenInAt`: when that went there last, here or on GitHub.
    public static func of(_ session: AgentSessionRecord, request: PullRequest? = nil, hasOpenWork: Bool = false, takenInAt: Date? = nil, mark: WorkMark? = nil, now: Date = Date()) -> WorkStage {
        let lastSign = session.lastActivityAt ?? session.startedAt ?? .distantPast
        switch session.activity {
        case .working: return .working
        case .needsAnswer: return .waiting
        case .failed, .finished, .past: break
        }
        // What the owner says counts until something new happens.
        if let mark, mark.isResolved, mark.at >= lastSign.addingTimeInterval(-1) { return .resolved }
        let isOpened = mark.map { !$0.isResolved && $0.at >= max(lastSign, takenInAt ?? .distantPast).addingTimeInterval(-1) } ?? false
        if let request, request.state == .open { return request.isLanding ? .landing : .review }
        if hasOpenWork { return .review }
        if !isOpened, let takenInAt, takenInAt >= lastSign.addingTimeInterval(-60) { return .resolved }
        let since = isOpened ? mark?.at ?? lastSign : lastSign
        if now.timeIntervalSince(since) > rest { return .resolved }
        return session.activity == .failed ? .waiting : .idle
    }
}

/// The owner said that a session's work is done, or that it is not.
public struct WorkMark: Codable, Equatable, Sendable {
    public let isResolved: Bool
    public let at: Date
    public init(isResolved: Bool, at: Date = Date()) { self.isResolved = isResolved; self.at = at }
}
