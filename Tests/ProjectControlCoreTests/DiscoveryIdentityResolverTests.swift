import Testing
@testable import ProjectControlCore

@Suite("Repository identity resolution")
struct DiscoveryIdentityResolverTests {
    private let input = RepositoryIdentityInput(
        workspacePath: "/workspace/current",
        gitCommonDirectory: "/git/current",
        repositoryFingerprint: "fingerprint"
    )

    @Test("User-confirmed mapping wins over lower-priority evidence")
    func confirmedMappingWins() {
        let projects = [
            KnownProjectIdentity(
                projectID: "confirmed",
                userConfirmedWorkspacePaths: ["/workspace/current"]
            ),
            KnownProjectIdentity(
                projectID: "path",
                workspacePaths: ["/workspace/current"],
                gitCommonDirectories: ["/git/current"]
            ),
        ]

        #expect(IdentityResolver().resolve(input, among: projects) == .matched(
            projectID: "confirmed",
            basis: .userConfirmedMapping
        ))
    }

    @Test("Exact workspace path wins over common directory")
    func workspaceWins() {
        let projects = [
            KnownProjectIdentity(
                projectID: "workspace",
                workspacePaths: ["/workspace/current"]
            ),
            KnownProjectIdentity(
                projectID: "common",
                gitCommonDirectories: ["/git/current"]
            ),
        ]

        #expect(IdentityResolver().resolve(input, among: projects) == .matched(
            projectID: "workspace",
            basis: .exactWorkspacePath
        ))
    }

    @Test("Alias requires both exact path and fingerprint")
    func aliasAndFingerprint() {
        let projects = [
            KnownProjectIdentity(
                projectID: "matching",
                aliases: [
                    ProjectIdentityAlias(
                        workspacePath: "/workspace/current",
                        repositoryFingerprint: "fingerprint"
                    ),
                ]
            ),
            KnownProjectIdentity(
                projectID: "wrong-fingerprint",
                aliases: [
                    ProjectIdentityAlias(
                        workspacePath: "/workspace/current",
                        repositoryFingerprint: "different"
                    ),
                ]
            ),
        ]

        #expect(IdentityResolver().resolve(input, among: projects) == .matched(
            projectID: "matching",
            basis: .priorAliasAndFingerprint
        ))
    }

    @Test("Ambiguous exact evidence is a conflict")
    func conflictingEvidence() {
        let projects = [
            KnownProjectIdentity(
                projectID: "a",
                gitCommonDirectories: ["/git/current"]
            ),
            KnownProjectIdentity(
                projectID: "b",
                gitCommonDirectories: ["/git/current"]
            ),
        ]

        #expect(IdentityResolver().resolve(input, among: projects) == .conflict(
            projectIDs: ["a", "b"],
            basis: .exactGitCommonDirectory
        ))
    }

    @Test("Fingerprint-only evidence remains a candidate")
    func fingerprintCandidate() {
        let projects = [
            KnownProjectIdentity(
                projectID: "candidate",
                repositoryFingerprints: ["fingerprint"]
            ),
        ]

        #expect(IdentityResolver().resolve(input, among: projects) == .candidate([
            IdentityCandidate(
                projectID: "candidate",
                basis: .repositoryFingerprintOnly
            ),
        ]))
    }

    @Test("Matching folder names alone never produce a match")
    func folderNameIsIgnored() {
        let sameFolderElsewhere = KnownProjectIdentity(
            projectID: "same-folder-name",
            workspacePaths: ["/different/parent/current"]
        )

        #expect(
            IdentityResolver().resolve(input, among: [sameFolderElsewhere])
                == .candidate([])
        )
    }
}
