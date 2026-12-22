import Foundation

/// What the person chose for the smart wake alarm. Plain values: nothing here rings, vibrates or connects.
public struct SmartWakeSettings: Codable, Equatable, Sendable {
    /// How many minutes before the deadline an early call may come. 0: never early.
    public static let windowChoices = [0, 15, 20, 30, 45]
    /// Fifteen minutes catches most of what thirty does for about a third of the sleep (`docs/SMART_WAKE.md`).
    public static let defaultWindowMinutes = 15
    /// Minutes between the deadline and the iPhone's own alarm.
    public static let phoneDelayChoices = [0, 1, 2, 5]
    public static let defaultPhoneDelayMinutes = 2

    public var isOn: Bool
    /// The deadline in minutes since midnight, local wall-clock time.
    public var minuteOfDay: Int
    public var windowMinutes: Int
    /// `Calendar` weekdays, 1 (Sunday) to 7 (Saturday). Empty: once, then the alarm turns itself off.
    public var weekdays: Set<Int>
    /// The one deadline of an alarm without weekdays, fixed when it is turned on (`armed(at:calendar:)`).
    public var onceDeadline: Date?
    public var phoneRings: Bool
    public var phoneDelayMinutes: Int
    public var pattern: SmartWakePattern

    public init(isOn: Bool = false, minuteOfDay: Int = 7 * 60, windowMinutes: Int = defaultWindowMinutes,
                weekdays: Set<Int> = [], onceDeadline: Date? = nil, phoneRings: Bool = true,
                phoneDelayMinutes: Int = defaultPhoneDelayMinutes, pattern: SmartWakePattern = .pulsed) {
        self.isOn = isOn
        self.minuteOfDay = min(max(minuteOfDay, 0), 24 * 60 - 1)
        self.windowMinutes = min(max(windowMinutes, 0), 60)
        self.weekdays = weekdays.filter { (1...7).contains($0) }
        self.onceDeadline = onceDeadline
        self.phoneRings = phoneRings
        self.phoneDelayMinutes = min(max(phoneDelayMinutes, 0), 30)
        self.pattern = pattern
    }

    /// Reads what an older or a newer build saved: a missing field takes its default, an odd value is clamped.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        let pattern = try saved.decodeIfPresent(String.self, forKey: .pattern).flatMap(SmartWakePattern.init)
        self.init(isOn: try saved.decodeIfPresent(Bool.self, forKey: .isOn) ?? false,
                  minuteOfDay: try saved.decodeIfPresent(Int.self, forKey: .minuteOfDay) ?? 7 * 60,
                  windowMinutes: try saved.decodeIfPresent(Int.self, forKey: .windowMinutes)
                      ?? Self.defaultWindowMinutes,
                  weekdays: try saved.decodeIfPresent(Set<Int>.self, forKey: .weekdays) ?? [],
                  onceDeadline: try saved.decodeIfPresent(Date.self, forKey: .onceDeadline),
                  phoneRings: try saved.decodeIfPresent(Bool.self, forKey: .phoneRings) ?? true,
                  phoneDelayMinutes: try saved.decodeIfPresent(Int.self, forKey: .phoneDelayMinutes)
                      ?? Self.defaultPhoneDelayMinutes,
                  pattern: pattern ?? .pulsed)
    }

    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    // MARK: When it rings

    /// The same alarm with its one deadline fixed, when it has no weekdays: the next time the clock
    /// shows `minuteOfDay`. Called whenever the person turns the alarm on or changes its time.
    public func armed(at now: Date, calendar: Calendar) -> SmartWakeSettings {
        var copy = self
        copy.onceDeadline = isOn && weekdays.isEmpty ? nextClockTime(after: now, calendar: calendar) : nil
        return copy
    }

    /// How long after its last ring an alarm without weekdays still counts as on. Switching it off sooner
    /// would take down the iPhone alarm that is about to ring, or is ringing.
    static let spentAfter: TimeInterval = 30 * 60

    /// The same alarm, switched off once its one deadline, and the iPhone alarm after it, are well past.
    public func switchedOffIfSpent(at now: Date) -> SmartWakeSettings {
        guard isOn, weekdays.isEmpty, let onceDeadline,
              now >= onceDeadline.addingTimeInterval(TimeInterval(phoneDelayMinutes * 60) + Self.spentAfter)
        else { return self }
        var copy = self
        copy.isOn = false
        copy.onceDeadline = nil
        return copy
    }

    /// The first deadline strictly after `now`; nil when the alarm is off or spent.
    public func nextOccurrence(after now: Date, calendar: Calendar) -> SmartWakeOccurrence? {
        guard isOn else { return nil }
        guard !weekdays.isEmpty else {
            return onceDeadline.flatMap { $0 > now ? SmartWakeOccurrence(deadline: $0, windowMinutes: windowMinutes) : nil }
        }
        var cursor = now
        // Eight steps reach the same weekday next week even when today's time has just passed.
        for _ in 0..<8 {
            guard let candidate = nextClockTime(after: cursor, calendar: calendar) else { return nil }
            if weekdays.contains(calendar.component(.weekday, from: candidate)) {
                return SmartWakeOccurrence(deadline: candidate, windowMinutes: windowMinutes)
            }
            cursor = candidate
        }
        return nil
    }

    /// The next moment the wall clock shows the chosen time. A time the clock skips in spring becomes
    /// the first moment after the gap; one it repeats in autumn is taken the first time.
    private func nextClockTime(after date: Date, calendar: Calendar) -> Date? {
        calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
                          matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }
}

/// One deadline on one date, and the stretch before it.
public struct SmartWakeOccurrence: Codable, Equatable, Hashable, Sendable {
    /// The app may start following the strap this long before the deadline.
    public static let nightLength: TimeInterval = 12 * 3600
    /// The last early call starts this long before the deadline, so it has ended when the deadline rings.
    public static let quietBeforeDeadline: TimeInterval = 90

    public let deadline: Date
    public let windowMinutes: Int

    public init(deadline: Date, windowMinutes: Int) {
        self.deadline = deadline
        self.windowMinutes = max(windowMinutes, 0)
    }

    public var nightStart: Date { deadline.addingTimeInterval(-Self.nightLength) }
    public var windowStart: Date { deadline.addingTimeInterval(-TimeInterval(windowMinutes * 60)) }
    public var lastCall: Date { deadline.addingTimeInterval(-Self.quietBeforeDeadline) }

    /// The night is on: from `nightStart` up to the deadline.
    public func isNight(at now: Date) -> Bool { now >= nightStart && now < deadline }
    /// An early call may start now.
    public func allowsCall(at now: Date) -> Bool { windowMinutes > 0 && now >= windowStart && now <= lastCall }
}
