import XCTest
@testable import OpenCircuitKit

final class SmartWakeReminderPlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo") ?? .current
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }

    private func reminders(_ settings: SmartWakeSettings, bedtime: Int? = nil, isOnStrap: @escaping (Date) -> Bool = { _ in true },
                           at now: Date) -> [SmartWakeReminderPlan.Reminder] {
        SmartWakeReminderPlan.reminders(for: settings, bedtime: bedtime, isOnStrap: isOnStrap, at: now, calendar: calendar)
    }

    func testEveryComingNightHasItsOwn() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: Set(1...7))
        let found = reminders(alarm, at: try date(21, 12))
        XCTAssertEqual(found.count, 7)
        XCTAssertEqual(found.first, .init(deadline: try date(22, 7), at: try date(21, 22, 30)))
        XCTAssertEqual(found.last, .init(deadline: try date(28, 7), at: try date(27, 22, 30)))
        XCTAssertEqual(reminders(alarm, at: try date(21, 23)).first?.deadline, try date(23, 7), "tonight's is over")
    }

    func testAKnownBedtimeDecides() throws {
        let alarm = SmartWakeSettings(isOn: true, onceDeadline: try date(22, 7))
        XCTAssertEqual(reminders(alarm, bedtime: 23 * 60 + 30, at: try date(21, 12)).map(\.at), [try date(21, 23)])
        XCTAssertEqual(reminders(alarm, bedtime: 30, at: try date(21, 12)).map(\.at), [try date(22, 0)])
        XCTAssertEqual(reminders(alarm, bedtime: 20 * 60, at: try date(21, 12)).map(\.at), [try date(21, 21)],
                       "not before the night may begin")
        XCTAssertEqual(reminders(alarm, bedtime: 5 * 60, at: try date(21, 12)).map(\.at), [try date(21, 22, 30)],
                       "a bedtime two hours before the alarm isn't this night's")
    }

    func testNoneWhenTheAppIsNotNeeded() throws {
        XCTAssertTrue(reminders(SmartWakeSettings(isOn: true, windowMinutes: 0, weekdays: [2]), at: try date(21, 12)).isEmpty)
        XCTAssertTrue(reminders(SmartWakeSettings(isOn: false, weekdays: [2]), at: try date(21, 12)).isEmpty)
        let skipped = SmartWakeSettings(isOn: true, onceDeadline: try date(22, 7)).skipped(try date(22, 7))
        XCTAssertTrue(reminders(skipped, at: try date(21, 12)).isEmpty)
    }

    /// Tuesday was skipped, and the app hasn't run since to give the strap its Tuesday back.
    func testAMorningTheStrapDoesNotHaveIsRemindedEvenWithoutAnEarlyCall() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, windowMinutes: 0, weekdays: [3, 4]), tuesday = try date(29, 7)
        XCTAssertEqual(reminders(alarm, isOnStrap: { $0 != tuesday }, at: try date(22, 12)).map(\.deadline), [tuesday])
    }
}
