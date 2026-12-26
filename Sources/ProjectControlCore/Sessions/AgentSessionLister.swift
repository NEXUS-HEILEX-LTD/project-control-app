import Foundation
import Synchronization

/// Asks the installed Codex and Claude Code for their session lists and keeps
/// the last good answer of each. It only lists: no session is opened, resumed,
/// or sent a prompt. One tool failing never hides the other's sessions.
public actor AgentSessionLister {
    public struct Configuration: Sendable {
        /// Nil when the tool is not installed or not chosen.
        public var codex: AgentRuntimeConfiguration?
        public var claude: AgentRuntimeConfiguration?
        /// Claude Code's folder, for sessions that are no longer open.
        public var claudeHome: URL
        /// Sessions that are not open are listed for this many days.
        public var historyDays: Int

        public init(codex: AgentRuntimeConfiguration?, claude: AgentRuntimeConfiguration?,
                    claudeHome: URL, historyDays: Int = 45) {
            self.codex = codex; self.claude = claude
            self.claudeHome = claudeHome; self.historyDays = max(1, historyDays)
        }
    }

    /// A tool that failed is asked again after this long, not on every refresh.
    static let retryDelay: TimeInterval = 60
    static let planLimitInterval: TimeInterval = 300

    private var catalog = AgentSessionCatalog()
    private var codex: NativeAgentRuntime?
    private var codexEvents: Task<Void, Never>?
    private var codexExecutable: String?
    private var index: (home: URL, reader: ClaudeTranscriptIndex)?
    private var retryAfter: [AgentProvider: Date] = [:]
    private var planLimitsReadAt = Date.distantPast
    /// Counts stops.
    private let stops = Mutex(0)

    public init() {}

    /// Take it where the refresh is decided on. A stop makes every earlier
    /// ticket invalid: a refresh that the stop overtook on its way here asks
    /// nothing, and an answer that arrives after a stop belongs to nobody.
    public nonisolated var ticket: Int { stops.withLock { $0 } }

    /// `askingAgain` is for the owner's own request: a tool that just failed
    /// is asked at once instead of after the pause.
    public func refresh(_ configuration: Configuration, ticket: Int? = nil, now: Date = Date(), askingAgain: Bool = false) async -> AgentSessionCatalog {
        let ticket = ticket ?? self.ticket
        guard ticket == self.ticket else { return catalog }
        if askingAgain { retryAfter = [:] }
        async let claude: Void = refreshClaude(configuration, ticket, now: now)
        async let codex: Void = refreshCodex(configuration, ticket, now: now)
        _ = await (claude, codex)
        return catalog
    }

    /// Forgets what was listed and stops the Codex service this lister started.
    public func stop() async {
        stops.withLock { $0 += 1 }
        catalog = AgentSessionCatalog()
        retryAfter = [:]; planLimitsReadAt = .distantPast; index = nil
        await stopCodex()
    }

    /// The owner signed in to a tool. The Codex service knows only the sign-in
    /// it started with, so the next refresh starts another.
    public func renew(_ provider: AgentProvider) async {
        retryAfter[provider] = nil
        guard provider == .codex else { return }
        planLimitsReadAt = .distantPast; catalog.codexLimits = []
        await stopCodex()
    }

    /// For tests: what is held now, and whether a Codex service is running.
    var listed: AgentSessionCatalog { catalog }
    var hasService: Bool { codex != nil }

    private func shouldAsk(_ provider: AgentProvider, now: Date) -> Bool {
        retryAfter[provider].map { now >= $0 } ?? true
    }

    private func replace(_ provider: AgentProvider, with sessions: [AgentSessionRecord], state: AgentSessionSourceState) {
        catalog.sessions = catalog.sessions.filter { $0.provider != provider } + sessions
        catalog.sources[provider] = state
        retryAfter[provider] = nil
    }

    /// Keeps the last list, but nothing in it may still claim to be running.
    private func fail(_ provider: AgentProvider, _ message: String, now: Date) {
        for index in catalog.sessions.indices where catalog.sessions[index].provider == provider {
            switch catalog.sessions[index].activity {
            case .working, .needsAnswer: catalog.sessions[index].activity = .past
            case .failed, .finished, .past: break
            }
            catalog.sessions[index].waitingFor = nil
            catalog.sessions[index].isOpen = false
            catalog.sessions[index].processID = nil
        }
        catalog.sources[provider] = AgentSessionSourceState(status: .failed(message), checkedAt: now,
            sessionCount: catalog.sessions.count { $0.provider == provider })
        retryAfter[provider] = now.addingTimeInterval(Self.retryDelay)
    }

    private static func isInstalled(_ configuration: AgentRuntimeConfiguration?) -> Bool {
        configuration.map { FileManager.default.isExecutableFile(atPath: $0.executablePath) } ?? false
    }

    private func refreshClaude(_ configuration: Configuration, _ ticket: Int, now: Date) async {
        guard ticket == self.ticket else { return }
        guard let claude = configuration.claude, Self.isInstalled(claude) else {
            replace(.claude, with: [], state: AgentSessionSourceState(status: .notInstalled, checkedAt: now))
            return
        }
        guard shouldAsk(.claude, now: now) else { return }
        if index?.home != configuration.claudeHome {
            index = (configuration.claudeHome, ClaudeTranscriptIndex(home: configuration.claudeHome))
        }
        guard let reader = index?.reader else { return }
        let since = now.addingTimeInterval(-Double(configuration.historyDays) * 86_400)
        do {
            async let history = Task.detached(priority: .utility) { reader.entries(since: since) }.value
            let answer = try await RuntimeProcessProbe.ask(claude, ClaudeSessionListing.arguments)
            guard answer.0 == 0 else {
                throw AgentRuntimeError.protocolFailure("Claude Code could not list its sessions (exit \(answer.0)). It may need an update.")
            }
            let live = try ClaudeSessionListing.records(from: Data(answer.1.utf8))
            let past = await history
            let sessions = ClaudeSessionListing.merged(live: live, index: past.entries)
            guard ticket == self.ticket else { return }
            replace(.claude, with: sessions, state: AgentSessionSourceState(status: .ok, checkedAt: now,
                sessionCount: sessions.count, unreadableCount: past.unreadable))
        } catch {
            guard ticket == self.ticket else { return }
            fail(.claude, error.localizedDescription, now: now)
        }
    }

    private func refreshCodex(_ configuration: Configuration, _ ticket: Int, now: Date) async {
        guard ticket == self.ticket else { return }
        guard let settings = configuration.codex, Self.isInstalled(settings) else {
            await stopCodex()
            guard ticket == self.ticket else { return }
            catalog.codexLimits = []
            replace(.codex, with: [], state: AgentSessionSourceState(status: .notInstalled, checkedAt: now))
            return
        }
        guard shouldAsk(.codex, now: now) else { return }
        if codexExecutable != settings.executablePath { await stopCodex() }
        guard ticket == self.ticket else { return }
        let runtime: NativeAgentRuntime
        if let codex { runtime = codex }
        else {
            var settings = settings
            settings.requestTimeoutSeconds = min(settings.requestTimeoutSeconds, 15)
            runtime = NativeAgentRuntime(configuration: settings)
            codex = runtime; codexExecutable = settings.executablePath
            // Nothing here uses the runtime's events; drain them so they never pile up.
            let events = await runtime.events()
            guard ticket == self.ticket else { return }
            codexEvents = Task { for await _ in events {} }
        }
        do {
            let threads = try await runtime.codexThreads(now: now)
            guard ticket == self.ticket else { return }
            replace(.codex, with: threads, state: AgentSessionSourceState(status: .ok, checkedAt: now, sessionCount: threads.count))
            if now.timeIntervalSince(planLimitsReadAt) >= Self.planLimitInterval {
                planLimitsReadAt = now
                // A failed read keeps the threads and shows no limit at all.
                let limits = (try? await runtime.codexPlanLimits()) ?? []
                guard ticket == self.ticket else { return }
                catalog.codexLimits = limits
            }
        } catch {
            // The service was stopped on purpose, or another one runs by now.
            guard ticket == self.ticket, codex === runtime else { return }
            fail(.codex, error.localizedDescription, now: now)
            await stopCodex()
        }
    }

    private func stopCodex() async {
        let runtime = codex, events = codexEvents
        codex = nil; codexExecutable = nil; codexEvents = nil
        await runtime?.shutdown()
        events?.cancel()
    }
}
