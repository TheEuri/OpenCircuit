import Foundation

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

    /// The hold's own times: when it ends by itself, and when the window for an early call begins.
    struct Times: Codable, Equatable {
        var until: Date
        var windowStart: Date
    }

    let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var times: Times? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Times.self, from: $0) }
    }

    func take(until: Date, windowStart: Date) {
        defaults.set(try? JSONEncoder().encode(Times(until: until, windowStart: windowStart)), forKey: Self.key)
    }

    func release() { defaults.removeObject(forKey: Self.key) }

    /// The night is using the strap now.
    func holds(at now: Date) -> Bool { times.map { now < $0.until } ?? false }

    /// Inside the window (or past it, until the hold ends) nothing may take the strap, not even a sync the
    /// person asks for: seconds count there.
    func isInWindow(at now: Date) -> Bool { times.map { now >= $0.windowStart && now < $0.until } ?? false }
}
