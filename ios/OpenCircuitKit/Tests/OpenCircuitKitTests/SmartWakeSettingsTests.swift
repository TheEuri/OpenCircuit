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
        XCTAssertTrue(alarm.tidied(at: deadline.addingTimeInterval(119)).isOn, "the iPhone alarm is still to ring")
        let spent = alarm.tidied(at: deadline.addingTimeInterval(4 * 60))
        XCTAssertFalse(spent.isOn)
        XCTAssertNil(spent.onceDeadline)
        XCTAssertEqual(weekly([2]).tidied(at: .distantFuture), weekly([2]), "a repeating alarm is never spent")
    }

    // MARK: Changes and skipped mornings

    func testANewTimeOrDaysMakesANewAlarm() throws {
        let calendar = try calendar()
        let now = try date("2026-12-21 23:00", calendar)
        let old = weekly([2, 3]).skipped(try date("2026-12-22 07:00", calendar))
        var later = old
        later.minuteOfDay = 8 * 60
        XCTAssertNil(later.saved(over: old, at: now, calendar: calendar).skipping)
        var once = old
        once.weekdays = []
        let saved = once.saved(over: old, at: now, calendar: calendar)
        XCTAssertEqual(saved.onceDeadline, try date("2026-12-22 07:00", calendar))
        XCTAssertEqual(saved.armedAt, now)
        XCTAssertNil(saved.skipping)
        var off = old
        off.isOn = false
        XCTAssertNil(off.saved(over: old, at: now, calendar: calendar).onceDeadline)
    }

    func testAQuietIPhoneLastsOneMorning() throws {
        let calendar = try calendar()
        let deadline = try date("2026-12-22 07:00", calendar), now = try date("2026-12-22 06:55", calendar)
        var old = weekly([2, 3])
        old.phoneQuiet = deadline
        XCTAssertTrue(old.isPhoneQuiet(deadline, calendar: calendar))
        XCTAssertFalse(old.isPhoneQuiet(deadline.addingTimeInterval(7 * 86_400), calendar: calendar))
        var edited = old
        edited.windowMinutes = 30
        XCTAssertEqual(edited.saved(over: old, at: now, calendar: calendar).phoneQuiet, deadline)
        edited.minuteOfDay = 8 * 60
        XCTAssertNil(edited.saved(over: old, at: now, calendar: calendar).phoneQuiet, "a new alarm sounds on both")
        XCTAssertEqual(old.tidied(at: deadline.addingTimeInterval(60)).phoneQuiet, deadline)
        XCTAssertNil(old.tidied(at: deadline.addingTimeInterval(4 * 60)).phoneQuiet)
        XCTAssertEqual(try JSONDecoder().decode(SmartWakeSettings.self, from: JSONEncoder().encode(old)), old)
    }

    /// Up at 6:50, then a different vibration at 6:55: 7:00 must stay quiet.
    func testOtherChangesLeaveTheMorningAsItWas() throws {
        let calendar = try calendar()
        let deadline = try date("2026-12-22 07:00", calendar), now = try date("2026-12-22 06:55", calendar)
        for alarm in [weekly([2, 3]), SmartWakeSettings(isOn: true, onceDeadline: deadline)] {
            let old = alarm.skipped(deadline)
            var edited = old
            edited.pattern = .pulsed
            edited.windowMinutes = 0
            let saved = edited.saved(over: old, at: now, calendar: calendar)
            XCTAssertEqual(saved.skipping, deadline)
            XCTAssertEqual(saved.onceDeadline, old.onceDeadline)
            XCTAssertEqual(saved.armedAt, old.armedAt)
            XCTAssertEqual(saved.pattern, .pulsed)
            XCTAssertNotEqual(saved.nextOccurrence(after: now, calendar: calendar)?.deadline, deadline)
        }
    }

    /// Changed at 6:31 to half an hour before seven: whoever does that is awake, and nobody calls them at 6:32.
    func testALongerWindowCountsAsMakingTheAlarmAnew() throws {
        let calendar = try calendar()
        let now = try date("2026-12-22 06:31", calendar), evening = try date("2026-12-21 22:00", calendar)
        let deadline = try date("2026-12-22 07:00", calendar)
        var old = SmartWakeSettings(isOn: true, onceDeadline: deadline, armedAt: evening)
        old.windowMinutes = 15
        var longer = old
        longer.windowMinutes = 30
        let saved = longer.saved(over: old, at: now, calendar: calendar)
        XCTAssertEqual(saved.armedAt, now)
        XCTAssertEqual(saved.onceDeadline, deadline)
        XCTAssertEqual(old.saved(over: longer, at: now, calendar: calendar).armedAt, evening, "a shorter one can only wait longer")
    }

    func testASkippedMorningIsPassedOverOnce() throws {
        let calendar = try calendar()
        let now = try date("2026-12-21 23:00", calendar), tuesday = try date("2026-12-22 07:00", calendar)
        let daily = weekly([1, 2, 3, 4, 5, 6, 7]).skipped(tuesday)
        XCTAssertEqual(daily.nextOccurrence(after: now, calendar: calendar)?.deadline, try date("2026-12-23 07:00", calendar))
        XCTAssertEqual(daily.skippedDeadline(after: now, calendar: calendar), tuesday)
        XCTAssertNil(daily.skippedDeadline(after: tuesday, calendar: calendar))
        XCTAssertEqual(weekly([3]).skipped(tuesday).nextOccurrence(after: now, calendar: calendar)?.deadline,
                       try date("2026-12-29 07:00", calendar), "the only weekday comes back next week")
        XCTAssertNil(daily.tidied(at: tuesday.addingTimeInterval(4 * 60)).skipping)
        XCTAssertNotNil(daily.tidied(at: tuesday.addingTimeInterval(60)).skipping)
    }

    func testASkippedDayHoldsInAnotherTimeZone() throws {
        let home = try calendar(), away = try calendar("Europe/Lisbon")
        let alarm = weekly([1, 2, 3, 4, 5, 6, 7]).skipped(try date("2026-12-22 07:00", home))
        let now = try date("2026-12-22 03:00", away)
        XCTAssertEqual(alarm.skippedDeadline(after: now, calendar: away), try date("2026-12-22 07:00", away))
        XCTAssertEqual(alarm.nextOccurrence(after: now, calendar: away)?.deadline, try date("2026-12-23 07:00", away))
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
                                      phoneDelayMinutes: 5, pattern: .pulsed)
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
        XCTAssertEqual(odd.pattern, .steady)
    }

    func testTheOfferedChoicesIncludeTheDefaults() {
        XCTAssertTrue(SmartWakeSettings.windowChoices.contains(SmartWakeSettings.defaultWindowMinutes))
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
