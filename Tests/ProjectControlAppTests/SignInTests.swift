import Foundation
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// Signing in to a tool from here, the way its own console does it. The
/// stand-in (Tests/RuntimeFixtures/live-engine.py) plays the tool and the page:
/// no browser opens, and no real account is touched.
@MainActor @Suite("The window to sign in", .serialized)
struct SignInTests {
    @Test("Connecting brings up the window for each tool that nobody is signed in to, one after the other")
    func connect() async throws {
        let place = try await place(isConnected: false); defer { place.remove() }
        let center = place.model.center, workspace = place.model.workspace
        await place.model.sessions.connect()
        let first = try #require(center.signIn)
        #expect(first.provider == .claude && first.step == .asking)
        #expect(place.openedPages.isEmpty && place.logins == 0, "The browser opens with a click")
        first.cancel()
        #expect(center.signIn?.provider == .codex && center.signIn?.step == .asking)
        center.signIn?.cancel()
        #expect(center.signIn == nil)
        // The pages that need the tools still say it.
        #expect(AgentProvider.allCases.allSatisfy { workspace.signInProblem($0)?.hasPrefix("You are not signed in to") == true })
        await center.shutdown()
    }

    @Test("With both tools signed in, nothing asks")
    func quiet() async throws {
        let place = try await place([.claude: "plan", .codex: "plan"], isConnected: false); defer { place.remove() }
        await place.model.sessions.connect()
        #expect(place.model.center.signIn == nil && AgentProvider.allCases.allSatisfy { place.model.workspace.signInProblem($0) == nil })
        await place.model.center.shutdown()
    }

    @Test("A click opens the page, and the window closes by itself once the owner is done there", arguments: AgentProvider.allCases)
    func signsIn(provider: AgentProvider) async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, workspace = place.model.workspace
        var renewed: [AgentProvider] = []
        center.onSignedIn = { renewed.append($0) }
        center.withoutSignIn = [provider]
        center.openSignIn(provider)
        let signIn = try #require(center.signIn)
        #expect(signIn.step == .opening)
        #expect(await place.waitUntil { signIn.address != nil })
        // Claude Code opens the page itself.
        #expect(place.openedPages == (provider == .codex ? [signIn.address] : []))
        #expect(signIn.takesCode == (provider == .claude))
        signIn.openPage()
        #expect(place.openedPages.last == signIn.address)

        try place.approve(provider)
        #expect(await place.waitUntil { signIn.step == .done })
        #expect(center.signIn === signIn && place.returns == 1, "The owner sees that it worked")
        #expect(workspace.readiness[provider]?.authenticated == true && workspace.signInProblem(provider) == nil)
        #expect(workspace.state.auditLog?.last?.action == "Signed in to \(provider.displayName)")
        #expect(renewed == [provider] && center.withoutSignIn.isEmpty)
        #expect(await place.waitUntil { center.signIn == nil })
        await center.shutdown()
    }

    @Test("The code from the page works as well. A wrong one is explained, and the next try starts afresh")
    func code() async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center
        center.openSignIn(.claude)
        let signIn = try #require(center.signIn)
        #expect(await place.waitUntil { signIn.takesCode })
        signIn.code = "  "; signIn.useCode()
        #expect(!signIn.isCodeSent)
        signIn.code = "jalapeño"; signIn.useCode()
        #expect(await place.waitUntil { signIn.codeProblem == "This is not the code from the page. Copy it again." })
        #expect(!signIn.isCodeSent && signIn.takesCode)
        signIn.code = "wrong#code"; signIn.useCode()
        #expect(signIn.isCodeSent && signIn.codeProblem == nil)
        #expect(await place.waitUntil { signIn.step == .failed("That code wasn't accepted. Sign in again to get a new code.") })
        signIn.start()
        #expect(signIn.code.isEmpty && !signIn.isCodeSent)
        #expect(await place.waitUntil { signIn.takesCode })
        signIn.code = "right#code"; signIn.useCode()
        #expect(await place.waitUntil { signIn.step == .done })
        #expect(place.logins == 2)
        await center.shutdown()
    }

    @Test("Closing the window ends the sign-in, and one that was there stays", arguments: AgentProvider.allCases)
    func cancels(provider: AgentProvider) async throws {
        let place = try await place([provider: "plan"]); defer { place.remove() }
        let center = place.model.center
        for waits in [true, false] {
            center.openSignIn(provider)
            let signIn = try #require(center.signIn)
            if waits { #expect(await place.waitUntil { signIn.address != nil }) }
            signIn.cancel()
            #expect(center.signIn == nil)
        }
        // Another try is not in the way of the one before.
        center.openSignIn(provider)
        let last = try #require(center.signIn)
        #expect(await place.waitUntil { last.address != nil })
        try place.approve(provider)
        #expect(await place.waitUntil { last.step == .done })
        #expect(place.model.workspace.readiness[provider]?.authenticated == true)
        await center.shutdown()
    }

    @Test("What goes wrong is said in the window, and can be tried again")
    func failure() async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center
        place.executable = "/usr/bin/false"
        center.openSignIn(.claude)
        let signIn = try #require(center.signIn)
        #expect(await place.waitUntil { signIn.step == .failed("Claude Code ended the sign-in (exit 1).") })
        place.executable = nil
        signIn.start()
        #expect(await place.waitUntil { signIn.address != nil })
        // An account that is billed per use is not what this app works with.
        try place.approve(.claude, as: "console")
        #expect(await place.waitUntil { if case let .failed(reason) = signIn.step { reason.contains("Sign in with your Claude plan") } else { false } })
        #expect(center.signIn === signIn && place.model.workspace.signInProblem(.claude) != nil)
        await center.shutdown()
        #expect(center.signIn == nil)
    }

    @Test("Two tools get one window after the other. One that the owner asked for comes up in any case")
    func oneAtATime() async throws {
        let place = try await place([.claude: "plan", .codex: "plan"]); defer { place.remove() }
        let center = place.model.center, desk = center.desk
        await place.model.workspace.checkEngines()
        desk.choose(folders: [place.atlas]); desk.choose(tools: AgentProvider.allCases)
        desk.draft.text = " /login "
        #expect(desk.send().isEmpty && desk.draft.text.isEmpty && center.sessions.isEmpty)
        let first = try #require(center.signIn)
        // The same one again, and one that nothing needs.
        center.openSignIn(first.provider, asksFirst: true)
        #expect(center.signIn === first)
        first.cancel()
        let second = try #require(center.signIn)
        #expect(second.provider != first.provider && second.step == .asking)
        center.openSignIn(first.provider, asksFirst: true)
        second.cancel()
        #expect(center.signIn == nil)
        await center.shutdown()
    }
}

@MainActor @Suite("Prompts that wait for a sign-in", .serialized)
struct SignInPromptTests {
    @Test("A prompt stays in the conversation until the owner has signed in, and then goes out by itself", arguments: AgentProvider.allCases)
    func waits(provider: AgentProvider) async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.lacksSignIn })
        #expect(center.signIn?.provider == provider && center.signIn?.step == .asking && place.logins == 0)
        #expect(session.waiting.count == 1 && session.draft.isEmpty && !session.isWorking && session.problem == nil)
        #expect(session.activity == .needsAnswer && session.waitingFor == "Needs you to sign in" && session.isListed)
        let window = try #require(center.signIn)
        #expect(center.isAwaited(window))
        #expect(place.prompts.isEmpty, "Nothing left the app")
        // What is written meanwhile waits behind it.
        session.send(text: "second")
        #expect(await place.waitUntil { session.lacksSignIn && session.waiting.count == 2 })

        center.openSignIn(provider)
        let signIn = try #require(center.signIn)
        #expect(await place.waitUntil { signIn.address != nil })
        try place.approve(provider)
        #expect(await place.waitUntil { place.prompts == ["hello", "second"] && !session.isWorking && session.waiting.isEmpty })
        #expect(session.result?.outcome == .finished && !session.lacksSignIn && session.lastAnswer?.isEmpty == false)
        #expect(session.prompts == ["hello", "second"])
        await center.shutdown()
    }

    @Test("Every session that waits goes on after one sign-in")
    func several() async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center
        let sessions = [center.new(.codex, in: place.atlas), center.new(.codex, in: place.root.appendingPathComponent("harbor").path), center.new(.claude, in: place.atlas)]
        for session in sessions { session.send(text: "hello") }
        #expect(await place.waitUntil { sessions.allSatisfy(\.lacksSignIn) })
        #expect(center.sessions.allSatisfy { $0.activity == .needsAnswer })
        for _ in 0..<2 {
            let signIn = try #require(center.signIn)
            signIn.start()
            #expect(await place.waitUntil { signIn.address != nil })
            try place.approve(signIn.provider)
            #expect(await place.waitUntil { center.signIn !== signIn })
        }
        #expect(await place.waitUntil { sessions.allSatisfy { $0.result?.outcome == .finished } })
        #expect(center.signIn == nil && place.prompts.count == 3)
        await center.shutdown()
    }

    @Test("Without signing in the prompt comes back to where it was written", arguments: [false, true])
    func takesBack(one: Bool) async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.lacksSignIn })
        center.signIn?.cancel()
        #expect(session.lacksSignIn && session.waiting.count == 1, "The card stays until the owner decides")
        if one { session.withdraw(try #require(session.waiting.first).id) } else { session.postponeSignIn() }
        #expect(!session.needsOwner && session.draft.text == "hello" && session.waiting.isEmpty && session.isBlank)
        // Nothing goes out later either.
        try place.sign(in: .claude)
        await center.lookForSignIns()
        #expect(place.model.workspace.readiness[.claude]?.authenticated == true && session.draft.text == "hello" && place.prompts.isEmpty)
        await center.shutdown()
    }

    @Test("/login opens the window from a session, and is no prompt")
    func command() async throws {
        let place = try await place([.claude: "plan"]); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        session.send(text: "/login")
        #expect(session.isBlank && session.draft.isEmpty && center.signIn?.step == .opening)
        center.signIn?.cancel()
        #expect(!SignIn.isCommand("/login now") && !SignIn.isCommand("login") && SignIn.isCommand("\n/login "))
        await center.shutdown()
    }

    @Test("A sign-in that the tool does not take any more: what it did nothing for is back in the field, and never goes out twice by itself", arguments: AgentProvider.allCases)
    func refused(provider: AgentProvider) async throws {
        let place = try await place([provider: "expired"]); defer { place.remove() }
        let center = place.model.center, workspace = place.model.workspace, session = center.new(provider, in: place.atlas)
        await workspace.checkEngines()
        #expect(workspace.signInProblem(provider) == nil, "The tool itself takes it for a good one")
        session.isOnScreen = true
        session.send(text: "hello")
        #expect(await place.waitUntil { session.lacksSignIn })
        #expect(session.result?.outcome == .failed && session.draft.text == "hello" && session.waiting.isEmpty)
        #expect(SignInCard.detail(session).contains("it is back where you typed it"))
        #expect(workspace.signInProblem(provider) == "\(provider.displayName) does not take your sign-in any more.")
        #expect(center.signIn?.provider == provider && center.signIn?.step == .asking)
        let window = try #require(center.signIn)
        #expect(!center.isAwaited(window))

        let native = session.nativeID
        center.openSignIn(provider)
        let signIn = try #require(center.signIn)
        #expect(await place.waitUntil { signIn.address != nil })
        try place.approve(provider)
        #expect(await place.waitUntil { center.signIn == nil })
        #expect(!session.needsOwner && workspace.signInProblem(provider) == nil && place.prompts == ["hello"])
        session.send()
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(session.nativeID == native && session.lastAnswer == "Hello from the fixture" && place.prompts == ["hello", "hello"])
        await center.shutdown()
    }

    @Test("After work that broke off in the middle the owner says how to go on")
    func brokeOff() async throws {
        let place = try await place([.codex: "expired"]); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas)
        session.send(text: "permission")
        #expect(await place.waitUntil { !session.requests.isEmpty })
        session.answer(try #require(session.requests.first), .allow)
        #expect(await place.waitUntil { session.lacksSignIn })
        #expect(center.signIn == nil, "Nobody is looking at this session")
        #expect(session.draft.isEmpty && session.activity == .needsAnswer, "It was worked on, so it is not simply sent again")
        // What the owner types meanwhile is not something that came back.
        session.draft.text = "go on"
        #expect(SignInCard.detail(session).contains("tell it to go on"))
        session.draft.text = ""
        try place.sign(in: .codex)
        try await center.finishSignIn(.codex)
        #expect(!session.needsOwner && place.prompts == ["permission"])
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        await center.shutdown()
    }

    /// The tool has read it: it stands in its own record.
    private static func isSent(_ entry: TimelineEntry) -> Bool {
        if case let .prompt(prompt) = entry.content { prompt.delivery == .sent } else { false }
    }

    @Test("A refusal that is reported twice gives the prompt back once")
    func refusedTwice() async throws {
        let place = try await place([.claude: "plan"]); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        session.send(text: "hang")
        #expect(await place.waitUntil { session.phase.isWorking && session.timeline.entries.contains(where: Self.isSent) })
        session.receive(.entry(TimelineEntry(id: "end", date: Date(), content: .turnEnd(TimelineTurnEnd(.failed, message: "Login expired")))))
        session.receive(.signedOut([]))
        session.receive(.signedOut([]))
        #expect(session.draft.text == "hang" && session.lacksSignIn)
        #expect(SignInCard.detail(session).contains("it is back where you typed it"))
        await center.shutdown()
    }

    @Test("Another prompt after a refused one tries the sign-in again")
    func triesAgain() async throws {
        let place = try await place([.claude: "expired"]); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.lacksSignIn })
        // Signed in with the tool itself: it says the same as before, so only
        // using it can tell.
        try place.sign(in: .claude)
        session.send()
        #expect(!session.lacksSignIn && session.draft.isEmpty)
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(place.model.workspace.signInProblem(.claude) == nil && place.prompts.count == 2)
        await center.shutdown()
    }
}

@MainActor @Suite("A sign-in and the rest of the app", .serialized)
struct SignInMoreTests {
    @Test("A sign-in made elsewhere is noticed when the owner comes back", arguments: AgentProvider.allCases)
    func elsewhere(provider: AgentProvider) async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, session = center.new(provider, in: place.atlas)
        session.send(text: "hello")
        #expect(await place.waitUntil { center.signIn?.step == .asking })
        let start = Date()
        await center.lookForSignIns(now: start)
        #expect(session.lacksSignIn && center.signIn != nil)
        try place.sign(in: provider)
        await center.lookForSignIns(now: start.addingTimeInterval(3))
        #expect(session.lacksSignIn, "Not at every click on the window")
        await center.lookForSignIns(now: start.addingTimeInterval(30))
        #expect(center.signIn?.provider != provider)
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(place.logins == 0 && place.prompts == ["hello"])
        await center.shutdown()
    }

    @Test("Writing in a session finds out that nobody is signed in, without a window in between")
    func whileWriting() async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, session = center.new(.claude, in: place.atlas)
        await place.model.workspace.checkEngines()
        place.forgetLog()
        for _ in 0..<5 { session.prepare(); try await Task.sleep(for: .milliseconds(60)) }
        #expect(await place.waitUntil { place.startedSessions.count == 1 })
        try await Task.sleep(for: .milliseconds(200)); session.prepare(); try await Task.sleep(for: .milliseconds(200))
        #expect(place.startedSessions.count == 1, "Not once for every key")
        #expect(center.signIn == nil && session.isBlank && place.model.workspace.signInProblem(.claude) != nil)
        try place.sign(in: .claude)
        session.send(text: "hello")
        #expect(await place.waitUntil { session.result?.outcome == .finished })
        #expect(await place.waitUntil { place.model.workspace.signInProblem(.claude) == nil }, "It took a prompt, so the notice goes")
        await center.shutdown()
    }

    @Test("Closing the app ends a sign-in, and what waited for it is there again")
    func shutdown() async throws {
        let place = try await place(); defer { place.remove() }
        let center = place.model.center, session = center.new(.codex, in: place.atlas), other = center.new(.claude, in: place.atlas)
        center.desk.recall()
        session.send(text: "for later"); other.send(text: "and this")
        #expect(await place.waitUntil { session.lacksSignIn && other.lacksSignIn })
        center.signIn?.cancel()
        while let signIn = center.signIn, signIn.provider != .codex { signIn.cancel() }
        center.openSignIn(.codex)
        #expect(await place.waitUntil { center.signIn?.address != nil })
        await center.shutdown()
        #expect(center.signIn == nil && place.told("account/login/cancel") == 1 && place.prompts.isEmpty)
        let next = place.newModel()
        try await next.open(place.store)
        next.center.desk.recall()
        #expect(next.center.desk.draft.text == "for later\n\nand this")
    }

    @Test("A question to the Manager that nobody took is there to be asked again, and its tool starts anew", arguments: AgentProvider.allCases)
    func manager(provider: AgentProvider) async throws {
        let place = try await place(engine: .lists); defer { place.remove() }
        place.environment["FIXTURE_WORKSPACE"] = place.folder.appendingPathComponent("planning").path
        let center = place.model.center, workspace = place.model.workspace
        workspace.newPlan(projectID: nil, provider: provider)
        let conversation = try #require(workspace.selectedConversationID)
        // The first time nobody is signed in, the second time it only looks so.
        for account in ["expired", "plan"] {
            #expect(await workspace.send("What next?", conversationID: conversation, model: nil))
            #expect(await place.waitUntil { center.signIn?.step == .asking })
            #expect(workspace.returnedQuestion == .init(conversationID: conversation, text: "What next?") && workspace.error == nil)
            workspace.returnedQuestion = nil
            let signIn = try #require(center.signIn)
            #expect(!center.isAwaited(signIn))
            place.engine = .sessions
            signIn.start()
            #expect(await place.waitUntil { signIn.address != nil })
            place.engine = .lists
            try place.approve(provider, as: account)
            #expect(await place.waitUntil { center.signIn == nil })
        }
        #expect(workspace.runtime.runs.map(\.status) == [.failed, .failed], "Nothing is asked twice by itself")
        #expect(await workspace.send("What next?", conversationID: conversation, model: nil))
        #expect(await place.waitUntil { workspace.runtime.runs.last?.status == .succeeded })
        #expect(workspace.runtime.messages.map(\.role) == ["user", "user", "user", "assistant"] && workspace.signInProblem(provider) == nil)
        // Another account from here on: the tool that ran keeps the old one.
        try place.sign(in: provider, as: "expired")
        #expect(await workspace.send("And then?", conversationID: conversation, model: nil))
        #expect(await place.waitUntil { workspace.runtime.runs.count == 4 && workspace.runtime.runs.last?.status == .failed })
        await center.shutdown(); await workspace.shutdown()
    }
}

@MainActor
private func place(_ accounts: [AgentProvider: String] = [:], engine: TestPlace.Engine = .sessions, isConnected: Bool = true) async throws -> TestPlace {
    let place = try await TestPlace(engine)
    try FileManager.default.createDirectory(at: place.accounts, withIntermediateDirectories: true)
    place.environment["FIXTURE_ACCOUNTS"] = place.accounts.path
    for (provider, account) in accounts { try place.sign(in: provider, as: account) }
    await place.model.addApprovedRoots([place.root])
    place.model.center.update { $0.trustedFolders = [FolderTrust.canonical(place.root.path)] }
    if isConnected { await place.model.workspace.setEngineAccess(true) }
    place.forgetLog()
    return place
}

private extension TestPlace {
    var accounts: URL { folder.appendingPathComponent("accounts", isDirectory: true) }
    /// Somebody signs in with the tool itself.
    func sign(in provider: AgentProvider, as account: String = "plan") throws { try Data(account.utf8).write(to: accounts.appendingPathComponent(provider.rawValue)) }
    /// The owner is done on the page in their browser.
    func approve(_ provider: AgentProvider, as account: String = "plan") throws {
        try Data(account.utf8).write(to: accounts.appendingPathComponent(provider.rawValue + "-page"), options: .atomic)
    }
    func told(_ method: String) -> Int { heard("in").count { $0["method"].stringValue == method } }
    /// How often a tool was asked to sign somebody in.
    var logins: Int {
        told("account/login/start") + heard("start").count { ($0["args"].arrayValue ?? []).compactMap(\.stringValue) == ["auth", "login"] }
    }
}
