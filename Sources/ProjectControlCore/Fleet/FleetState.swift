import Foundation

/// What is stored about commands to all projects: how the owner wants them
/// carried out, those that run or ran last, and what was said to the Manager.
public struct FleetState: Codable, Equatable, Sendable {
    public var settings: Mission.Settings
    /// Newest first.
    public private(set) var missions: [Mission]
    /// Oldest first.
    public private(set) var talks: [FleetTalk]
    /// Whether Home's line spoke to all projects last, or to one. Nil: the
    /// owner has not chosen yet.
    public var asksAll: Bool?

    static let maximumMissions = 12
    static let maximumTalks = 6

    public init(settings: Mission.Settings = Mission.Settings(), missions: [Mission] = [], talks: [FleetTalk] = [], asksAll: Bool? = nil) {
        self.settings = settings; self.missions = missions; self.talks = talks; self.asksAll = asksAll
    }

    private enum CodingKeys: String, CodingKey { case settings, missions, talks, asksAll }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(settings: try container.decodeIfPresent(Mission.Settings.self, forKey: .settings) ?? Mission.Settings(),
            missions: try container.decodeIfPresent([Mission].self, forKey: .missions) ?? [],
            talks: try container.decodeIfPresent([FleetTalk].self, forKey: .talks) ?? [],
            asksAll: try container.decodeIfPresent(Bool.self, forKey: .asksAll))
    }

    /// One that still has something to do is never dropped for room.
    public mutating func keep(_ missions: [Mission]) {
        var places = Self.maximumMissions
        self.missions = missions.filter { mission in
            places -= 1
            return places >= 0 || !mission.isOver
        }
    }

    public mutating func add(_ talk: FleetTalk) { talks = talks.suffix(Self.maximumTalks - 1) + [talk] }

    /// How far every project came with the last command that it was part of.
    public static func outcomes(_ missions: [Mission]) -> [ProjectID: String] {
        var outcomes: [ProjectID: String] = [:]
        for mission in missions {
            for item in mission.items where outcomes[item.project] == nil {
                let state = switch item.state {
                case .waiting: mission.isPaused ? "paused" : "waits for its turn"
                case .working: "works on it"
                case .needsOwner: "needs the owner"
                case .done: "done"
                case .failed: "failed"
                case .stopped: "stopped by the owner"
                }
                outcomes[item.project] = "“\(FleetBrief.line(mission.command, 80))”: \(state)" + (item.words.isEmpty ? "" : ", " + item.words)
            }
        }
        return outcomes
    }
}
