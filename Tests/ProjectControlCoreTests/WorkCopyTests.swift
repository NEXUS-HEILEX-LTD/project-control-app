import Foundation
import Testing
@testable import ProjectControlCore

extension CloudWorkshop {
    static let author = GitAuthor(name: "Ada Lovelace", email: "ada@example.invalid")
    var copies: URL { folder.appendingPathComponent("home/.project-control/copies", isDirectory: true) }

    func copy(_ title: String = "Fix the links", mark: String = "abc234", from place: String? = nil) async throws -> CopyGit {
        let made = try await CopyGit.make(from: place ?? project.path, title: title, provider: .claude, home: copies, environment: environment, mark: mark)
        #expect(made.missing.isEmpty)
        return CopyGit(made.copy, environment: environment)
    }
    /// Work in a copy, as a session does it.
    func work(in copy: WorkCopy, _ file: String, _ text: String, commit message: String? = nil) async throws {
        let place = URL(fileURLWithPath: copy.root, isDirectory: true)
        try Data(text.utf8).write(to: place.appendingPathComponent(file))
        if let message { try await git(["add", file], in: place); try await git(["commit", "-q", "-m", message], in: place) }
    }
    func text(_ file: String, in copy: WorkCopy) -> String? { try? String(contentsOf: URL(fileURLWithPath: copy.root).appendingPathComponent(file), encoding: .utf8) }
}

@Suite("A session on this Mac can have a branch of its own")
struct WorkCopyTests {
    @Test("A copy begins with the last commit, and the project stays as it is")
    func making() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try place.write("README.md", "my own work\n"); try place.write("loose.txt", "loose\n")
        let here = await CopyPlace.read(place.project.path)
        #expect(here == CopyPlace(branch: "main", uncommitted: 2))
        #expect(here.start == "It begins with the last commit of “main”, in a folder of its own. 2 changed files are not committed here, and will be missing there.")
        let git = try await place.copy(), copy = git.copy
        #expect(copy.branch == "claude/fix-the-links-abc234" && copy.startBranch == "main" && copy.origin == place.project.path && copy.folder == copy.root)
        #expect(copy.root == place.copies.path + "/atlas/fix-the-links-abc234" && !copy.root.contains(" "))
        #expect(place.text("README.md", in: copy) == "# atlas\n" && place.text("loose.txt", in: copy) == nil)
        #expect(place.read("README.md") == "my own work\n")
        #expect(try await place.open == "main")
        // Nothing is on GitHub, and the branch follows no other.
        #expect(try await place.git(["ls-remote", "--heads", "origin"]).split(separator: "\n").count == 1)
        let work = try await git.work()
        #expect(work == CopyWork(branch: copy.branch, tip: copy.startCommit, base: copy.startCommit, target: "main", repository: CloudWorkshop.repository) && !work.hasWork)
        try await place.git(["remote", "remove", "origin"])
        #expect(try await git.work().repository == nil)
    }

    @Test("Where there is no commit or no repository it says so, and leaves nothing behind")
    func obstacles() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let plain = place.folder.appendingPathComponent("plain"), empty = place.folder.appendingPathComponent("empty"), fresh = place.project.appendingPathComponent("fresh")
        for folder in [plain, empty, fresh] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await place.git(["init", "-q"], in: empty)
        #expect(await CopyPlace.read(plain.path).obstacle == CopyPlace.noRepository)
        #expect(await CopyPlace.read(empty.path).obstacle == CopyPlace.noCommit)
        for folder in [plain, empty, fresh] { await #expect(throws: CopyProblem.self) { try await place.copy(from: folder.path) } }
        #expect(try await place.git(["branch", "--format=%(refname:short)"]) == "main")
        #expect(try await place.git(["worktree", "list"]).split(separator: "\n").count == 1)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: place.copies.path + "/atlas"))?.isEmpty ?? true)
    }

    @Test("A project inside a larger repository has its own folder in the copy")
    func part() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try FileManager.default.createDirectory(at: place.project.appendingPathComponent("web/app"), withIntermediateDirectories: true)
        try await place.commit("web/app/index.html", "x\n", "The page")
        let copy = try await place.copy(from: place.project.path + "/web").copy
        #expect(copy.folder == copy.root + "/web" && copy.top == place.project.path)
        let origins = CopyOrigins([copy])
        #expect(origins.origin(of: copy.folder) == place.project.path + "/web")
        #expect(origins.origin(of: copy.root + "/web/app") == place.project.path + "/web/app")
        #expect(origins.origin(of: copy.root) == place.project.path && origins.origin(of: copy.root + "-other") == copy.root + "-other" && origins.origin(of: "/x") == "/x")
    }

    @Test("Files that Git ignores come along where the project names them")
    func ignored() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        try await place.commit(".gitignore", ".env*\nkeys/\nout/\n", "Ignore")
        try await place.commit(".worktreeinclude", ".env.local\nkeys/\nnotes.txt\n", "Take along")
        try FileManager.default.createDirectory(at: place.project.appendingPathComponent("keys/a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: place.project.appendingPathComponent("out"), withIntermediateDirectories: true)
        for file in [".env.local", ".env.other", "keys/a/k.pem", "out/big", "notes.txt"] { try place.write(file, file) }
        let copy = try await place.copy().copy
        #expect(place.text(".env.local", in: copy) == ".env.local" && place.text("keys/a/k.pem", in: copy) == "keys/a/k.pem")
        // Not named, or not ignored: Git would show the last one as new work.
        #expect(place.text(".env.other", in: copy) == nil && place.text("out/big", in: copy) == nil && place.text("notes.txt", in: copy) == nil)
        #expect(CopyFiles.both(["a/", "b/c", "../x", ".git/", "d"], ["a/one", "a/two/", "b/", "../x", ".git/"]) == ["a/one", "a/two", "b/c"])
    }

    @Test("Its work is counted, committed or not, and what the project has more is told")
    func reading() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let git = try await place.copy(), copy = git.copy
        try await place.work(in: copy, "a.txt", "one\ntwo\n", commit: "Begin with a")
        try await place.work(in: copy, "a.txt", "one\n"); try await place.work(in: copy, "b.txt", "b\n")
        try await place.commit("main.txt", "m\n", "Meanwhile")
        let work = try await git.work()
        #expect(work.count == 1 && work.commits.map(\.subject) == ["Begin with a"] && work.uncommitted == 2 && work.behind == 1 && work.target == "main" && !work.isHome)
        #expect(work.files == [CloudFile(path: "a.txt", added: 1, removed: 0), CloudFile(path: "b.txt", added: 1, removed: 0)] && work.added == 2 && work.removed == 0)
        #expect(work.base == copy.startCommit)
    }

    @Test("Taking it in goes forward, or puts two lines of work together, and never through the owner's own changes")
    func takingIn() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var git = try await place.copy(), copy = git.copy
        try await place.work(in: copy, "a.txt", "a\n", commit: "Add a"); try await place.work(in: copy, "b.txt", "b\n")
        // Nobody has told Git who the owner is.
        await #expect(throws: CopyProblem.needsAuthor) { try await git.takeIn("Fix the links", asOne: false, by: nil) }
        try place.write("README.md", "my own work\n")
        var home = try await git.takeIn("Fix the links", asOne: false, by: CloudWorkshop.author)
        #expect(home.branch == "main" && place.read("a.txt") == "a\n" && place.read("b.txt") == "b\n" && place.read("README.md") == "my own work\n")
        #expect(try await place.git(["log", "--format=%s|%an"]) == "Fix the links|Ada Lovelace\nAdd a|Tests\nBegin|Tests")
        copy.homeTip = home.tip; copy.homeBranch = home.branch; copy.homeCommit = home.commit; git = CopyGit(copy, environment: place.environment)
        #expect(try await git.work().home == "main")
        // The project went on, and so does the session.
        try await place.git(["checkout", "-q", "README.md"]); try await place.commit("main.txt", "m\n", "Meanwhile")
        try await place.work(in: copy, "c.txt", "c\n", commit: "Add c")
        #expect(try await git.work().commits.map(\.subject) == ["Add c"])
        home = try await git.takeIn("Fix more", asOne: false, by: CloudWorkshop.author)
        #expect(place.read("c.txt") == "c\n" && place.read("main.txt") == "m\n")
        #expect(try await place.git(["log", "-1", "--format=%s|%b"]).hasPrefix("Merge branch 'claude/fix-the-links-abc234'|Fix more"))
        #expect(try await place.git(["status", "--porcelain"]).isEmpty)
        // What the owner has not committed stands in the way only in the same file.
        try await place.work(in: copy, "README.md", "from the session\n", commit: "Write the start"); try place.write("README.md", "my own work\n")
        do { _ = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author); Issue.record("It went over the owner's work") } catch {
            #expect(error.localizedDescription.contains("not committed: README.md") && place.read("README.md") == "my own work\n")
        }
        #expect(try await !place.git(["log", "--format=%s"]).contains("Write the start"))
    }

    @Test("Several times as one commit fits together without conflicts")
    func asOne() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        var git = try await place.copy(), copy = git.copy
        for step in 1...3 {
            try await place.work(in: copy, "a.txt", (1...step).map { "line \($0)\n" }.joined(), commit: "Step \(step)")
            try await place.work(in: copy, "a.txt", (1...step).map { "line \($0) \(step)\n" }.joined(), commit: "Better \(step)")
            #expect(try await git.work().count == 2)
            let home = try await git.takeIn("All of step \(step)", asOne: true, by: CloudWorkshop.author)
            copy.homeTip = home.tip; copy.homeBranch = home.branch; copy.homeCommit = home.commit
            git = CopyGit(copy, environment: place.environment)
            #expect(place.read("a.txt") == (1...step).map { "line \($0) \(step)\n" }.joined())
            let work = try await git.work()
            #expect(work.isHome && !work.hasWork && work.files.isEmpty)
        }
        #expect(try await place.git(["log", "--format=%s"]) == "All of step 3\nAll of step 2\nAll of step 1\nBegin")
    }

    @Test("Where both changed the same lines nothing is changed, and the files are named")
    func conflicts() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        let git = try await place.copy(), copy = git.copy
        try await place.work(in: copy, "README.md", "from the session\n", commit: "Mine")
        try await place.commit("README.md", "from the owner\n", "Theirs")
        let before = try await place.git(["rev-parse", "HEAD"])
        await #expect(throws: CopyProblem.conflicts(["README.md"], with: "main")) { try await git.takeIn("x", asOne: false, by: CloudWorkshop.author) }
        await #expect(throws: CopyProblem.conflicts(["README.md"], with: "main")) { try await git.takeIn("x", asOne: true, by: CloudWorkshop.author) }
        #expect(try await place.git(["rev-parse", "HEAD"]) == before)
        #expect(try await place.git(["status", "--porcelain"]).isEmpty)
        // The session brings the other branch in, and leaves the merge open.
        let folder = URL(fileURLWithPath: copy.root)
        _ = try? await place.git(["merge", "-q", "main"], in: folder)
        do { _ = try await git.takeIn("x", asOne: false, by: CloudWorkshop.author); Issue.record("It committed a file with marks in it") } catch {
            #expect(error.localizedDescription.contains("A merge is not finished") && error.localizedDescription.contains("README.md"))
        }
        try await place.work(in: copy, "README.md", "from both\n")
        #expect(try await git.takeIn("Both", asOne: false, by: CloudWorkshop.author).branch == "main")
        #expect(place.read("README.md") == "from both\n")
    }

    @Test("A folder goes only when nothing in it can get lost, and a branch only when its work is elsewhere")
    func removing() async throws {
        let place = try await CloudWorkshop(); defer { place.remove() }
        func branches() async throws -> [String] { try await place.git(["branch", "--format=%(refname:short)"]).split(separator: "\n").map(String.init) }
        let one = try await place.copy("One", mark: "aaaaaa")
        try await place.work(in: one.copy, "a.txt", "a\n")
        await #expect(throws: AgentRuntimeError.self) { try await one.remove(evenWork: false, keepsBranch: false) }
        #expect(place.text("a.txt", in: one.copy) == "a\n")
        try await one.commitRest("Keep it", by: CloudWorkshop.author)
        try await one.remove(evenWork: false, keepsBranch: false)
        // Its commit is nowhere else, so the branch stays.
        #expect(!FileManager.default.fileExists(atPath: one.copy.root))
        #expect(try await branches() == ["claude/one-aaaaaa", "main"])
        let two = try await place.copy("Two", mark: "bbbbbb")
        try await place.work(in: two.copy, "b.txt", "b\n", commit: "b")
        _ = try await two.takeIn("b", asOne: false, by: CloudWorkshop.author)
        try await two.remove(evenWork: false, keepsBranch: false)
        #expect(try await branches() == ["claude/one-aaaaaa", "main"])
        // Thrown away: the last commit is told, so that it can still be found.
        let three = try await place.copy("Three", mark: "cccccc")
        try await place.work(in: three.copy, "c.txt", "c\n", commit: "c"); try await place.work(in: three.copy, "d.txt", "d\n")
        let tip = try #require(try await three.remove(evenWork: true, keepsBranch: false))
        #expect(try await branches() == ["claude/one-aaaaaa", "main"])
        #expect(try await place.git(["log", "-1", "--format=%s", tip]) == "c")
        // A folder that the owner took away by hand.
        let four = try await place.copy("Four", mark: "dddddd")
        try FileManager.default.removeItem(atPath: four.copy.root)
        try await four.remove(evenWork: false, keepsBranch: false)
        #expect(try await branches() == ["claude/one-aaaaaa", "main"])
        #expect(try await place.git(["worktree", "list"]).split(separator: "\n").count == 1)
    }

    @Test("What is stored can be read again, and what is not there yet is nothing")
    func storing() throws {
        var state = CopyState(author: CloudWorkshop.author)
        for index in 0..<3 {
            state.add(WorkCopy(id: "copy-\(index)", origin: "/x/atlas", root: "/c/\(index)", folder: "/c/\(index)", branch: "b", startBranch: nil, startCommit: "c", title: "T", provider: .codex, madeAt: Date(timeIntervalSince1970: 1)))
        }
        state.change("copy-1") { $0.session = "s"; $0.removedAt = Date(timeIntervalSince1970: 2) }
        #expect(state.copies.map(\.id) == ["copy-2", "copy-1", "copy-0"] && state["copy-1"]?.recordID == AgentSessionRecord.identifier(provider: .codex, nativeID: "s"))
        #expect(try JSONDecoder().decode(CopyState.self, from: JSONEncoder().encode(state)) == state)
        #expect(try JSONDecoder().decode(CopyState.self, from: Data("{}".utf8)) == CopyState())
        #expect(!GitAuthor(name: "Ada", email: "ada").isUsable && !GitAuthor(name: "A<b>", email: "a@b").isUsable && !GitAuthor(name: " ", email: "a@b").isUsable && CloudWorkshop.author.isUsable)
        #expect(CopyGit.plain("Größe & mehr") == "Gro-e---mehr" || CopyGit.plain("Größe & mehr").allSatisfy { $0.isASCII && !$0.isWhitespace })
        #expect(CopyGit.plain("../..") == "project" && CopyGit.plain("a/b") == "a-b")
    }
}
