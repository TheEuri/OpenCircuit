import XCTest
@testable import OpenCircuitKit

final class SmartWakeStrapPlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo") ?? .current
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second)))
    }

    private func wanted(_ settings: SmartWakeSettings, at now: Date) -> SmartWakeStrapAlarm? {
        SmartWakeStrapPlan.wanted(for: settings, at: now, calendar: calendar)
    }

    // 2026-12-22 is a Tuesday, weekday 3.
    private func weekly(_ days: Set<Int>) -> SmartWakeSettings {
        SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: days)
    }

    func testARepeatingAlarmNeverChangesByItself() throws {
        for now in [try date(21, 23), try date(22, 7), try date(22, 7, 5), try date(26, 12)] {
            XCTAssertEqual(wanted(weekly([2, 3]), at: now), SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [2, 3]))
            XCTAssertNil(SmartWakeStrapPlan.nextChange(for: weekly([2, 3]), at: now, calendar: calendar))
        }
        XCTAssertNil(wanted(SmartWakeSettings(isOn: false, weekdays: [2]), at: try date(21, 23)))
    }

    func testASkippedMorningTakesItsDayOutAndPutsItBack() throws {
        let alarm = weekly([3, 4]).skipped(try date(22, 7))
        XCTAssertEqual(wanted(alarm, at: try date(22, 6, 50))?.weekdays, [4])
        XCTAssertEqual(SmartWakeStrapPlan.nextChange(for: alarm, at: try date(22, 6, 50), calendar: calendar), try date(22, 7, 2))
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 2))?.weekdays, [3, 4])
        XCTAssertNil(SmartWakeStrapPlan.nextChange(for: alarm, at: try date(22, 7, 2), calendar: calendar))
    }

    /// An empty set of days means "once" on the strap, and would ring this very morning.
    func testSkippingTheOnlyDaySwitchesTheAlarmOff() throws {
        let alarm = weekly([3]).skipped(try date(22, 7))
        XCTAssertEqual(wanted(alarm, at: try date(22, 6, 50)),
                       SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3], isEnabled: false))
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 2)), SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3]))
    }

    func testAnAlarmForOneMorningGoesOnceItIsOverOrSkipped() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, onceDeadline: try date(22, 7))
        XCTAssertEqual(wanted(alarm, at: try date(21, 23)), SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: []))
        XCTAssertEqual(SmartWakeStrapPlan.nextChange(for: alarm, at: try date(21, 23), calendar: calendar), try date(22, 7, 2))
        XCTAssertNil(wanted(alarm, at: try date(22, 7, 2)))
        XCTAssertNil(wanted(alarm.skipped(try date(22, 7)), at: try date(22, 6, 50)))
    }

    func testNothingIsWrittenWhileTheStrapMayBeGoingOff() throws {
        for alarm in [weekly([3]), weekly([3]).skipped(try date(22, 7)),
                      SmartWakeSettings(isOn: true, minuteOfDay: 420, onceDeadline: try date(22, 7))] {
            func quiet(_ now: Date) -> Date? { SmartWakeStrapPlan.quietUntil(for: alarm, at: now, calendar: calendar) }
            XCTAssertNil(quiet(try date(22, 6, 59, 30)))
            XCTAssertEqual(quiet(try date(22, 6, 59, 45)), try date(22, 7, 2))
            XCTAssertEqual(quiet(try date(22, 7, 1)), try date(22, 7, 2))
            XCTAssertNil(quiet(try date(22, 7, 2)))
        }
    }

    /// What the strap does before it hears of a change.
    func testAMorningNobodyWantsAnyMoreIsFoundInTheAlarmTheStrapHas() throws {
        let everyDay = Set(1...7)
        func unwanted(_ held: SmartWakeStrapAlarm, _ settings: SmartWakeSettings, at now: Date) -> Date? {
            SmartWakeStrapPlan.unwanted(from: held, for: settings, at: now, calendar: calendar)
        }
        let daily = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: everyDay)
        let evening = try date(21, 22)
        XCTAssertNil(unwanted(daily, weekly(everyDay), at: evening))
        XCTAssertEqual(unwanted(daily, weekly(everyDay).skipped(try date(22, 7)), at: evening), try date(22, 7))
        XCTAssertNil(unwanted(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [4]), weekly([3, 4]).skipped(try date(22, 7)), at: evening),
                     "it heard of the skip")

        // Friday evening, the weekend taken out.
        let friday = try date(25, 22), weekdays = Set(2...6)
        XCTAssertEqual(unwanted(daily, weekly(weekdays), at: friday), try date(26, 7))
        XCTAssertNil(unwanted(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: weekdays), weekly(weekdays), at: friday))

        // The same morning at another time is no extra one.
        XCTAssertNil(unwanted(SmartWakeStrapAlarm(minuteOfDay: 390, weekdays: everyDay), weekly(everyDay), at: evening))
        // Six in the morning, moved to five: the next one is tomorrow, and the strap still goes off today.
        let earlier = SmartWakeSettings(isOn: true, minuteOfDay: 300, weekdays: everyDay)
        XCTAssertEqual(unwanted(daily, earlier, at: try date(22, 6)), try date(22, 7))

        // Turned off: the next time it goes off, up to a week away.
        let off = SmartWakeSettings(isOn: false, weekdays: [3])
        let tuesdays = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3])
        XCTAssertEqual(unwanted(tuesdays, off, at: evening), try date(22, 7))
        XCTAssertEqual(unwanted(tuesdays, off, at: try date(22, 7)), try date(29, 7))
        XCTAssertNil(unwanted(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3], isEnabled: false), off, at: evening))
    }

    func testWhetherAStoredAlarmGoesOffAtADeadline() throws {
        let tuesday = try date(22, 7)
        XCTAssertTrue(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]).goesOff(at: tuesday, calendar: calendar))
        XCTAssertTrue(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: []).goesOff(at: tuesday, calendar: calendar))
        XCTAssertFalse(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [4]).goesOff(at: tuesday, calendar: calendar))
        XCTAssertFalse(SmartWakeStrapAlarm(minuteOfDay: 421, weekdays: [3]).goesOff(at: tuesday, calendar: calendar))
        XCTAssertFalse(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3], isEnabled: false).goesOff(at: tuesday, calendar: calendar))
    }

    /// The iPhone waits only for a strap that does what is wanted, not for one that happens to go off as well.
    func testAnAlarmForOneMorningDoesNotCoverARepeatingOne() throws {
        let tuesday = try date(22, 7), once = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [])
        XCTAssertTrue(once.covers(tuesday, of: SmartWakeSettings(isOn: true, onceDeadline: tuesday), calendar: calendar))
        XCTAssertFalse(once.covers(tuesday, of: weekly([3]), calendar: calendar))
        XCTAssertTrue(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]).covers(tuesday, of: weekly([3]), calendar: calendar))
        XCTAssertFalse(SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3]).covers(tuesday, of: SmartWakeSettings(isOn: true, onceDeadline: tuesday),
                                                                                   calendar: calendar))
    }
}
