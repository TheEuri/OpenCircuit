import OpenCircuitKit
import XCTest
@testable import OpenCircuit

/// The suggested bedtime follows the smart wake alarm: that is when the person gets up.
final class SmartAlarmBedtimeTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func defaults(_ settings: SmartWakeSettings, device: ActiveDeviceChoice = .helioStrap) throws -> UserDefaults {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SmartAlarmBedtimeTests"))
        defaults.removePersistentDomain(forName: "SmartAlarmBedtimeTests")
        defaults.set(device.rawValue, forKey: ActiveDeviceChoiceStore.key)
        defaults.set(try JSONEncoder().encode(settings), forKey: SmartAlarmController.Key.settings)
        return defaults
    }

    /// 21 December 2026 is a Monday.
    private let weekdays = SmartWakeSettings(isOn: true, minuteOfDay: 7 * 60, weekdays: [2, 3, 4, 5, 6])
    private let schedule = ManualSleepSchedule(enabled: true, bedMinutes: 1350, wakeMinutes: 390)

    private func wake(_ settings: SmartWakeSettings, at now: Date, device: ActiveDeviceChoice = .helioStrap) throws -> Date? {
        SleepNeedAdapter.compute(nights: [], naps: [], now: now, calendar: calendar,
                                 defaults: try defaults(settings, device: device), schedule: schedule).nextWake
    }

    func testTomorrowsAlarmComesBeforeTheSchedule() throws {
        XCTAssertEqual(try wake(weekdays, at: at(21, 21)), at(22, 7))
    }

    func testWithoutAnAlarmTomorrowTheScheduleCounts() throws {
        XCTAssertEqual(try wake(weekdays, at: at(25, 21)), at(26, 6, 30), "Friday evening: the next alarm is on Monday")
        XCTAssertEqual(try wake(weekdays.skipped(at(22, 7)), at: at(21, 21)), at(22, 6, 30))
        var off = weekdays
        off.isOn = false
        XCTAssertEqual(try wake(off, at: at(21, 21)), at(22, 6, 30))
    }

    func testAnAlarmThatEndsANapSaysNothingAboutTheNight() throws {
        func once(madeAt made: Date, for time: Date) -> SmartWakeSettings {
            let at = calendar.dateComponents([.hour, .minute], from: time)
            return SmartWakeSettings(isOn: true, minuteOfDay: at.hour! * 60 + at.minute!, onceDeadline: time, armedAt: made)
        }
        XCTAssertEqual(try wake(once(madeAt: at(21, 14), for: at(21, 14, 20)), at: at(21, 14, 1)), at(22, 6, 30))
        XCTAssertEqual(try wake(once(madeAt: at(21, 22), for: at(22, 5)), at: at(21, 22, 1)), at(22, 5), "one early morning")
    }

    func testWithTheRingInUseTheStrapsAlarmDoesNotCount() throws {
        XCTAssertEqual(try wake(weekdays, at: at(21, 21), device: .ringConn), at(22, 6, 30))
    }
}
