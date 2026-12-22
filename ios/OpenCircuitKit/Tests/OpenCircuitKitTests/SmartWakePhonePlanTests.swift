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

    private func wanted(_ settings: SmartWakeSettings, strapHasAlarm: Bool = true, at now: Date) -> Set<SmartWakePhoneAlarm.When> {
        SmartWakePhonePlan.wanted(for: settings, strapHasNext: strapHasAlarm, strapDays: strapHasAlarm ? Set(1...7) : [], at: now,
                                  calendar: calendar)
    }

    /// The single alarms of the weeks after a skipped one.
    private func weeks(after ring: Date) -> Set<SmartWakePhoneAlarm.When> {
        Set((1...4).compactMap { calendar.date(byAdding: .day, value: 7 * $0, to: ring).map { .once($0) } })
    }

    func testOneWeeklyAlarmPerChosenDay() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [2, 4], phoneDelayMinutes: 2)
        XCTAssertEqual(wanted(alarm, at: try date(21, 12)),
                       [.weekly(weekday: 2, minuteOfDay: 422), .weekly(weekday: 4, minuteOfDay: 422)])
    }

    /// Nobody else would ring at 7:00, so the iPhone doesn't wait.
    func testWithoutTheStrapsAlarmTheIPhoneRingsAtTheDeadline() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [2], phoneDelayMinutes: 2)
        XCTAssertEqual(wanted(alarm, strapHasAlarm: false, at: try date(21, 12)), [.weekly(weekday: 2, minuteOfDay: 420)])
        let once = SmartWakeSettings(isOn: true, onceDeadline: try date(22, 7), phoneDelayMinutes: 5)
        XCTAssertEqual(wanted(once, strapHasAlarm: false, at: try date(21, 23)), [.once(try date(22, 7))])
    }

    /// A day added while the strap was away: there the iPhone is the only one.
    func testTheIPhoneWaitsOnlyOnTheStrapsOwnDays() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [2, 7], phoneDelayMinutes: 2)
        XCTAssertEqual(SmartWakePhonePlan.wanted(for: alarm, strapHasNext: true, strapDays: [2], at: try date(21, 12), calendar: calendar),
                       [.weekly(weekday: 2, minuteOfDay: 422), .weekly(weekday: 7, minuteOfDay: 420)])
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
        XCTAssertTrue(wanted(alarm.skipped(try date(22, 7)), at: try date(22, 6, 50)).isEmpty)
        XCTAssertTrue(wanted(alarm, at: try date(22, 7, 6)).isEmpty)
    }

    /// A skipped Tuesday: that day's alarm misses a week, the others stay, and once the skipped moment has passed
    /// the weekly alarm is wanted again. Until the app runs then, there is one for each of the next Tuesdays.
    func testASkippedDayMissesOneWeek() throws {
        let alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [3, 4], phoneDelayMinutes: 2)
            .skipped(try date(22, 7))
        let skipping = weeks(after: try date(22, 7, 2)).union([.weekly(weekday: 4, minuteOfDay: 422)])
        XCTAssertTrue(skipping.contains(.once(try date(29, 7, 2))))
        XCTAssertEqual(wanted(alarm, at: try date(22, 6, 50)), skipping)
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 1)), skipping, "also between the deadline and the ring")
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 3)), skipping, "not back within its own minute")
        XCTAssertEqual(wanted(alarm, at: try date(22, 7, 4)),
                       [.weekly(weekday: 3, minuteOfDay: 422), .weekly(weekday: 4, minuteOfDay: 422)])
    }

    /// "I'm up": for the iPhone it is the same as a skipped morning, and for the strap it is nothing at all.
    func testAQuietIPhoneLeavesTheStrapItsAlarm() throws {
        var alarm = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [3, 4], phoneDelayMinutes: 2)
        alarm.phoneQuiet = try date(22, 7)
        let now = try date(22, 6, 50)
        XCTAssertEqual(wanted(alarm, at: now), weeks(after: try date(22, 7, 2)).union([.weekly(weekday: 4, minuteOfDay: 422)]))
        XCTAssertEqual(SmartWakeStrapPlan.wanted(for: alarm, at: now, calendar: calendar),
                       SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]))
        XCTAssertEqual(alarm.nextOccurrence(after: now, calendar: calendar)?.deadline, try date(22, 7))
        var once = SmartWakeSettings(isOn: true, minuteOfDay: 420, onceDeadline: try date(22, 7))
        once.phoneQuiet = try date(22, 7)
        XCTAssertTrue(wanted(once, at: now).isEmpty)
        XCTAssertNotNil(SmartWakeStrapPlan.wanted(for: once, at: now, calendar: calendar))
    }

    /// iOS may refuse the new alarms. The one of a skipped morning goes even then, and no other.
    func testTheAlarmOfASkippedMorningIsKnown() throws {
        let tuesday = SmartWakePhoneAlarm.When.weekly(weekday: 3, minuteOfDay: 422), now = try date(21, 22)
        func isSkipped(_ old: SmartWakePhoneAlarm.When, _ wanted: Set<SmartWakePhoneAlarm.When>) -> Bool {
            SmartWakePhonePlan.isSkipped(old, in: wanted, at: now, calendar: calendar)
        }
        XCTAssertTrue(isSkipped(tuesday, weeks(after: try date(22, 7))))
        XCTAssertFalse(isSkipped(.weekly(weekday: 4, minuteOfDay: 422), weeks(after: try date(22, 7))))
        XCTAssertFalse(isSkipped(tuesday, [.once(try date(22, 6, 30))]), "tomorrow at another time is no skip")
        XCTAssertFalse(isSkipped(tuesday, [.weekly(weekday: 3, minuteOfDay: 392)]))
    }

    func testChangesAddBeforeTheyRemoveAndKeepWhatFits() throws {
        let keep = SmartWakePhoneAlarm(when: .weekly(weekday: 4, minuteOfDay: 422))
        let double = SmartWakePhoneAlarm(when: .weekly(weekday: 4, minuteOfDay: 422))
        let old = SmartWakePhoneAlarm(when: .weekly(weekday: 3, minuteOfDay: 422))
        let next = SmartWakePhoneAlarm.When.once(try date(29, 7, 2))
        let changes = SmartWakePhonePlan.changes(from: [keep, double, old], to: [next, keep.when], at: try date(22, 7))
        XCTAssertEqual(changes.add, [next])
        XCTAssertEqual(changes.remove, [double, old])
        XCTAssertTrue(SmartWakePhonePlan.changes(from: [keep], to: [keep.when], at: try date(22, 7)).isEmpty)
    }

    func testAMomentThatHasPassedIsNotAddedAgain() throws {
        let rang = SmartWakePhoneAlarm.When.once(try date(22, 7, 2))
        XCTAssertTrue(SmartWakePhonePlan.changes(from: [], to: [rang], at: try date(22, 7, 2)).isEmpty)
        XCTAssertEqual(SmartWakePhonePlan.changes(from: [], to: [rang], at: try date(22, 7, 1)).add, [rang])
        XCTAssertTrue(SmartWakePhonePlan.changes(from: [SmartWakePhoneAlarm(when: rang)], to: [rang], at: try date(22, 7, 3)).isEmpty,
                      "one that is going off stays")
    }

    func testTheMinutesAroundTheAlarmBelongToThePerson() throws {
        let once = SmartWakeSettings(isOn: true, onceDeadline: try date(22, 7), phoneDelayMinutes: 2)
        let weekly = SmartWakeSettings(isOn: true, minuteOfDay: 420, weekdays: [3], phoneDelayMinutes: 2)
        for alarm in [once, weekly] {
            let isUnderWay = { (now: Date) in SmartWakePhonePlan.isUnderWay(for: alarm, at: now, calendar: self.calendar) }
            XCTAssertFalse(isUnderWay(try date(22, 6, 58)))
            XCTAssertTrue(isUnderWay(try date(22, 6, 59)))
            XCTAssertTrue(isUnderWay(try date(22, 7, 1)))
            XCTAssertTrue(isUnderWay(try date(22, 7, 3)))
            XCTAssertFalse(isUnderWay(try date(22, 7, 5)))
            XCTAssertFalse(SmartWakePhonePlan.isUnderWay(for: alarm.skipped(try date(22, 7)), at: try date(22, 7, 1), calendar: calendar),
                           "nothing goes off on a skipped morning")
        }
    }
}
