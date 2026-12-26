import Foundation

/// One field a proposed change would set or alter.
public struct ProposalFieldChange: Equatable, Sendable {
    public let field: String
    public let before: String?
    public let after: String?
}

/// A reviewable description of one proposed planning change: what it acts on,
/// named readably, and exactly which fields differ from the current plan.
public struct ProposalChangeReview: Equatable, Sendable {
    public enum Action: String, Sendable { case add, update, delete }
    public let action: Action
    public let subject: String
    public let fields: [ProposalFieldChange]
}

public enum ManagerProposalReview {
    public static func review(
        _ change: PlanningChange,
        in state: PlanningState,
        projectTitle: (ProjectID) -> String
    ) -> ProposalChangeReview {
        func taskName(_ id: String?) -> String? {
            guard let id else { return nil }
            return state.tasks.first { $0.id == id }.map { "“\($0.title)”" } ?? "an unknown task"
        }
        func milestoneName(_ id: String?) -> String? {
            guard let id else { return nil }
            return state.milestones.first { $0.id == id }.map { "“\($0.title)”" } ?? "an unknown milestone"
        }
        switch change.kind {
        case .upsertTask:
            guard let task = change.task else { return invalid(change) }
            let prior = state.tasks.first { $0.id == task.id }
            let fields = diff([
                ("Project", prior.map { projectTitle($0.projectID) }, projectTitle(task.projectID)),
                ("Title", prior?.title, task.title),
                ("Details", prior?.details.nonEmpty, task.details.nonEmpty),
                ("Status", prior?.status.displayName, task.status.displayName),
                ("Priority", prior?.priority.rawValue, task.priority.rawValue),
                ("Due", day(prior?.dueAt), day(task.dueAt)),
                ("Estimate", hours(prior?.estimateHours), hours(task.estimateHours)),
                ("Acceptance criteria", list(prior?.acceptanceCriteria), list(task.acceptanceCriteria)),
                ("Parent", taskName(prior?.parentTaskID), taskName(task.parentTaskID)),
                ("Depends on", list(prior?.dependencyTaskIDs.compactMap(taskName)), list(task.dependencyTaskIDs.compactMap(taskName))),
                ("Milestone", milestoneName(prior?.milestoneID), milestoneName(task.milestoneID)),
                ("Blockers", list(prior?.blockers), list(task.blockers)),
            ], isNew: prior == nil)
            return ProposalChangeReview(action: prior == nil ? .add : .update,
                subject: "Task “\(task.title)”", fields: fields)
        case .upsertMilestone:
            guard let milestone = change.milestone else { return invalid(change) }
            let prior = state.milestones.first { $0.id == milestone.id }
            let fields = diff([
                ("Project", prior.map { projectTitle($0.projectID) }, projectTitle(milestone.projectID)),
                ("Title", prior?.title, milestone.title),
                ("Details", prior?.details.nonEmpty, milestone.details.nonEmpty),
                ("Due", day(prior?.dueAt), day(milestone.dueAt)),
                ("Completed", prior.map { $0.completed ? "Yes" : "No" }, milestone.completed ? "Yes" : "No"),
            ], isNew: prior == nil)
            return ProposalChangeReview(action: prior == nil ? .add : .update,
                subject: "Milestone “\(milestone.title)”", fields: fields)
        case .upsertPlan:
            guard let plan = change.plan else { return invalid(change) }
            let prior = state.plans.first { $0.id == plan.id }
            let fields = diff([
                ("Goal", prior?.goal.nonEmpty, plan.goal.nonEmpty),
                ("Priority", prior?.priority.rawValue, plan.priority.rawValue),
                ("Start", day(prior?.startAt), day(plan.startAt)),
                ("Due", day(prior?.dueAt), day(plan.dueAt)),
            ], isNew: prior == nil)
            return ProposalChangeReview(action: prior == nil ? .add : .update,
                subject: "Plan for \(projectTitle(plan.id))", fields: fields)
        case .deleteTask:
            return ProposalChangeReview(action: .delete,
                subject: "Task \(taskName(change.targetID) ?? "an unknown task")", fields: [])
        case .deleteMilestone:
            return ProposalChangeReview(action: .delete,
                subject: "Milestone \(milestoneName(change.targetID) ?? "an unknown milestone")", fields: [])
        }
    }

    private static func invalid(_ change: PlanningChange) -> ProposalChangeReview {
        ProposalChangeReview(action: .update, subject: change.kind.rawValue, fields: [])
    }

    /// New items list every field they set; updates list only what changes.
    private static func diff(
        _ candidates: [(String, String?, String?)], isNew: Bool
    ) -> [ProposalFieldChange] {
        candidates.compactMap { field, before, after in
            if isNew {
                return after.map { ProposalFieldChange(field: field, before: nil, after: $0) }
            }
            return before == after ? nil : ProposalFieldChange(field: field, before: before, after: after)
        }
    }

    private static func day(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func hours(_ value: Double?) -> String? {
        value.map { $0 == $0.rounded() ? "\(Int($0)) h" : String(format: "%.1f h", $0) }
    }

    private static func list(_ values: [String]?) -> String? {
        guard let values, !values.isEmpty else { return nil }
        return values.joined(separator: "; ")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
