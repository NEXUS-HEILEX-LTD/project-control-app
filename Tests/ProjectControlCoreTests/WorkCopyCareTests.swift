import Foundation
import Testing
@testable import ProjectControlCore

extension CloudWorkshop {
    func folder(of copy: WorkCopy) -> URL { URL(fileURLWithPath: copy.root, isDirectory: true) }
    /// The owner's own settings, as in `~/.gitconfig`.
    func settings(_ text: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent("home/.gitconfig")) }
    func subject(_ commit: String) async throws -> String { try await git(["log", "-1", "--format=%s", commit]) }
    /// What was taken in is written down, as the app does it.
    func noting(_ home: (branch: String, tip: String, commit: String), in git: CopyGit) -> CopyGit {
        var copy = git.copy
        copy.homeTip = home.tip; copy.homeBranch = home.branch; copy.homeCommit = home.commit
        return CopyGit(copy, environment: environment)
    }
    /// The reason of a refusal. Nil: there was none.
    func refusal(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return error.localizedDescription }
    }
}

/// What the owner's settings, a session that knows Git well, or a project with
/// more than text in it could break.
@Suite("Nothing of a session's work, or of the owner's, gets lost on the way")
struct WorkCopyCareTests {
    @Test("What a session has committed beside its branch is put on it, or nothing is taken away")
    func detached() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let git = try await place.copy(), copy = git.copy, folder = place.folder(of: copy)
        try await place.work(in: copy, "a.txt", "a\n", commit: "One")
        try await place.git(["switch", "-q", "--detach"], in: folder)
        try await place.work(in: copy, "b.txt", "b\n", commit: "Two"); try await place.work(in: copy, "c.txt", "c\n")
        #expect(try await git.work().branch == nil)
        #expect(try await git.commitRest("Three", by: CloudWorkshop.author))
        #expect(try await git.work().branch == copy.branch)
        #expect(try await place.git(["log", "--format=%s", copy.branch]) == "Three\nTwo\nOne\nBegin")
        // One that only looks at another commit still has its work, and all of it is taken in.
        try await place.git(["switch", "-q", "--detach", "HEAD~2"], in: folder)
        var work = try await git.work()
        #expect(work.branch == nil && work.commits.map(\.subject) == ["Three", "Two", "One"] && work.files.map(\.path) == ["a.txt", "b.txt", "c.txt"] && work.uncommitted == 0)
        try await place.work(in: copy, "new.txt", "new\n")
        #expect(await place.refusal { try await git.commitRest("x", by: CloudWorkshop.author) }?.contains("does not follow “claude/fix-the-links-abc234”") == true)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("new.txt"))
        try await git.push()
        #expect(try await git.work().branch == nil)
        let home = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author)
        #expect(try await place.subject(home.commit) == "Three")
        work = try await place.noting(home, in: git).work()
        #expect(work.branch == copy.branch && work.isHome && place.read("c.txt") == "c\n")
        // Also where the project's branch has gone on, and it looks at that one.
        try await place.work(in: copy, "e.txt", "e\n", commit: "Four"); try await place.commit("f.txt", "f\n", "Later")
        try await place.git(["switch", "-q", "--detach", "main"], in: folder)
        #expect(try await git.work().commits.map(\.subject) == ["Four"])
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).isEmpty)
        #expect(try await place.subject(copy.branch) == "Merge branch 'main' into claude/fix-the-links-abc234")
        // Beside the branch, and on no other.
        try await place.git(["switch", "-q", "--detach", "HEAD~1"], in: folder)
        try await place.work(in: copy, "d.txt", "d\n", commit: "Elsewhere")
        #expect(await place.refusal { try await git.commitRest("x", by: CloudWorkshop.author) }?.contains("does not follow “claude/fix-the-links-abc234”") == true)
        #expect(await place.refusal { try await git.remove(evenWork: false, keepsBranch: true) }?.contains("are on no branch") == true)
        #expect(await place.refusal { try await git.push() }?.contains("is not open in the folder") == true)
        #expect(place.text("d.txt", in: copy) == "d\n")
        // Thrown away, it can still be found.
        let last = try #require(try await git.remove(evenWork: true, keepsBranch: false))
        #expect(try await place.subject(last) == "Elsewhere")
    }

    @Test("The owner's own changes stay as they are, whatever their settings say about a merge")
    func stash() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.git(["config", "merge.autoStash", "true"]); try await place.git(["config", "branch.main.mergeOptions", "--squash --autostash"])
        let git = try await place.copy(), copy = git.copy
        try place.write("README.md", "my own work\n")
        try await place.work(in: copy, "README.md", "from the session\n", commit: "Mine")
        #expect(await place.refusal { _ = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author) }?.contains("not committed: README.md") == true)
        #expect(place.read("README.md") == "my own work\n")
        #expect(try await place.git(["stash", "list"]).isEmpty)
        try await place.git(["checkout", "-q", "README.md"]); try place.write("own.txt", "mine\n"); try await place.git(["add", "own.txt"])
        let home = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author)
        #expect(try await place.git(["rev-parse", "main"]) == home.commit && home.commit == home.tip)
        #expect(place.read("README.md") == "from the session\n")
        #expect(try await place.git(["status", "--porcelain"]) == "A  own.txt")
        // The same for what comes from GitHub.
        try await place.push("main", "own.txt", "theirs\n", "Later", from: "main")
        #expect(await place.refusal { try await place.cloudGit.catchUp(with: "main") } != nil)
        #expect(place.read("own.txt") == "mine\n")
        #expect(try await place.git(["stash", "list"]).isEmpty)
    }

    @Test("A merge is over only when each file was put together, also one that has no marks")
    func merges() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.commit(".gitattributes", "lock.txt -merge\n", "Rules")
        for (name, text) in [("both.txt", "one\n"), ("lock.txt", "1\n"), ("logo.bin", "\0one"), ("old.txt", "old\n"), ("gone.txt", "gone\n")] { try await place.commit(name, text, "Add \(name)") }
        let git = try await place.copy(), copy = git.copy, folder = place.folder(of: copy)
        for (name, text) in [("both.txt", "mine\n"), ("lock.txt", "2\n"), ("logo.bin", "\0mine"), ("old.txt", "mine\n")] { try await place.work(in: copy, name, text, commit: "Change \(name)") }
        try await place.git(["rm", "-q", "gone.txt"], in: folder); try await place.git(["commit", "-q", "-m", "Without it"], in: folder)
        for (name, text) in [("both.txt", "theirs\n"), ("lock.txt", "3\n"), ("logo.bin", "\0theirs"), ("gone.txt", "theirs\n")] { try await place.commit(name, text, "Change \(name) here") }
        try await place.git(["rm", "-q", "old.txt"]); try await place.git(["commit", "-q", "-m", "Without the old one"])
        func open() async throws -> [String: CopyConflict.Kind] { Dictionary(try await git.conflicts().map { ($0.path, $0.kind) }) { first, _ in first } }

        #expect(try await git.conflicts().isEmpty)
        let begun = try await git.bringIn("main", isOnGitHub: false, "Fix the links", by: CloudWorkshop.author)
        #expect(Dictionary(uniqueKeysWithValues: begun.map { ($0.path, $0.kind) }) == ["both.txt": .marks, "lock.txt": .kept, "logo.bin": .kept, "old.txt": .deletedThere, "gone.txt": .deletedHere])
        // What the session had lies there, and is no answer by itself.
        #expect(place.text("lock.txt", in: copy) == "2\n")
        #expect(await place.refusal { try await git.commitRest("x", by: CloudWorkshop.author) }?.contains("A merge is not finished in the folder of this branch") == true)
        try await place.work(in: copy, "both.txt", "both\n"); try await place.work(in: copy, "lock.txt", "4\n")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.txt"))
        #expect(try await open() == ["logo.bin": .kept, "old.txt": .deletedThere])
        // Asked for once more, it goes on with the same merge.
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).map(\.path) == ["logo.bin", "old.txt"])
        try await place.git(["add", "logo.bin"], in: folder); try await place.git(["rm", "-q", "--cached", "old.txt"], in: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("old.txt"))
        #expect(try await git.conflicts().isEmpty)
        let home = try await git.takeIn("Fix the links", asOne: false, by: CloudWorkshop.author)
        #expect(home.branch == "main" && place.read("both.txt") == "both\n" && place.read("lock.txt") == "4\n" && place.read("logo.bin") == "\0mine" && place.read("old.txt") == nil)
        #expect(try await place.git(["log", "-1", "--format=%s|%b|%p"]).hasPrefix("Merge branch 'main' into claude/fix-the-links-abc234|Fix the links\n|"))
        // Nothing is left of it in the copy.
        #expect(try await place.git(["status", "--porcelain"], in: folder).isEmpty)
    }

    @Test("A merge that Git can do alone, or that changes no file, is a commit like any other")
    func quietMerges() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try place.settings("[merge]\n\tff = only\n[commit]\n\tgpgsign = false\n[rerere]\n\tenabled = true\n\tautoUpdate = true\n")
        let git = try await place.copy(), copy = git.copy, folder = place.folder(of: copy)
        try await place.work(in: copy, "a.txt", "a\n", commit: "Add a"); try await place.commit("b.txt", "b\n", "Add b")
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).isEmpty)
        #expect(place.text("b.txt", in: copy) == "b\n")
        #expect(try await place.subject(copy.branch) == "Merge branch 'main' into claude/fix-the-links-abc234")
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).isEmpty)
        // Solved in favour of what the session had: no file changes, and it is still to be committed.
        try await place.work(in: copy, "c.txt", "mine\n", commit: "Add c"); try await place.commit("c.txt", "theirs\n", "Add c here")
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author) == [CopyConflict(path: "c.txt", kind: .marks)])
        try await place.work(in: copy, "c.txt", "mine\n"); try await place.git(["add", "c.txt"], in: folder)
        #expect(try await git.work().uncommitted == 1)
        #expect(try await git.commitRest("Keep mine", by: CloudWorkshop.author))
        #expect(try await git.work().uncommitted == 0)
        #expect(try await place.git(["merge-base", "--is-ancestor", "main", copy.branch]).isEmpty)
        // A file that is ignored here is one of the owner's, and nothing goes over it.
        try await place.git(["config", "core.excludesFile", place.folder.appendingPathComponent("names").path])
        try Data("*.env\nout\nown.cfg\n".utf8).write(to: place.folder.appendingPathComponent("names"))
        try await place.work(in: copy, "keys.env", "secret\n"); try await place.work(in: copy, "out", "mine\n")
        try FileManager.default.createDirectory(at: place.project.appendingPathComponent("out"), withIntermediateDirectories: true)
        try place.write("keys.env", "theirs\n"); try place.write("out/x.txt", "theirs\n")
        try await place.git(["add", "-f", "keys.env", "out/x.txt"]); try await place.git(["commit", "-q", "-m", "Add keys"])
        #expect(await place.refusal { _ = try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author) }?.contains("files that Git ignores, and the other branch has files in their place: keys.env, out.") == true)
        #expect(place.text("keys.env", in: copy) == "secret\n" && place.text("out", in: copy) == "mine\n")
        // What its session has taken out of Git itself is in nobody's way.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("keys.env")); try FileManager.default.removeItem(at: folder.appendingPathComponent("out"))
        try place.write("own.cfg", "1\n"); try await place.git(["add", "-f", "own.cfg"]); try await place.git(["commit", "-q", "-m", "Add settings"])
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).isEmpty)
        try await place.git(["rm", "-q", "--cached", "own.cfg"], in: folder); try await place.git(["commit", "-q", "-m", "Keep them out"], in: folder)
        try await place.work(in: copy, "own.cfg", "mine\n"); try await place.commit("g.txt", "g\n", "Add g")
        #expect(try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author).isEmpty)
        #expect(place.text("own.cfg", in: copy) == "mine\n" && place.text("g.txt", in: copy) == "g\n")
        // Until the other side changes them.
        try place.write("own.cfg", "2\n"); try await place.git(["commit", "-q", "-a", "-m", "Change settings"])
        #expect(await place.refusal { _ = try await git.bringIn("main", isOnGitHub: false, "x", by: CloudWorkshop.author) }?.contains("in their place: own.cfg.") == true)
        #expect(place.text("own.cfg", in: copy) == "mine\n")
    }

    @Test("What the owner has undone, or has in another branch only, is not taken for done")
    func undone() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var git = try await place.copy()
        let copy = git.copy, start = copy.startCommit
        try await place.work(in: copy, "a.txt", "a\n", commit: "Add a")
        git = place.noting(try await git.takeIn("All of a", asOne: true, by: CloudWorkshop.author), in: git)
        #expect(try await git.work().home == "main")
        // Another branch is open now, which does not have it.
        try await place.git(["switch", "-q", "-c", "other", start])
        var work = try await git.work()
        #expect(work.isHome && work.home == "main" && work.target == "other")
        try await place.work(in: copy, "b.txt", "b\n", commit: "Add b")
        work = try await git.work()
        #expect(work.commits.map(\.subject) == ["Add b", "Add a"] && !work.isHome && work.files.map(\.path) == ["a.txt", "b.txt"])
        #expect(await place.refusal { _ = try await git.takeIn("x", into: "main", asOne: true, by: CloudWorkshop.author) }?.contains("has “other” open now, and “main” no longer") == true)
        #expect(place.read("b.txt") == nil)
        git = place.noting(try await git.takeIn("All of it", into: "other", asOne: true, by: CloudWorkshop.author), in: git)
        #expect(place.read("a.txt") == "a\n" && place.read("b.txt") == "b\n")
        #expect(try await git.work().home == "other")
        // The owner takes it back. Then it is new work again, and its branch stays.
        try await place.git(["reset", "-q", "--hard", start])
        work = try await git.work()
        #expect(!work.isHome && work.count == 2 && work.files.count == 2)
        try await place.work(in: copy, "c.txt", "c\n", commit: "Add c")
        git = place.noting(try await git.takeIn("Once more", asOne: true, by: CloudWorkshop.author), in: git)
        #expect(["a.txt", "b.txt", "c.txt"].compactMap(place.read) == ["a\n", "b\n", "c\n"])
        try await place.git(["reset", "-q", "--hard", start])
        try await git.remove(evenWork: false, keepsBranch: false)
        #expect(try await place.subject(copy.ownBranch) == "Add c")
    }

    @Test("Names that the owner's Git leaves out everywhere count for nothing", arguments: [true, false])
    func ignored(isUsualPlace: Bool) async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let list = place.folder.appendingPathComponent(isUsualPlace ? "home/.config/git/ignore" : "home/names")
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(".DS_Store\n".utf8).write(to: list)
        if !isUsualPlace { try place.settings("[core]\n\texcludesFile = ~/names\n") }
        let git = try await place.copy(), copy = git.copy
        try await place.work(in: copy, ".DS_Store", "x"); try place.write(".DS_Store", "x")
        #expect(try await !git.work().hasWork)
        #expect(try await !git.commitRest("x", by: CloudWorkshop.author))
        let names = await GitClient.ignoreList(in: place.project.path, environment: place.environment)
        #expect(names == list.path)
        #expect(await CopyPlace.read(place.project.path, ignoring: names).uncommitted == 0)
        #expect(await CopyPlace.read(place.project.path).uncommitted == 1)
        try await git.remove(evenWork: false, keepsBranch: false)
        #expect(!FileManager.default.fileExists(atPath: copy.root))
    }

    @Test("Only its branch goes to GitHub, and what is still missing there is known in every clone")
    func pushing() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try place.settings("[push]\n\tfollowTags = true\n\trecurseSubmodules = on-demand\n")
        let git = try await place.copy(), copy = git.copy, folder = place.folder(of: copy)
        try await place.work(in: copy, "a.txt", "a\n", commit: "Add a"); try await place.git(["tag", "-a", "-m", "One", "v1"], in: folder)
        try await git.push()
        #expect(try await place.git(["ls-remote", "origin"]).split(separator: "\n").map { $0.split(separator: "\t")[1] }.sorted() == ["HEAD", "refs/heads/\(copy.branch)", "refs/heads/main"])
        // A clone with only the last commit of one branch, as some tools make it.
        let small = place.folder.appendingPathComponent("small")
        try await place.git(["clone", "-q", "--depth", "1", "--single-branch", place.github.appendingPathComponent("atlas.git").absoluteString, small.path], in: place.folder)
        let other = try await place.copy("Another", mark: "xyz789", from: small.path)
        try await place.work(in: other.copy, "b.txt", "b\n", commit: "Add b")
        #expect(try await other.unpushed() == nil)
        try await other.push()
        #expect(try await other.unpushed() == 0)
        try await place.work(in: other.copy, "c.txt", "c\n", commit: "Add c")
        #expect(try await other.unpushed() == 1)
        try await other.push()
        #expect(try await other.unpushed() == 0)
        // Which branches a session has made itself, also from an old commit.
        try await place.git(["branch", "notes", copy.startCommit], in: folder)
        let later = CopyGit(WorkCopy(origin: copy.origin, root: copy.root, folder: copy.folder, branch: copy.branch, startBranch: "main", startCommit: copy.startCommit, title: "T", provider: .claude,
            madeAt: Date().addingTimeInterval(60)), environment: place.environment)
        for (branch, isIts) in [(copy.branch, true), ("notes", true), ("nothing", false), ("-x", false)] { #expect(try await git.hasMade(branch) == isIts, "\(branch)") }
        #expect(try await !later.hasMade("notes"))
        // Its own one under another name began before the copy was ready.
        try await place.git(["branch", "-m", copy.branch, "better"], in: folder); try await place.git(["branch", "-m", "better", "best"], in: folder)
        #expect(try await later.hasMade("best"))
    }

    @Test("A repository inside of the work does not become an empty folder, and a submodule loses nothing")
    func inner() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try place.settings("[protocol \"file\"]\n\tallow = always\n")
        let library = place.folder.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try await place.git(["init", "-q", "-b", "main"], in: library); try Data("l\n".utf8).write(to: library.appendingPathComponent("l.txt"))
        try await place.git(["add", "."], in: library); try await place.git(["commit", "-q", "-m", "Library"], in: library)

        var git = try await place.copy()
        let copy = git.copy, folder = place.folder(of: copy), tool = folder.appendingPathComponent("tool")
        try FileManager.default.createDirectory(at: tool, withIntermediateDirectories: true)
        try await place.git(["init", "-q", "-b", "main"], in: tool); try Data("t\n".utf8).write(to: tool.appendingPathComponent("t.txt"))
        #expect(await place.refusal { try await git.commitRest("x", by: CloudWorkshop.author) }?.contains("“tool” has a Git repository of its own") == true)
        // Its session commits it all the same.
        try await place.git(["add", "."], in: tool); try await place.git(["commit", "-q", "-m", "Tool"], in: tool)
        try await place.git(["add", "tool"], in: folder); try await place.git(["commit", "-q", "-m", "Add the tool"], in: folder)
        #expect(await place.refusal { _ = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author) }?.contains("“tool” has a Git repository of its own") == true)
        try await place.git(["rm", "-q", "--cached", "tool"], in: folder); try FileManager.default.removeItem(at: tool); try await place.git(["commit", "-q", "-m", "Without it"], in: folder)

        // A submodule is registered, and may name what others can get.
        let inner = folder.appendingPathComponent("lib")
        try await place.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library.absoluteString, "lib"], in: folder); try await place.git(["commit", "-q", "-m", "Add the library"], in: folder)
        git = place.noting(try await git.takeIn("x", asOne: false, by: CloudWorkshop.author), in: git)
        try Data("more\n".utf8).write(to: inner.appendingPathComponent("l.txt"))
        #expect(await place.refusal { try await git.remove(evenWork: false, keepsBranch: true) }?.contains("not committed") == true)
        #expect(await place.refusal { try await git.commitRest("x", by: CloudWorkshop.author) }?.contains("The submodule “lib” has work that is not committed") == true)
        try await place.git(["commit", "-q", "-a", "-m", "Change the library"], in: inner); try await place.git(["add", "lib"], in: folder); try await place.git(["commit", "-q", "-m", "Use it"], in: folder)
        #expect(await place.refusal { _ = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author) }?.contains("The submodule “lib” has commits that are only in this folder") == true)
        #expect(await place.refusal { try await git.remove(evenWork: false, keepsBranch: true) }?.contains("The submodule “lib” has work that is only in this folder") == true)
        #expect(await place.refusal { try await git.push() }?.contains("The submodule “lib” has commits that are only in this folder") == true)
        try await place.git(["push", "-q", "origin", "HEAD:refs/heads/better"], in: inner)
        git = place.noting(try await git.takeIn("x", asOne: false, by: CloudWorkshop.author), in: git)
        try await git.remove(evenWork: false, keepsBranch: false)
        #expect(!FileManager.default.fileExists(atPath: copy.root))
        #expect(try await place.git(["branch", "--format=%(refname:short)"]) == "main")
    }

    @Test("Git forgets the folder that is gone, and no other one")
    func missing() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        // One of the owner's lies on a disk that is not there now.
        let far = place.folder.appendingPathComponent("disk/far"), git = try await place.copy(), copy = git.copy
        try await place.git(["worktree", "add", "-q", "-b", "far", far.path])
        try FileManager.default.moveItem(at: place.folder.appendingPathComponent("disk"), to: place.folder.appendingPathComponent("away"))
        try await place.work(in: copy, "a.txt", "a\n", commit: "Add a")
        try FileManager.default.removeItem(atPath: copy.root)
        #expect(try await git.restore() == copy.branch)
        #expect(place.text("a.txt", in: copy) == "a\n")
        try FileManager.default.removeItem(atPath: copy.root)
        try await git.remove(evenWork: false, keepsBranch: true)
        let known = try await place.git(["worktree", "list", "--porcelain"])
        #expect(known.contains("branch refs/heads/far") && !known.contains(copy.branch))
    }
}
