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
/// morning swaps that weekday's weekly alarm for a single one the week after; the next time the app runs once
/// the skipped moment is over, the plan asks for the weekly alarm back.
public enum SmartWakePhonePlan {
    /// - Parameter strapHasAlarm: the strap confirmed its own alarm, so the iPhone comes second and waits its
    ///   minutes. Otherwise the iPhone is the only one, and rings at the deadline itself.
    public static func wanted(for settings: SmartWakeSettings, strapHasAlarm: Bool, at now: Date,
                              calendar: Calendar) -> Set<SmartWakePhoneAlarm.When> {
        guard settings.isOn, settings.phoneRings else { return [] }
        // For the iPhone, a morning on which the person is up already is one to skip.
        var settings = settings
        settings.skipping = settings.skipping ?? settings.phoneQuiet
        let delayMinutes = strapHasAlarm ? settings.phoneDelayMinutes : 0
        let delay = TimeInterval(delayMinutes * 60)
        guard !settings.weekdays.isEmpty else {
            guard let deadline = settings.onceDeadline, !settings.isSkipped(deadline, calendar: calendar),
                  deadline.addingTimeInterval(delay) > now else { return [] }
            return [.once(deadline.addingTimeInterval(delay))]
        }
        // The skip matters until the moment it silences is well past: a weekly alarm put back within its own
        // minute might go off at once.
        let skippedRing = settings.skippedDeadline(after: now.addingTimeInterval(-delay - backAfterRing), calendar: calendar)?
            .addingTimeInterval(delay)
        let ring = settings.minuteOfDay + delayMinutes
        return Set(settings.weekdays.map { weekday in
            // A delay can carry the ring past midnight, into the next weekday.
            let ringDay = ring < 24 * 60 ? weekday : weekday % 7 + 1
            if let skippedRing, calendar.component(.weekday, from: skippedRing) == ringDay,
               let nextWeek = calendar.date(byAdding: .day, value: 7, to: skippedRing) {
                return .once(nextWeek)
            }
            return .weekly(weekday: ringDay, minuteOfDay: ring % (24 * 60))
        })
    }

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
