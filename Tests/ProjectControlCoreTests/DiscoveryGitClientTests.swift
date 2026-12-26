import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Read-only Git client")
struct DiscoveryGitClientTests {
    @Test("Collects repository and linked-worktree metadata")
    func metadata() async throws {
        try await withTemporaryDirectory { root in
            let main = root.appendingPathComponent("main")
            let linked = root.appendingPathComponent("linked")
            try await GitTestSupport.createRepository(at: main)
            try await GitTestSupport.run(
                ["remote", "add", "origin", "https://example.invalid/team/repository.git"],
                in: main
            )
            try await GitTestSupport.run(
                ["worktree", "add", "-b", "feature", linked.path],
                in: main
            )
            try Data("untracked\n".utf8).write(
                to: linked.appendingPathComponent("untracked.txt")
            )

            let metadata = try await GitClient().inspect(
                repositoryAt: linked,
                approvedRoots: [root]
            )

            #expect(metadata.topLevel == linked.standardizedFileURL.path)
            #expect(metadata.gitCommonDirectory == main
                .appendingPathComponent(".git")
                .standardizedFileURL.path)
            #expect(metadata.gitDirectory != metadata.gitCommonDirectory)
            #expect(metadata.isLinkedWorktree)
            #expect(metadata.head?.count == 40)
            #expect(metadata.branch == "feature")
            #expect(metadata.isDirty)
            #expect(metadata.dirtyFingerprint.count == 64)
            #expect(!metadata.statusWasTruncated)
            #expect(metadata.originURL == "https://example.invalid/team/repository.git")
            #expect(metadata.identityFingerprint.count == 64)
            #expect(metadata.worktrees.count == 2)
            #expect(metadata.worktrees.contains { $0.path == linked.path && $0.branch == "feature" })
        }
    }

    @Test("Clean and dirty states have different deterministic fingerprints")
    func dirtyFingerprint() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)
            let client = GitClient()

            let clean = try await client.inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )
            try Data("change\n".utf8).write(
                to: repository.appendingPathComponent("change.txt")
            )
            let firstDirty = try await client.inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )
            let secondDirty = try await client.inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )

            #expect(!clean.isDirty)
            #expect(firstDirty.isDirty)
            #expect(clean.dirtyFingerprint != firstDirty.dirtyFingerprint)
            #expect(firstDirty.dirtyFingerprint == secondDirty.dirtyFingerprint)
        }
    }

    @Test("Editing an already-modified or untracked file changes the fingerprint; restoring it restores the fingerprint")
    func dirtyFingerprintCoversContent() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)
            let client = GitClient()
            let readme = repository.appendingPathComponent("README.md")
            let untracked = repository.appendingPathComponent("new/notes.txt")
            try FileManager.default.createDirectory(
                at: untracked.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            try Data("tests pass against this\n".utf8).write(to: readme)
            try Data("draft\n".utf8).write(to: untracked)
            let first = try await client.inspect(repositoryAt: repository, approvedRoots: [root])

            // Same set of changed paths, different tracked content.
            try Data("entirely different code\n".utf8).write(to: readme)
            let trackedEdit = try await client.inspect(repositoryAt: repository, approvedRoots: [root])

            // Same paths again, different untracked content.
            try Data("tests pass against this\n".utf8).write(to: readme)
            try Data("rewritten\n".utf8).write(to: untracked)
            let untrackedEdit = try await client.inspect(repositoryAt: repository, approvedRoots: [root])

            // Back to the first content: the fingerprint is content-defined.
            try Data("draft\n".utf8).write(to: untracked)
            let restored = try await client.inspect(repositoryAt: repository, approvedRoots: [root])

            #expect(first.isDirty)
            #expect(first.dirtyFingerprint != trackedEdit.dirtyFingerprint)
            #expect(first.dirtyFingerprint != untrackedEdit.dirtyFingerprint)
            #expect(trackedEdit.dirtyFingerprint != untrackedEdit.dirtyFingerprint)
            #expect(first.dirtyFingerprint == restored.dirtyFingerprint)
        }
    }

    @Test("A staged edit with an identical status line still changes the fingerprint")
    func dirtyFingerprintCoversStagedContent() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)
            let readme = repository.appendingPathComponent("README.md")

            try Data("staged one\n".utf8).write(to: readme)
            try await GitTestSupport.run(["add", "README.md"], in: repository)
            let first = try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root])

            try Data("staged two\n".utf8).write(to: readme)
            try await GitTestSupport.run(["add", "README.md"], in: repository)
            let second = try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root])

            #expect(first.isDirty && second.isDirty)
            #expect(first.dirtyFingerprint != second.dirtyFingerprint)
        }
    }

    @Test("The fingerprint never reads through a symbolic link, and Finder metadata counts by presence only")
    func dirtyFingerprintReadBoundary() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("approved/repository")
            let outside = root.appendingPathComponent("outside.txt")
            try await GitTestSupport.createRepository(at: repository)
            try Data("secret one\n".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: repository.appendingPathComponent("link-out"),
                withDestinationURL: outside
            )
            try Data("finder one".utf8).write(to: repository.appendingPathComponent(".DS_Store"))
            let approved = [root.appendingPathComponent("approved")]
            let first = try await GitClient().inspect(repositoryAt: repository, approvedRoots: approved)

            // Content outside the approved root, reachable only through the
            // link, and Finder's metadata both change: neither may count.
            try Data("secret two, a different length\n".utf8).write(to: outside)
            try Data("finder two, rewritten".utf8).write(to: repository.appendingPathComponent(".DS_Store"))
            let second = try await GitClient().inspect(repositoryAt: repository, approvedRoots: approved)

            #expect(first.isDirty)
            #expect(first.dirtyFingerprint == second.dirtyFingerprint)
        }
    }

    @Test("Porcelain v2 records yield the worktree paths whose content can differ")
    func worktreePathParsing() {
        let records: [String] = [
            "1 M. N... 100644 100644 100644 aaaa bbbb staged only.txt",
            "1 .M N... 100644 100644 100644 aaaa aaaa src/edited file.c",
            "2 R. N... 100644 100644 100644 aaaa aaaa R100 renamed.txt",
            "original.txt",
            "2 RM N... 100644 100644 100644 aaaa aaaa R090 moved.txt",
            "was.txt",
            "u UU N... 100644 100644 100644 100644 aaaa bbbb cccc conflict.txt",
            "? untracked/one.txt",
            "! ignored.log",
        ]
        let stream = Data(records.map { $0 + "\u{0}" }.joined().utf8)
        let parsed = DirtyStateFingerprint.worktreePaths(in: stream)
        #expect(parsed.isComplete)
        #expect(parsed.paths.map { String(decoding: $0, as: UTF8.self) } == [
            "src/edited file.c", "moved.txt", "conflict.txt", "untracked/one.txt",
        ])

        let cut = DirtyStateFingerprint.worktreePaths(in: stream.prefix(stream.count - 5))
        #expect(!cut.isComplete)
    }

    @Test("Caps oversized Git status output and fingerprints it deterministically")
    func outputBudget() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)
            for index in 0..<80 {
                let filename = String(
                    format: "untracked-%03d-%@.txt",
                    index,
                    String(repeating: "x", count: 32)
                )
                try Data("fixture\n".utf8).write(
                    to: repository.appendingPathComponent(filename)
                )
            }

            let constrained = try await GitClient(outputLimitBytes: 1_024).inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )
            let repeated = try await GitClient(outputLimitBytes: 1_024).inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )
            let unconstrained = try await GitClient(outputLimitBytes: 64 * 1_024).inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )

            #expect(constrained.isDirty)
            #expect(constrained.statusWasTruncated)
            #expect(unconstrained.isDirty)
            #expect(!unconstrained.statusWasTruncated)
            // A truncated listing names only some files, so it cannot hash the
            // content of the rest: its fingerprint is stable but marked apart
            // from the complete one rather than claiming to be the same state.
            #expect(constrained.dirtyFingerprint == repeated.dirtyFingerprint)
            #expect(constrained.dirtyFingerprint != unconstrained.dirtyFingerprint)
        }
    }

    @Test("Terminates Git metadata commands that exceed their deadline")
    func commandTimeout() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)

            do {
                _ = try await GitClient(timeout: .zero).inspect(
                    repositoryAt: repository,
                    approvedRoots: [root]
                )
                Issue.record("Expected a Git metadata command to time out")
            } catch let GitClientError.timedOut(arguments) {
                #expect(!arguments.isEmpty)
            } catch {
                Issue.record("Expected a timeout, received \(error)")
            }
        }
    }

    @Test("Never executes repository-defined Git filters")
    func repositoryFiltersAreNotExecuted() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            let marker = root.appendingPathComponent("filter-executed")
            let filter = root.appendingPathComponent("filter.sh")
            try await GitTestSupport.createRepository(at: repository)

            try Data("baseline\n".utf8).write(
                to: repository.appendingPathComponent("tracked.txt")
            )
            try Data("*.txt filter=reviewprobe\n".utf8).write(
                to: repository.appendingPathComponent(".gitattributes")
            )
            try await GitTestSupport.run(
                ["add", ".gitattributes", "tracked.txt"],
                in: repository
            )
            try await GitTestSupport.run(
                [
                    "-c", "user.name=Project Control Tests",
                    "-c", "user.email=project-control-tests@example.invalid",
                    "commit", "-m", "filter fixture",
                ],
                in: repository
            )

            let script = """
            #!/bin/sh
            /usr/bin/touch "\(marker.path)"
            /bin/cat
            """
            try Data(script.utf8).write(to: filter)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: filter.path
            )
            try await GitTestSupport.run(
                ["config", "--local", "filter.reviewprobe.clean", filter.path],
                in: repository
            )
            try Data("changed\n".utf8).write(
                to: repository.appendingPathComponent("tracked.txt"),
                options: .atomic
            )

            let metadata = try await GitClient().inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )

            #expect(metadata.isDirty)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    @Test("Reads the branch's commits, changed files, and distance from its upstream")
    func activity() async throws {
        try await withTemporaryDirectory { root in
            let remote = root.appendingPathComponent("remote.git")
            let repository = root.appendingPathComponent("repository")
            let identity = ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"]
            try await GitTestSupport.run(["init", "--bare", "-b", "main"], in: remote)
            try await GitTestSupport.createRepository(at: repository)
            let unborn = root.appendingPathComponent("unborn")
            try await GitTestSupport.run(["init", "-b", "main"], in: unborn)

            var activity = try #require(try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root]).activity)
            #expect(activity.lastCommit?.subject == "fixture")
            #expect(activity.uncommittedFiles == 0)
            #expect(activity.upstream == nil && activity.ahead == nil)
            #expect(activity.tags.isEmpty)

            try await GitTestSupport.run(["remote", "add", "origin", remote.path], in: repository)
            try await GitTestSupport.run(["push", "-u", "origin", "main"], in: repository)
            try await GitTestSupport.run(identity + ["commit", "--allow-empty", "-m", "Second: a \u{202E}trick\n\nBody stays out"], in: repository)
            try await GitTestSupport.run(["mv", "README.md", "GUIDE.md"], in: repository)
            try Data("x".utf8).write(to: repository.appendingPathComponent("new file.txt"))
            try Data("y".utf8).write(to: repository.appendingPathComponent("other.txt"))
            activity = try #require(try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root]).activity)
            #expect(activity.recentCommits.map(\.subject) == ["Second: a \\u{202E}trick", "fixture"])
            #expect(activity.commits(since: Date().addingTimeInterval(-3_600)).count == 2)
            #expect(activity.commits(since: Date().addingTimeInterval(3_600)).isEmpty)
            // The rename is one change although Git lists two paths.
            #expect(activity.changedFiles == 1)
            #expect(activity.untrackedFiles == 2)
            #expect(activity.upstream == "origin/main" && activity.ahead == 1 && activity.behind == 0)

            // A version is a tag, with or without a message of its own.
            try await GitTestSupport.run(["tag", "v0.1.0"], in: repository)
            try await GitTestSupport.run(identity + ["tag", "-a", "v0.2.0", "-m", "Second"], in: repository)
            activity = try #require(try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root]).activity)
            #expect(Set(activity.tags.map(\.name)) == ["v0.1.0", "v0.2.0"])
            #expect(activity.tags.allSatisfy { abs($0.createdAt.timeIntervalSinceNow) < 3_600 })

            let empty = try #require(try await GitClient().inspect(repositoryAt: unborn, approvedRoots: [root]).activity)
            #expect(empty.recentCommits.isEmpty && empty.tags.isEmpty)
        }
    }

    @Test("A busy branch names its last 50 commits and counts all of the last 30 days")
    func busyBranch() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            try await GitTestSupport.createRepository(at: repository)
            // One import instead of 70 processes: 60 recent commits after 10 old ones.
            let now = Int(Date().timeIntervalSince1970)
            let stream: String = (0..<70).map { index -> String in
                let time = index < 10 ? now - 60 * 86_400 + index : now - (70 - index) * 3_600
                let text = "commit \(index)"
                return "commit refs/heads/busy\ncommitter Tests <tests@example.invalid> \(time) +0000\ndata \(text.utf8.count)\n\(text)\n"
            }.joined()
            let file = root.appendingPathComponent("import.txt")
            try Data(stream.utf8).write(to: file)
            let importer = Process()
            importer.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            importer.arguments = ["-C", repository.path, "fast-import", "--quiet"]
            importer.standardInput = try FileHandle(forReadingFrom: file)
            try importer.run(); importer.waitUntilExit()
            #expect(importer.terminationStatus == 0)
            try await GitTestSupport.run(["checkout", "--quiet", "busy"], in: repository)

            let activity = try #require(try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root]).activity)
            #expect(activity.recentCommits.count == 50 && activity.recentCommits.first?.subject == "commit 69")
            #expect(activity.commitTimes.count == 60)
            // On a quiet branch the named commits already say everything.
            try await GitTestSupport.run(["checkout", "--quiet", "main"], in: repository)
            let quiet = try #require(try await GitClient().inspect(repositoryAt: repository, approvedRoots: [root]).activity)
            #expect(quiet.commitTimes == quiet.recentCommits.map(\.committedAt) && quiet.commitTimes.count == 1)
        }
    }

    @Test("Parses upstream distance, commit lines, and versions")
    func activityParsing() {
        let tags = GitClient.tags(fromRefs: "1800000000\0v1.0\n\0no-date\n1700000000\0v0.9\u{202E}\n5\0\nbroken")
        #expect(tags.map(\.name) == ["v1.0", "v0.9\\u{202E}"] && tags[0].createdAt == Date(timeIntervalSince1970: 1_800_000_000))
        func distance(_ text: String) -> [String] {
            let value = GitClient.upstreamDistance(text)
            return [value.upstream ?? "-", value.ahead.map(String.init) ?? "-", value.behind.map(String.init) ?? "-"]
        }
        #expect(distance("origin/main\0ahead 2, behind 1") == ["origin/main", "2", "1"])
        #expect(distance("origin/main\0behind 7") == ["origin/main", "0", "7"])
        #expect(distance("origin/main\0") == ["origin/main", "0", "0"])
        #expect(distance("origin/main\0gone") == ["-", "-", "-"])
        #expect(distance("\0") == ["-", "-", "-"])
        #expect(GitClient.commits(fromLog: "1700000000\0One\nnot a line\n0\0Zero\n1600000000\0").map(\.subject) == ["One", ""])
    }

    @Test("A worktree outside the approved folders is counted, never read, and does not reject the project")
    func externalWorktree() async throws {
        try await withTemporaryDirectory { root in
            let approved = root.appendingPathComponent("approved")
            let main = approved.appendingPathComponent("main")
            let inside = approved.appendingPathComponent("inside")
            let outside = root.appendingPathComponent("tool-home/worktrees/outside")
            try await GitTestSupport.createRepository(at: main)
            try await GitTestSupport.run(["worktree", "add", "-b", "inside", inside.path], in: main)
            try await GitTestSupport.run(["worktree", "add", "-b", "outside", outside.path], in: main)

            for checkout in [main, inside] {
                let metadata = try await GitClient().inspect(repositoryAt: checkout, approvedRoots: [approved])
                #expect(metadata.outsideWorktreeCount == 1)
                #expect(Set(metadata.worktrees.map(\.branch)) == ["main", "inside"])
                #expect(!metadata.worktrees.contains { $0.path.contains("tool-home") })
            }
            let all = try await GitClient().inspect(repositoryAt: main, approvedRoots: [root])
            #expect(all.outsideWorktreeCount == 0 && all.worktrees.count == 3)
        }
    }

    @Test("Rejects a linked-worktree gitdir outside approved roots")
    func externalGitDirectory() async throws {
        try await withTemporaryDirectory { root in
            let approved = root.appendingPathComponent("approved")
            let main = root.appendingPathComponent("external-main")
            let linked = approved.appendingPathComponent("linked")
            try FileManager.default.createDirectory(
                at: approved,
                withIntermediateDirectories: true
            )
            try await GitTestSupport.createRepository(at: main)
            try await GitTestSupport.run(
                ["worktree", "add", "-b", "feature", linked.path],
                in: main
            )

            let escapedGitDirectory = main
                .appendingPathComponent(".git/worktrees/linked")
                .standardizedFileURL.path
            do {
                _ = try await GitClient().inspect(
                    repositoryAt: linked,
                    approvedRoots: [approved]
                )
                Issue.record("Expected the external gitdir to be rejected")
            } catch {
                #expect(
                    error as? GitClientError
                        == .pathOutsideApprovedRoots(escapedGitDirectory)
                )
            }
        }
    }

    @Test("Rejects a common Git directory outside approved roots")
    func externalCommonDirectory() async throws {
        try await withTemporaryDirectory { root in
            let approved = root.appendingPathComponent("approved")
            let repository = approved.appendingPathComponent("repository")
            let gitDirectory = repository.appendingPathComponent(".git-data")
            let externalCommonDirectory = root.appendingPathComponent("external-common")
            try FileManager.default.createDirectory(
                at: gitDirectory,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: externalCommonDirectory,
                withIntermediateDirectories: true
            )
            try Data("gitdir: .git-data\n".utf8).write(
                to: repository.appendingPathComponent(".git")
            )
            try Data("\(externalCommonDirectory.path)\n".utf8).write(
                to: gitDirectory.appendingPathComponent("commondir")
            )

            do {
                _ = try await GitClient().inspect(
                    repositoryAt: repository,
                    approvedRoots: [approved]
                )
                Issue.record("Expected the external common directory to be rejected")
            } catch {
                #expect(
                    error as? GitClientError
                        == .pathOutsideApprovedRoots(
                            externalCommonDirectory.standardizedFileURL.path
                        )
                )
            }
        }
    }

    @Test("Rejects a config include that resolves outside approved roots")
    func externalConfigurationInclude() async throws {
        try await withTemporaryDirectory { root in
            let approved = root.appendingPathComponent("approved")
            let repository = approved.appendingPathComponent("repository")
            let externalConfiguration = root.appendingPathComponent("external.config")
            try await GitTestSupport.createRepository(at: repository)
            try Data("[core]\n\tbare = false\n".utf8).write(
                to: externalConfiguration
            )
            try FileManager.default.createSymbolicLink(
                at: repository.appendingPathComponent(".git/included.config"),
                withDestinationURL: externalConfiguration
            )
            try await GitTestSupport.run(
                ["config", "--local", "include.path", "included.config"],
                in: repository
            )

            do {
                _ = try await GitClient().inspect(
                    repositoryAt: repository,
                    approvedRoots: [approved]
                )
                Issue.record("Expected the external config include to be rejected")
            } catch {
                #expect(
                    error as? GitClientError
                        == .pathOutsideApprovedRoots(
                            externalConfiguration.standardizedFileURL.path
                        )
                )
            }
        }
    }

    @Test("Rejects a conditional config include outside approved roots")
    func externalConditionalConfigurationInclude() async throws {
        try await withTemporaryDirectory { root in
            let approved = root.appendingPathComponent("approved")
            let repository = approved.appendingPathComponent("repository")
            let externalConfiguration = root.appendingPathComponent("conditional.config")
            try await GitTestSupport.createRepository(at: repository)
            try Data("[core]\n\tbare = false\n".utf8).write(
                to: externalConfiguration
            )
            try await GitTestSupport.run(
                [
                    "config",
                    "--local",
                    "includeIf.gitdir:/**.path",
                    externalConfiguration.path,
                ],
                in: repository
            )

            do {
                _ = try await GitClient().inspect(
                    repositoryAt: repository,
                    approvedRoots: [approved]
                )
                Issue.record("Expected the external conditional include to be rejected")
            } catch {
                #expect(
                    error as? GitClientError
                        == .pathOutsideApprovedRoots(
                            externalConfiguration.standardizedFileURL.path
                        )
                )
            }
        }
    }

    @Test("Allows recursive config includes contained by an approved root")
    func inRootConfigurationInclude() async throws {
        try await withTemporaryDirectory { root in
            let repository = root.appendingPathComponent("repository")
            let firstInclude = repository.appendingPathComponent(".git/first.config")
            let secondInclude = repository.appendingPathComponent(".git/second.config")
            try await GitTestSupport.createRepository(at: repository)
            try Data(
                """
                [include]
                    path = second.config
                """
                .utf8
            ).write(to: firstInclude)
            try Data(
                """
                [filter "contained"]
                    required = false
                """
                .utf8
            ).write(to: secondInclude)
            try await GitTestSupport.run(
                ["config", "--local", "include.path", "first.config"],
                in: repository
            )

            let metadata = try await GitClient().inspect(
                repositoryAt: repository,
                approvedRoots: [root]
            )

            #expect(metadata.topLevel == repository.standardizedFileURL.path)
        }
    }
}
