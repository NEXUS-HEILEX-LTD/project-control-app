import Foundation

/// The owner's choices about the session list, stored in the encrypted
/// checkpoint. It holds identifiers, folders, and times; session titles are
/// never stored.
public struct SessionListingState: Codable, Equatable, Sendable {
    /// Off until the owner turns it on: only then does Project Control ask
    /// Codex and Claude Code for their session lists.
    public var isEnabled: Bool
    /// Sessions the owner put in a project, by `AgentSessionRecord.id`.
    public var sessionProjects: [String: ProjectID]
    /// Folders whose sessions all belong to one project.
    public var folderProjects: [String: ProjectID]
    /// For a session, the time of the newest result the owner has seen.
    public var seen: [String: Date]
    /// Everything up to this moment counts as seen.
    public var seenBefore: Date
    /// Sessions the owner does not want listed.
    public var hidden: Set<String>
    /// Whether macOS shows a notification when a session starts to wait.
    public var notifies: Bool

    static let maximumEntries = 5_000

    public init(isEnabled: Bool = false, sessionProjects: [String: ProjectID] = [:],
                folderProjects: [String: ProjectID] = [:], seen: [String: Date] = [:],
                seenBefore: Date = .distantPast, hidden: Set<String> = [], notifies: Bool = false) {
        self.isEnabled = isEnabled; self.sessionProjects = sessionProjects
        self.folderProjects = folderProjects; self.seen = seen
        self.seenBefore = seenBefore; self.hidden = hidden; self.notifies = notifies
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, sessionProjects, folderProjects, seen, seenBefore, hidden, notifies
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        sessionProjects = try container.decodeIfPresent([String: ProjectID].self, forKey: .sessionProjects) ?? [:]
        folderProjects = try container.decodeIfPresent([String: ProjectID].self, forKey: .folderProjects) ?? [:]
        seen = try container.decodeIfPresent([String: Date].self, forKey: .seen) ?? [:]
        seenBefore = try container.decodeIfPresent(Date.self, forKey: .seenBefore) ?? .distantPast
        hidden = try container.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? []
        notifies = try container.decodeIfPresent(Bool.self, forKey: .notifies) ?? false
    }

    /// Whether this session has a result the owner has not seen yet.
    public func isNews(_ session: AgentSessionRecord) -> Bool {
        switch session.activity {
        case .finished, .failed:
            let happenedAt = session.lastActivityAt ?? session.startedAt ?? .distantPast
            return happenedAt > max(seenBefore, seen[session.id] ?? .distantPast)
        case .needsAnswer, .working, .past:
            return false
        }
    }

    public mutating func markSeen(_ session: AgentSessionRecord) {
        guard let happenedAt = session.lastActivityAt ?? session.startedAt, happenedAt > seenBefore else { return }
        seen[session.id] = max(seen[session.id] ?? .distantPast, happenedAt)
        if seen.count > Self.maximumEntries {
            let kept = seen.sorted { $0.value > $1.value }.prefix(Self.maximumEntries)
            seen = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    public mutating func markAllSeen(now: Date = Date()) {
        seenBefore = now
        seen.removeAll()
    }

    /// Puts one session in a project, or removes the owner's choice with nil.
    public mutating func assign(sessionID: String, to projectID: ProjectID?) {
        guard let projectID else { sessionProjects.removeValue(forKey: sessionID); return }
        guard sessionProjects[sessionID] != nil || sessionProjects.count < Self.maximumEntries else { return }
        sessionProjects[sessionID] = projectID
    }

    /// Puts every session of a folder, and of folders below it, in a project.
    public mutating func assign(folder: String, to projectID: ProjectID?) {
        let folder = Self.canonicalFolder(folder)
        guard let projectID else { folderProjects.removeValue(forKey: folder); return }
        guard folderProjects[folder] != nil || folderProjects.count < Self.maximumEntries else { return }
        folderProjects[folder] = projectID
    }

    public static func canonicalFolder(_ folder: String) -> String {
        URL(fileURLWithPath: folder).standardizedFileURL.path
    }
}

/// Decides which project a session belongs to: the owner's choice for the
/// session, then for its folder, then the project whose folder contains it,
/// then the project with the same Git remote, then the only project inside the
/// session's folder (Codex gives a new chat its own folder and clones into it).
/// Where two projects fit equally well, nothing is decided, and a session that
/// ran in a folder that holds the projects, or above it, belongs to none.
public struct SessionProjectMatcher: Sendable {
    private let sessionProjects: [String: ProjectID]
    private let chosenFolders: [(path: String, project: ProjectID)]
    private let projectFolders: [(path: String, project: ProjectID)]
    private let byFingerprint: [String: Set<ProjectID>]
    private let names: [(name: String, project: ProjectID)]
    private let ownerFolders: [String]
    private let origins: CopyOrigins

    /// `origins`: a session in a copy belongs to the project it was made from.
    public init(projects: [ProjectSnapshot], workspaces: [PersistedWorkspaceIdentity],
                aliases: [ProjectCanonicalAlias] = [], state: SessionListingState, ownerFolders: [String] = [], origins: CopyOrigins = CopyOrigins()) {
        self.ownerFolders = ownerFolders; self.origins = origins
        let registry = IdentityRegistry(aliases: aliases)
        let known = Set(projects.map(\.id))
        func current(_ id: ProjectID) -> ProjectID? {
            let canonical = registry.canonicalProjectID(id)
            return known.contains(canonical) ? canonical : (known.contains(id) ? id : nil)
        }
        sessionProjects = state.sessionProjects.compactMapValues(current)
        chosenFolders = state.folderProjects
            .compactMap { path, id in current(id).map { (path, $0) } }
            .sorted { $0.path.count > $1.path.count }
        var folders: [(path: String, project: ProjectID)] = []
        var fingerprints: [String: Set<ProjectID>] = [:]
        for workspace in workspaces {
            guard let project = current(workspace.projectID) else { continue }
            for path in Set([workspace.currentPath]).union(workspace.confirmedPaths) { folders.append((path, project)) }
            for fingerprint in workspace.repositoryFingerprints { fingerprints[fingerprint, default: []].insert(project) }
        }
        projectFolders = folders.sorted { $0.path.count > $1.path.count }
        byFingerprint = fingerprints
        // Two projects with one name cannot be told apart by a title.
        let named = Dictionary(grouping: projects) { Self.words($0.displayName).joined(separator: " ") }
        names = named.compactMap { name, matches in
            matches.count == 1 && name.count >= 4 ? (name, matches[0].id) : nil
        }.sorted { $0.name.count > $1.name.count }
    }

    public func project(for session: AgentSessionRecord) -> ProjectID? {
        if let chosen = sessionProjects[session.id] { return chosen }
        let place = origins.origin(of: session.folder)
        if let chosen = chosenFolders.first(where: { Self.contains(place, in: $0.path) }) { return chosen.project }
        if let folder = projectFolders.first(where: { Self.contains(place, in: $0.path) }) { return folder.project }
        if let origin = session.originURL {
            let candidates = GitClient.originFingerprints(origin).reduce(into: Set<ProjectID>()) {
                $0.formUnion(byFingerprint[$1] ?? [])
            }
            if candidates.count == 1 { return candidates.first }
        }
        guard !ownerFolders.contains(where: { Self.contains($0, in: place) }) else { return nil }
        let inside = Set(projectFolders.filter { Self.contains($0.path, in: place) }.map(\.project))
        return inside.count == 1 ? inside.first : nil
    }

    /// A project named in the session's title, offered as a one-click choice.
    /// It never assigns anything by itself.
    public func suggestion(for session: AgentSessionRecord) -> ProjectID? {
        let title = " " + Self.words(session.title).joined(separator: " ") + " "
        let matches = names.filter { title.contains(" " + $0.name + " ") }
        guard let best = matches.first else { return nil }
        // "garden" inside "garden book" is the same mention.
        return matches.dropFirst().allSatisfy({ (" " + best.name + " ").contains(" " + $0.name + " ") }) ? best.project : nil
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    public static func contains(_ folder: String, in parent: String) -> Bool {
        folder == parent || folder.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }
}
