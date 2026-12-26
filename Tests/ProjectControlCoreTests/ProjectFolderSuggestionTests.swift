import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Project folders that the sessions suggest")
struct ProjectFolderSuggestionTests {
    private let home = "/Users/someone"

    /// `repositories` are the ones on this imagined disk.
    private func suggestions(_ folders: [String], repositories: [String], approved: [String] = [], limit: Int = 5) -> [ProjectFolderSuggestion] {
        let sessions = folders.enumerated().map { AgentSessionRecord(provider: .claude, nativeID: String($0), title: "", folder: $1, activity: .past) }
        return ProjectFolderSuggestion.suggestions(for: sessions, approved: approved, home: home, limit: limit) { folder in
            repositories.first { folder == $0 || folder.hasPrefix($0 + "/") }
        }
    }

    @Test("A folder with several repositories stands for all of them, a repository alone for itself")
    func groups() {
        let found = suggestions(["\(home)/code/atlas", "\(home)/code/atlas/Sources", "\(home)/code/harbor", "\(home)/work/kestrel", "\(home)/notes"],
            repositories: ["\(home)/code/atlas", "\(home)/code/harbor", "\(home)/work/kestrel"])
        #expect(found == [.init(path: "\(home)/code", projectCount: 2, sessionCount: 3), .init(path: "\(home)/work/kestrel", projectCount: 1, sessionCount: 1)])
    }

    @Test("The home folder and the folders everything lands in are never suggested whole")
    func broad() {
        let repositories = ["\(home)/atlas", "\(home)/harbor", "\(home)/Documents/kestrel", "\(home)/Documents/quill"]
        #expect(suggestions(repositories, repositories: repositories).map(\.path).sorted() == repositories.sorted())
    }

    @Test("What programs keep for themselves, throwaway folders, and approved folders are left out")
    func leftOut() {
        let repositories = ["\(home)/.codex/worktrees/1a2b/atlas", "\(home)/Library/Caches/tool", "/private/tmp/try", "/", "\(home)/code/atlas", "/Volumes/Disk/code/harbor", "/Volumes/Disk"]
        #expect(suggestions(repositories, repositories: repositories, approved: ["\(home)/code"]).map(\.path) == ["/Volumes/Disk/code/harbor"])
    }

    @Test("A folder inside another one is counted there, and only the most used are named")
    func nested() {
        let repositories = ["\(home)/code/a", "\(home)/code/b", "\(home)/code/old/c", "\(home)/code/old/d", "\(home)/x/one", "\(home)/y/two"]
        let found = suggestions(repositories + ["\(home)/y/two"], repositories: repositories, limit: 2)
        #expect(found == [.init(path: "\(home)/code", projectCount: 4, sessionCount: 4), .init(path: "\(home)/y/two", projectCount: 1, sessionCount: 2)])
    }
}
