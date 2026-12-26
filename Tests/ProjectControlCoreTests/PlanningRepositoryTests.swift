import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Structured project planning")
struct PlanningRepositoryTests {
    private let project = ProjectID("project-planning")
    private let otherProject = ProjectID("other-project")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let repository = ProjectPlanRepository()

    @Test("a project, milestone, task, and subtask can be committed atomically")
    func structuredPlanningTransaction() throws {
        let milestone = PlanningMilestone(id: "launch", projectID: project, title: "Launch", dueAt: now)
        let parent = PlanningTask(
            id: "parent", projectID: project, title: "Prepare launch",
            status: .inProgress, priority: .high, dueAt: now,
            estimateHours: 8, acceptanceCriteria: ["Release tests pass"],
            milestoneID: milestone.id
        )
        let child = PlanningTask(
            id: "child", projectID: project, title: "Run release tests",
            parentTaskID: parent.id, dependencyTaskIDs: [parent.id], milestoneID: milestone.id
        )
        let state = try repository.applying([
            .upsertPlan(ProjectPlan(id: project, goal: "Ship the Mac app")),
            .upsertMilestone(milestone), .upsertTask(parent), .upsertTask(child),
        ], to: PlanningState(), now: now)
        #expect(state.revision == 1)
        #expect(state.tasks.count == 2)
        #expect(state.tasks.first?.createdAt == now)
        #expect(state.tasks.first?.estimateHours == 8)
        #expect(state.auditHistory.count == 1)
        #expect(state.auditHistory.first?.changes.count == 4)
        #expect(state.blockingReasons(for: child) == ["Waiting for Prepare launch"])

        var finished = state.tasks[0]
        finished.status = .done
        let updated = try repository.applying([.upsertTask(finished)], to: state, now: now.addingTimeInterval(1))
        #expect(updated.blockingReasons(for: child).isEmpty)
        #expect(updated.tasks[0].createdAt == now)
        #expect(updated.tasks[0].updatedAt == now.addingTimeInterval(1))
        #expect(updated.auditHistory[0] == state.auditHistory[0])
    }

    @Test("references prevent destructive deletes unless removed in the same transaction")
    func referenceDeletionIsAtomic() throws {
        let first = PlanningTask(id: "first", projectID: project, title: "First")
        var second = PlanningTask(id: "second", projectID: project, title: "Second", dependencyTaskIDs: [first.id])
        let state = base(tasks: [first, second])
        #expect(throws: PlanningValidationError.missingReference(first.id)) {
            _ = try repository.applying([.deleteTask(first.id)], to: state)
        }
        #expect(state.tasks.count == 2)
        #expect(state.revision == 0)
        second.dependencyTaskIDs = []
        let updated = try repository.applying([.deleteTask(first.id), .upsertTask(second)], to: state, now: now)
        #expect(updated.tasks.map(\.id) == [second.id])
        #expect(updated.revision == 1)
    }

    @Test("indirect dependency cycles and subtask ancestry cycles are rejected")
    func rejectsCycles() throws {
        let a = PlanningTask(id: "a", projectID: project, title: "A", dependencyTaskIDs: ["b"])
        let b = PlanningTask(id: "b", projectID: project, title: "B", dependencyTaskIDs: ["c"])
        let c = PlanningTask(id: "c", projectID: project, title: "C", dependencyTaskIDs: ["a"])
        #expect(throws: PlanningValidationError.dependencyCycle("a")) {
            try repository.validate(base(tasks: [a, b, c]))
        }
        var parent = a
        var child = b
        parent.dependencyTaskIDs = []
        child.dependencyTaskIDs = []
        parent.parentTaskID = child.id
        child.parentTaskID = parent.id
        #expect(throws: PlanningValidationError.parentCycle("a")) {
            try repository.validate(base(tasks: [parent, child]))
        }
    }

    @Test("cross-project parents, dependencies, and unknown projects fail closed")
    func projectBounds() throws {
        let other = PlanningTask(id: "other", projectID: otherProject, title: "Other")
        let task = PlanningTask(id: "task", projectID: project, title: "Task", dependencyTaskIDs: [other.id])
        let state = PlanningState(
            plans: [ProjectPlan(id: project), ProjectPlan(id: otherProject)], tasks: [other, task]
        )
        #expect(throws: PlanningValidationError.crossProjectReference(other.id)) {
            try repository.validate(state)
        }
        #expect(throws: PlanningValidationError.unknownProject(otherProject)) {
            try repository.validate(state, allowedProjectIDs: [project])
        }
        #expect(throws: PlanningValidationError.missingReference("missing")) {
            try repository.validate(base(tasks: [PlanningTask(
                id: "orphan", projectID: project, title: "Orphan", parentTaskID: "missing"
            )]))
        }
    }

    @Test("selected proposal changes preserve execution bindings and record their approval")
    func selectedProposalChanges() throws {
        var task = PlanningTask(
            id: "task", projectID: project, title: "Existing", linkedSessionIDs: ["session"],
            linkedRunIDs: ["run"], createdAt: now
        )
        let original = base(tasks: [task])
        task.title = "Reviewed new title"
        task.linkedSessionIDs = ["invented-session"]
        task.linkedRunIDs = []
        let selected = PlanningChange(id: "selected", kind: .upsertTask, task: task)
        let unselected = PlanningChange(
            id: "unselected", kind: .upsertTask,
            task: PlanningTask(id: "new", projectID: project, title: "Not selected")
        )
        let proposal = ManagerProposal(id: "proposal", baseRevision: 0, summary: "Improve plan", changes: [selected, unselected])
        let result = try repository.applying(
            proposal: proposal, selectedChangeIDs: [selected.id], to: original, now: now
        )
        #expect(result.tasks.count == 1)
        #expect(result.tasks[0].title == "Reviewed new title")
        #expect(result.tasks[0].linkedSessionIDs == ["session"])
        #expect(result.tasks[0].linkedRunIDs == ["run"])
        #expect(result.auditHistory.last?.actor == .managerProposal)
        #expect(result.auditHistory.last?.proposalID == "proposal")
        #expect(original.tasks[0].title == "Existing")
    }

    @Test("a selected subset cannot leave a missing dependency or overwrite a newer plan")
    func subsetAndRevisionChecks() throws {
        let prerequisite = PlanningChange(
            id: "prerequisite", kind: .upsertTask,
            task: PlanningTask(id: "prerequisite-task", projectID: project, title: "Prepare")
        )
        let dependent = PlanningChange(
            id: "dependent", kind: .upsertTask,
            task: PlanningTask(id: "dependent-task", projectID: project, title: "Ship", dependencyTaskIDs: ["prerequisite-task"])
        )
        let proposal = ManagerProposal(baseRevision: 0, summary: "Launch", changes: [prerequisite, dependent])
        #expect(throws: PlanningValidationError.missingReference("prerequisite-task")) {
            _ = try repository.applying(proposal: proposal, selectedChangeIDs: [dependent.id], to: base())
        }
        let current = try repository.applying([.upsertTask(PlanningTask(projectID: project, title: "Unrelated edit"))], to: base())
        #expect(throws: PlanningValidationError.staleRevision(expected: 0, actual: 1)) {
            _ = try repository.applying(proposal: proposal, selectedChangeIDs: [prerequisite.id, dependent.id], to: current)
        }
        #expect(throws: PlanningValidationError.unknownSelection("unknown")) {
            _ = try repository.applying(proposal: proposal, selectedChangeIDs: ["unknown"], to: base())
        }
    }

    @Test("ambiguous change payloads, duplicate IDs, and invalid estimates are rejected")
    func validatesMalformedInput() throws {
        let task = PlanningTask(id: "task", projectID: project, title: "Task")
        let malformed = PlanningChange(id: "ambiguous", kind: .deleteTask, task: task, targetID: task.id)
        #expect(throws: PlanningValidationError.invalidChange(malformed.id)) {
            _ = try repository.applying([malformed], to: base(tasks: [task]))
        }
        #expect(throws: PlanningValidationError.duplicateIdentifier(task.id)) {
            try repository.validate(base(tasks: [task, task]))
        }
        var invalid = task
        invalid.estimateHours = -2
        #expect(throws: (any Error).self) {
            _ = try repository.applying([.upsertTask(invalid)], to: base())
        }
        invalid.estimateHours = .infinity
        #expect(throws: (any Error).self) { try repository.validate(base(tasks: [invalid])) }
    }

    private func base(tasks: [PlanningTask] = []) -> PlanningState {
        PlanningState(plans: [ProjectPlan(id: project, goal: "Ship")], tasks: tasks)
    }
}

@Suite("Read-only AI manager proposals")
struct PlanningManagerProposalTests {
    private let project = ProjectID("project-planning")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let repository = ProjectPlanRepository()

    @Test("concise JSON proposals decode safely without executing or applying changes")
    func decodeConciseProposal() throws {
        let state = PlanningState(plans: [ProjectPlan(id: project)])
        let json = #"""
        {"schemaVersion":1,"id":"proposal","baseRevision":0,"summary":"Prepare a release","referenceIDs":["project:project-planning"],"changes":[{"id":"add-task","kind":"upsertTask","rationale":"Start with validation","referenceIDs":[],"task":{"id":"tests","projectID":"project-planning","title":"Validate release","dueAt":"2026-10-09T12:00:00Z","estimateHours":2}}]}
        """#
        let proposal = try ManagerProposalService().decode(
            data: Data(json.utf8), state: state, allowedProjectIDs: [project]
        )
        #expect(proposal.changes[0].task?.status == .todo)
        #expect(proposal.changes[0].task?.priority == .normal)
        #expect(proposal.changes[0].task?.dueAt != nil)
        #expect(state.tasks.isEmpty)
        #expect(state.revision == 0)
        let schema = try JSONSerialization.jsonObject(with: Data(ManagerProposalService.outputSchemaJSON.utf8)) as? [String: Any]
        #expect(schema?["$defs"] != nil)
    }

    @Test("concise manager updates keep existing fields the proposal omits")
    func conciseUpdatePreservesExistingFields() throws {
        let milestone = PlanningMilestone(
            id: "launch", projectID: project, title: "Launch",
            details: "Ship it", dueAt: now, completed: true
        )
        let dependency = PlanningTask(id: "dep", projectID: project, title: "Dependency", status: .done)
        let task = PlanningTask(
            id: "task", projectID: project, title: "Validate", details: "Run the suite",
            status: .done, priority: .normal, dueAt: now, estimateHours: 3,
            acceptanceCriteria: ["All green"], dependencyTaskIDs: ["dep"],
            milestoneID: "launch", blockers: ["Waiting on CI"]
        )
        let state = PlanningState(
            plans: [ProjectPlan(id: project, goal: "Ship", startAt: now, dueAt: now.addingTimeInterval(86_400))],
            tasks: [dependency, task], milestones: [milestone]
        )
        let json = #"""
        {"schemaVersion":1,"id":"proposal","baseRevision":0,"summary":"Raise priority","referenceIDs":["project:project-planning"],"changes":[
        {"id":"c1","kind":"upsertTask","rationale":"Urgent","referenceIDs":[],"task":{"id":"task","projectID":"project-planning","title":"Validate release","priority":"high","estimateHours":null}},
        {"id":"c2","kind":"upsertMilestone","rationale":"Rename","referenceIDs":[],"milestone":{"id":"launch","projectID":"project-planning","title":"Launch v1"}},
        {"id":"c3","kind":"upsertPlan","rationale":"Escalate","referenceIDs":[],"plan":{"id":"project-planning","goal":"Ship v1","priority":"high"}}]}
        """#
        let proposal = try ManagerProposalService().decode(
            data: Data(json.utf8), state: state, allowedProjectIDs: [project]
        )
        let applied = try repository.applying(
            proposal: proposal, selectedChangeIDs: ["c1", "c2", "c3"],
            to: state, allowedProjectIDs: [project], now: now
        )
        let updated = try #require(applied.tasks.first { $0.id == "task" })
        #expect(updated.title == "Validate release")
        #expect(updated.priority == .high)
        #expect(updated.estimateHours == nil)
        #expect(updated.status == .done)
        #expect(updated.details == "Run the suite")
        #expect(updated.acceptanceCriteria == ["All green"])
        #expect(updated.dependencyTaskIDs == ["dep"])
        #expect(updated.milestoneID == "launch")
        #expect(updated.blockers == ["Waiting on CI"])
        #expect(updated.dueAt == now)
        let updatedMilestone = try #require(applied.milestones.first { $0.id == "launch" })
        #expect(updatedMilestone.title == "Launch v1")
        #expect(updatedMilestone.completed)
        #expect(updatedMilestone.details == "Ship it")
        let plan = try #require(applied.plans.first { $0.id == project })
        #expect(plan.goal == "Ship v1")
        #expect(plan.priority == .high)
        #expect(plan.startAt == now)
        #expect(plan.dueAt == now.addingTimeInterval(86_400))
    }

    @Test("canceled dependencies no longer block their dependents")
    func canceledDependencyDoesNotBlock() {
        let canceled = PlanningTask(id: "a", projectID: project, title: "Abandoned", status: .canceled)
        let open = PlanningTask(id: "b", projectID: project, title: "Prerequisite", status: .inProgress)
        let dependent = PlanningTask(id: "c", projectID: project, title: "Dependent", dependencyTaskIDs: ["a", "b"])
        let state = PlanningState(tasks: [canceled, open, dependent])
        #expect(state.blockingReasons(for: dependent) == ["Waiting for Prerequisite"])
    }

    @Test("fabricated citations and duplicate JSON keys are rejected")
    func rejectsUnsupportedGrounding() throws {
        let state = PlanningState(plans: [ProjectPlan(id: project)])
        let proposal = ManagerProposal(baseRevision: 0, summary: "Invented", changes: [], referenceIDs: ["evidence:not-available"])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        #expect(throws: PlanningValidationError.unknownGroundingReference("evidence:not-available")) {
            _ = try ManagerProposalService().decode(data: encoder.encode(proposal), state: state, allowedProjectIDs: [project])
        }
        let duplicate = #"{"schemaVersion":1,"schemaVersion":2,"id":"p","baseRevision":0,"summary":"","changes":[],"referenceIDs":[]}"#
        #expect(throws: PlanningValidationError.malformedProposal) {
            _ = try ManagerProposalService().decode(data: Data(duplicate.utf8), state: state, allowedProjectIDs: [project])
        }
    }

    @Test("prompt preserves exact plan revision, project IDs, and date context")
    func groundedPrompt() throws {
        let state = PlanningState(revision: 7, plans: [ProjectPlan(id: project, goal: "Ship")])
        let snapshot = ProjectSnapshot(
            id: project, displayName: "Project Control", asOf: Date(timeIntervalSince1970: 1_790_000_000),
            activity: .active, reportedDeliveryStage: .hardening, deliveryStage: .hardening,
            gateStatus: .noGo, ownerGateOpen: false, blocker: .security, sessions: [], evidence: [],
            sourceStatuses: [], coverage: .partial, isStale: true, nextAction: nil, attentionItems: []
        )
        let prompt = try ManagerProposalService().prompt(
            question: "Which project should I do next?", state: state,
            projects: [snapshot], tokenSummary: "Partial local usage: 1200 tokens"
        )
        #expect(prompt.contains("baseRevision exactly 7"))
        #expect(prompt.contains("project:project-planning"))
        #expect(prompt.contains("security"))
        #expect(prompt.contains("usage:portfolio"))
        #expect(prompt.contains("read-only tools"))
    }
}
