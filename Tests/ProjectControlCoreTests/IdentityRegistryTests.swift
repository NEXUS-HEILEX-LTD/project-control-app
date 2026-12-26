import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Durable identity registry")
struct IdentityRegistryTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    @Test("same path and linked common directory preserve project identity")
    func strongEvidenceMatches() {
        var registry = IdentityRegistry()
        let first = registry.reconcile(
            input(path: "/approved/main", common: "/git/common", fingerprint: "fp-a"),
            suggestedProjectID: ProjectID("project-a"),
            suggestedWorkspaceID: WorkspaceID("workspace-a"),
            issueID: IdentityIssueID("issue-a"),
            observedAt: now
        )
        #expect(first.status == .created)

        let samePath = registry.reconcile(
            input(path: "/approved/main", common: "/git/common", fingerprint: "fp-b"),
            suggestedProjectID: ProjectID("must-not-win"),
            suggestedWorkspaceID: WorkspaceID("must-not-win"),
            issueID: IdentityIssueID("issue-b"),
            observedAt: now.addingTimeInterval(1)
        )
        #expect(samePath.projectID == first.projectID)
        #expect(samePath.workspaceID == first.workspaceID)
        #expect(samePath.matchBasis == .exactWorkspacePath)

        let linked = registry.reconcile(
            input(path: "/approved/linked", common: "/git/common", fingerprint: "fp-a"),
            suggestedProjectID: ProjectID("project-linked"),
            suggestedWorkspaceID: WorkspaceID("workspace-linked"),
            issueID: IdentityIssueID("issue-linked"),
            observedAt: now.addingTimeInterval(2)
        )
        #expect(linked.projectID == first.projectID)
        #expect(linked.matchBasis == .exactGitCommonDirectory)
        #expect(registry.projects.count == 1)
        #expect(registry.workspaces.count == 2)
    }

    @Test("fingerprint-only move remains a reversible proposal")
    func fingerprintProposalCanBeConfirmedAndRevoked() throws {
        var registry = IdentityRegistry()
        _ = registry.reconcile(
            input(path: "/approved/original", common: "/git/original", fingerprint: "fp"),
            suggestedProjectID: ProjectID("original"),
            suggestedWorkspaceID: WorkspaceID("workspace-original"),
            issueID: IdentityIssueID("unused"),
            observedAt: now
        )

        let moved = registry.reconcile(
            input(path: "/approved/moved", common: "/git/moved", fingerprint: "fp"),
            suggestedProjectID: ProjectID("provisional"),
            suggestedWorkspaceID: WorkspaceID("workspace-moved"),
            issueID: IdentityIssueID("move-proposal"),
            observedAt: now.addingTimeInterval(1)
        )
        #expect(moved.status == .needsConfirmation)
        #expect(moved.projectID == ProjectID("provisional"))
        #expect(registry.issues.first?.candidateProjectIDs == [ProjectID("original")])

        let aliasResult = registry.confirm(
            issueID: IdentityIssueID("move-proposal"),
            targetProjectID: ProjectID("original"),
            aliasID: IdentityAliasID("alias-move"),
            at: now.addingTimeInterval(2)
        )
        let alias = try #require(aliasResult)
        #expect(alias.isActive)
        #expect(
            registry.canonicalProjectID(ProjectID("provisional"))
                == ProjectID("original")
        )
        #expect(
            registry.workspaces.first { $0.id == WorkspaceID("workspace-moved") }?
                .projectID == ProjectID("original")
        )

        let revokedResult = registry.revokeAlias(
            IdentityAliasID("alias-move"),
            at: now.addingTimeInterval(3)
        )
        let revoked = try #require(revokedResult)
        #expect(!revoked.isActive)
        #expect(
            registry.canonicalProjectID(ProjectID("provisional"))
                == ProjectID("provisional")
        )
        #expect(
            registry.workspaces.first { $0.id == WorkspaceID("workspace-moved") }?
                .projectID == ProjectID("provisional")
        )
    }

    private func input(
        path: String,
        common: String,
        fingerprint: String
    ) -> RepositoryIdentityInput {
        RepositoryIdentityInput(
            workspacePath: path,
            gitCommonDirectory: common,
            repositoryFingerprint: fingerprint
        )
    }
}
