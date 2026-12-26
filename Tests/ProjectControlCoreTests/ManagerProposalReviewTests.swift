import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Manager proposal review")
struct ManagerProposalReviewTests {
    private let project = ProjectID("project")
    private func title(_ id: ProjectID) -> String { id == project ? "Mac app" : "Other" }

    private var state: PlanningState {
        PlanningState(
            plans: [ProjectPlan(id: project, goal: "Ship")],
            tasks: [
                PlanningTask(id: "t1", projectID: project, title: "Write tests", status: .todo, priority: .normal),
                PlanningTask(id: "t2", projectID: project, title: "Fix bug"),
            ],
            milestones: [PlanningMilestone(id: "m1", projectID: project, title: "Beta")]
        )
    }

    @Test("an update lists only the fields that change, with readable references")
    func updateShowsFieldDiff() {
        var task = state.tasks[0]
        task.status = .inProgress
        task.priority = .high
        task.dependencyTaskIDs = ["t2"]
        task.milestoneID = "m1"
        let review = ManagerProposalReview.review(
            PlanningChange(kind: .upsertTask, task: task), in: state, projectTitle: title
        )
        #expect(review.action == .update)
        #expect(review.subject == "Task “Write tests”")
        #expect(review.fields.map(\.field) == ["Status", "Priority", "Depends on", "Milestone"])
        #expect(review.fields.first { $0.field == "Depends on" }?.after == "“Fix bug”")
        #expect(review.fields.first { $0.field == "Milestone" }?.before == nil)
        #expect(review.fields.first { $0.field == "Milestone" }?.after == "“Beta”")
        #expect(review.fields.first { $0.field == "Priority" }?.before == "normal")
    }

    @Test("a new task lists every field it sets")
    func addListsSetFields() {
        let task = PlanningTask(id: "new", projectID: project, title: "Release notes",
            dueAt: Date(timeIntervalSince1970: 1_800_000_000), estimateHours: 2)
        let review = ManagerProposalReview.review(
            PlanningChange(kind: .upsertTask, task: task), in: state, projectTitle: title
        )
        #expect(review.action == .add)
        #expect(review.fields.contains { $0.field == "Project" && $0.after == "Mac app" })
        #expect(review.fields.contains { $0.field == "Due" && $0.after == "2027-01-15" })
        #expect(review.fields.contains { $0.field == "Estimate" && $0.after == "2 h" })
        #expect(review.fields.allSatisfy { $0.before == nil })
    }

    @Test("deletions name the item instead of showing its raw ID")
    func deletionsAreReadable() {
        let task = ManagerProposalReview.review(
            PlanningChange(kind: .deleteTask, targetID: "t2"), in: state, projectTitle: title
        )
        #expect(task.action == .delete)
        #expect(task.subject == "Task “Fix bug”")
        let milestone = ManagerProposalReview.review(
            PlanningChange(kind: .deleteMilestone, targetID: "m1"), in: state, projectTitle: title
        )
        #expect(milestone.subject == "Milestone “Beta”")
        let missing = ManagerProposalReview.review(
            PlanningChange(kind: .deleteTask, targetID: "gone"), in: state, projectTitle: title
        )
        #expect(missing.subject == "Task an unknown task")
        #expect(!missing.subject.contains("gone"))
    }

    @Test("a proposal's conversation link survives encoding and older proposals decode without one")
    func conversationLinkIsOptional() throws {
        let linked = ManagerProposal(baseRevision: 1, summary: "s", changes: [], conversationID: "conversation-1")
        let decoded = try JSONDecoder().decode(ManagerProposal.self, from: JSONEncoder().encode(linked))
        #expect(decoded.conversationID == "conversation-1")
        let legacy = #"{"schemaVersion":1,"id":"p","baseRevision":1,"summary":"s","changes":[],"referenceIDs":[]}"#
        #expect(try JSONDecoder().decode(ManagerProposal.self, from: Data(legacy.utf8)).conversationID == nil)
    }
}
