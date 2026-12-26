import ProjectControlCore
import SwiftUI

extension PortfolioModel {
    /// How far the work of a session is.
    func group(of record: AgentSessionRecord, now: Date = Date()) -> WorkStage {
        let mark = center.choices.marks[record.id]
        if record.isInCloud, let session = cloud[record.id] {
            let isMerged = session.request?.state == .merged
            return WorkStage.of(record, request: session.request, hasOpenWork: session.hasWork && !session.isHome && !isMerged, takenInAt: isMerged ? session.request?.mergedAt : session.homeAt, mark: mark, now: now)
        }
        // It waits for its plan, and nobody has to do anything.
        if routines.rests.contains(where: { $0.id == record.id }) { return .working }
        guard let copy = copies.copy(of: record) else { return WorkStage.of(record, mark: mark, now: now) }
        return WorkStage.of(record, request: copy.request, hasOpenWork: copies.hasOpenWork(copy), takenInAt: [copy.homeAt, copy.request?.mergedAt].compactMap { $0 }.max(), mark: mark, now: now)
    }

    /// The owner says that nothing more is to be done there, or that there is.
    func mark(_ record: AgentSessionRecord, isResolved: Bool) {
        center.update { $0.mark(record.id, isResolved: isResolved) }
        if isResolved { sessions.markSeen(record) }
    }
}

/// The sessions of a project by how far they are.
struct WorkOverview: View {
    let records: [AgentSessionRecord]
    let model: PortfolioModel
    let sessions: SessionCenter
    @State private var showsResolved = false
    @State private var wide: Set<WorkStage> = []

    static let limit = 8

    var body: some View {
        let groups = Dictionary(grouping: records) { model.group(of: $0) }, shown = WorkStage.allCases.filter { groups[$0]?.isEmpty == false }
        ForEach(shown) { group in
            let rows = groups[group] ?? [], isOpen = group != .resolved || showsResolved, hasMore = rows.count > Self.limit
            VStack(alignment: .leading, spacing: 2) {
                GroupLine(group: group, count: rows.count, isOpen: group == .resolved ? showsResolved : nil) { showsResolved.toggle() }
                if isOpen {
                    ForEach(hasMore && !wide.contains(group) ? Array(rows.prefix(Self.limit)) : rows) { record in
                        SessionRow(session: record, model: model, sessions: sessions, style: .project, isPinned: model.center.choices.pinned.contains(record.id))
                    }
                    if hasMore {
                        Button(wide.contains(group) ? "Show fewer" : "Show all \(rows.count)") { wide.formSymmetricDifference([group]) }.buttonStyle(.link).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }
            }
            .padding(.top, group == shown.first ? 0 : 8)
            .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.group.\(group.rawValue)")
        }
    }
}

/// The name of a group. The one with what is over is folded.
private struct GroupLine: View {
    let group: WorkStage
    let count: Int
    /// Nil: it is always open.
    let isOpen: Bool?
    let toggle: () -> Void

    var body: some View {
        if let isOpen {
            Button(action: toggle) {
                HStack(spacing: 7) {
                    words
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 6)
            .accessibilityLabel("\(group.title), \(count)").accessibilityValue(isOpen ? "Shown" : "Folded")
        } else {
            HStack(spacing: 7) { words }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
                .accessibilityElement(children: .ignore).accessibilityLabel("\(group.title), \(count)").accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var words: some View {
        Circle().fill(color).frame(width: 7, height: 7)
        Text(group.title).font(.callout.weight(.semibold))
        Text(count.formatted()).font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }

    private var color: Color {
        switch group {
        case .review: Palette.done
        case .waiting: Palette.needsYou
        case .working, .landing: Palette.live
        case .idle, .resolved: Color.secondary.opacity(0.45)
        }
    }
}
