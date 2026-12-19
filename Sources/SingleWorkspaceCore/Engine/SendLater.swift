import Foundation

public enum SendLaterPreset: String, CaseIterable, Identifiable, Sendable {
    case inOneHour
    case tomorrowMorning
    case mondayMorning

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .inOneHour: "In one hour"
        case .tomorrowMorning: "Tomorrow morning"
        case .mondayMorning: "Monday morning"
        }
    }

    public func date(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .inOneHour:
            return now.addingTimeInterval(3600)
        case .tomorrowMorning:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        case .mondayMorning:
            return calendar.nextDate(
                after: now, matching: DateComponents(hour: 9, minute: 0, weekday: 2), matchingPolicy: .nextTime
            ) ?? now.addingTimeInterval(7 * 86_400)
        }
    }

    /// On a Sunday, tomorrow morning is Monday morning, so only one of them is offered.
    public static func offered(now: Date = Date(), calendar: Calendar = .current) -> [SendLaterPreset] {
        var seen: Set<Date> = []
        return allCases.filter { seen.insert($0.date(from: now, calendar: calendar)).inserted }
    }
}

public enum SendLater {
    /// A Mac that was asleep or a Copycat that was closed can still send this late. After that the user decides again.
    public static let longestDelay: TimeInterval = 3600

    public enum Decision: Equatable, Sendable {
        case wait
        case send
        case tooLate
    }

    public static func decision(sendAt: Date, now: Date = Date()) -> Decision {
        if now < sendAt { return .wait }
        return now.timeIntervalSince(sendAt) <= longestDelay ? .send : .tooLate
    }

    /// "today at 14:30", "tomorrow at 09:00" or "Mon, 21 Dec at 09:00", in the user's own time format.
    public static func label(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow at \(time)"
        }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) at \(time)"
    }
}
