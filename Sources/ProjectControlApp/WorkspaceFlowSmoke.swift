import AppKit
import ProjectControlCore

/// Which step of the check did not go as it should.
private struct FlowFailure: Error {
    let step: String
    init(_ step: String) { self.step = step }
}

extension PortfolioModel {
    /// Goes once through what the owner does here, with stand-ins for both
    /// tools: lists sessions, works in one of each tool on a task, asks the
    /// Manager, gives a command to all projects, on this Mac and in the cloud,
    /// plans a task, and counts tokens where the build can.
    /// Reachable only with the validated, private, temporary audit
    /// configuration.
    func runWorkspaceFlowSmoke() async -> String {
        do { try await checkWorkspaceFlow(); return "workspace-flow-passed" }
        catch { return (error as? FlowFailure)?.step ?? "failed: \(error.localizedDescription)" }
    }

    private func checkWorkspaceFlow() async throws {
        guard AppDistribution.allowsFixtureEngines,
            let repository = UIAuditLaunchConfiguration.existingArtifact(.repository) else { throw FlowFailure("invalid-audit") }
        let fixtures = repository.deletingLastPathComponent()
        workspace.planningFolder = fixtures.appendingPathComponent("planning", isDirectory: true)
        await scan(approvedRoots: [fixtures])
        guard let project = projects.first(where: { $0.displayName == repository.lastPathComponent }) else { throw FlowFailure("discovery-failed") }

        // The session list is a choice of its own: it works while neither tool
        // may be given work, and puts the running session on its project.
        try use(fixtures.appendingPathComponent("coding-engine.py"))
        await sessions.setEnabled(true)
        for provider in AgentProvider.allCases where sessions.catalog.sources[provider]?.status != .ok {
            throw FlowFailure("session-list-failed: \(provider.rawValue) \(SessionText.problem(sessions.catalog.sources[provider], provider: provider) ?? "not listed")")
        }
        guard let running = sessions.today.working.first, sessions.project(for: running) == project.id,
            sessions.today.projects.first?.id == project.id else { throw FlowFailure("session-matching-failed") }

        workspace.state.preferences.engineAccessEnabled = true
        guard workspace.save(planning: workspace.planning, state: workspace.state) else { throw FlowFailure("consent-save-failed") }
        try use(fixtures.appendingPathComponent("live-engine.py"))
        for provider in AgentProvider.allCases {
            do { try await checkSession(provider, in: repository.path, of: project.id, isFirst: provider == AgentProvider.allCases.first) }
            catch let failure as FlowFailure { throw FlowFailure("\(provider.rawValue)-\(failure.step)") }
        }
        try await checkKeys()
        let talk = try await checkManager()
        try await checkCommandToAll(in: talk)
        try use(fixtures.appendingPathComponent("cloud-engine.py"))
        try FileManager.default.moveItem(at: fixtures.appendingPathComponent("trusted.json"), to: fixtures.appendingPathComponent("claude/.claude.json"))
        try await checkCloud()
        await center.shutdown()
        guard center.sessions.isEmpty else { throw FlowFailure("shutdown-failed") }

        try use(fixtures.appendingPathComponent("coding-engine.py"))
        try await checkPlans()
        if workspace.hasTokenCounter { try await checkUsage(of: project.id) }
    }

    /// Both stand-ins play Codex and Claude Code.
    private func use(_ fixture: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: fixture.path),
            (try? fixture.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw FlowFailure("missing-fixture") }
        workspace.state.preferences.codexExecutable = fixture.path
        workspace.state.preferences.claudeExecutable = fixture.path
    }

    private func checkSession(_ provider: AgentProvider, in folder: String, of project: ProjectID, isFirst: Bool) async throws {
        let task = PlanningTask(projectID: project, title: "Fixture task for \(provider.displayName)", acceptanceCriteria: ["Review the result"])
        workspace.change([.upsertTask(task)])
        func status() -> PlanningTaskStatus? { workspace.planning.tasks.first { $0.id == task.id }?.status }

        let session = center.begin(task, with: provider, in: folder)
        show(session)
        guard session.draft.text.contains(task.title), status() == .todo || status() == .backlog else { throw FlowFailure("task-draft-failed") }
        session.draft.text = "permission"
        session.send()
        if isFirst {
            // Nothing runs in a folder before the owner says that they trust it.
            try await wait("trust-question-failed") { session.asksTrust }
            guard session.nativeID == nil, sessions.today.needsAnswer.contains(where: { $0.id == session.recordID }) else { throw FlowFailure("trust-order-failed") }
            session.decideTrust(true)
        }
        try await wait("permission-failed: \(session.problem ?? "no question")") { !session.requests.isEmpty }
        guard let request = session.requests.first, case .permission = request.content, status() == .inProgress,
            sessions.today.needsAnswer.contains(where: { $0.id == session.recordID }), sessions.project(in: folder, id: session.recordID)?.id == project
        else { throw FlowFailure("waiting-session-failed") }
        session.answer(request, .allow)
        try await wait("answer-failed") { session.result?.outcome == .finished }
        guard session.lastAnswer == "Done." else { throw FlowFailure("result-failed") }
        guard status() == .review else { throw FlowFailure("review-transition-failed") }
        let record = SessionRunObservation.sessionID(recordID: session.recordID)
        try await wait("record-failed") { projects.first { $0.id == project }?.sessions.first { $0.id == record }?.lifecycle == .succeeded }

        session.send(text: "question")
        try await wait("question-failed") { !session.requests.isEmpty }
        guard let asked = session.requests.first, case let .questions(questions) = asked.content, let question = questions.first else { throw FlowFailure("question-card-failed") }
        session.answer(asked, .answers([question.id: ["First"]]))
        try await wait("question-answer-failed") { session.result?.outcome == .finished }

        session.send(text: "hang")
        try await wait("long-turn-failed") { session.phase.isWorking }
        session.stop()
        try await wait("stop-failed") { session.result?.outcome == .stopped }

        // A tool that breaks down says so, and the next prompt starts it again.
        session.send(text: "crash")
        try await wait("crash-failed") { session.result?.outcome == .failed }
        session.send(text: "hello")
        try await wait("restart-failed: \(session.problem ?? "no answer")") { session.result?.outcome == .finished }
        guard center.handOver(session).draft.text.contains("hello") else { throw FlowFailure("handover-failed") }
    }

    /// The Manager is a conversation: it looks into the projects and says what it
    /// found there, and what it is told to have done stands below it as a plan.
    /// Returns the conversation.
    private func checkManager() async throws -> LiveSession {
        showManager()
        // As its page does when it appears. In a hidden app that may take long.
        guard let fleet, case let talk = fleet.managers.show(about: nil), openManager === talk, talk.isBlank, openSession == nil else { throw FlowFailure("manager-conversation-failed") }
        func say(_ words: String) { talk.draft.text = words; talk.send() }
        say("Which of my projects have to do with workspace fixture?")
        // Something shows at once, long before there is an answer.
        guard talk.isWorking, talk.draft.isEmpty, talk.prompts.count == 1 else { throw FlowFailure("manager-silent") }
        try await wait("manager-answer-failed: \(talk.problem ?? "no answer")") { talk.result?.outcome == .finished && !talk.isWorking }
        let named = ManagerAnswer.projects(in: talk.lastAnswer ?? "", among: fleet.managers.names)
        guard named.count == projects.count, let asked = talk.lastPromptID, ManagerProgress.rows(talk, after: asked).count > 1 else { throw FlowFailure("manager-search-failed: \(talk.lastAnswer ?? "no answer")") }

        say("Finish all projects that have not reached a first release")
        try await wait("manager-plan-failed: \(talk.problem ?? "no plan")") { fleet.orders.first?.step == .planned }
        guard let order = fleet.orders.first, order.conversation == talk.manages?.conversation, order.chosen.count == projects.count - 1 else { throw FlowFailure("manager-plan-projects-failed") }
        // The Manager could read in folders that nobody trusts yet. So the owner
        // looks at this plan first, and a word does not start it.
        say("start it")
        try await wait("manager-word-failed") { fleet[order: order.id]?.asks != nil }
        guard fleet.missions.isEmpty, talk.prompts.count == 3 else { throw FlowFailure("manager-began-without-consent") }
        fleet.drop(order.id)
        return talk
    }

    /// The projects without a version begin together and go on until they are
    /// done; the one that has one is left out. Home's line goes on with the
    /// conversation `talk`.
    private func checkCommandToAll(in talk: LiveSession) async throws {
        open(.home)
        center.desk.chooseAll()
        guard center.desk.isForAll, let fleet else { throw FlowFailure("command-line-failed") }
        // The session that the other stand-in listed is over, and how busy this
        // Mac is does not count.
        await sessions.refresh()
        fleet.room = { MacRoom(memory: 16 << 30, processors: 8) }
        fleet.give(["repository", "atlas", "harbor"].map { $0 + ": go on, done" }.joined(separator: "; "))
        try await wait("command-plan-failed: \(fleet.orders.first.map { "\($0.step)" } ?? "no order")") { fleet.orders.first?.step == .planned }
        guard let order = fleet.orders.first, order.chosen.count == projects.count - 1, order.plan?.left.map(\.name) == ["lantern"], fleet.missions.isEmpty else { throw FlowFailure("command-projects-failed") }
        guard order.conversation == talk.manages?.conversation else { throw FlowFailure("command-conversation-failed") }
        fleet.edit(order.id) { $0.trustsFolders = true }
        fleet.start(order.id)
        guard let mission = fleet.missions.first, mission.count(.working) == mission.items.count, fleet.orders.isEmpty else {
            throw FlowFailure("command-start-failed: \(fleet.missions.first?.items.compactMap(\.hold) ?? [])")
        }
        try await wait("command-end-failed: \(fleet.missions.first?.summary ?? "gone")") { fleet.missions.first?.isOver == true }
        let items = fleet.missions.first?.items ?? [], own = Set(center.sessions.filter { $0.part != nil }.map(\.recordID))
        guard items.allSatisfy({ $0.state == .done && $0.rounds == 2 }) else { throw FlowFailure("command-result-failed: \(items.map { "\($0.state) after \($0.rounds)" })") }
        // The panel tells how it went, so its sessions are no news of their own.
        guard own.count == items.count, !sessions.today.news.contains(where: { own.contains($0.id) }) else { throw FlowFailure("command-news-failed") }
        // The conversation says it as well: it was started, each is done, and it
        // is over.
        func lines() -> [ManagerConversation.Line.Kind] { fleet.managers[talk]?.lines.map(\.kind) ?? [] }
        try await wait("command-lines-failed: \(lines())") { lines().last == .over && lines().filter { $0 == .done }.count == items.count }
    }

    /// The same in the cloud, for the two projects that have a stand-in for
    /// GitHub. Nothing begins before the owner has allowed it, and what they
    /// did comes home.
    private func checkCloud() async throws {
        guard let fleet, let cloud else { throw FlowFailure("cloud-missing") }
        // It looks at GitHub once a minute.
        cloud.pause = { session, _ in session.state == .working ? 0.3 : nil }
        fleet.give("repository: go on, done; atlas: done; harbor: done", in: .cloud)
        func isRead(_ order: FleetCenter.Order) -> Bool { order.step == .planned && !order.chosen.contains { fleet.place(of: $0, in: order) == .looking } }
        try await wait("cloud-plan-failed") { fleet.orders.first.map(isRead) == true }
        // Each tool has a way of its own into its cloud.
        for work in fleet.orders.first?.chosen ?? [] { fleet.use(work.name == "repository" ? .claude : .codex, for: work.id, in: fleet.orders[0].id) }
        try await wait("cloud-tools-failed") { fleet.orders.first.map(isRead) == true }
        guard let order = fleet.orders.first else { throw FlowFailure("cloud-order-failed") }
        let away = order.chosen.filter { fleet.place(of: $0, in: order).isInCloud }
        guard Set(away.map(\.name)) == ["repository", "atlas"], order.chosen.count == 3 else { throw FlowFailure("cloud-places-failed: \(order.chosen.map { "\($0.name) \(fleet.place(of: $0, in: order))" })") }
        fleet.start(order.id)
        try await wait("cloud-question-failed") { cloud.question != nil }
        guard fleet.missions.count == 1, cloud.sessions.isEmpty, let question = cloud.question, question.tools.count == 2 else { throw FlowFailure("cloud-began-without-consent") }
        cloud.question = nil
        question.agreed?()
        try await wait("cloud-end-failed: \(fleet.missions.first?.items.map { "\($0.name) \($0.state) \($0.words) \($0.hold ?? "")" } ?? [])") { fleet.missions.count == 2 && fleet.missions[0].isOver }
        let mission = fleet.missions[0]
        guard mission.count(.done) == 3, mission.items.first(where: { $0.name == "repository" })?.rounds == 2, Set(cloud.sessions.map(\.provider)).count == 2,
            cloud.sessions.allSatisfy({ $0.state == .done && $0.nativeID != nil && $0.commits > 0 }) else {
            throw FlowFailure("cloud-result-failed: \(mission.items.map { "\($0.name) \($0.state) after \($0.rounds): \($0.words)" })")
        }
        await fleet.bringHome(mission.id, opens: true)
        guard fleet.homecomings[mission.id]?.words?.hasPrefix("2 projects have the new branch open now.") == true, cloud.sessions.allSatisfy(\.isHome) else {
            throw FlowFailure("cloud-homecoming-failed: \(fleet.homecomings[mission.id]?.words ?? "nothing")")
        }
    }

    /// Keys without Command are easily lost to the field one writes in, so they
    /// have to be in the menu bar, and reach what they are for.
    private func checkKeys() async throws {
        guard let session = openSession else { throw FlowFailure("keys-session-missing") }
        // The way every key takes, so that menus as they were at the start are
        // found as well.
        func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code).map(NSApp.sendEvent)
        }
        func showsSteps() -> Bool { ProjectControlApp.viewChoices.bool(forKey: Transcript.showsStepsKey) }
        press("f", 3, .command)
        try await wait("find-key-failed") { session.search.isOpen }
        session.search.close()
        let before = showsSteps()
        press("o", 31, .control)
        try await wait("steps-key-failed") { showsSteps() != before }
        press("i", 34, [.command, .option])
        try await wait("details-key-failed") { ProjectControlApp.viewChoices.bool(forKey: SessionPage.showsInspectorKey) }
        press("\t", 48, .control)
        try await wait("tab-key-failed") { openSession !== session }
    }

    /// The page with the plans, where a tool proposes goals and tasks and the
    /// owner takes them over.
    private func checkPlans() async throws {
        workspace.newPlan(projectID: nil, provider: .codex)
        guard let conversation = workspace.selectedConversationID else { throw FlowFailure("plans-conversation-failed") }
        await workspace.send("Suggest the next task", conversationID: conversation, model: nil)
        try await wait("plans-answer-failed: \(workspace.error ?? "no answer")") { workspace.runtime.runs.last { $0.conversationID == conversation }?.status == .succeeded }
        guard let proposal = workspace.planning.proposals.last else { throw FlowFailure("plans-proposal-failed: \(workspace.error ?? "missing proposal")") }
        workspace.applyProposal(proposal, selectedIDs: Set(proposal.changes.map(\.id)))
        guard workspace.planning.tasks.contains(where: { $0.id == "manager-task" }) else { throw FlowFailure("proposal-apply-failed") }
    }

    private func checkUsage(of project: ProjectID) async throws {
        await workspace.setTracking(true)
        for _ in 0..<100 where workspace.state.tokens.snapshot?.entities.isEmpty != false {
            try? await Task.sleep(for: .milliseconds(100))
            await workspace.refreshUsage()
        }
        let isCounted = workspace.assignedUsage.contains { $0.projectID == project }
        await workspace.setTracking(false)
        guard isCounted else { throw FlowFailure("usage-failed: \(workspace.state.tokens.lastErrorCode ?? "empty")") }
    }

    private func wait(_ step: @autoclosure () -> String, until isDone: () -> Bool) async throws {
        for _ in 0..<200 {
            if isDone() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        throw FlowFailure(step())
    }
}
