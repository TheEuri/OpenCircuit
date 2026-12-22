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
/// Weekly alarms, one per weekday, because they keep ringing even if the app never runs again. "I'm awake"
/// skips today by swapping that weekday's weekly alarm for a single one next week; the next time the app
/// runs after the skipped moment, the plan asks for the weekly alarm back.
public enum SmartWakePhonePlan {
    /// - Parameter skipping: the deadline whose iPhone alarm must not ring (the person is up), if any.
    public static func wanted(for settings: SmartWakeSettings, skipping: Date?, at now: Date,
                              calendar: Calendar) -> Set<SmartWakePhoneAlarm.When> {
        guard settings.isOn, settings.phoneRings else { return [] }
        let delay = TimeInterval(settings.phoneDelayMinutes * 60)
        guard !settings.weekdays.isEmpty else {
            guard let deadline = settings.onceDeadline, deadline != skipping,
                  deadline.addingTimeInterval(delay) > now else { return [] }
            return [.once(deadline.addingTimeInterval(delay))]
        }
        let ring = settings.minuteOfDay + settings.phoneDelayMinutes
        // The skip matters only until the moment it silences has passed.
        let skippedRing = skipping.map { $0.addingTimeInterval(delay) }.flatMap { $0 > now ? $0 : nil }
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

    public struct Changes: Equatable, Sendable {
        /// Do these first: if the app is stopped half way, one alarm too many is the safe side.
        public var add: [SmartWakePhoneAlarm.When]
        public var remove: [SmartWakePhoneAlarm]
        public var isEmpty: Bool { add.isEmpty && remove.isEmpty }
    }

    public static func changes(from existing: [SmartWakePhoneAlarm],
                               to wanted: Set<SmartWakePhoneAlarm.When>) -> Changes {
        var missing = wanted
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
