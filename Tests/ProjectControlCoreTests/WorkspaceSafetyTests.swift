import Foundation
import Testing
@testable import ProjectControlCore

@Suite("What is off until the owner turns it on")
struct WorkspaceSafetyTests {
    private let alpha = ProjectID("alpha")
    private let beta = ProjectID("beta")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("work in both tools is off by default and in checkpoints that predate the switch")
    func engineAccessDefaultsOff() throws {
        #expect(!WorkspacePreferences().engineAccessEnabled)
        #expect(!PersonalWorkspaceState().preferences.engineAccessEnabled)

        let legacy = #"{"codexExecutable":"/usr/local/bin/codex","claudeExecutable":"","preferredProvider":"claude"}"#
        let decoded = try JSONDecoder().decode(WorkspacePreferences.self, from: Data(legacy.utf8))
        #expect(!decoded.engineAccessEnabled)
        #expect(decoded.codexExecutable == "/usr/local/bin/codex")
        #expect(decoded.preferredProvider == .claude)
        // Only Codex was found there, so new work is not offered to Claude Code.
        #expect(decoded.firstProvider == .codex)
        #expect(WorkspacePreferences(preferredProvider: .claude).firstProvider == .claude)
        #expect(WorkspacePreferences(codexExecutable: "/codex", claudeExecutable: "/claude", preferredProvider: .claude).firstProvider == .claude)

        var enabled = decoded
        enabled.engineAccessEnabled = true
        let roundTrip = try JSONDecoder().decode(
            WorkspacePreferences.self,
            from: JSONEncoder().encode(enabled)
        )
        #expect(roundTrip.engineAccessEnabled)
    }

    @Test("a project Manager conversation sends only that project's planning data and evidence")
    func managerContextIsScoped() throws {
        let state = PlanningState(
            revision: 7,
            plans: [ProjectPlan(id: alpha, goal: "Alpha goal"), ProjectPlan(id: beta, goal: "Beta goal")],
            tasks: [
                PlanningTask(id: "alpha-task", projectID: alpha, title: "Alpha task"),
                PlanningTask(id: "beta-task", projectID: beta, title: "Beta secret task"),
            ],
            milestones: [
                PlanningMilestone(id: "alpha-milestone", projectID: alpha, title: "Alpha milestone"),
                PlanningMilestone(id: "beta-milestone", projectID: beta, title: "Beta milestone"),
            ]
        )
        let projects = [project(alpha, "Alpha"), project(beta, "Beta Private")]

        let scoped = ManagerProposalService.scoped(state: state, projects: projects, to: alpha)
        #expect(scoped.state.revision == 7)
        #expect(scoped.state.plans.map(\.id) == [alpha])
        #expect(scoped.state.tasks.map(\.id) == ["alpha-task"])
        #expect(scoped.state.milestones.map(\.id) == ["alpha-milestone"])
        #expect(scoped.projects.map(\.id) == [alpha])

        let prompt = try ManagerProposalService().prompt(
            question: "What next?", state: scoped.state, projects: scoped.projects
        )
        #expect(prompt.contains("Alpha task"))
        for leaked in ["Beta secret task", "Beta milestone", "Beta goal", "Beta Private", "beta-evidence"] {
            #expect(!prompt.contains(leaked))
        }
        let preview = try ManagerProposalService().contextJSON(
            question: "What next?", state: scoped.state, projects: scoped.projects
        )
        #expect(prompt.contains(preview))

        let portfolio = ManagerProposalService.scoped(state: state, projects: projects, to: nil)
        #expect(portfolio.state == state)
        #expect(portfolio.projects.map(\.id) == [alpha, beta])
    }

    private func project(_ id: ProjectID, _ name: String) -> ProjectSnapshot {
        let evidence = EvidenceItem(
            id: EvidenceID("\(id.rawValue)-evidence"), projectID: id, sourceID: SourceID("local-git"),
            kind: .gitState, trust: .localObservation, summary: "\(name) evidence",
            revision: "abc", dirtyFingerprint: "clean", observedAt: now
        )
        return ProjectSnapshot(
            id: id, displayName: name, asOf: now, activity: .active,
            reportedDeliveryStage: .prototype, deliveryStage: .prototype, gateStatus: .unknown,
            ownerGateOpen: false, blocker: .none, sessions: [],
            evidence: [ProjectedEvidence(item: evidence, freshness: .current)],
            sourceStatuses: [], coverage: .complete, isStale: false, nextAction: nil, attentionItems: []
        )
    }
}
