import XCTest
@testable import OpenCircuitKit

final class SmartWakeSettingsTests: XCTestCase {
    private func calendar(_ zone: String = "America/Sao_Paulo") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    private func date(_ text: String, _ calendar: Calendar) throws -> Date {
        let parts = text.split { "-T: ".contains($0) }.compactMap { Int($0) }
        return try XCTUnwrap(calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4],
            second: parts.count > 5 ? parts[5] : 0)))
    }

    private func weekly(_ days: Set<Int>, _ hour: Int = 7, _ minute: Int = 0, window: Int = 15) -> SmartWakeSettings {
        SmartWakeSettings(isOn: true, minuteOfDay: hour * 60 + minute, windowMinutes: window, weekdays: days)
    }

    // MARK: The next deadline

    func testWeekdaysPickTheNextChosenDay() throws {
        let calendar = try calendar()
        let weekdays = weekly([2, 3, 4, 5, 6])
        // 2026-12-21 is a Monday.
        XCTAssertEqual(weekdays.nextOccurrence(after: try date("2026-12-21 06:00", calendar), calendar: calendar)?.deadline,
                       try date("2026-12-21 07:00", calendar))
        XCTAssertEqual(weekdays.nextOccurrence(after: try date("2026-12-21 07:00", calendar), calendar: calendar)?.deadline,
                       try date("2026-12-22 07:00", calendar), "a deadline that is now is no longer next")
        XCTAssertEqual(weekdays.nextOccurrence(after: try date("2026-12-25 23:00", calendar), calendar: calendar)?.deadline,
                       try date("2026-12-28 07:00", calendar), "over the weekend")
    }

    func testOneWeekdayComesBackNextWeek() throws {
        let calendar = try calendar()
        XCTAssertEqual(weekly([2]).nextOccurrence(after: try date("2026-12-21 07:00:01", calendar), calendar: calendar)?.deadline,
                       try date("2026-12-28 07:00", calendar))
    }

    func testADeadlineJustAfterMidnight() throws {
        let calendar = try calendar()
        let alarm = weekly([3], 0, 5, window: 30)   // Tuesday 00:05
        let next = try XCTUnwrap(alarm.nextOccurrence(after: try date("2026-12-21 23:00", calendar), calendar: calendar))
        XCTAssertEqual(next.deadline, try date("2026-12-22 00:05", calendar))
        XCTAssertEqual(next.windowStart, try date("2026-12-21 23:35", calendar), "the window starts the day before")
        XCTAssertTrue(next.allowsCall(at: try date("2026-12-21 23:40", calendar)))
    }

    func testOffHasNoDeadline() throws {
        let calendar = try calendar()
        var alarm = weekly([2])
        alarm.isOn = false
        XCTAssertNil(alarm.nextOccurrence(after: try date("2026-12-20 12:00", calendar), calendar: calendar))
    }

    // MARK: Once

    func testOnceRingsAtTheNextSuchTimeAndThenSwitchesOff() throws {
        let calendar = try calendar()
        let evening = try date("2026-12-21 23:00", calendar), deadline = try date("2026-12-22 07:00", calendar)
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 7 * 60).armed(at: evening, calendar: calendar)
        XCTAssertEqual(alarm.onceDeadline, deadline)
        XCTAssertEqual(alarm.nextOccurrence(after: evening, calendar: calendar)?.deadline, deadline)
        XCTAssertNil(alarm.nextOccurrence(after: deadline, calendar: calendar))
        XCTAssertTrue(alarm.switchedOffIfSpent(at: deadline.addingTimeInterval(3 * 60)).isOn,
                      "the iPhone alarm that follows is still to ring, or ringing")
        let spent = alarm.switchedOffIfSpent(at: deadline.addingTimeInterval(33 * 60))
        XCTAssertFalse(spent.isOn)
        XCTAssertNil(spent.onceDeadline)
    }

    func testArmingARepeatingAlarmForgetsTheOnceDate() throws {
        let calendar = try calendar()
        var alarm = SmartWakeSettings(isOn: true).armed(at: try date("2026-12-21 23:00", calendar), calendar: calendar)
        alarm.weekdays = [2]
        XCTAssertNil(alarm.armed(at: try date("2026-12-21 23:01", calendar), calendar: calendar).onceDeadline)
        XCTAssertEqual(alarm.switchedOffIfSpent(at: .distantFuture), alarm, "a repeating alarm is never spent")
    }

    // MARK: Clock changes

    func testSpringForwardGapRingsRightAfterIt() throws {
        let calendar = try calendar("America/New_York")
        // 2026-03-08: 02:00 jumps to 03:00.
        let next = weekly([1], 2, 30).nextOccurrence(after: try date("2026-03-07 22:00", calendar), calendar: calendar)
        XCTAssertEqual(next?.deadline, try date("2026-03-08 03:00", calendar))
    }

    func testFallBackRingsTheFirstTime() throws {
        let calendar = try calendar("America/New_York")
        // 2026-11-01: 01:30 happens twice, an hour apart.
        let next = try XCTUnwrap(weekly([1], 1, 30).nextOccurrence(after: try date("2026-10-31 22:00", calendar),
                                                                   calendar: calendar))
        let midnight = try date("2026-11-01 00:00", calendar)
        XCTAssertEqual(next.deadline.timeIntervalSince(midnight), 90 * 60, accuracy: 1)
    }

    // MARK: Saved settings

    func testSettingsSurviveARoundTrip() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 402, windowMinutes: 30, weekdays: [2, 4], phoneRings: false,
                                      phoneDelayMinutes: 5, pattern: .steady)
        XCTAssertEqual(try JSONDecoder().decode(SmartWakeSettings.self, from: JSONEncoder().encode(alarm)), alarm)
    }

    func testOldAndOddSavedSettingsStillOpen() throws {
        let empty = try JSONDecoder().decode(SmartWakeSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, SmartWakeSettings())
        let odd = try JSONDecoder().decode(SmartWakeSettings.self, from: Data("""
        {"isOn": true, "minuteOfDay": 9999, "windowMinutes": -5, "weekdays": [0, 2, 9], "phoneDelayMinutes": 900, "pattern": "disco"}
        """.utf8))
        XCTAssertEqual(odd.minuteOfDay, 1439)
        XCTAssertEqual(odd.windowMinutes, 0)
        XCTAssertEqual(odd.weekdays, [2])
        XCTAssertEqual(odd.phoneDelayMinutes, 30)
        XCTAssertEqual(odd.pattern, .pulsed)
    }

    func testTheOfferedChoicesIncludeTheDefaults() {
        XCTAssertTrue(SmartWakeSettings.windowChoices.contains(SmartWakeSettings.defaultWindowMinutes))
        XCTAssertTrue(SmartWakeSettings.phoneDelayChoices.contains(SmartWakeSettings.defaultPhoneDelayMinutes))
    }

    // MARK: Patterns

    func testACallIsUnderAMinuteAndEndsBeforeTheDeadline() {
        for pattern in SmartWakePattern.allCases {
            let end = pattern.call.last?.end ?? 0
            XCTAssertGreaterThan(end, 50, "\(pattern)")
            XCTAssertLessThan(end, 60, "\(pattern)")
            XCTAssertLessThan(end, SmartWakeOccurrence.quietBeforeDeadline, "\(pattern)")
            for (pulse, next) in zip(pattern.call, pattern.call.dropFirst()) {
                XCTAssertGreaterThan(next.start, pulse.end, "\(pattern): pulses never touch")
            }
            XCTAssertEqual(pattern.sample, Array(pattern.call.prefix(pattern.sample.count)))
            XCTAssertLessThanOrEqual(pattern.sample.last?.end ?? 99, 6)
        }
        XCTAssertEqual(SmartWakePattern.pulsed.call.count, 48)
        XCTAssertEqual(SmartWakePattern.pulsed.call[6], SmartWakePulse(start: 7, length: 0.5))
    }
}
