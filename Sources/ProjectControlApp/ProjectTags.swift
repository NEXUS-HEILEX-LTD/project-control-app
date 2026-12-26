import ProjectControlCore
import SwiftUI

/// A project as a prompt names it: "#harbor Fix the links" goes there, from
/// wherever it is written.
struct ProjectTag: Identifiable {
    let item: ProjectToday
    /// What stands after the sign.
    let tag: String
    let name: String
    /// Where its sessions run, if it is on this Mac.
    let folder: String?
    var id: ProjectID { item.id }
    /// So that nobody has to guess which one is meant.
    @MainActor var place: String { folder.map(SortSessionsView.shortPath) ?? "no folder on this Mac" }

    @MainActor static func all(_ model: PortfolioModel) -> [ProjectTag] {
        let items = model.sessions.today.projects, tags = tags(items.map { ($0.id, model.projectName($0.id)) })
        return items.map { item in
            ProjectTag(item: item, tag: tags[item.id] ?? "", name: model.projectName(item.id), folder: ProjectFolders.main(item, model))
        }
    }

    /// The names without their spaces. Two projects never share one: the later
    /// ones get a number, always the same.
    static func tags(_ projects: [(id: ProjectID, name: String)]) -> [ProjectID: String] {
        var taken = Set<String>(), tags: [ProjectID: String] = [:]
        for project in projects.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
            let plain = project.name.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            var tag = plain, number = 2
            while !taken.insert(tag.lowercased()).inserted { tag = "\(plain)-\(number)"; number += 1 }
            tags[project.id] = tag
        }
        return tags
    }

    /// The projects a text begins with, and what follows them. A word that is
    /// not exactly the name of a project belongs to the prompt.
    static func split(_ text: String, known: [ProjectTag]) -> (projects: [ProjectTag], rest: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)[...], found: [ProjectTag] = []
        while rest.first == "#" {
            let word = rest.prefix { !$0.isWhitespace }
            guard let project = known.first(where: { $0.tag.lowercased() == word.dropFirst().lowercased() }) else { break }
            if !found.contains(where: { $0.id == project.id }) { found.append(project) }
            rest = rest.dropFirst(word.count).drop(while: \.isWhitespace)
        }
        return (found, String(rest))
    }

    @MainActor var suggestion: QuickSwitcher.Item {
        QuickSwitcher.Item(id: tag, title: name, detail: place, mark: .project(item), text: name + " " + tag, open: {})
    }
}
