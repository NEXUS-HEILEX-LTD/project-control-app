import Foundation

/// What is stored about commands to all projects: how the owner wants them
/// carried out, those that run or ran last, what was said to the Manager, and
/// where the conversations with it are found again.
public struct FleetState: Codable, Equatable, Sendable {
    public var settings: Mission.Settings
    /// Newest first.
    public private(set) var missions: [Mission]
    /// Oldest first.
    public private(set) var talks: [FleetTalk]
    /// Whether Home's line spoke to all projects last, or to one. Nil: the
    /// owner has not chosen yet.
    public var asksAll: Bool?
    /// The one that was used last comes first.
    public private(set) var conversations: [ManagerConversation]

    static let maximumMissions = 24
    /// For all projects, and for each one.
    static let maximumConversations = 12
    static let maximumConversationsInAll = 200
    /// For all projects, and for each one.
    static let maximumTalks = 6
    static let maximumTalksInAll = 120

    public init(settings: Mission.Settings = Mission.Settings(), missions: [Mission] = [], talks: [FleetTalk] = [], asksAll: Bool? = nil, conversations: [ManagerConversation] = []) {
        self.settings = settings; self.missions = missions; self.talks = talks; self.asksAll = asksAll; self.conversations = conversations
    }

    private enum CodingKeys: String, CodingKey { case settings, missions, talks, asksAll, conversations }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(settings: try container.decodeIfPresent(Mission.Settings.self, forKey: .settings) ?? Mission.Settings(),
            missions: try container.decodeIfPresent([Mission].self, forKey: .missions) ?? [],
            talks: try container.decodeIfPresent([FleetTalk].self, forKey: .talks) ?? [],
            asksAll: try container.decodeIfPresent(Bool.self, forKey: .asksAll),
            conversations: try container.decodeIfPresent([ManagerConversation].self, forKey: .conversations) ?? [])
    }

    /// One that still has something to do is never dropped for room.
    public mutating func keep(_ missions: [Mission]) {
        var places = Self.maximumMissions
        self.missions = missions.filter { mission in
            places -= 1
            return places >= 0 || !mission.isOver
        }
    }

    public mutating func add(_ talk: FleetTalk) {
        talks.append(talk)
        let same = talks.indices.filter { talks[$0].project == talk.project }
        if same.count > Self.maximumTalks { talks.remove(at: same[0]) }
        if talks.count > Self.maximumTalksInAll { talks.removeFirst() }
    }
    /// What was said about one project, or about all of them.
    public func talks(about project: ProjectID?) -> [FleetTalk] { talks.filter { $0.project == project } }

    /// Those about one project, or about all of them.
    public func conversations(about project: ProjectID?) -> [ManagerConversation] { conversations.filter { $0.project == project } }
    public subscript(conversation id: String) -> ManagerConversation? { conversations.first { $0.id == id } }

    /// All of them as they are now. One that no tool knows yet is left out.
    /// The conversations themselves stay in the tool's store when they leave
    /// this list.
    public mutating func keep(_ conversations: [ManagerConversation]) {
        var count: [ProjectID?: Int] = [:]
        let known = conversations.filter { $0.session != nil }.sorted { $0.usedAt > $1.usedAt }
            .filter { count[$0.project, default: 0] += 1; return count[$0.project, default: 0] <= Self.maximumConversations }
        self.conversations = Array(known.prefix(Self.maximumConversationsInAll))
    }

    /// How far a session came with the last command that it worked on, by its
    /// ID in the lists. Nil for one that the tool has not named yet.
    public static func work(_ missions: [Mission]) -> [String: String] {
        var work: [String: String] = [:]
        for item in missions.flatMap(\.items) {
            guard let session = item.session else { continue }
            let id = AgentSessionRecord.identifier(provider: item.provider, nativeID: session)
            guard work[id] == nil, item.state != .waiting, item.state != .working else { continue }
            let state = switch item.state { case .needsOwner: "needs the owner"; case .done: "done"; case .failed: "failed"; default: "stopped by the owner" }
            work[id] = "its part of the last command: \(state)" + (item.words.isEmpty ? "" : ", " + item.words)
        }
        return work
    }

    /// How far every project came with the last command that it was part of.
    public static func outcomes(_ missions: [Mission]) -> [ProjectID: String] {
        var outcomes: [ProjectID: String] = [:]
        for mission in missions {
            for (project, items) in Dictionary(grouping: mission.items, by: \.project) where outcomes[project] == nil {
                let states = items.map { item in
                    let state = switch item.state {
                    case .waiting: mission.isPaused ? "paused" : "waits for its turn"
                    case .working: "works on it"
                    case .needsOwner: "needs the owner"
                    case .done: "done"
                    case .failed: "failed"
                    case .stopped: "stopped by the owner"
                    }
                    return items.count > 1 ? "\(FleetBrief.line(item.title, 40)) \(state)" : state + (item.words.isEmpty ? "" : ", " + item.words)
                }
                outcomes[project] = "“\(FleetBrief.line(mission.command, 80))”: " + states.joined(separator: "; ")
            }
        }
        return outcomes
    }
}
