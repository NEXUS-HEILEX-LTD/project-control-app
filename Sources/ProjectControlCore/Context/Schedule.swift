import Foundation

/// Something that the owner wants done again and again, or once later. It runs
/// while Project Control is open and the Mac is awake.
public struct Schedule: Codable, Equatable, Identifiable, Sendable {
    public enum Rhythm: Codable, Equatable, Hashable, Sendable {
        case once
        /// Every so many hours.
        case hours(Int)
        case daily
        /// Monday to Friday.
        case weekdays
        /// 1 is Sunday, as in the calendar.
        case weekly(Int)
    }
    public let id: String
    public var prompt: String
    /// Nil: all projects, through the Manager.
    public var project: ProjectID?
    /// Nil: what the project worked with last.
    public var provider: AgentProvider?
    public var level: PermissionLevel
    public var place: WorkPlace
    public var rhythm: Rhythm
    /// The minute of the day, in the owner's own time.
    public var minute: Int
    public var nextAt: Date?
    /// Whether one that was missed runs once when the app is back.
    public var catchesUp: Bool
    public var isOn: Bool
    public var lastAt: Date?
    /// Why the last one did not begin.
    public var problem: String?
    /// The session it started last, by the ID the lists use.
    public var session: String?
    /// The time that was missed and did not run.
    public var missedAt: Date?

    public static let maximumPrompt = 20_000

    public init(id: String = "schedule-" + UUID().uuidString.lowercased(), prompt: String, project: ProjectID?, provider: AgentProvider? = nil, level: PermissionLevel = .auto,
                place: WorkPlace = .folder, rhythm: Rhythm, minute: Int, startsAt: Date? = nil, catchesUp: Bool = true, now: Date = Date(), calendar: Calendar = .current) {
        self.id = id; self.prompt = prompt; self.project = project; self.provider = provider; self.level = level; self.place = place; self.rhythm = rhythm
        self.minute = min(max(minute, 0), 1_439); self.catchesUp = catchesUp; isOn = true
        nextAt = rhythm == .once ? startsAt : next(after: now, calendar: calendar)
    }

    /// The next time after a moment. Nil: there is none.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        let time = DateComponents(hour: minute / 60, minute: minute % 60)
        switch rhythm {
        case .once: return nil
        case let .hours(count):
            // From the time of day on, so that it stays at the same minute.
            guard let first = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: date) else { return nil }
            let step = TimeInterval(max(1, count)) * 3_600
            var next = first.addingTimeInterval(-86_400)
            while next <= date { next += step }
            return next
        case .daily: return Self.next(time, after: date, calendar) { _ in true }
        case .weekdays: return Self.next(time, after: date, calendar) { (2...6).contains(calendar.component(.weekday, from: $0)) }
        case let .weekly(day):
            var time = time; time.weekday = min(max(day, 1), 7)
            return Self.next(time, after: date, calendar) { _ in true }
        }
    }

    /// The next day on which it is this time, and that fits. When the clocks go
    /// back, an hour comes twice, and only the first one counts.
    private static func next(_ time: DateComponents, after date: Date, _ calendar: Calendar, _ fits: (Date) -> Bool) -> Date? {
        var last = date
        for _ in 0..<12 {
            guard let next = calendar.nextDate(after: last, matching: time, matchingPolicy: .nextTime) else { return nil }
            let first = calendar.nextDate(after: calendar.startOfDay(for: next).addingTimeInterval(-1), matching: time, matchingPolicy: .nextTime)
            if first == next, fits(next) { return next }
            last = next
        }
        return nil
    }

    public enum Due: Equatable, Sendable { case notYet, now, missed(Date) }
    /// So late it still counts as in time: the Mac was only busy.
    static let patience: TimeInterval = 600

    public func due(now: Date = Date()) -> Due {
        guard isOn, let nextAt, nextAt <= now else { return .notYet }
        return now.timeIntervalSince(nextAt) <= Self.patience ? .now : .missed(nextAt)
    }

    /// It begins now, or its time has gone by.
    public mutating func moveOn(ran: Bool, missed: Date? = nil, now: Date = Date(), calendar: Calendar = .current) {
        if ran { lastAt = now; missedAt = nil } else { missedAt = missed }
        nextAt = next(after: now, calendar: calendar)
        if nextAt == nil { isOn = false }
    }

    /// In a few words, for a list.
    public func when(calendar: Calendar = .current, locale: Locale = .current) -> String {
        var time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar); time.timeZone = calendar.timeZone
        let clock = (calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()).formatted(time)
        switch rhythm {
        case .once:
            var day = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar); day.timeZone = calendar.timeZone
            return (nextAt ?? lastAt ?? missedAt).map { "Once, \($0.formatted(day))" } ?? "Once"
        case let .hours(count): return count == 1 ? "Every hour" : "Every \(count) hours"
        case .daily: return "Every day at \(clock)"
        case .weekdays: return "Monday to Friday at \(clock)"
        case let .weekly(day): return "Every \(Self.dayName(day)) at \(clock)"
        }
    }

    public static func dayName(_ day: Int) -> String { ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][min(max(day, 1), 7) - 1] }
}
