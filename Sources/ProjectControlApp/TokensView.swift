import Charts
import ProjectControlCore
import SwiftUI

/// What the owner's sessions used, as recorded on this Mac: the sum, per day,
/// and per project. Every number is also in the Sessions table.
struct UsageView: View {
    @ObservedObject var model: PortfolioModel
    @ObservedObject var workspace: WorkspaceModel
    @State private var showsSessions = false
    @State private var showsAllProjects = false
    @State private var history = TokenDays()
    @State private var range = 30
    @State private var historyKey: String?
    @State private var assignments: [String: ProjectID] = [:]
    @State private var pendingUnassign: TokenWorkspaceBinding?

    static let projectLimit = 10

    init(model: PortfolioModel) { self.model = model; workspace = model.workspace }

    var body: some View {
        let snapshot = workspace.usageSnapshot
        Group {
            if showsSessions, let snapshot { TokenSessionTable(rows: TokenSessionTable.rows(snapshot, workspace)) } else {
                Page(maximumWidth: 980) { width in page(snapshot, width: width) }
            }
        }
        .navigationTitle("Tokens")
        .navigationSubtitle(snapshot.map { "Counted \(TimeText.ago($0.capturedAt))" } ?? "")
        .toolbar {
            if snapshot != nil {
                ToolbarItem(placement: .principal) {
                    Picker("Page", selection: $showsSessions) { Text("Overview").tag(false); Text("Sessions").tag(true) }
                        .pickerStyle(.segmented).labelsHidden()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await workspace.refreshUsage() } } label: {
                    if workspace.isRefreshingUsage { ProgressView().controlSize(.small) } else { Label("Count now", systemImage: "arrow.clockwise") }
                }
                .disabled(!workspace.state.tokens.isEnabled || workspace.isRefreshingUsage).help("Counts again now").accessibilityLabel("Count now")
            }
        }
        .accessibilityIdentifier("project-control.view.usage")
        .task {
            // Someone is looking: keep the numbers moving.
            while !Task.isCancelled {
                await workspace.refreshUsage()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task(id: snapshot?.scanID) {
            guard let points = workspace.usageSnapshot?.history else { return }
            history = await Task.detached(priority: .userInitiated) { TokenDays(points) }.value
        }
        .confirmationDialog("Unassign this folder?", isPresented: Binding(
            get: { pendingUnassign != nil }, set: { if !$0 { pendingUnassign = nil } }
        ), titleVisibility: .visible, presenting: pendingUnassign) { mapping in
            Button("Unassign", role: .destructive) {
                pendingUnassign = nil; workspace.unmapUsage(path: mapping.canonicalWorkspacePath)
            }
            Button("Cancel", role: .cancel) { pendingUnassign = nil }
        } message: { mapping in
            Text("Usage recorded in \(SortSessionsView.shortPath(mapping.canonicalWorkspacePath)) will no longer count toward \(workspace.title(for: mapping.projectID)).")
        }
    }

    @ViewBuilder private func page(_ snapshot: TokenUsageSnapshot?, width: CGFloat) -> some View {
        let isOn = workspace.state.tokens.isEnabled
        if let error = workspace.error { Notice(text: error) { Button("Dismiss") { workspace.error = nil } } }
        let problem = isOn ? TokenText.problem(workspace.state.tokens.lastErrorCode, isStale: snapshot?.health.isStale == true) : nil
        if let snapshot {
            if let problem { Notice("\(problem) These are the numbers from the last count that worked.") }
            if isOn, problem == nil, let remark = TokenText.remark(snapshot.health.errorCode) { Notice(remark, kind: .information) }
            let usage = workspace.assignedUsage.sorted { ($0.counters.totalTokens ?? 0) > ($1.counters.totalTokens ?? 0) }
            sum(snapshot, width: width)
            perDay(snapshot)
            perProject(usage)
            unassigned(usage)
            if !snapshot.agentLoopRuns.isEmpty { agentLoop(snapshot) }
            about(snapshot)
        } else { start(problem) }
    }

    private func section(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
    }

    // MARK: Before the first count

    private func start(_ problem: String?) -> some View {
        let isOn = workspace.state.tokens.isEnabled
        return VStack(spacing: 18) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 34, weight: .medium)).foregroundStyle(Palette.live)
            VStack(spacing: 6) {
                Text(!isOn ? "See where your tokens go" : (problem == nil ? "Counting for the first time" : "The first count did not work")).font(.title2.weight(.semibold))
                Text(isOn ? problem ?? "The first count reads every session on this Mac and may take a minute."
                    : "Project Control can count the tokens of every Codex and Claude Code session, per project and per day. It reads the tools' session files on this Mac and sends nothing anywhere.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            }
            if problem != nil {
                Button("Try again") { Task { await workspace.refreshUsage() } }.controlSize(.large).disabled(workspace.isRefreshingUsage)
            } else if isOn { ProgressView() } else {
                Button("Turn on counting") { Task { await workspace.setTracking(true) } }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!workspace.isReady)
                    .accessibilityIdentifier("project-control.usage.enable")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }

    // MARK: The sum

    private func sum(_ snapshot: TokenUsageSnapshot, width: CGFloat) -> some View {
        let counters = snapshot.totalCounters, split = TokenText.split(snapshot.entities), total = max(split.reduce(0) { $0 + $1.amount }, 1)
        let uncounted = snapshot.entities.count { $0.counters.totalTokens == nil }
        return VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 40) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(TokenText.short(counters.totalTokens)).font(.system(size: 52, weight: .semibold)).contentTransition(.numericText())
                    Text("tokens in \(snapshot.entities.count.formatted()) sessions").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    ToolSplitBar(amounts: split, height: 12)
                    ForEach(split, id: \.provider) { part in
                        HStack(spacing: 8) {
                            Circle().fill(Palette.tool(part.provider)).frame(width: 9, height: 9)
                            Text(part.provider.displayName)
                            Spacer()
                            Text(TokenText.short(Int64(part.amount))).monospacedDigit()
                            Text("\(Int((part.amount / total * 100).rounded()))%").foregroundStyle(.secondary).monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            }
            Divider()
            HStack(alignment: .top, spacing: 32) {
                detail("Sent to the model", TokenText.short(counters.inputTokens))
                detail("Of that, from the cache", Self.share(counters.cachedInputTokens, of: counters.inputTokens))
                detail("Written by the model", TokenText.short(counters.outputTokens))
                if uncounted > 0 { detail("Sessions without a count", uncounted.formatted()) }
                Spacer(minLength: 0)
            }
        }
        .panel(padding: 20)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium))
        }.accessibilityElement(children: .combine)
    }

    static func share(_ part: Int64?, of whole: Int64?) -> String {
        guard let part, let whole, whole > 0 else { return "Unknown" }
        return (Double(part) / Double(whole)).formatted(.percent.precision(.fractionLength(0)))
    }

    // MARK: Per day

    private func perDay(_ snapshot: TokenUsageSnapshot) -> some View {
        let days = history.last(range, key: historyKey)
        return section {
            GroupTitle(title: "Per day") {
                Picker("Project", selection: $historyKey) {
                    Text("All projects").tag(Optional<String>.none)
                    ForEach(snapshot.projects.sorted { ($0.counters.totalTokens ?? 0) > ($1.counters.totalTokens ?? 0) }) { project in
                        Text(project.projectRoot.map(AgentSessionRecord.folderName) ?? "Unknown folder").tag(Optional(project.projectKey))
                    }
                }.labelsHidden().fixedSize()
                Picker("Period", selection: $range) { Text("7 days").tag(7); Text("30 days").tag(30) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                if days.contains(where: { $0.tokens > 0 }) { TokenDayChart(days: days) }
                else {
                    QuietLine(text: "Nothing recorded in this period. Counting per day starts when counting is turned on.", symbol: "calendar")
                }
            }
            .panel(padding: 14)
        }
    }

    // MARK: Per project

    private func perProject(_ usage: [AssignedTokenUsage]) -> some View {
        let rows = usage.filter { $0.projectID != nil }, largest = Double(rows.first?.counters.totalTokens ?? 1)
        return section {
            GroupTitle(title: "By project", count: rows.count) {
                if rows.count > Self.projectLimit {
                    Button(showsAllProjects ? "Show the largest" : "Show all") { showsAllProjects.toggle() }.buttonStyle(.link)
                }
            }
            VStack(spacing: 0) {
                ForEach(showsAllProjects ? rows : Array(rows.prefix(Self.projectLimit)), id: \.projectID) { row in
                    if let id = row.projectID {
                        Button { model.show(id) } label: {
                            HStack(spacing: 14) {
                                Beacon(name: workspace.title(for: id), seed: id.rawValue, size: 26)
                                Text(workspace.title(for: id)).fontWeight(.medium).lineLimit(1).frame(width: 170, alignment: .leading)
                                GeometryReader { proxy in
                                    ToolSplitBar(amounts: TokenText.split(row.entities), height: 8)
                                        .frame(width: max(8, proxy.size.width * Double(row.counters.totalTokens ?? 0) / max(largest, 1)))
                                        .frame(maxHeight: .infinity)
                                }.frame(height: 26)
                                Text(TokenText.short(row.counters.totalTokens)).monospacedDigit().frame(width: 64, alignment: .trailing)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                        }
                        .buttonStyle(RowButtonStyle())
                        .help(Self.explain(row))
                        .accessibilityLabel("\(workspace.title(for: id)): \(TokenText.short(row.counters.totalTokens)) tokens")
                    }
                }
            }
            .padding(6).panel()
        }
    }

    static func explain(_ row: AssignedTokenUsage) -> String {
        let split = TokenText.split(row.entities).filter { $0.amount > 0 }.map { "\($0.provider.displayName): \(TokenText.short(Int64($0.amount)))" }
        return (split + ["\(row.threadCount) session\(row.threadCount == 1 ? "" : "s")"] + (row.unknownThreadCount > 0 ? ["\(row.unknownThreadCount) without a count"] : [])).joined(separator: "\n")
    }

    // MARK: Without a project

    @ViewBuilder private func unassigned(_ usage: [AssignedTokenUsage]) -> some View {
        let loose = usage.first { $0.projectID == nil }
        let folders = Dictionary(grouping: (loose?.entities ?? []).filter { ($0.workspacePath ?? $0.projectRoot)?.hasPrefix("/") == true }) { $0.workspacePath ?? $0.projectRoot ?? "" }
            .map { (path: $0.key, tokens: TokenCounters.aggregate($0.value.map(\.counters)).totalTokens ?? 0) }.sorted { $0.tokens > $1.tokens }
        if !folders.isEmpty || !workspace.state.tokenMappings.isEmpty {
            section {
                GroupTitle("Not in a project", count: folders.isEmpty ? nil : folders.count)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(folders.prefix(12), id: \.path) { folder in
                        HStack(spacing: 12) {
                            Text(SortSessionsView.shortPath(folder.path)).lineLimit(1).truncationMode(.middle).help(folder.path).textSelection(.enabled)
                            Spacer()
                            Text(TokenText.short(folder.tokens)).foregroundStyle(.secondary).monospacedDigit()
                            Picker("Project", selection: Binding(get: { assignments[folder.path] }, set: { assignments[folder.path] = $0 })) {
                                Text("Choose a project").tag(Optional<ProjectID>.none)
                                ForEach(workspace.projects) { Text(workspace.title(for: $0.id)).tag(Optional($0.id)) }
                            }.labelsHidden().frame(width: 170)
                            Button("Assign") {
                                if let project = assignments[folder.path] { workspace.mapUsage(path: folder.path, to: project); assignments[folder.path] = nil }
                            }.disabled(assignments[folder.path] == nil)
                        }.accessibilityIdentifier("project-control.usage.unassigned-workspace")
                    }
                    if folders.count > 12 { Text("and \(folders.count - 12) smaller ones, listed under Sessions").font(.callout).foregroundStyle(.secondary) }
                    if !workspace.state.tokenMappings.isEmpty {
                        if !folders.isEmpty { Divider() }
                        ForEach(workspace.state.tokenMappings, id: \.canonicalWorkspacePath) { mapping in
                            HStack(spacing: 12) {
                                Text(SortSessionsView.shortPath(mapping.canonicalWorkspacePath)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer()
                                Text("counts toward \(workspace.title(for: mapping.projectID))").foregroundStyle(.secondary)
                                Button("Unassign…") { pendingUnassign = mapping }
                            }.accessibilityIdentifier("project-control.usage.assignment")
                        }
                    }
                    Text("An assignment covers the usage recorded in exactly that folder.").font(.caption).foregroundStyle(.secondary)
                }
                .panel(padding: 14)
            }
        }
    }

    private func agentLoop(_ snapshot: TokenUsageSnapshot) -> some View {
        section {
            GroupTitle("Agent loop runs", count: snapshot.agentLoopRuns.count)
            VStack(alignment: .leading, spacing: 8) {
                Text("Reported by the agent loop itself and not part of the sums above, because its passes can be the same sessions.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(snapshot.agentLoopRuns.prefix(20)) { run in
                    HStack {
                        Text(run.runID).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        if run.telemetryStatus != "complete" { Text(run.telemetryStatus.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary) }
                        Text(TokenText.short(run.counters.totalTokens)).monospacedDigit()
                    }
                }
            }
            .panel(padding: 14)
        }
    }

    // MARK: About

    private func about(_ snapshot: TokenUsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Count tokens on this Mac", isOn: Binding(get: { workspace.state.tokens.isEnabled }, set: { enabled in Task { await workspace.setTracking(enabled) } }))
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier("project-control.usage.enable")
            Text("The numbers come from the tools' session files and stay on this Mac. They are what the sessions recorded, not your bill or your plan's limit."
                + (snapshot.health.isPartial ? " Some sessions could not be read completely." : "")
                + (snapshot.historyIsPartial ? " The days before counting was turned on are incomplete." : ""))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
    }
}

extension TokenText {
    /// Why there is no new count, in words. Codes are for logs, not for people.
    static func problem(_ code: String?, isStale: Bool) -> String? {
        switch code {
        // The first count still runs, or counting is off: nothing went wrong.
        case "token_no_completed_scan", "token_tracking_disabled": return nil
        case nil, resetCode: return isStale ? "The counter has not finished a count for a while." : nil
        case "token_companion_unavailable": return "The counter could not be started."
        case "token_version_unsupported": return "The counter that answered does not belong to this version of Project Control. Quit the app and open it again."
        default: return "The last count did not finish. Project Control keeps trying."
        }
    }

    /// Something to know about a count that worked.
    static func remark(_ code: String?) -> String? {
        code == resetCode ? "One session started its count again from zero. Its highest count is kept, so its sum may be too low." : nil
    }
    private static let resetCode = "counter_reset_detected"
}

/// Tokens per day, summed once for each count instead of on every redraw.
struct TokenDays: Sendable {
    struct Day: Identifiable, Equatable, Sendable { var day: Date; var tokens: Int64; var id: Date { day } }
    private var byKey: [String: [Date: Int64]] = [:]

    init() {}
    init(_ history: [String: [TokenHistoryPoint]], calendar: Calendar = .current) {
        byKey = history.mapValues { points in
            points.reduce(into: [:]) { days, point in
                if let delta = point.deltaTokens, delta > 0 { days[calendar.startOfDay(for: point.observedAt), default: 0] += delta }
            }
        }
    }

    func last(_ count: Int, key: String?, now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: now), sources = key.map { [byKey[$0] ?? [:]] } ?? Array(byKey.values)
        return (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
            .map { day in Day(day: day, tokens: sources.reduce(0) { $0 + ($1[day] ?? 0) }) }
    }
}

/// One column per day; the day under the pointer in words above it.
private struct TokenDayChart: View {
    let days: [TokenDays.Day]
    @State private var selected: Date?

    var body: some View {
        let hovered = selected.flatMap { date in days.last { $0.day <= date } }
        let sum = days.reduce(0) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 10) {
            Text(hovered.map { "\($0.day.formatted(.dateTime.weekday(.wide).day().month())): \(TokenText.short($0.tokens))" }
                ?? "\(TokenText.short(sum)) in \(days.count) days").font(.callout).foregroundStyle(.secondary)
            Chart(days) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", day.tokens), width: .ratio(0.62))
                    .cornerRadius(3)
                    .foregroundStyle(Palette.live.opacity(hovered == nil || hovered == day ? 1 : 0.4))
            }
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: days.count > 10 ? 7 : 1)) { _ in
                    AxisValueLabel(format: days.count > 10 ? .dateTime.day().month(.abbreviated) : .dateTime.weekday(.abbreviated), centered: true)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel { if let tokens = value.as(Double.self) { Text(tokens == 0 ? "0" : TokenText.short(Int64(tokens))) } }
                }
            }
            .frame(height: 150)
            .accessibilityLabel("Tokens per day")
        }
    }
}

/// Every counted session, to sort and to look something up.
struct TokenSessionTable: View {
    struct Row: Identifiable {
        let id: String, tool: String, project: String, session: String, folder: String
        let input: Int64, cached: Int64, output: Int64, total: Int64
        let isKnown: Bool
    }
    let rows: [Row]
    @State private var order = [KeyPathComparator(\Row.total, order: .reverse)]

    @MainActor static func rows(_ snapshot: TokenUsageSnapshot, _ workspace: WorkspaceModel) -> [Row] {
        var projects: [String: String] = [:]
        for usage in workspace.assignedUsage { if let id = usage.projectID { for entity in usage.entities { projects[entity.id] = workspace.title(for: id) } } }
        return snapshot.entities.map { entity in
            Row(id: entity.id, tool: entity.provider == "codex" ? "Codex" : "Claude Code", project: projects[entity.id] ?? "None",
                session: entity.sessionID ?? entity.threadID ?? entity.entityKey, folder: entity.workspacePath ?? entity.projectRoot ?? "",
                input: entity.counters.inputTokens ?? 0, cached: entity.counters.cachedInputTokens ?? 0, output: entity.counters.outputTokens ?? 0,
                total: entity.counters.totalTokens ?? 0, isKnown: entity.counters.totalTokens != nil)
        }
    }

    var body: some View {
        Table(rows.sorted(using: order), sortOrder: $order) {
            TableColumn("Project", value: \.project) { Text($0.project).lineLimit(1) }.width(min: 110, ideal: 170)
            TableColumn("Tool", value: \.tool) { Text($0.tool) }.width(min: 70, ideal: 90)
            TableColumn("Total", value: \.total) { Text($0.isKnown ? $0.total.formatted() : "Unknown").monospacedDigit() }.width(min: 90, ideal: 120).alignment(.trailing)
            TableColumn("Sent", value: \.input) { Text($0.input.formatted()).monospacedDigit() }.width(min: 90, ideal: 120).alignment(.trailing)
            TableColumn("From cache", value: \.cached) { Text($0.cached.formatted()).monospacedDigit() }.width(min: 90, ideal: 120).alignment(.trailing)
            TableColumn("Written", value: \.output) { Text($0.output.formatted()).monospacedDigit() }.width(min: 80, ideal: 100).alignment(.trailing)
            TableColumn("Folder", value: \.folder) { Text(SortSessionsView.shortPath($0.folder)).lineLimit(1).truncationMode(.middle).help($0.folder) }.width(min: 120, ideal: 220)
            TableColumn("Session", value: \.session) { Text($0.session).font(.system(size: 11, design: .monospaced)).lineLimit(1).textSelection(.enabled) }.width(min: 100, ideal: 200)
        }
    }
}
