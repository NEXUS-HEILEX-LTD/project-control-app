import Foundation
import Testing
@testable import ProjectControlCore

@Suite("Project names")
struct ProjectNamesTests {
    private func project(_ id: String, _ name: String) -> ProjectSnapshot {
        ProjectSnapshot(id: ProjectID(rawValue: id), displayName: name, asOf: Date(timeIntervalSince1970: 0), activity: .unknown,
            reportedDeliveryStage: .unknown, deliveryStage: .unknown, gateStatus: .unknown, ownerGateOpen: false, blocker: .unknown,
            sessions: [], evidence: [], sourceStatuses: [], coverage: .partial, isStale: false, nextAction: nil, attentionItems: [])
    }

    private func names(_ entries: [(id: String, name: String, folder: String?)]) -> [String: String] {
        let shown = ProjectNames.shown(entries.map { project($0.id, $0.name) },
            folders: Dictionary(uniqueKeysWithValues: entries.compactMap { entry in entry.folder.map { (ProjectID(rawValue: entry.id), [$0]) } }))
        return Dictionary(uniqueKeysWithValues: shown.map { ($0.key.rawValue, $0.value) })
    }

    @Test("A name that only one project has stays as it is")
    func unique() {
        #expect(names([("a", "atlas", "/code/atlas"), ("b", "harbor", "/code/harbor"), ("c", "loose", nil)])
            == ["a": "atlas", "b": "harbor", "c": "loose"])
    }

    @Test("Projects with one name are told apart by the folder around them")
    func shared() {
        #expect(names([("a", "site", "/code/client/site"), ("b", "Site", "/code/archive/Site"), ("c", "atlas", "/code/atlas")])
            == ["a": "site (client)", "b": "Site (archive)", "c": "atlas"])
    }

    @Test("When those folders share a name too, enough of the path is added")
    func deeper() {
        #expect(names([("a", "app", "/code/client/src/app"), ("b", "app", "/code/server/src/app")])
            == ["a": "app (client/src)", "b": "app (server/src)"])
    }

    @Test("A project without a folder keeps its plain name")
    func withoutFolder() {
        #expect(names([("a", "app", "/code/app"), ("b", "app", nil)]) == ["a": "app (code)", "b": "app"])
        #expect(names([("a", "app", nil), ("b", "app", nil)]) == ["a": "app", "b": "app"])
    }

    @Test("Invisible characters in a name or a folder are shown")
    func hidden() {
        #expect(names([("a", "at\u{200B}las", "/code/atlas")]) == ["a": "at\\u{200B}las"])
        #expect(names([("a", "app", "/x\u{202E}y/app"), ("b", "app", "/code/app")])["a"] == "app (x\\u{202E}y)")
    }
}
