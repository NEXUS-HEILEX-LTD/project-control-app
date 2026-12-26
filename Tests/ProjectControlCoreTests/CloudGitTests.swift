import Foundation
import Testing
@testable import ProjectControlCore

/// Reading along and bringing home, with a folder that plays GitHub.
@Suite("The work of a cloud comes back through Git")
struct CloudGitTests {
    private let branch = "claude/fix-abc234"

    @Test("What a project's folder has for a cloud is said in plain words")
    func places() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var here = await CloudPlace.read(place.project.path)
        #expect(here.repository?.shown == "example/atlas" && here.branch == "main" && here.unpushed == 0 && here.uncommitted == 0 && here.obstacle == nil && here.missing == nil)
        try await place.commit("new.txt", "new\n", "Not pushed"); try place.write("README.md", "changed\n"); try place.write("loose.txt", "loose\n")
        here = await CloudPlace.read(place.project.path)
        #expect(here.unpushed == 1 && here.uncommitted == 2 && here.missing == "Only on this Mac: 1 commit and 2 changed files. It begins from what is on GitHub.")
        try await place.git(["switch", "-q", "-c", "feature"])
        here = await CloudPlace.read(place.project.path)
        #expect(here.unpushed == nil && here.missing?.contains("GitHub does not have the branch “feature” yet") == true)
        try await place.git(["switch", "-q", "--detach"])
        #expect(await CloudPlace.read(place.project.path).missing?.contains("No branch is open here") == true)
        try await place.git(["remote", "set-url", "origin", "https://gitlab.com/example/atlas.git"])
        #expect(await CloudPlace.read(place.project.path).obstacle == CloudPlace.noGitHub)
        try await place.git(["remote", "remove", "origin"])
        #expect(await CloudPlace.read(place.project.path).obstacle == CloudPlace.noGitHub)
        let plain = place.folder.appendingPathComponent("plain"), empty = place.folder.appendingPathComponent("empty")
        for folder in [plain, empty] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await place.git(["init", "-q"], in: empty)
        #expect(await CloudPlace.read(plain.path).obstacle == CloudPlace.noRepository)
        #expect(await CloudPlace.read(empty.path).obstacle == CloudPlace.noCommit)
        #expect(await CloudPlace.read("/nonexistent/atlas").obstacle?.contains("is not there") == true)
    }

    @Test("It reads the branch of the session and nothing else changes")
    func news() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var one = await place.session()
        let git = place.cloudGit
        #expect(try await git.news(of: one, in: git.branches()) == nil)
        try place.write("README.md", "my own work\n")
        try await place.push(branch, "a.txt", "one\ntwo\n", "Read the code")
        try await place.push(branch, "b.txt", "one\n", "Change it\n\nIt works now.\n\nSTATUS: DONE - all of it is there")
        try await place.push("other", "c.txt", "c\n", "Somebody else")
        let news = try #require(try await git.news(of: one, in: git.branches()))
        #expect(news.count == 2 && news.commits.map(\.subject) == ["Change it", "Read the code"] && news.commits.first?.words == "It works now.")
        #expect(news.files == [CloudFile(path: "a.txt", added: 2, removed: 0), CloudFile(path: "b.txt", added: 1, removed: 0)])
        #expect(news.base == one.startCommit)
        one.take(news)
        #expect(one.state == .done && one.commits == 2 && one.added == 3)
        // The owner's files, their branch, and their branches are as they were.
        #expect(place.read("README.md") == "my own work\n" && place.read("a.txt") == nil)
        #expect(try await place.git(["branch", "--format=%(refname)"]) == "refs/heads/main")
        #expect(try await !place.git(["branch", "-r"]).contains("other"))
        #expect(!FileManager.default.fileExists(atPath: place.project.appendingPathComponent(".git/FETCH_HEAD").path))
        // The same tip is not read twice, and what GitHub has more on its main branch is not the session's work.
        #expect(try await git.news(of: one, in: git.branches(), known: news) == news)
    }

    @Test("What GitHub already had more than this Mac is not taken for its work")
    func bases() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.push("main", "main.txt", "m\n", "By somebody else")
        try await place.push(branch, "a.txt", "a\n", "Its own")
        let git = place.cloudGit, news = try #require(try await git.news(of: await place.session(), in: git.branches()))
        #expect(news.commits.map(\.subject) == ["Its own"] && news.files.map(\.path) == ["a.txt"])
        // It stays so when its work goes into the main branch.
        var one = await place.session(); one.take(news)
        try await place.push("main", "x.txt", "x\n", "More")
        try await place.push(branch, "b.txt", "b\n", "More of its own")
        #expect(try await git.news(of: one, in: git.branches())?.count == 2)
    }

    @Test("A branch with the session's ID in its name is its own, and any other is not")
    func names() {
        var one = CloudSession(provider: .claude, folder: "/x", repository: CloudRepository(remote: "https://github.com/example/atlas")!, title: "Fix", branch: branch)
        #expect(CloudGit.branch(of: one, in: ["main": "a", "claude/other": "b"]) == nil)
        one.nativeID = "session_01HJKLMNOPQRSTUVWXYZ"
        #expect(CloudGit.branch(of: one, in: ["main": "a", "claude/fix-login-01hjklmnopqrstuvwxyz": "b"]) == "claude/fix-login-01hjklmnopqrstuvwxyz")
        #expect(CloudGit.branch(of: one, in: [branch: "a", "claude/fix-login-01hjklmnopqrstuvwxyz": "b"]) == branch)
    }

    @Test("The owner's own way to GitHub stays, and nothing leads to another repository")
    func environment() {
        let values = CloudGit.environment(["GIT_DIR": "/elsewhere/.git", "GIT_INDEX_FILE": "/elsewhere/index", "GIT_WORK_TREE": "/elsewhere", "GIT_TERMINAL_PROMPT": "1", "GIT_SSH_COMMAND": "ssh -i own", "PATH": "/bin"])
        #expect(values["GIT_SSH_COMMAND"] == "ssh -i own" && values["PATH"] == "/bin" && values["GIT_TERMINAL_PROMPT"] == "0")
        #expect(["GIT_DIR", "GIT_INDEX_FILE", "GIT_WORK_TREE"].allSatisfy { values[$0] == nil })
    }

    @Test("Without GitHub it says what Git says, and asks for nothing")
    func offline() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.git(["config", "--unset-all", "url.\(place.github.appendingPathComponent("atlas.git").path).insteadOf"])
        try await place.git(["remote", "set-url", "origin", place.folder.appendingPathComponent("gone.git").path])
        await #expect(throws: AgentRuntimeError.self) { try await place.cloudGit.branches() }
    }

    @Test("It opens the branch when nothing can get lost, and goes forward with it")
    func home() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.push(branch, "a.txt", "one\n", "One")
        let one = await place.session(), git = place.cloudGit
        try place.write("loose.txt", "loose\n")
        #expect(try await git.bringHome(one, opens: true) == .open(branch: branch))
        #expect(place.read("a.txt") == "one\n" && place.read("loose.txt") == "loose\n")
        #expect(try await place.open == branch)
        try await place.push(branch, "a.txt", "two\n", "Two")
        #expect(try await git.bringHome(one, opens: true) == .open(branch: branch))
        #expect(place.read("a.txt") == "two\n")
        // Nothing went back to GitHub.
        #expect(try await place.git(["rev-parse", "HEAD"]) == place.git(["rev-parse", "origin/\(branch)"]))
    }

    @Test("Work that is not committed is never touched")
    func dirty() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.push(branch, "README.md", "from the cloud\n", "One")
        try place.write("README.md", "my own work\n")
        let one = await place.session(), git = place.cloudGit
        guard case let .beside(name, reason) = try await git.bringHome(one, opens: true) else { Issue.record("It opened the branch"); return }
        #expect(name == branch && reason.contains("not committed") && place.read("README.md") == "my own work\n")
        #expect(try await place.open == "main")
        #expect(try await place.git(["rev-parse", "--verify", "refs/heads/\(branch)"]) == place.git(["rev-parse", "origin/\(branch)"]))
        // Also where the branch is open itself, and in the middle of a merge.
        try await place.git(["stash", "-q"]); try await place.git(["switch", "-q", branch]); try await place.push(branch, "README.md", "again\n", "Two"); try place.write("README.md", "mine\n")
        guard case .beside = try await git.bringHome(one, opens: true) else { Issue.record("It moved the branch"); return }
        #expect(place.read("README.md") == "mine\n")
        try await place.git(["restore", "README.md"]); try Data("x".utf8).write(to: place.project.appendingPathComponent(".git/MERGE_HEAD"))
        guard case let .beside(_, why) = try await git.bringHome(one, opens: true) else { Issue.record("It moved the branch"); return }
        #expect(why.contains("in the middle") && place.read("README.md") == "from the cloud\n")
    }

    @Test("A file that Git does not know is not written over")
    func untracked() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.push(branch, "a.txt", "from the cloud\n", "One")
        try place.write("a.txt", "mine\n")
        guard case let .beside(_, reason) = try await place.cloudGit.bringHome(await place.session(), opens: true) else { Issue.record("It opened the branch"); return }
        #expect(reason.hasPrefix("Git says:") && place.read("a.txt") == "mine\n")
        #expect(try await place.open == "main")
    }

    @Test("Commits of the owner on the same branch stay")
    func ownCommits() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.push(branch, "a.txt", "one\n", "One")
        let one = await place.session(), git = place.cloudGit
        #expect(try await git.bringHome(one, opens: false) == .beside(branch: branch, reason: ""))
        #expect(try await place.open == "main")
        try await place.git(["switch", "-q", branch]); try await place.commit("b.txt", "mine\n", "Mine"); try await place.push(branch, "a.txt", "two\n", "Two")
        for here in [branch, "main"] {
            try await place.git(["switch", "-q", here])
            guard case let .beside(_, reason) = try await git.bringHome(one, opens: true) else { Issue.record("It moved the branch"); return }
            #expect(reason.contains("commits that the cloud does not have"))
            #expect(try await place.git(["log", "-1", "--format=%s", branch]) == "Mine")
        }
        // Once the owner has put the two together, there is nothing left to bring.
        try await place.git(["switch", "-q", branch]); try await place.git(["merge", "-q", "-m", "Both", "origin/\(branch)"])
        #expect(try await git.bringHome(one, opens: true) == .open(branch: branch))
    }

    @Test("No program of the repository runs while it reads along")
    func hooks() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let mark = place.folder.appendingPathComponent("hook-ran").path
        for name in ["reference-transaction", "post-checkout", "post-merge"] {
            let hook = place.project.appendingPathComponent(".git/hooks/\(name)")
            try Data("#!/bin/sh\necho x >> '\(mark)'\n".utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }
        try await place.push(branch, "a.txt", "one\n", "One")
        let git = place.cloudGit
        _ = try await git.news(of: await place.session(), in: git.branches())
        _ = try await git.bringHome(await place.session(), opens: true)
        #expect(!FileManager.default.fileExists(atPath: mark))
    }
}
