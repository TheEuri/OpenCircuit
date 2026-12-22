import Foundation
import OpenCircuitKit

/// "The night of the smart wake alarm is using the strap": while it holds, nothing that runs in the
/// background may sync, tear down or disconnect the strap's link. `SmartAlarmController` takes and releases
/// it; the code that owns the link asks.
///
/// It is stored with an end time, so a process iOS ended and started again still knows, and a hold nobody
/// released can't block the strap's syncs for ever.
///
/// It is not a workout's hold (`StrapWorkoutRecorder.holdsStrapLink`): that one also unlocks workout-only
/// commands.
struct SmartAlarmLinkHold {
    static let key = "smartAlarm.linkHold.v1"

    /// The hold's own times: when it ends by itself, when the window for an early call begins, and the wake-up
    /// time itself, when the strap's own alarm goes off.
    struct Times: Codable, Equatable {
        var until: Date
        var windowStart: Date
        var deadline: Date
    }

    /// Around the strap's own alarm nothing about vibrating is sent, not even a stop that is owed: nobody
    /// knows whether a stop would also silence the alarm.
    static let quietBefore: TimeInterval = 20
    static let quietAfter: TimeInterval = 70

    let defaults: UserDefaults
    private let calendar: Calendar
    init(_ defaults: UserDefaults = .standard, calendar: Calendar = .current) {
        self.defaults = defaults
        self.calendar = calendar
    }

    var times: Times? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Times.self, from: $0) }
    }

    func take(_ times: Times) { defaults.set(try? JSONEncoder().encode(times), forKey: Self.key) }

    func release() { defaults.removeObject(forKey: Self.key) }

    /// The night is using the strap now.
    func holds(at now: Date) -> Bool { times.map { now < $0.until } ?? false }

    /// Inside the window (or past it, until the hold ends) nothing may take the strap, not even a sync the
    /// person asks for: seconds count there.
    func isInWindow(at now: Date) -> Bool { times.map { now >= $0.windowStart && now < $0.until } ?? false }

    /// The strap's own alarm may be going off. Also without a night: it goes off with "Only on time" too, and after a
    /// night that let go of the strap early.
    func isQuiet(at now: Date) -> Bool { quietMinute(after: now).map { now >= $0 } ?? false }

    /// When the quiet minute begins that is under way or comes next.
    func quietMinute(after now: Date) -> Date? {
        let from = now.addingTimeInterval(-Self.quietAfter)
        var settings = SmartAlarmController.savedSettings(defaults)
        // The strap may not have heard of a skip.
        settings?.skipping = nil
        let saved = settings?.nextOccurrence(after: from, calendar: calendar)?.deadline
        return [times?.deadline, saved].compactMap { $0 }.filter { $0 > from }.min()?.addingTimeInterval(-Self.quietBefore)
    }
}
