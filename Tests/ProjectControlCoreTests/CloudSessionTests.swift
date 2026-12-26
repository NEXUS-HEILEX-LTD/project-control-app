import Foundation
import Testing
@testable import ProjectControlCore

@Suite("What is known of a session in the cloud")
struct CloudSessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func session(_ provider: AgentProvider = .claude) -> CloudSession {
        CloudSession(provider: provider, folder: "/code/atlas", repository: CloudRepository(remote: "git@github.com:example/atlas.git")!, title: "Fix it", branch: "claude/fix-abc234", startedAt: start)
    }
    private func commit(_ message: String, at date: Date, id: String = String(repeating: "a", count: 40)) -> CloudCommit {
        CloudCommit(id: id, date: date, subject: "A step", message: message)
    }
    private func news(_ commits: [CloudCommit], tip: String = "b") -> CloudNews {
        CloudNews(branch: "claude/fix-abc234", tip: String(repeating: tip, count: 40), base: String(repeating: "0", count: 40), count: commits.count, commits: commits,
            files: [CloudFile(path: "a.swift", added: 3, removed: 1), CloudFile(path: "logo.png", added: nil, removed: nil)])
    }

    @Test("Only a repository on github.com is one that a cloud can use", arguments: [
        ("https://github.com/example/atlas.git", "example/atlas"), ("https://github.com/example/atlas", "example/atlas"), ("https://github.com/example/atlas/", "example/atlas"),
        ("https://someone@GitHub.com/example/atlas.js.git", "example/atlas.js"), ("git@github.com:example/atlas.git", "example/atlas"), ("ssh://git@github.com/example/atlas.git", "example/atlas"),
        ("ssh://git@ssh.github.com:443/example/atlas.git", "example/atlas"), ("git@github.com:/example/atlas", "example/atlas"),
        ("https://gitlab.com/example/atlas.git", nil), ("https://github.com.example.net/example/atlas", nil), ("git@work:example/atlas.git", nil), ("/srv/git/atlas.git", nil), ("file:///srv/github.com/a/b", nil),
        ("https://github.com/example", nil), ("https://github.com/example/atlas/tree/main", nil), ("https://github.com/example/..", nil), ("https://github.com/exa mple/atlas", nil),
        ("https://github.com/example/atlas?x=1", "example/atlas"), ("git@github.com:example/$(touch x)", nil), ("", nil)
    ] as [(String, String?)])
    func repositories(remote: String, shown: String?) { #expect(CloudRepository(remote: remote)?.shown == shown) }

    @Test("A branch is named after the work, and only with letters that Git and a shell take")
    func branches() {
        #expect(CloudBrief.branch(for: "Fix the Login-Page, please!", .claude, mark: "abc234") == "claude/fix-the-login-page-please-abc234")
        #expect(CloudBrief.branch(for: "Naïve manœuvre", .codex, mark: "abc234") == "codex/naive-man-uvre-abc234")
        #expect(CloudBrief.branch(for: "修复登录", .claude, mark: "abc234") == "claude/work-abc234")
        #expect(CloudBrief.branch(for: "'; rm -rf /; '", .claude, mark: "abc234") == "claude/rm-rf-abc234")
        #expect(CloudBrief.branch(for: String(repeating: "long ", count: 40), .claude).count < 60)
        #expect(CloudBrief.branch(for: "Same", .claude) != CloudBrief.branch(for: "Same", .claude))
        for name in ["claude/fix-abc234", "feature/café", "v1.0"] { #expect(CloudGit.isBranch(name)) }
        for name in ["", "-x", "--upload-pack=x", "a b", "a..b", "a:b", "a^", "a\u{202E}b", "/a", "a/", "a.lock", "@", "a@{1}", "a\nb", "a*"] { #expect(!CloudGit.isBranch(name), "\(name)") }
    }

    @Test("The first prompt begins with the owner's words and says how to report")
    func prompts() {
        let prompt = CloudBrief.prompt("Fix the login page", branch: "claude/fix-abc234", from: "origin/feature")
        #expect(prompt.hasPrefix("Fix the login page\n"))
        #expect(prompt.contains("on the branch `claude/fix-abc234`. Make that branch from `origin/feature`") && prompt.contains("STATUS: NEEDS ME") && prompt.contains("no pull request"))
        // What the tools would take for something else is told as words.
        for text in ["session_01HJKLMNOPQRSTUVWXYZ", "cse_01HJKLMNOPQRSTUVWXYZ please", "https://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ", "-p", "/review", "--print", "- first point"] {
            #expect(CloudBrief.prompt(text, branch: "x").hasPrefix("Do this: \(text)"), "\(text)")
            #expect(CloudBrief.answer(text).hasPrefix("Do this: "))
        }
        #expect(CloudBrief.answer("Take the first name").hasPrefix("Take the first name\n") && CloudBrief.answer("x").contains("STATUS line"))
    }

    @Test("A session's ID is read whole, and its page is made from it alone")
    func addresses() {
        let id = "session_01HJKLMNOPQRSTUVWXYZ"
        #expect(CloudAddress.session(from: " \(id)\n") == id)
        #expect(CloudAddress.session(from: "https://claude.ai/code/\(id)?from=cli&m=0") == id)
        #expect(CloudAddress.session(from: "claude.ai/code/cse_01HJKLMNOPQRSTUVWXYZ") == "cse_01HJKLMNOPQRSTUVWXYZ")
        for text in ["https://claude.ai.example.net/code/\(id)", "https://claude.ai/chat/\(id)", "session_short", "session_01HJKLMN'; x", "", "https://example.net/?u=claude.ai/code/\(id)"] { #expect(CloudAddress.session(from: text) == nil, "\(text)") }
        #expect(CloudAddress.sessions(in: "see \(id), \(id) and mysession_01HJKLMNOPQRSTUVWXYZ, cse_0123456789ab.") == [id, "cse_0123456789ab"])
        #expect(CloudAddress.page(.claude, id).absoluteString == "https://claude.ai/code/\(id)")
        #expect(CloudAddress.page(.claude, "session_x/../../evil").absoluteString == "https://claude.ai/code")
        #expect(CloudAddress.page(.codex, UUID().uuidString).absoluteString == "https://chatgpt.com/codex")
    }

    @Test("What it writes in its commits says how far it is")
    func reports() {
        var one = session()
        #expect(one.record(now: start).activity == .working && one.record(now: start).isInCloud)
        one.began(as: "session_01HJKLMNOPQRSTUVWXYZ")
        #expect(one.state == .working)
        one.take(news([commit("Looked around.", at: start.addingTimeInterval(60))]), now: start.addingTimeInterval(90))
        #expect(one.state == .working && one.words == "A step" && one.newsAt == start.addingTimeInterval(60))
        #expect(one.added == 3 && one.removed == 1 && one.files == 2 && one.commits == 1)
        one.take(news([commit("Which one?\n\nSTATUS: NEEDS ME - the name of the file\n\nCo-Authored-By: Claude <x@example.invalid>", at: start.addingTimeInterval(120))], tip: "c"), now: start.addingTimeInterval(150))
        #expect(one.state == .needsOwner && one.record().activity == .needsAnswer && one.record().waitingFor == "the name of the file")
        // The same news again changes nothing.
        let before = one
        one.take(news([commit("Which one?\n\nSTATUS: NEEDS ME - the name of the file", at: start.addingTimeInterval(120))], tip: "c"), now: start.addingTimeInterval(200))
        #expect(one == before)
        // After an answer it works, whatever was pushed before that.
        one.asked(now: start.addingTimeInterval(300))
        #expect(one.state == .working && one.words.isEmpty)
        one.take(news([commit("STATUS: NEEDS ME - still the name", at: start.addingTimeInterval(299))], tip: "d"), now: start.addingTimeInterval(310))
        #expect(one.state == .working)
        one.take(news([commit("STATUS: DONE - all of it is there", at: start.addingTimeInterval(400))], tip: "e"), now: start.addingTimeInterval(410))
        #expect(one.state == .done && one.words == "all of it is there" && one.record().activity == .finished)
        // It may be gone on with on its own page, so it is looked at for a while.
        #expect(one.pause(now: start.addingTimeInterval(500)) == 600 && one.pause(now: start.addingTimeInterval(4_100)) == nil)
        one.asked(now: start.addingTimeInterval(500))
        one.take(news([commit("STATUS: GO ON - the tests are left", at: start.addingTimeInterval(600))], tip: "f"), now: start.addingTimeInterval(610))
        #expect(one.state == .paused && one.record().waitingFor == "It can go on")
        // It may be answered on its own page, so it is still looked at.
        #expect(one.pause(now: start.addingTimeInterval(700)) == 600 && one.pause(now: start.addingTimeInterval(2 * 86_400)) == 3_600)
        // The answer is here before the tool has said that the words arrived.
        one.take(news([commit("STATUS: DONE - it was quick", at: start.addingTimeInterval(740))], tip: "g"), now: start.addingTimeInterval(745))
        one.asked(now: start.addingTimeInterval(720))
        #expect(one.state == .done && one.words == "it was quick" && one.askedAt == start.addingTimeInterval(720))
    }

    @Test("A date that cannot be is not believed, and the tool's own word counts more than a commit")
    func dates() {
        var one = session()
        one.began(as: "session_01HJKLMNOPQRSTUVWXYZ")
        one.take(news([commit("STATUS: DONE", at: start.addingTimeInterval(99_999))]), now: start.addingTimeInterval(60))
        #expect(one.newsAt == start.addingTimeInterval(60))
        var watched = session(.codex)
        watched.began(as: UUID().uuidString)
        watched.take(news([commit("STATUS: DONE", at: start.addingTimeInterval(30))]), isWatched: true, now: start.addingTimeInterval(60))
        #expect(watched.state == .working && watched.commits == 1)
        // It falls silent: the app was closed, or the line to it broke.
        var silent = watched
        silent.take(news([commit("STATUS: DONE", at: start.addingTimeInterval(30))]), now: start.addingTimeInterval(90))
        #expect(silent.state == .done && silent.newsAt == start.addingTimeInterval(30))
        // It ended the turn itself, and asked something in its last words.
        watched.told(WorkReport(.needsOwner, "which one?"), else: "", over: true, now: start.addingTimeInterval(80))
        watched.take(news([commit("STATUS: DONE", at: start.addingTimeInterval(30))]), now: start.addingTimeInterval(90))
        #expect(watched.state == .needsOwner && watched.words == "which one?")
        // What it is told next is not answered by that old commit.
        watched.asked(now: start.addingTimeInterval(100))
        watched.take(news([commit("STATUS: DONE", at: start.addingTimeInterval(30))]), now: start.addingTimeInterval(110))
        #expect(watched.state == .working)
    }

    @Test("The commit's link gives a lost ID back")
    func lostID() {
        var one = session()
        one.interrupted()
        #expect(one.state == .unclear && one.nativeID == nil && one.record().activity == .needsAnswer)
        one.take(news([commit("Begun.\n\nhttps://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ", at: start.addingTimeInterval(30))]), now: start.addingTimeInterval(60))
        #expect(one.nativeID == "session_01HJKLMNOPQRSTUVWXYZ" && one.state == .working)
        #expect(commit("Begun.\n\nCo-Authored-By: X <x@example.invalid>\nhttps://claude.ai/code/session_01HJKLMNOPQRSTUVWXYZ\nSTATUS: DONE", at: start).words == "Begun.")
    }

    @Test("Silence is said once, and it looks less and less often")
    func silence() {
        var one = session()
        one.began(as: "session_01HJKLMNOPQRSTUVWXYZ")
        #expect(one.pause(now: start.addingTimeInterval(60)) == 60)
        let later = start.addingTimeInterval(CloudSession.silence + 60)
        #expect(one.isSilent(now: later) && one.record(now: later).activity == .needsAnswer && one.pause(now: later) == 600)
        one.silenceKnownAt = later
        #expect(one.record(now: later).activity == .past)
        #expect(one.pause(now: start.addingTimeInterval(3 * 86_400)) == 3_600 && one.pause(now: start.addingTimeInterval(30 * 86_400)) == nil)
        one.asked(now: later)
        #expect(one.record(now: later).activity == .working)
    }

    @Test("It is stored without the prompts, and an older store is read")
    func storage() throws {
        var state = CommandState(), one = session()
        one.began(as: "session_01HJKLMNOPQRSTUVWXYZ", notes: ["Branch x is not on GitHub"])
        state.cloud.keep([one]); state.cloud.agree(to: .claude)
        let data = try JSONEncoder().encode(state), read = try JSONDecoder().decode(CommandState.self, from: data)
        #expect(read == state && read.cloud.sessions == [one] && read.cloud.hasAgreed(to: .claude) && !read.cloud.hasAgreed(to: .codex))
        #expect(try JSONDecoder().decode(CommandState.self, from: Data("{}".utf8)).cloud == CloudState())
        // A long list loses the old ones that are over, and never one that works.
        var done = session(); done.change(to: .done)
        var cloud = CloudState()
        cloud.keep((0..<CloudState.maximumSessions).map { _ in done } + [one, done])
        #expect(cloud.sessions.count == CloudState.maximumSessions + 1 && cloud.sessions.last == one)
    }

    @Test("Words of others are shown as they are")
    func words() {
        var one = session()
        one.change(to: .failed, "\u{1B}[31mno\u{202E}\u{1B}[0m " + String(repeating: "x", count: 5_000))
        #expect(!one.words.contains("\u{1B}") && !one.words.contains("\u{202E}") && one.words.count <= 1_001)
        #expect(CloudGit.commits("\u{1e}\(String(repeating: "a", count: 40))\u{0}1800000000\u{0}Sub\u{202E}ject\u{0}Body\n\u{1e}broken").map(\.subject) == ["Sub\\u{202E}ject"])
        #expect(CloudGit.files("3\t1\ta b.swift\u{0}-\t-\tlogo.png\u{0}") == [CloudFile(path: "a b.swift", added: 3, removed: 1), CloudFile(path: "logo.png", added: nil, removed: nil)])
    }
}
