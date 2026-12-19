import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Send later times")
struct SendLaterTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test("Presets mean nine in the morning, also late at night and on a Monday")
    func presets() {
        let fridayNight = date(18, 23, 50)
        #expect(SendLaterPreset.inOneHour.date(from: fridayNight, calendar: calendar) == date(19, 0, 50))
        #expect(SendLaterPreset.tomorrowMorning.date(from: fridayNight, calendar: calendar) == date(19, 9))
        #expect(SendLaterPreset.mondayMorning.date(from: fridayNight, calendar: calendar) == date(21, 9))
        #expect(SendLaterPreset.mondayMorning.date(from: date(21, 10), calendar: calendar) == date(28, 9))
    }

    @Test("The same time is never offered twice")
    func sunday() {
        #expect(SendLaterPreset.offered(now: date(20, 12), calendar: calendar) == [.inOneHour, .tomorrowMorning])
        #expect(SendLaterPreset.offered(now: date(18, 12), calendar: calendar).count == 3)
    }

    @Test("Never early, up to an hour late, then not at all")
    func decision() {
        let nine = date(21, 9)
        #expect(SendLater.decision(sendAt: nine, now: date(21, 8, 59)) == .wait)
        #expect(SendLater.decision(sendAt: nine, now: nine) == .send)
        #expect(SendLater.decision(sendAt: nine, now: date(21, 10)) == .send)
        #expect(SendLater.decision(sendAt: nine, now: date(21, 10, 1)) == .tooLate)
    }
}
