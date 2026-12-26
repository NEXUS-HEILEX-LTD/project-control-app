import Foundation

/// Project names as the owner reads them. Two projects can share a name, and a
/// menu that lists only names would let the owner pick the wrong one. Then the
/// folder around each one is added: "site (client)" and "site (archive)".
public enum ProjectNames {
    /// `folders` holds each project's folders; the first one counts.
    public static func shown(_ projects: [ProjectSnapshot], folders: [ProjectID: [String]]) -> [ProjectID: String] {
        var names: [ProjectID: String] = [:]
        for same in Dictionary(grouping: projects, by: { $0.displayName.lowercased() }).values {
            guard same.count > 1 else {
                for project in same { names[project.id] = ApprovalDisplay.visible(project.displayName).text }
                continue
            }
            let around = same.map { (folders[$0.id]?.first ?? "").split(separator: "/").dropLast().map(String.init) }
            // One folder is nearly always enough; otherwise as many as it takes.
            let depth = (1...max(1, around.map(\.count).max() ?? 1)).first { depth in
                Set(around.map { $0.suffix(depth) }).count == same.count
            } ?? 1
            for (project, folders) in zip(same, around) {
                let place = folders.suffix(depth).joined(separator: "/")
                names[project.id] = ApprovalDisplay.visible(place.isEmpty ? project.displayName : "\(project.displayName) (\(place))").text
            }
        }
        return names
    }
}
