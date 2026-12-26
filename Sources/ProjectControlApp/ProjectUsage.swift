import ProjectControlCore
import SwiftUI

extension PortfolioModel {
    /// What the sessions of a project have used, the most first.
    func uses(of project: ProjectID) -> [(id: String, counted: CountedUse)] {
        center.choices.uses.filter { $0.value.project.map { workspace.canonicalProjectID($0) } == project }.map { ($0.key, $0.value) }
            .sorted { ($0.counted.use.total, $1.id) > ($1.counted.use.total, $0.id) }
    }
}

/// Tokens by session, for all that worked here.
struct ProjectUsage: View {
    private static let limit = 8
    @ObservedObject var model: PortfolioModel
    let project: ProjectID
    @State private var showsAll = false

    var body: some View {
        let rows = model.uses(of: project), all = rows.reduce(SessionUse()) { $0 + $1.counted.use }
        // The titles they have now, and those that the tools still list.
        let listed = model.sessions.today.projects.first { $0.id == project }?.sessions ?? []
        if let largest = rows.first?.counted.use.total, largest > 0 {
            PanelSection(title: "Usage", footer: "As the two tools report it, for what ran in Project Control on this Mac. What a tool reads again from its cache counts too.") {
                HStack(spacing: 14) {
                    if rows.count > Self.limit { Button(showsAll ? "Show the largest" : "Show all \(rows.count)") { showsAll.toggle() }.buttonStyle(.link) }
                    Text("\(TokenText.short(Int64(all.total))) tokens").foregroundStyle(.secondary).monospacedDigit().help(TokenText.words(all, of: "All of them have"))
                }
            } content: {
                ForEach(showsAll ? rows : Array(rows.prefix(Self.limit)), id: \.id) { row in
                    UseRow(id: row.id, counted: row.counted, record: listed.first { $0.id == row.id }, largest: largest, model: model)
                }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.setup.usage")
        }
    }
}

private struct UseRow: View {
    let id: String
    let counted: CountedUse
    let record: AgentSessionRecord?
    let largest: Int
    let model: PortfolioModel

    var body: some View {
        let title = record?.title ?? model.center.sessions.first { $0.recordID == id }?.title ?? counted.title
        let row = HStack(spacing: 14) {
            ToolTag(provider: counted.provider).frame(width: 58, alignment: .leading)
            Text(ApplicationVisibleText.shown(title)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { proxy in
                ToolSplitBar(amounts: [(counted.provider, 1)], height: 8).frame(width: max(8, proxy.size.width * Double(counted.use.total) / Double(largest))).frame(maxHeight: .infinity)
            }.frame(width: 130, height: 18)
            Text(TokenText.short(Int64(counted.use.total))).monospacedDigit().frame(width: 52, alignment: .trailing)
        }.contentShape(Rectangle())
        Group {
            if let record { Button { model.show(model.center.open(record)) } label: { row }.buttonStyle(.plain) } else { row }
        }
        .help(TokenText.words(counted.use))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(title), \(counted.provider.displayName): \(TokenText.short(Int64(counted.use.total))) tokens")
        .accessibilityAddTraits(record == nil ? [] : .isButton)
    }
}
