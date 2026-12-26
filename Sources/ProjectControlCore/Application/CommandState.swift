import Foundation

/// What the owner chose for working with both tools from Project Control,
/// stored in the encrypted checkpoint. Conversations are not in it: they stay
/// in the tools' own stores. Only a prompt that was typed and not sent is kept.
public struct CommandState: Codable, Equatable, Sendable {
    /// Folders whose files the owner trusts. In these a project's own
    /// settings, hooks, and servers load, and those can run programs.
    public var trustedFolders: Set<String>
    /// Without this no session can be given full access at all.
    public var allowsFullAccess: Bool
    /// How the last session with each tool was set up, by its name.
    public var settings: [String: SessionSettings]
    /// The tool last used in a folder.
    public var tools: [String: AgentProvider]
    /// Unsent text by session, or by `startPage`.
    public var drafts: [String: String]
    /// Sessions the owner wants at the top, by `AgentSessionRecord.id`.
    public var pinned: [String]
    /// The task a session was started for.
    public var tasks: [String: String]
    /// The models each tool offered last, by its name, so that they can be
    /// chosen before the tool runs.
    public var models: [String: [SessionModelChoice]]
    /// Projects the owner wants at the top of the list, by ID, in their order.
    public var pinnedProjects: [String]
    /// Projects that stay out of the list while nothing goes on in them.
    public var hiddenProjects: Set<String>
    /// The names the owner gave to projects, by ID.
    public var projectNames: [String: String]
    /// Commands to all projects, and how they are carried out.
    public var fleet: FleetState
    /// Sessions that run in the cloud, and whether they may.
    public var cloud: CloudState
    /// Branches of their own for sessions on this Mac.
    public var copies: CopyState
    /// What the owner tells the sessions of a project, by its ID.
    public var contexts: [String: ProjectContext]
    public var schedules: [Schedule]
    /// Sessions whose work the owner called done or opened again.
    public var marks: [String: WorkMark]
    /// What sessions of one project ask another one.
    public var talks: [ProjectTalk]
    /// Sessions that go on by themselves when a plan opens again.
    public var rests: [LimitRest]
    /// What sessions propose to do next. Oldest first.
    public var steps: [ProjectStep]

    /// The key of the text on the start page.
    public static let startPage = "new"
    static let maximumEntries = 2_000
    static let maximumNameCharacters = 80
    static let maximumDrafts = 60
    static let maximumDraftBytes = 200_000
    public static let maximumSchedules = 100
    /// Tokens of the sessions that worked here, by the ID the lists use.
    public var uses: [String: CountedUse]
    /// The Mac does not go to sleep by itself while a session works.
    public var keepsAwake: Bool

    public static let maximumTalks = 200
    public static let maximumSteps = 200

    public init(trustedFolders: Set<String> = [], allowsFullAccess: Bool = false, settings: [String: SessionSettings] = [:],
                tools: [String: AgentProvider] = [:], drafts: [String: String] = [:], pinned: [String] = [], tasks: [String: String] = [:],
                models: [String: [SessionModelChoice]] = [:], pinnedProjects: [String] = [], hiddenProjects: Set<String> = [],
                projectNames: [String: String] = [:], fleet: FleetState = FleetState(), cloud: CloudState = CloudState(), copies: CopyState = CopyState(),
                contexts: [String: ProjectContext] = [:], schedules: [Schedule] = [], marks: [String: WorkMark] = [:], talks: [ProjectTalk] = [], rests: [LimitRest] = [], steps: [ProjectStep] = [],
                uses: [String: CountedUse] = [:], keepsAwake: Bool = false) {
        self.trustedFolders = trustedFolders; self.allowsFullAccess = allowsFullAccess; self.settings = settings
        self.tools = tools; self.drafts = drafts; self.pinned = pinned; self.tasks = tasks; self.models = models
        self.pinnedProjects = pinnedProjects; self.hiddenProjects = hiddenProjects; self.projectNames = projectNames; self.fleet = fleet
        self.cloud = cloud; self.copies = copies; self.contexts = contexts; self.schedules = schedules; self.marks = marks; self.talks = talks; self.rests = rests; self.steps = steps
        self.uses = uses; self.keepsAwake = keepsAwake
    }

    /// What a restored checkpoint brings back is what the owner wanted then.
    /// Nothing in it goes on by itself, and nothing counts again that they have
    /// taken back since. `current`: what is known about now, if anything is.
    mutating func forgetConsent(replacing current: CommandState?) {
        allowsFullAccess = false
        // What leaves this Mac for a cloud is asked about again, and a plan for
        // many projects is shown again before it starts.
        cloud.forgetConsent()
        fleet.settings.startsAtOnce = false
        // A folder the owner no longer trusts stays that way. Where nothing is
        // known about now, each folder is asked about again.
        trustedFolders.formIntersection(current?.trustedFolders ?? [])
        // A scheduled prompt waits until it is turned on again. What was on its
        // way between sessions has arrived since, or never will.
        for index in schedules.indices { schedules[index].isOn = false }
        rests = []; talks = []
        copies.forgetConsent(replacing: current?.copies)
        for (id, now) in current?.contexts ?? [:] where now.isPaused { contexts[id, default: ProjectContext()].isPaused = true }
        for id in contexts.keys { contexts[id]?.forgetConsent(replacing: current?.contexts[id]) }
    }

    private enum CodingKeys: String, CodingKey {
        case trustedFolders, allowsFullAccess, settings, tools, drafts, pinned, tasks, models, pinnedProjects, hiddenProjects, projectNames, fleet, cloud, copies, contexts, schedules, marks, talks, rests, steps, uses, keepsAwake
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trustedFolders = try container.decodeIfPresent(Set<String>.self, forKey: .trustedFolders) ?? []
        allowsFullAccess = try container.decodeIfPresent(Bool.self, forKey: .allowsFullAccess) ?? false
        settings = try container.decodeIfPresent([String: SessionSettings].self, forKey: .settings) ?? [:]
        tools = try container.decodeIfPresent([String: AgentProvider].self, forKey: .tools) ?? [:]
        drafts = try container.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
        pinned = try container.decodeIfPresent([String].self, forKey: .pinned) ?? []
        tasks = try container.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        models = try container.decodeIfPresent([String: [SessionModelChoice]].self, forKey: .models) ?? [:]
        pinnedProjects = try container.decodeIfPresent([String].self, forKey: .pinnedProjects) ?? []
        hiddenProjects = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenProjects) ?? []
        projectNames = try container.decodeIfPresent([String: String].self, forKey: .projectNames) ?? [:]
        fleet = try container.decodeIfPresent(FleetState.self, forKey: .fleet) ?? FleetState()
        cloud = try container.decodeIfPresent(CloudState.self, forKey: .cloud) ?? CloudState()
        copies = try container.decodeIfPresent(CopyState.self, forKey: .copies) ?? CopyState()
        contexts = try container.decodeIfPresent([String: ProjectContext].self, forKey: .contexts) ?? [:]
        schedules = try container.decodeIfPresent([Schedule].self, forKey: .schedules) ?? []
        marks = try container.decodeIfPresent([String: WorkMark].self, forKey: .marks) ?? [:]
        talks = try container.decodeIfPresent([ProjectTalk].self, forKey: .talks) ?? []
        rests = try container.decodeIfPresent([LimitRest].self, forKey: .rests) ?? []
        steps = try container.decodeIfPresent([ProjectStep].self, forKey: .steps) ?? []
        uses = try container.decodeIfPresent([String: CountedUse].self, forKey: .uses) ?? [:]
        keepsAwake = try container.decodeIfPresent(Bool.self, forKey: .keepsAwake) ?? false
    }

    /// How a new session with this tool starts. Full access is never carried
    /// over: each session gets it by a choice of its own.
    public func startSettings(_ provider: AgentProvider) -> SessionSettings {
        var settings = settings[provider.rawValue] ?? SessionSettings()
        if settings.level == .full { settings.level = .ask }
        return settings
    }

    public mutating func remember(_ settings: SessionSettings, for provider: AgentProvider, folder: String) {
        self.settings[provider.rawValue] = settings
        guard tools[folder] != nil || tools.count < Self.maximumEntries else { return }
        tools[folder] = provider
    }

    public mutating func keepDraft(_ text: String, for id: String) {
        let text = RuntimeState.truncated(text, toBytes: Self.maximumDraftBytes) ?? text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drafts[id] = nil }
        else if drafts[id] != nil || drafts.count < Self.maximumDrafts { drafts[id] = text }
    }

    public mutating func setPinned(_ id: String, _ isPinned: Bool) {
        pinned.removeAll { $0 == id }
        if isPinned, pinned.count < Self.maximumEntries { pinned.append(id) }
    }

    /// The pinned ones first, in the order they were pinned.
    public func pinnedFirst(_ sessions: [AgentSessionRecord]) -> [AgentSessionRecord] {
        let ids = Set(pinned), first = pinned.compactMap { id in sessions.first { $0.id == id } }
        return first.isEmpty ? sessions : first + sessions.filter { !ids.contains($0.id) }
    }

    /// A pinned project is one the owner wants to see, so it is not hidden.
    public mutating func setPinned(_ project: ProjectID, _ isPinned: Bool) {
        pinnedProjects.removeAll { $0 == project.rawValue }
        guard isPinned, pinnedProjects.count < Self.maximumEntries else { return }
        pinnedProjects.append(project.rawValue)
        hiddenProjects.remove(project.rawValue)
    }

    public mutating func setHidden(_ project: ProjectID, _ isHidden: Bool) {
        guard isHidden else { hiddenProjects.remove(project.rawValue); return }
        guard hiddenProjects.count < Self.maximumEntries else { return }
        hiddenProjects.insert(project.rawValue)
        pinnedProjects.removeAll { $0 == project.rawValue }
    }

    /// Without a name the project has the one from its folder again.
    public mutating func rename(_ project: ProjectID, to name: String) {
        let name = String(AgentSessionRecord.displayTitle(name, fallback: "").prefix(Self.maximumNameCharacters)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { projectNames[project.rawValue] = nil; return }
        guard projectNames[project.rawValue] != nil || projectNames.count < Self.maximumEntries else { return }
        projectNames[project.rawValue] = name
    }

    /// What is known about a project. One that has nothing takes no room.
    public mutating func change(_ project: ProjectID, _ change: (inout ProjectContext) -> Void) {
        var context = contexts[project.rawValue] ?? ProjectContext()
        guard contexts[project.rawValue] != nil || contexts.count < Self.maximumEntries else { return }
        change(&context)
        context.instructions = String(context.instructions.prefix(ProjectContext.maximumInstructions))
        contexts[project.rawValue] = context.isEmpty ? nil : context
    }

    public mutating func count(_ use: CountedUse, of session: String) {
        uses[session] = use
        if uses.count > Self.maximumEntries, let oldest = uses.min(by: { $0.value.at < $1.value.at })?.key { uses[oldest] = nil }
    }

    public mutating func mark(_ session: String, isResolved: Bool, now: Date = Date()) {
        marks[session] = WorkMark(isResolved: isResolved, at: now)
        if marks.count > Self.maximumEntries, let oldest = marks.min(by: { $0.value.at < $1.value.at })?.key { marks[oldest] = nil }
    }

    /// What the owner chose for this project, or else what they used last.
    public func startSettings(_ provider: AgentProvider, in project: ProjectID?) -> SessionSettings {
        var settings = project.flatMap { contexts[$0.rawValue]?.settings[provider.rawValue] } ?? startSettings(provider)
        if settings.level == .full { settings.level = .ask }
        return settings
    }

    public mutating func link(_ session: String, to task: String?) {
        guard let task else { tasks[session] = nil; return }
        guard tasks[session] != nil || tasks.count < Self.maximumEntries else { return }
        tasks[session] = task
    }
}
