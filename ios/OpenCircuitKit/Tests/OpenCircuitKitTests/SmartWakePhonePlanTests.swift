import XCTest
@testable import OpenCircuitKit

final class SmartWakePhonePlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo") ?? .current
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
    }

    private func wanted(_ settings: SmartWakeSettings, skipping: Date? = nil, at now: Date) -> Set<SmartWakePhoneAlarm.When> {
        SmartWakePhonePlan.wanted(for: settings, skipping: skipping, at: now, calendar: calendar)
    }

    func testOneWeeklyAlarmPerChosenDay() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [2, 4], phoneDelayMinutes: 2)
        XCTAssertEqual(wanted(alarm, at: try date(21, 12)),
                       [.weekly(weekday: 2, minuteOfDay: 422), .weekly(weekday: 4, minuteOfDay: 422)])
    }

    func testADelayPastMidnightMovesToTheNextWeekday() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 23 * 60 + 59, weekdays: [7], phoneDelayMinutes: 2)
        XCTAssertEqual(wanted(alarm, at: try date(21, 12)), [.weekly(weekday: 1, minuteOfDay: 1)])
    }

    func testOffOrSilentWantsNothing() throws {
        XCTAssertTrue(wanted(SmartWakeSettings(isOn: false, weekdays: [2]), at: try date(21, 12)).isEmpty)
        XCTAssertTrue(wanted(SmartWakeSettings(isOn: true, weekdays: [2], phoneRings: false), at: try date(21, 12)).isEmpty)
    }

    func testOnceRingsOnceAfterItsDeadline() throws {
        let alarm = SmartWakeSettings(isOn: true, onceDeadline: try date(22, 7), phoneDelayMinutes: 5)
        XCTAssertEqual(wanted(alarm, at: try date(21, 23)), [.once(try date(22, 7, 5))])
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 3)), [.once(try date(22, 7, 5))],
                       "between the deadline and the ring it must stay")
        XCTAssertTrue(wanted(alarm, skipping: try date(22, 7), at: try date(22, 6, 50)).isEmpty)
        XCTAssertTrue(wanted(alarm, at: try date(22, 7, 6)).isEmpty)
    }

    /// "I'm awake" on a Tuesday: that day's alarm skips a week, the others stay, and once the skipped
    /// moment has passed the weekly alarm is wanted again.
    func testBeingAwakeSkipsTodayAndKeepsNextWeek() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [3, 4], phoneDelayMinutes: 2)
        let tuesday = try date(22, 7)
        XCTAssertEqual(wanted(alarm, skipping: tuesday, at: try date(22, 6, 50)),
                       [.once(try date(29, 7, 2)), .weekly(weekday: 4, minuteOfDay: 422)])
        XCTAssertEqual(wanted(alarm, skipping: tuesday, at: try date(22, 7, 3)),
                       [.weekly(weekday: 3, minuteOfDay: 422), .weekly(weekday: 4, minuteOfDay: 422)])
    }

    func testChangesAddBeforeTheyRemoveAndKeepWhatFits() throws {
        let keep = SmartWakePhoneAlarm(when: .weekly(weekday: 4, minuteOfDay: 422))
        let double = SmartWakePhoneAlarm(when: .weekly(weekday: 4, minuteOfDay: 422))
        let old = SmartWakePhoneAlarm(when: .weekly(weekday: 3, minuteOfDay: 422))
        let next = SmartWakePhoneAlarm.When.once(try date(29, 7, 2))
        let changes = SmartWakePhonePlan.changes(from: [keep, double, old], to: [next, keep.when])
        XCTAssertEqual(changes.add, [next])
        XCTAssertEqual(changes.remove, [double, old])
        XCTAssertTrue(SmartWakePhonePlan.changes(from: [keep], to: [keep.when]).isEmpty)
    }
}
