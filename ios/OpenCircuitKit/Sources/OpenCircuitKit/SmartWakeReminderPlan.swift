import Foundation

/// When to ask the person, in the evening, to open the app: for a night that hasn't begun by itself.
///
/// Every coming night gets its own dated reminder, so they also appear on evenings the app never ran at all
/// (its signature may have expired). The app withdraws tonight's once the night is running.
public enum SmartWakeReminderPlan {
    public struct Reminder: Equatable, Sendable {
        /// The wake-up time it belongs to.
        public let deadline: Date
        public let at: Date

        public init(deadline: Date, at: Date) {
            self.deadline = deadline
            self.at = at
        }
    }

    /// Without a known bedtime: 22:30 for a 7:00 alarm.
    static let usualNight: TimeInterval = 8.5 * 3600
    static let beforeBedtime: TimeInterval = 30 * 60
    /// A bedtime closer to the deadline than this isn't the night's (a nap, or another schedule).
    static let shortestNight: TimeInterval = 4 * 3600

    /// - Parameter bedtime: the person's usual bedtime in minutes since midnight, when they told the app one.
    public static func reminders(for settings: SmartWakeSettings, bedtime: Int?, at now: Date, calendar: Calendar,
                                 count: Int = 7) -> [Reminder] {
        // An alarm that never calls early doesn't need the app at all.
        guard settings.windowMinutes > 0 else { return [] }
        return settings.occurrences(after: now, count: count, calendar: calendar).compactMap { night in
            let at = time(for: night, bedtime: bedtime, calendar: calendar)
            return at > now ? Reminder(deadline: night.deadline, at: at) : nil
        }
    }

    private static func time(for night: SmartWakeOccurrence, bedtime: Int?, calendar: Calendar) -> Date {
        let usual = night.deadline.addingTimeInterval(-usualNight)
        guard let bedtime,
              let bed = calendar.nextDate(after: night.deadline, matching: DateComponents(hour: bedtime / 60, minute: bedtime % 60),
                                          matchingPolicy: .nextTime, direction: .backward),
              night.deadline.timeIntervalSince(bed) >= shortestNight else { return usual }
        // Never before the night may begin: opening the app would do nothing yet.
        return max(bed.addingTimeInterval(-beforeBedtime), night.nightStart)
    }
}
