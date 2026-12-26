import ProjectControlCore
import SwiftUI

enum RepositoryText {
    static func reason(_ failure: RepositoryInspectionFailureCode) -> String {
        switch failure {
        case .gitUnavailable: "Git is not available. Install Xcode or its Command Line Tools."
        case .launchFailed: "Git could not be started."
        case .timedOut: "Git took too long to answer."
        case .commandFailed: "Git reported an error."
        case .invalidOutput: "Git's answer could not be read."
        case .invalidRepository: "its Git folder is damaged or unusual."
        case .outsideApprovedRoots: "its Git data lies outside the folders you approved. Add that folder to read it."
        case .safetyLimitExceeded: "it is larger than Project Control's limits."
        case .unknown: "the reason is unknown."
        }
    }

    static func uncommitted(_ item: ProjectToday) -> String {
        guard !item.repositories.isEmpty else { return "" }
        let files = item.uncommittedFiles
        return files == 0 ? "Clean" : "\(files.formatted()) file\(files == 1 ? "" : "s")"
    }

    /// Why a project's files are not shown, if they are not.
    static func problem(_ item: ProjectToday) -> String? {
        if let failure = item.repositories.first?.failure { return "Could not be read: " + reason(failure) }
        if item.repositories.isEmpty { return item.hasUnreadRepository ? "Not read yet" : "No Git repository" }
        return nil
    }
}

/// Projects as a map of the last two weeks, of a month where there is room, or
/// of one week where there is little: which are hot, which went quiet, and what
/// lies uncommitted.
struct ProjectTable: View {
    let items: [ProjectToday]
    let model: PortfolioModel
    var days = 14
    var rowIdentifier = "project-control.project-row"
    @State private var hovered: DayActivity?

    /// The names keep about the same room; what a wide page has more goes to
    /// the days.
    static func days(in width: CGFloat) -> Int { width >= 920 ? 30 : width >= 620 ? 14 : 7 }
    private static let files: CGFloat = 84, last: CGFloat = 104

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("Project").frame(maxWidth: .infinity, alignment: .leading)
                Text(hovered.map(ActivityStrip.describe) ?? "Last \(days) days").lineLimit(1)
                    .fixedSize().frame(width: ActivityStrip.width(days), alignment: .leading)
                Text(hovered == nil ? "Uncommitted" : "").frame(width: Self.files, alignment: .trailing)
                Text("Last active").frame(width: Self.last, alignment: .trailing)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
            .accessibilityHidden(true)
            ForEach(items) { item in
                Button { model.show(item.id) } label: { row(item) }
                    .buttonStyle(RowButtonStyle())
                    .contextMenu { ProjectMenu(item: item, model: model) }
                    .accessibilityIdentifier("\(rowIdentifier).\(item.id.rawValue)")
            }
        }
        .padding(6)
        .panel()
    }

    private func row(_ item: ProjectToday) -> some View {
        let name = model.projectName(item.id), tasks = item.goingOn
        return HStack(spacing: 16) {
            HStack(spacing: 11) {
                Beacon(item, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).fontWeight(.semibold).lineLimit(1)
                    // As in the sidebar: the task that waits or runs there.
                    if let task = tasks.first {
                        Text(tasks.count > 1 ? "\(task.title), and \(tasks.count - 1) more" : task.title).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(tasks.map(\.title).joined(separator: "\n"))
                    } else if let problem = RepositoryText.problem(item) {
                        Text(problem).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(problem)
                    } else if item.repositories.count > 1 {
                        Text("\(item.repositories.count) checkouts").font(.caption).foregroundStyle(.secondary)
                    } else if let branch = item.repositories.first?.branch {
                        BranchText(branch)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ActivityStrip(days: Array(item.days.suffix(days)), hovered: $hovered)
            Text(RepositoryText.uncommitted(item))
                .foregroundStyle(item.uncommittedFiles == 0 ? .secondary : .primary).monospacedDigit()
                .frame(width: Self.files, alignment: .trailing)
            Text(item.workingCount > 0 ? "Now" : (item.lastActivityAt.map { TimeText.ago($0) } ?? "Nothing yet"))
                .foregroundStyle(item.workingCount > 0 ? .primary : .secondary).lineLimit(1)
                .frame(width: Self.last, alignment: .trailing)
        }
        .font(.callout)
        .padding(.horizontal, 6).padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([ProjectList.Row(item: item, tasks: tasks).spoken(as: name), ActivityStrip.spoken(Array(item.days.suffix(days))), RepositoryText.uncommitted(item)].joined(separator: ", "))
    }
}
