import Foundation

public enum PlanningValidationError: Error, Equatable, Sendable, LocalizedError {
    case staleRevision(expected: Int, actual: Int)
    case duplicateIdentifier(String)
    case invalidChange(String)
    case unknownSelection(String)
    case unknownProject(ProjectID)
    case missingReference(String)
    case crossProjectReference(String)
    case invalidValue(String)
    case parentCycle(String)
    case dependencyCycle(String)
    case unsupportedProposalVersion(Int)
    case unknownGroundingReference(String)
    case proposalTooLarge
    case malformedProposal

    public var errorDescription: String? {
        switch self {
        case let .staleRevision(expected, actual):
            "This change uses plan revision \(expected); the current revision is \(actual). Reload the editor or request a fresh proposal before applying."
        case let .duplicateIdentifier(id): "Duplicate identifier: \(id)."
        case let .invalidChange(id): "Change \(id) has an invalid payload."
        case let .unknownSelection(id): "The selected change \(id) is not in this proposal."
        case let .unknownProject(id): "Unknown project: \(id.rawValue)."
        case let .missingReference(id): "Missing task or milestone: \(id)."
        case let .crossProjectReference(id): "The reference \(id) belongs to another project."
        case let .invalidValue(message): message
        case let .parentCycle(id): "Subtask ancestry contains a cycle at \(id)."
        case let .dependencyCycle(id): "Task dependencies contain a cycle at \(id)."
        case let .unsupportedProposalVersion(version): "Unsupported planning proposal version: \(version)."
        case let .unknownGroundingReference(id): "The proposal cites an unavailable reference: \(id)."
        case .proposalTooLarge: "The planning proposal exceeds the size limit."
        case .malformedProposal: "The engine did not return a valid structured planning proposal."
        }
    }
}

/// Pure, transactional planning operations. A caller persists the returned
/// candidate before publishing it to the UI; a validation failure leaves the
/// supplied state untouched. Proposal revision checks prevent lost updates.
public struct ProjectPlanRepository: Sendable {
    public init() {}

    public func applying(
        _ changes: [PlanningChange], to state: PlanningState,
        expectedRevision: Int? = nil, allowedProjectIDs: Set<ProjectID>? = nil,
        actor: PlanningActor = .user, proposalID: String? = nil, now: Date = Date()
    ) throws -> PlanningState {
        if let expectedRevision, expectedRevision != state.revision {
            throw PlanningValidationError.staleRevision(
                expected: expectedRevision, actual: state.revision
            )
        }
        guard !changes.isEmpty else { return state }
        try unique(changes.map(\.id))
        guard state.revision >= 0, state.revision < Int.max else {
            throw PlanningValidationError.invalidValue("The planning revision is invalid.")
        }

        var candidate = state
        var effectiveChanges = changes
        for index in changes.indices {
            let change = changes[index]
            try validateShape(change)
            switch change.kind {
            case .upsertPlan:
                var plan = change.plan!
                plan.updatedAt = now
                replace(plan, in: &candidate.plans, id: { $0.id })
                effectiveChanges[index].plan = plan
            case .upsertTask:
                var task = change.task!
                if let prior = candidate.tasks.first(where: { $0.id == task.id }) {
                    guard prior.projectID == task.projectID else {
                        throw PlanningValidationError.crossProjectReference(task.id)
                    }
                    task.createdAt = prior.createdAt
                    if actor == .managerProposal {
                        // Planning proposals cannot rewrite execution bindings.
                        task.linkedSessionIDs = prior.linkedSessionIDs
                        task.linkedRunIDs = prior.linkedRunIDs
                    }
                } else {
                    task.createdAt = now
                    if actor == .managerProposal {
                        task.linkedSessionIDs = []
                        task.linkedRunIDs = []
                    }
                }
                task.updatedAt = now
                replace(task, in: &candidate.tasks, id: { $0.id })
                effectiveChanges[index].task = task
            case .deleteTask:
                let id = change.targetID!
                guard candidate.tasks.contains(where: { $0.id == id }) else {
                    throw PlanningValidationError.missingReference(id)
                }
                candidate.tasks.removeAll { $0.id == id }
            case .upsertMilestone:
                let milestone = change.milestone!
                if let prior = candidate.milestones.first(where: { $0.id == milestone.id }),
                   prior.projectID != milestone.projectID {
                    throw PlanningValidationError.crossProjectReference(milestone.id)
                }
                replace(milestone, in: &candidate.milestones, id: { $0.id })
            case .deleteMilestone:
                let id = change.targetID!
                guard candidate.milestones.contains(where: { $0.id == id }) else {
                    throw PlanningValidationError.missingReference(id)
                }
                candidate.milestones.removeAll { $0.id == id }
            }
        }
        try validate(candidate, allowedProjectIDs: allowedProjectIDs)
        candidate.revision += 1
        candidate.auditHistory.append(PlanningAuditEntry(
            revision: candidate.revision, actor: actor, proposalID: proposalID,
            changes: effectiveChanges, recordedAt: now
        ))
        if let proposalID {
            candidate.proposals.removeAll { $0.id == proposalID }
        }
        return candidate
    }

    public func applying(
        proposal: ManagerProposal, selectedChangeIDs: Set<String>,
        to state: PlanningState, allowedProjectIDs: Set<ProjectID>? = nil,
        now: Date = Date()
    ) throws -> PlanningState {
        guard proposal.schemaVersion == ManagerProposal.currentSchemaVersion else {
            throw PlanningValidationError.unsupportedProposalVersion(proposal.schemaVersion)
        }
        try unique(proposal.changes.map(\.id))
        let availableIDs = Set(proposal.changes.map(\.id))
        if let unknown = selectedChangeIDs.subtracting(availableIDs).sorted().first {
            throw PlanningValidationError.unknownSelection(unknown)
        }
        return try applying(
            proposal.changes.filter { selectedChangeIDs.contains($0.id) },
            to: state, expectedRevision: proposal.baseRevision,
            allowedProjectIDs: allowedProjectIDs, actor: .managerProposal,
            proposalID: proposal.id, now: now
        )
    }

    public func validate(
        _ state: PlanningState, allowedProjectIDs: Set<ProjectID>? = nil
    ) throws {
        try unique(state.plans.map { $0.id.rawValue })
        try unique(state.tasks.map(\.id))
        try unique(state.milestones.map(\.id))
        let projects = allowedProjectIDs ?? Set(state.plans.map(\.id))
        let tasks = Dictionary(uniqueKeysWithValues: state.tasks.map { ($0.id, $0) })
        let milestones = Dictionary(uniqueKeysWithValues: state.milestones.map { ($0.id, $0) })
        for plan in state.plans {
            guard projects.contains(plan.id) else {
                throw PlanningValidationError.unknownProject(plan.id)
            }
            try validIdentifier(plan.id.rawValue)
            if let start = plan.startAt, let due = plan.dueAt, start > due {
                throw PlanningValidationError.invalidValue("Project start date must be before its due date.")
            }
        }
        for milestone in state.milestones {
            guard projects.contains(milestone.projectID) else {
                throw PlanningValidationError.unknownProject(milestone.projectID)
            }
            try validIdentifier(milestone.id)
            try nonemptyTitle(milestone.title)
        }
        for task in state.tasks {
            guard projects.contains(task.projectID) else {
                throw PlanningValidationError.unknownProject(task.projectID)
            }
            try validIdentifier(task.id)
            try nonemptyTitle(task.title)
            if let estimate = task.estimateHours, !estimate.isFinite || estimate < 0 {
                throw PlanningValidationError.invalidValue("Task estimates must be finite, nonnegative hours.")
            }
            if let parent = task.parentTaskID {
                try sameProjectReference(parent, task: task, tasks: tasks)
            }
            try unique(task.dependencyTaskIDs)
            for dependency in task.dependencyTaskIDs {
                try sameProjectReference(dependency, task: task, tasks: tasks)
            }
            if let milestoneID = task.milestoneID {
                guard let milestone = milestones[milestoneID] else {
                    throw PlanningValidationError.missingReference(milestoneID)
                }
                guard milestone.projectID == task.projectID else {
                    throw PlanningValidationError.crossProjectReference(milestoneID)
                }
            }
        }
        try validateAcyclic(tasks, parentOnly: true)
        try validateAcyclic(tasks, parentOnly: false)
    }

    public func validateShape(_ change: PlanningChange) throws {
        try validIdentifier(change.id)
        let valid: Bool
        switch change.kind {
        case .upsertPlan:
            valid = change.plan != nil && change.task == nil && change.milestone == nil && change.targetID == nil
        case .upsertTask:
            valid = change.task != nil && change.plan == nil && change.milestone == nil && change.targetID == nil
        case .upsertMilestone:
            valid = change.milestone != nil && change.plan == nil && change.task == nil && change.targetID == nil
        case .deleteTask, .deleteMilestone:
            valid = change.targetID != nil && change.plan == nil && change.task == nil && change.milestone == nil
        }
        guard valid else { throw PlanningValidationError.invalidChange(change.id) }
        if let target = change.targetID { try validIdentifier(target) }
    }

    private func replace<T, ID: Equatable>(
        _ value: T, in items: inout [T], id: (T) -> ID
    ) {
        if let index = items.firstIndex(where: { id($0) == id(value) }) {
            items[index] = value
        } else {
            items.append(value)
        }
    }

    private func unique(_ identifiers: [String]) throws {
        var seen = Set<String>()
        for id in identifiers {
            try validIdentifier(id)
            guard seen.insert(id).inserted else {
                throw PlanningValidationError.duplicateIdentifier(id)
            }
        }
    }

    private func validIdentifier(_ id: String) throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.utf8.count <= 512 else {
            throw PlanningValidationError.invalidValue("Identifiers must contain 1–512 bytes.")
        }
    }

    private func nonemptyTitle(_ title: String) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.utf8.count <= 16_384 else {
            throw PlanningValidationError.invalidValue("Task and milestone titles must contain 1–16,384 bytes.")
        }
    }

    private func sameProjectReference(
        _ id: String, task: PlanningTask, tasks: [String: PlanningTask]
    ) throws {
        guard let referenced = tasks[id] else {
            throw PlanningValidationError.missingReference(id)
        }
        guard referenced.projectID == task.projectID else {
            throw PlanningValidationError.crossProjectReference(id)
        }
    }

    private func validateAcyclic(
        _ tasks: [String: PlanningTask], parentOnly: Bool
    ) throws {
        // Iterative traversal also handles deep imports without stack overflow.
        var completed = Set<String>()
        for start in tasks.keys.sorted() where !completed.contains(start) {
            var active = Set<String>()
            var stack: [(String, Bool)] = [(start, false)]
            while let (id, exiting) = stack.popLast() {
                if exiting {
                    active.remove(id)
                    completed.insert(id)
                    continue
                }
                if completed.contains(id) { continue }
                guard active.insert(id).inserted else {
                    throw parentOnly
                        ? PlanningValidationError.parentCycle(id)
                        : PlanningValidationError.dependencyCycle(id)
                }
                stack.append((id, true))
                let edges = parentOnly ? tasks[id]?.parentTaskID.map { [$0] } ?? []
                    : tasks[id]?.dependencyTaskIDs ?? []
                for edge in edges.reversed() { stack.append((edge, false)) }
            }
        }
    }
}
