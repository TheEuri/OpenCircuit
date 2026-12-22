import Foundation

/// One alarm the iPhone's own system rings, with no app running.
public struct SmartWakePhoneAlarm: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum When: Codable, Equatable, Hashable, Sendable {
        /// Every week, on a `Calendar` weekday (1 is Sunday).
        case weekly(weekday: Int, minuteOfDay: Int)
        case once(Date)
    }

    public let id: UUID
    public let when: When

    public init(id: UUID = UUID(), when: When) {
        self.id = id
        self.when = when
    }
}

/// Which iPhone alarms should exist, and how to get there from the ones that do.
///
/// Weekly alarms, one per weekday, because they keep ringing even if the app never runs again. A skipped
/// morning swaps that weekday's weekly alarm for single ones in the weeks after; the next time the app runs once
/// the skipped moment is over, the plan asks for the weekly alarm back.
public enum SmartWakePhonePlan {
    /// The iPhone comes second where the strap is known to go off by itself, and waits its minutes there. Anywhere
    /// else it is the only one, and rings at the deadline itself.
    /// - Parameters:
    ///   - strapHasNext: the strap goes off at the next deadline. Decides for an alarm without weekdays.
    ///   - strapDays: the weekdays on which it goes off. Decides for one with weekdays.
    public static func wanted(for settings: SmartWakeSettings, strapHasNext: Bool, strapDays: Set<Int>, at now: Date,
                              calendar: Calendar) -> Set<SmartWakePhoneAlarm.When> {
        guard settings.isOn, settings.phoneRings else { return [] }
        // For the iPhone, a morning on which the person is up already is one to skip.
        var settings = settings
        settings.skipping = settings.skipping ?? settings.phoneQuiet
        guard !settings.weekdays.isEmpty else {
            let delay = TimeInterval((strapHasNext ? settings.phoneDelayMinutes : 0) * 60)
            guard let deadline = settings.onceDeadline, !settings.isSkipped(deadline, calendar: calendar),
                  deadline.addingTimeInterval(delay) > now else { return [] }
            return [.once(deadline.addingTimeInterval(delay))]
        }
        return Set(settings.weekdays.flatMap { weekday -> [SmartWakePhoneAlarm.When] in
            let delayMinutes = strapDays.contains(weekday) ? settings.phoneDelayMinutes : 0
            let delay = TimeInterval(delayMinutes * 60)
            // The skip matters until the moment it silences is well past: a weekly alarm put back within its own
            // minute might go off at once.
            if let skipped = settings.skippedDeadline(after: now.addingTimeInterval(-delay - backAfterRing), calendar: calendar),
               calendar.component(.weekday, from: skipped) == weekday {
                return (1...weeksAfterSkip).compactMap {
                    calendar.date(byAdding: .day, value: 7 * $0, to: skipped.addingTimeInterval(delay)).map { .once($0) }
                }
            }
            // A delay can carry the ring past midnight, into the next weekday.
            let ring = settings.minuteOfDay + delayMinutes
            return [.weekly(weekday: ring < 24 * 60 ? weekday : weekday % 7 + 1, minuteOfDay: ring % (24 * 60))]
        })
    }

    /// `old` is the weekly alarm of a morning that is skipped: single ones take over on its weekday, a week later at
    /// the earliest. It has to go even when iOS refuses those.
    public static func isSkipped(_ old: SmartWakePhoneAlarm.When, in wanted: Set<SmartWakePhoneAlarm.When>, at now: Date,
                                 calendar: Calendar) -> Bool {
        guard case .weekly(let weekday, _) = old else { return false }
        return wanted.contains {
            guard case .once(let date) = $0 else { return false }
            return date.timeIntervalSince(now) > 2 * 86_400 && calendar.component(.weekday, from: date) == weekday
        }
    }

    /// Someone may skip a morning, close the app and not open it again for weeks: that weekday must not end with the
    /// next one. iOS keeps only so many alarms, so it can't be forever; the evening before each, a notice asks for the
    /// app (`SmartWakeReminderPlan`).
    static let weeksAfterSkip = 4

    /// From just before a deadline until the iPhone has gone off for it. Whatever the strap says then, only the
    /// person may change the iPhone's alarms: a plan made in those minutes could take away the one about to sound.
    public static func isUnderWay(for settings: SmartWakeSettings, at now: Date, calendar: Calendar) -> Bool {
        guard settings.phoneRings else { return false }
        let rests = TimeInterval(settings.phoneDelayMinutes * 60) + quietAfterRing
        return settings.nextOccurrence(after: now.addingTimeInterval(-rests), calendar: calendar)
            .map { now >= $0.deadline.addingTimeInterval(-quietBefore) } ?? false
    }

    static let backAfterRing: TimeInterval = 90
    static let quietBefore: TimeInterval = 60
    static let quietAfterRing: TimeInterval = 120

    public struct Changes: Equatable, Sendable {
        /// Do these first: if the app is stopped half way, one alarm too many is the safe side.
        public var add: [SmartWakePhoneAlarm.When]
        public var remove: [SmartWakePhoneAlarm]
        public var isEmpty: Bool { add.isEmpty && remove.isEmpty }
    }

    public static func changes(from existing: [SmartWakePhoneAlarm], to wanted: Set<SmartWakePhoneAlarm.When>,
                               at now: Date) -> Changes {
        // A moment that has passed is never asked for again: it would go off at once.
        var missing = wanted.filter { when in
            if case .once(let date) = when { return date > now || existing.contains { $0.when == when } }
            return true
        }
        // Keep the first alarm found for each wanted moment; anything else, doubles included, goes.
        let remove = existing.filter { missing.remove($0.when) == nil }
        return Changes(add: missing.sorted(by: isEarlier), remove: remove)
    }

    private static func isEarlier(_ a: SmartWakePhoneAlarm.When, _ b: SmartWakePhoneAlarm.When) -> Bool {
        switch (a, b) {
        case let (.weekly(dayA, minuteA), .weekly(dayB, minuteB)): return (dayA, minuteA) < (dayB, minuteB)
        case let (.once(dateA), .once(dateB)): return dateA < dateB
        case (.weekly, .once): return true
        case (.once, .weekly): return false
        }
    }
}
