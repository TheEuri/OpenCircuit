import Foundation

/// The alarm the strap itself should hold: it rings on the strap's own clock, with no phone and no app.
public struct SmartWakeStrapAlarm: Codable, Equatable, Hashable, Sendable {
    public var minuteOfDay: Int
    /// `Calendar` weekdays, 1 (Sunday) to 7 (Saturday). Empty means once, the next time the clock shows it.
    public var weekdays: Set<Int>
    public var isEnabled: Bool

    public init(minuteOfDay: Int, weekdays: Set<Int>, isEnabled: Bool = true) {
        self.minuteOfDay = minuteOfDay
        self.weekdays = weekdays
        self.isEnabled = isEnabled
    }

    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    /// Stored like this, it goes off at `deadline`, a moment less than a day away. A time the clock skips in
    /// spring counts as no: nobody knows what the strap does then.
    public func goesOff(at deadline: Date, calendar: Calendar) -> Bool {
        let at = calendar.dateComponents([.hour, .minute, .weekday], from: deadline)
        return isEnabled && at.hour == hour && at.minute == minute
            && (weekdays.isEmpty || at.weekday.map(weekdays.contains) == true)
    }

    /// It does the strap's part of `settings` at `deadline`, so the iPhone may come after it. One for a single morning
    /// is no part of a repeating alarm, nor the other way round, even when they meet on one of its mornings.
    public func covers(_ deadline: Date, of settings: SmartWakeSettings, calendar: Calendar) -> Bool {
        weekdays.isEmpty == settings.weekdays.isEmpty && goesOff(at: deadline, calendar: calendar)
    }
}

/// Which alarm the strap should hold now, and when that next changes by itself.
///
/// The strap's alarm repeats on the chosen weekdays, so it needs nobody on later mornings. A skipped morning
/// takes its weekday out until that morning is over, and then puts it back. Both changes follow something the
/// person asked for; nothing else may write to the strap.
public enum SmartWakeStrapPlan {
    /// The strap vibrates for up to a minute at its time. From just before it until this long after, its alarm
    /// is left alone: nobody knows what a change does to one that is going off.
    static let quietBefore: TimeInterval = 20
    static let quietAfter: TimeInterval = 120

    /// nil: none of ours.
    public static func wanted(for settings: SmartWakeSettings, at now: Date, calendar: Calendar) -> SmartWakeStrapAlarm? {
        guard settings.isOn else { return nil }
        guard !settings.weekdays.isEmpty else {
            // Once its moment is over it goes, whatever the strap itself does with an alarm that rang once.
            guard settings.nextOccurrence(after: now, calendar: calendar) != nil else { return nil }
            return SmartWakeStrapAlarm(minuteOfDay: settings.minuteOfDay, weekdays: [])
        }
        guard let skipped = settings.skippedDeadline(after: now, calendar: calendar) else {
            return SmartWakeStrapAlarm(minuteOfDay: settings.minuteOfDay, weekdays: settings.weekdays)
        }
        let others = settings.weekdays.subtracting([calendar.component(.weekday, from: skipped)])
        // No weekday left would mean "once", and it would ring today: switch it off instead.
        return others.isEmpty
            ? SmartWakeStrapAlarm(minuteOfDay: settings.minuteOfDay, weekdays: settings.weekdays, isEnabled: false)
            : SmartWakeStrapAlarm(minuteOfDay: settings.minuteOfDay, weekdays: others)
    }

    /// The first time `held` goes off on a day without a wanted alarm: a morning that was skipped, a day that was
    /// taken out, or any day once the alarm is off. It happens while the strap hasn't heard of the change. nil when
    /// there is none before the day of the next wanted one.
    public static func unwanted(from held: SmartWakeStrapAlarm, for settings: SmartWakeSettings, at now: Date,
                                calendar: Calendar) -> Date? {
        let end = settings.nextOccurrence(after: now, calendar: calendar).map { calendar.startOfDay(for: $0.deadline) }
        var last = now
        for _ in 0..<7 {
            guard let time = calendar.nextDate(after: last, matching: DateComponents(hour: held.hour, minute: held.minute, second: 0),
                                               matchingPolicy: .nextTime, repeatedTimePolicy: .first),
                  end.map({ time < $0 }) ?? true else { return nil }
            if held.goesOff(at: time, calendar: calendar) { return time }
            last = time
        }
        return nil
    }

    /// The moment until which the strap's alarm must be left alone, when now is too close to its time.
    public static func quietUntil(for settings: SmartWakeSettings, at now: Date, calendar: Calendar) -> Date? {
        var unskipped = settings
        unskipped.skipping = nil
        guard let deadline = unskipped.nextOccurrence(after: now.addingTimeInterval(-quietAfter), calendar: calendar)?.deadline,
              now >= deadline.addingTimeInterval(-quietBefore) else { return nil }
        return deadline.addingTimeInterval(quietAfter)
    }

    /// When the strap's alarm next has to change without the person asking again: a skipped weekday to put
    /// back, or a one-time alarm to clear away. nil when it can stay as it is.
    public static func nextChange(for settings: SmartWakeSettings, at now: Date, calendar: Calendar) -> Date? {
        guard settings.isOn else { return nil }
        let deadline = settings.weekdays.isEmpty
            ? settings.nextOccurrence(after: now, calendar: calendar)?.deadline
            : settings.skippedDeadline(after: now, calendar: calendar)
        return deadline?.addingTimeInterval(quietAfter)
    }
}
