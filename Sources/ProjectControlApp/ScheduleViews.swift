import ProjectControlCore
import SwiftUI

/// How a schedule reads.
@MainActor
enum ScheduleText {
    /// A time to come, however far away it is.
    static func next(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(.dateTime.hour().minute()), days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<1: return "today at \(time)"
        case 1: return "tomorrow at \(time)"
        case 2...6: return date.formatted(.dateTime.weekday(.wide)) + " at \(time)"
        default: return date.formatted(.dateTime.day().month(.wide)) + " at \(time)"
        }
    }

    static func place(_ place: WorkPlace) -> String? {
        switch place { case .folder: nil; case .copy: "on a branch of its own"; case .cloud: "in the cloud" }
    }

    /// When, with what, and where.
    static func words(_ schedule: Schedule, project: String?, now: Date = Date()) -> String {
        [project, schedule.when(), schedule.provider?.displayName, place(schedule.place), schedule.isOn && schedule.rhythm != .once ? schedule.nextAt.map { "next " + next($0, now: now) } : nil]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }
}

/// Prompts that run at their time: those of a project, or of all.
struct ScheduleSection: View {
    let model: PortfolioModel
    /// Nil: those of every project.
    let project: ProjectID?

    var body: some View {
        let routines = model.routines!, schedules = routines.schedules(of: project)
        VStack(alignment: .leading, spacing: 10) {
            GroupTitle(title: "Scheduled prompts", count: schedules.isEmpty ? nil : schedules.count) {
                Button { routines.editing = routines.draft(for: project) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("New scheduled prompt").accessibilityLabel("New scheduled prompt").accessibilityIdentifier("project-control.schedule.new")
            }
            VStack(spacing: 2) {
                if schedules.isEmpty { QuietLine(text: "Nothing is scheduled. A prompt can run by itself, such as every Monday at nine.", symbol: "clock") }
                ForEach(schedules) { ScheduleRow(schedule: $0, model: model, showsProject: project == nil) }
            }.padding(6).panel()
            Text("They run while Project Control is open and this Mac is awake.").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.schedules")
    }
}

struct ScheduleRow: View {
    let schedule: Schedule
    let model: PortfolioModel
    let showsProject: Bool
    @State private var isRemoving = false

    private var routines: RoutineCenter { model.routines }

    var body: some View {
        let isAtWork = routines.isAtWork(schedule)
        HStack(alignment: .top, spacing: 12) {
            Group { if isAtWork { LiveRing(width: 2).frame(width: 14, height: 14) } else { Image(systemName: schedule.isOn ? "clock" : "clock.badge.xmark").foregroundStyle(.secondary) } }
                .frame(width: 20).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(ApplicationVisibleText.shown(schedule.prompt)).lineLimit(2).foregroundStyle(schedule.isOn ? .primary : .secondary)
                TimelineView(.everyMinute) { _ in
                    Text(ScheduleText.words(schedule, project: showsProject ? routines.name(schedule) : nil)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = schedule.problem { ScheduleProblem(schedule: schedule, problem: problem, model: model) }
            }
            Spacer(minLength: 8)
            Menu { choices } label: { Image(systemName: "ellipsis").frame(width: 18) }
                .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().help("Run, change, or remove it").accessibilityLabel("More about this scheduled prompt")
            // One that ran once and is over is not switched on again.
            if schedule.nextAt != nil || schedule.rhythm != .once {
                Toggle("On", isOn: Binding { schedule.isOn } set: { routines.turn(schedule.id, on: $0) }).toggleStyle(.switch).controlSize(.mini).labelsHidden().padding(.top, 1)
                    .accessibilityLabel("Runs at its time").accessibilityIdentifier("project-control.schedule.on")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .modifier(HoverRow())
        .onTapGesture { routines.editing = schedule }
        .contextMenu { choices }
        .confirmationDialog("Remove this scheduled prompt?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { routines.remove(schedule.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("What it has started stays.") }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.schedule")
    }

    @ViewBuilder private var choices: some View {
        Button("Run it now") { Task { await routines.run(schedule.id, isOwners: true) } }
        if let id = schedule.session { Button("Show what it started last") { routines.show(id) } }
        Button("Change…") { routines.editing = schedule }
        Divider()
        Button("Remove…") { isRemoving = true }
    }
}

/// Why it did not run, and what the owner can do.
struct ScheduleProblem: View {
    let schedule: Schedule
    let problem: String
    let model: PortfolioModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.needsYou).accessibilityHidden(true)
            Text((schedule.missedAt.map { "It did not run \(ScheduleText.missed($0)). " } ?? "") + problem).fixedSize(horizontal: false, vertical: true)
            Button("Run it now") { Task { await model.routines.run(schedule.id, isOwners: true) } }.buttonStyle(.link)
            Button("OK") { model.routines.forgetProblem(schedule.id) }.buttonStyle(.link)
        }.font(.callout)
    }
}

extension ScheduleText {
    /// A time that has gone by.
    static func missed(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDate(date, inSameDayAs: now) { return "at \(time)" }
        return "on " + date.formatted(.dateTime.day().month(.wide)) + " at \(time)"
    }
}

/// The window in which the owner writes a prompt for later down.
struct ScheduleSheet: View {
    let model: PortfolioModel
    @State private var schedule: Schedule
    @State private var kind: Kind
    @State private var hours: Int
    @State private var day: Int
    @State private var time: Date
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case once = "Once", hours = "Every few hours", daily = "Every day", weekdays = "Monday to Friday", weekly = "Every week"
        var id: Self { self }
    }

    init(model: PortfolioModel, schedule: Schedule, now: Date = Date()) {
        self.model = model
        _schedule = State(initialValue: schedule)
        _hours = State(initialValue: { if case let .hours(count) = schedule.rhythm { count } else { 4 } }())
        _day = State(initialValue: { if case let .weekly(day) = schedule.rhythm { day } else { 2 } }())
        _kind = State(initialValue: { switch schedule.rhythm { case .once: .once; case .hours: .hours; case .daily: .daily; case .weekdays: .weekdays; case .weekly: .weekly } }())
        let calendar = Calendar.current, once = schedule.rhythm == .once ? schedule.nextAt : nil
        _time = State(initialValue: once ?? calendar.date(bySettingHour: schedule.minute / 60, minute: schedule.minute % 60, second: 0, of: now) ?? now)
    }

    private var isNew: Bool { model.routines[schedule.id] == nil }
    private var rhythm: Schedule.Rhythm {
        switch kind { case .once: .once; case .hours: .hours(hours); case .daily: .daily; case .weekdays: .weekdays; case .weekly: .weekly(day) }
    }
    private var isPast: Bool { kind == .once && time <= Date() }
    private var canSave: Bool { !schedule.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isPast }
    private var levels: [PermissionLevel] { PermissionLevel.allCases.filter { $0 != .full } }

    var body: some View {
        SheetFrame(title: isNew ? "Schedule a prompt" : "Change a scheduled prompt", subtitle: "It runs while Project Control is open and this Mac is awake.") {
            Form {
                Section {
                    TextField("Prompt", text: $schedule.prompt, prompt: Text("What should happen?"), axis: .vertical).lineLimit(3...8).labelsHidden().accessibilityIdentifier("project-control.schedule.prompt")
                }
                Section {
                    Picker("Project", selection: $schedule.project) {
                        Text("All projects, through the Manager").tag(Optional<ProjectID>.none)
                        ForEach(model.sessions.projectChoices) { Text(model.projectName($0.id)).tag(Optional($0.id)) }
                    }.accessibilityIdentifier("project-control.schedule.project")
                    if schedule.project == nil {
                        SheetNote(text: model.fleet.settings.startsAtOnce ? "The Manager plans it and starts it at once, as you chose in Settings for commands to all projects." : "The Manager plans it, and its plan waits for you on Home. In Settings you can let such plans start at once.")
                    }
                    Picker("How often", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.accessibilityIdentifier("project-control.schedule.rhythm")
                    if kind == .hours { Stepper("Every \(hours == 1 ? "hour" : "\(hours) hours")", value: $hours, in: 1...24) }
                    if kind == .weekly { Picker("Day", selection: $day) { ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { Text(Schedule.dayName($0)).tag($0) } } }
                    if kind == .once { DatePicker("When", selection: $time) } else { DatePicker(kind == .hours ? "Counted from" : "At", selection: $time, displayedComponents: .hourAndMinute) }
                    if isPast { SheetNote(text: "This time has gone by.", isWarning: true) }
                }
                if schedule.project != nil {
                    Section {
                        Picker("With", selection: $schedule.provider) {
                            Text("The tool the project starts with").tag(Optional<AgentProvider>.none)
                            ForEach(AgentProvider.allCases.reversed()) { Text($0.displayName).tag(Optional($0)) }
                        }
                        Picker("Where", selection: $schedule.place) {
                            Text("In the project's folder").tag(WorkPlace.folder)
                            Text("On a branch of its own").tag(WorkPlace.copy)
                            Text("In the cloud").tag(WorkPlace.cloud)
                        }
                        if schedule.place != .cloud { Picker("How freely", selection: $schedule.level) { ForEach(levels) { Text($0.title).tag($0) } } }
                        SheetNote(text: freedom)
                    }
                }
                Section {
                    Toggle(isOn: $schedule.catchesUp) {
                        Text("Make up for a missed time")
                        Text("When the Mac slept or Project Control was closed, it runs once as soon as it can.")
                    }
                }
            }.formStyle(.grouped)
        } actions: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(isNew ? "Schedule" : "Save") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canSave).accessibilityIdentifier("project-control.schedule.save")
        }
        .frame(width: 560, height: 620)
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.schedule.sheet")
    }

    private var freedom: String {
        if schedule.place == .cloud { return "The project's code on GitHub goes to the computers of the tool's maker, as with every session in the cloud. It works on a branch of its own." }
        return switch schedule.level {
        case .auto: "It decides by itself what it may do, within the tool's rules. Nobody has to be there."
        case .plan: "It looks and plans, and changes nothing."
        default: "Where it needs your word, it waits until you are there."
        }
    }

    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let done = Schedule(id: schedule.id, prompt: schedule.prompt.trimmingCharacters(in: .whitespacesAndNewlines), project: schedule.project, provider: schedule.project == nil ? nil : schedule.provider,
            level: schedule.level, place: schedule.project == nil ? .folder : schedule.place, rhythm: rhythm, minute: (parts.hour ?? 0) * 60 + (parts.minute ?? 0), startsAt: kind == .once ? time : nil,
            catchesUp: schedule.catchesUp)
        model.routines.save(done)
        dismiss()
    }
}
