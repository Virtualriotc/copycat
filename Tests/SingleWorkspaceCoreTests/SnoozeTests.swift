import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Snooze wakes at a sensible time and says when")
struct SnoozeTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    /// Wednesday, 6 January 2027.
    private func at(day: Int = 6, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    @Test("Later today means three hours from now during the day")
    func laterTodayInTheDay() {
        #expect(SnoozePreset.laterToday.wakeDate(from: at(14), calendar: calendar) == at(17))
    }

    @Test("Later today never wakes in the middle of the night")
    func laterTodayAtNight() {
        #expect(SnoozePreset.laterToday.wakeDate(from: at(22), calendar: calendar) == at(day: 7, 9))
        #expect(SnoozePreset.laterToday.wakeDate(from: at(21), calendar: calendar) == at(day: 7, 9))
        #expect(SnoozePreset.laterToday.wakeDate(from: at(20, 59), calendar: calendar) == at(23, 59))
    }

    @Test("The label shows the real wake time")
    func labelShowsRealTime() {
        func label(_ date: Date) -> String {
            SnoozePreset.shortWakeLabel(for: date, now: at(22), calendar: calendar)
        }
        #expect(label(at(22, 30)) == "In 30m")
        #expect(label(at(day: 7, 9)) == "Tomorrow 9am")
        #expect(label(at(day: 7, 1, 5)) == "Tomorrow 1:05am")
        #expect(label(at(day: 8, 14, 30)) == "Fri 2:30pm")
        #expect(label(at(day: 8, 0)) == "Fri 12am")
    }
}
