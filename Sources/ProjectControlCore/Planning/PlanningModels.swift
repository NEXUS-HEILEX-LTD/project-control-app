import Foundation

public enum PlanningPriority: String, Codable, CaseIterable, Hashable, Sendable {
    case critical, high, normal, low

    public var rank: Int {
        switch self {
        case .critical: 0
        case .high: 1
        case .normal: 2
        case .low: 3
        }
    }
}

public enum PlanningTaskStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case backlog, todo, inProgress, review, done, canceled

    public var isFinished: Bool { self == .done || self == .canceled }
    public var displayName: String {
        switch self {
        case .backlog: "Backlog"
        case .todo: "To do"
        case .inProgress: "In progress"
        case .review: "Review"
        case .done: "Done"
        case .canceled: "Canceled"
        }
    }
}

public struct ProjectPlan: Codable, Equatable, Identifiable, Sendable {
    public var id: ProjectID
    public var goal: String
    public var priority: PlanningPriority
    public var startAt: Date?
    public var dueAt: Date?
    public var updatedAt: Date

    public init(
        id: ProjectID, goal: String = "", priority: PlanningPriority = .normal,
        startAt: Date? = nil, dueAt: Date? = nil, updatedAt: Date = Date()
    ) {
        self.id = id
        self.goal = goal
        self.priority = priority
        self.startAt = startAt
        self.dueAt = dueAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, goal, priority, startAt, dueAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ProjectID.self, forKey: .id)
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        priority = try c.decodeIfPresent(PlanningPriority.self, forKey: .priority) ?? .normal
        startAt = try c.decodeIfPresent(Date.self, forKey: .startAt)
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }
}

public struct PlanningMilestone: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var projectID: ProjectID
    public var title: String
    public var details: String
    public var dueAt: Date?
    public var completed: Bool

    public init(
        id: String = UUID().uuidString, projectID: ProjectID, title: String,
        details: String = "", dueAt: Date? = nil, completed: Bool = false
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.details = details
        self.dueAt = dueAt
        self.completed = completed
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, title, details, dueAt, completed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        projectID = try c.decode(ProjectID.self, forKey: .projectID)
        title = try c.decode(String.self, forKey: .title)
        details = try c.decodeIfPresent(String.self, forKey: .details) ?? ""
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
    }
}

public struct PlanningTask: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var projectID: ProjectID
    public var title: String
    public var details: String
    public var status: PlanningTaskStatus
    public var priority: PlanningPriority
    public var dueAt: Date?
    public var estimateHours: Double?
    public var acceptanceCriteria: [String]
    public var parentTaskID: String?
    public var dependencyTaskIDs: [String]
    public var milestoneID: String?
    public var blockers: [String]
    public var linkedSessionIDs: [String]
    public var linkedRunIDs: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString, projectID: ProjectID, title: String,
        details: String = "", status: PlanningTaskStatus = .todo,
        priority: PlanningPriority = .normal, dueAt: Date? = nil,
        estimateHours: Double? = nil, acceptanceCriteria: [String] = [],
        parentTaskID: String? = nil, dependencyTaskIDs: [String] = [],
        milestoneID: String? = nil, blockers: [String] = [],
        linkedSessionIDs: [String] = [], linkedRunIDs: [String] = [],
        createdAt: Date = Date(), updatedAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.details = details
        self.status = status
        self.priority = priority
        self.dueAt = dueAt
        self.estimateHours = estimateHours
        self.acceptanceCriteria = acceptanceCriteria
        self.parentTaskID = parentTaskID
        self.dependencyTaskIDs = dependencyTaskIDs
        self.milestoneID = milestoneID
        self.blockers = blockers
        self.linkedSessionIDs = linkedSessionIDs
        self.linkedRunIDs = linkedRunIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, title, details, status, priority, dueAt, estimateHours
        case acceptanceCriteria, parentTaskID, dependencyTaskIDs, milestoneID, blockers
        case linkedSessionIDs, linkedRunIDs, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        projectID = try c.decode(ProjectID.self, forKey: .projectID)
        title = try c.decode(String.self, forKey: .title)
        details = try c.decodeIfPresent(String.self, forKey: .details) ?? ""
        status = try c.decodeIfPresent(PlanningTaskStatus.self, forKey: .status) ?? .todo
        priority = try c.decodeIfPresent(PlanningPriority.self, forKey: .priority) ?? .normal
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        estimateHours = try c.decodeIfPresent(Double.self, forKey: .estimateHours)
        acceptanceCriteria = try c.decodeIfPresent([String].self, forKey: .acceptanceCriteria) ?? []
        parentTaskID = try c.decodeIfPresent(String.self, forKey: .parentTaskID)
        dependencyTaskIDs = try c.decodeIfPresent([String].self, forKey: .dependencyTaskIDs) ?? []
        milestoneID = try c.decodeIfPresent(String.self, forKey: .milestoneID)
        blockers = try c.decodeIfPresent([String].self, forKey: .blockers) ?? []
        linkedSessionIDs = try c.decodeIfPresent([String].self, forKey: .linkedSessionIDs) ?? []
        linkedRunIDs = try c.decodeIfPresent([String].self, forKey: .linkedRunIDs) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

public enum PlanningChangeKind: String, Codable, Sendable {
    case upsertPlan, upsertTask, deleteTask, upsertMilestone, deleteMilestone
}

/// A plain JSON payload usable by both engines' structured-output interfaces.
/// Each change has exactly the payload required by its kind; malformed or
/// ambiguous payloads are rejected before a proposed plan is displayed.
public struct PlanningChange: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: PlanningChangeKind
    public var plan: ProjectPlan?
    public var task: PlanningTask?
    public var milestone: PlanningMilestone?
    public var targetID: String?
    public var rationale: String
    public var referenceIDs: [String]

    public init(
        id: String = UUID().uuidString, kind: PlanningChangeKind,
        plan: ProjectPlan? = nil, task: PlanningTask? = nil,
        milestone: PlanningMilestone? = nil, targetID: String? = nil,
        rationale: String = "", referenceIDs: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.plan = plan
        self.task = task
        self.milestone = milestone
        self.targetID = targetID
        self.rationale = rationale
        self.referenceIDs = referenceIDs
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, plan, task, milestone, targetID, rationale, referenceIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(PlanningChangeKind.self, forKey: .kind)
        plan = try c.decodeIfPresent(ProjectPlan.self, forKey: .plan)
        task = try c.decodeIfPresent(PlanningTask.self, forKey: .task)
        milestone = try c.decodeIfPresent(PlanningMilestone.self, forKey: .milestone)
        targetID = try c.decodeIfPresent(String.self, forKey: .targetID)
        rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? ""
        referenceIDs = try c.decodeIfPresent([String].self, forKey: .referenceIDs) ?? []
    }

    public static func upsertPlan(_ plan: ProjectPlan) -> Self {
        Self(kind: .upsertPlan, plan: plan)
    }
    public static func upsertTask(_ task: PlanningTask) -> Self {
        Self(kind: .upsertTask, task: task)
    }
    public static func deleteTask(_ id: String) -> Self {
        Self(kind: .deleteTask, targetID: id)
    }
    public static func upsertMilestone(_ milestone: PlanningMilestone) -> Self {
        Self(kind: .upsertMilestone, milestone: milestone)
    }
    public static func deleteMilestone(_ id: String) -> Self {
        Self(kind: .deleteMilestone, targetID: id)
    }
}

public enum PlanningActor: String, Codable, Sendable { case user, managerProposal, runtime }

public struct PlanningAuditEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var revision: Int
    public var actor: PlanningActor
    public var proposalID: String?
    public var changes: [PlanningChange]
    public var recordedAt: Date

    public init(
        id: String = UUID().uuidString, revision: Int, actor: PlanningActor,
        proposalID: String? = nil, changes: [PlanningChange], recordedAt: Date
    ) {
        self.id = id
        self.revision = revision
        self.actor = actor
        self.proposalID = proposalID
        self.changes = changes
        self.recordedAt = recordedAt
    }
}

public struct PlanningState: Codable, Equatable, Sendable {
    public var revision: Int
    public var plans: [ProjectPlan]
    public var tasks: [PlanningTask]
    public var milestones: [PlanningMilestone]
    public var auditHistory: [PlanningAuditEntry]
    public var proposals: [ManagerProposal]

    public init(
        revision: Int = 0, plans: [ProjectPlan] = [], tasks: [PlanningTask] = [],
        milestones: [PlanningMilestone] = [], auditHistory: [PlanningAuditEntry] = [],
        proposals: [ManagerProposal] = []
    ) {
        self.revision = revision
        self.plans = plans
        self.tasks = tasks
        self.milestones = milestones
        self.auditHistory = auditHistory
        self.proposals = proposals
    }

    private enum CodingKeys: String, CodingKey {
        case revision, plans, tasks, milestones, auditHistory, proposals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        plans = try c.decodeIfPresent([ProjectPlan].self, forKey: .plans) ?? []
        tasks = try c.decodeIfPresent([PlanningTask].self, forKey: .tasks) ?? []
        milestones = try c.decodeIfPresent([PlanningMilestone].self, forKey: .milestones) ?? []
        auditHistory = try c.decodeIfPresent([PlanningAuditEntry].self, forKey: .auditHistory) ?? []
        proposals = try c.decodeIfPresent([ManagerProposal].self, forKey: .proposals) ?? []
    }

    public func tasks(for projectID: ProjectID) -> [PlanningTask] {
        tasks.filter { $0.projectID == projectID }
    }

    /// Explanations expose actual blockers instead of introducing a hidden
    /// priority score. Finished dependencies no longer block their dependents.
    public func blockingReasons(for task: PlanningTask) -> [String] {
        task.blockers + task.dependencyTaskIDs.compactMap { id in
            guard let dependency = tasks.first(where: { $0.id == id }) else {
                return "Missing dependency: \(id)"
            }
            return dependency.status.isFinished ? nil : "Waiting for \(dependency.title)"
        }
    }
}
