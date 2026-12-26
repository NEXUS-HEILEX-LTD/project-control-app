import Foundation

/// A folder that holds projects the owner works in already, as the sessions of
/// both tools tell. It is only offered: nothing in it is read before the owner
/// adds it.
public struct ProjectFolderSuggestion: Equatable, Identifiable, Sendable {
    public var path: String
    /// Repositories in it that sessions ran in.
    public var projectCount: Int
    public var sessionCount: Int
    public var id: String { path }

    public init(path: String, projectCount: Int, sessionCount: Int) {
        self.path = path; self.projectCount = projectCount; self.sessionCount = sessionCount
    }

    /// The folders these sessions' repositories lie in, most used first. A
    /// folder with several of them stands for all; a repository alone stands
    /// for itself. `repositoryRoot` names the repository a folder lies in.
    public static func suggestions(for sessions: [AgentSessionRecord], approved: [String] = [], home: String, limit: Int = 5,
                                   repositoryRoot: (String) -> String?) -> [ProjectFolderSuggestion] {
        let sessionsByFolder = Dictionary(grouping: sessions, by: \.folder).mapValues(\.count)
        var repositories: [String: Int] = [:]
        for (folder, count) in sessionsByFolder {
            guard let root = repositoryRoot(folder), isOrdinary(root, home: home),
                  !approved.contains(where: { SessionProjectMatcher.contains(root, in: $0) }) else { continue }
            repositories[root, default: 0] += count
        }
        var found: [ProjectFolderSuggestion] = []
        for (parent, roots) in Dictionary(grouping: repositories.keys, by: { ($0 as NSString).deletingLastPathComponent }) {
            if roots.count > 1, isOrdinary(parent, home: home), !isShared(parent, home: home) {
                found.append(ProjectFolderSuggestion(path: parent, projectCount: roots.count, sessionCount: roots.reduce(0) { $0 + (repositories[$1] ?? 0) }))
            } else {
                found += roots.map { ProjectFolderSuggestion(path: $0, projectCount: 1, sessionCount: repositories[$0] ?? 0) }
            }
        }
        // One that lies in another is covered by it.
        var result: [ProjectFolderSuggestion] = []
        for suggestion in found.sorted(by: { $0.path.count < $1.path.count }) {
            if let outer = result.firstIndex(where: { SessionProjectMatcher.contains(suggestion.path, in: $0.path) }) {
                result[outer].projectCount += suggestion.projectCount; result[outer].sessionCount += suggestion.sessionCount
            } else { result.append(suggestion) }
        }
        return Array(result.sorted { $0.sessionCount != $1.sessionCount ? $0.sessionCount > $1.sessionCount : $0.path < $1.path }.prefix(limit))
    }

    /// In the home folder or on another disk, and not among what programs keep
    /// for themselves, such as the working copies a tool made.
    private static func isOrdinary(_ path: String, home: String) -> Bool {
        let inHome = path.hasPrefix(home + "/"), rest = inHome ? path.dropFirst(home.count + 1) : path.dropFirst()
        let names = rest.split(separator: "/")
        guard !names.isEmpty, !names.contains(where: { $0.hasPrefix(".") }) else { return false }
        return inHome ? names[0] != "Library" : names[0] == "Volumes" && names.count > 2
    }

    /// Folders everything lands in say nothing about projects.
    private static func isShared(_ path: String, home: String) -> Bool {
        ["Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures", "Public"].contains { path == home + "/" + $0 }
    }
}
