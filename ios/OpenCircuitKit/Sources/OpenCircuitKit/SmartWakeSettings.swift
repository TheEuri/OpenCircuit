import Foundation

/// What the person chose for the smart wake alarm. Plain values: nothing here rings, vibrates or connects.
public struct SmartWakeSettings: Codable, Equatable, Sendable {
    /// How many minutes before the deadline an early call may come. 0: never early.
    public static let windowChoices = [0, 15, 30]
    /// Fifteen minutes finds two thirds of the moments thirty does, for a third of the sleep
    /// (`docs/SMART_WAKE.md`).
    public static let defaultWindowMinutes = 15
    /// Minutes the iPhone waits after the strap: time to answer the strap's own alarm first.
    public static let defaultPhoneDelayMinutes = 2

    public var isOn: Bool
    /// The deadline in minutes since midnight, local wall-clock time.
    public var minuteOfDay: Int
    public var windowMinutes: Int
    /// `Calendar` weekdays, 1 (Sunday) to 7 (Saturday). Empty: once, then the alarm turns itself off.
    public var weekdays: Set<Int>
    /// The one deadline of an alarm without weekdays, fixed when it is turned on (`armed(at:calendar:)`).
    public var onceDeadline: Date?
    /// When the person last made this alarm: turned it on, or gave it another time or other days.
    public var armedAt: Date?
    /// The one morning nothing may ring: "not tomorrow". Its day counts, not its time, so it still holds after a
    /// change of time zone.
    public var skipping: Date?
    /// "I'm up": the one morning the iPhone stays quiet. The strap still vibrates at the deadline, because a tap
    /// is no proof: a minute after a jump in heart rate, seven in ten sleepers slept on (`docs/SMART_WAKE.md`).
    public var phoneQuiet: Date?
    public var phoneRings: Bool
    public var phoneDelayMinutes: Int
    public var pattern: SmartWakePattern

    public init(isOn: Bool = false, minuteOfDay: Int = 7 * 60, windowMinutes: Int = defaultWindowMinutes,
                weekdays: Set<Int> = [], onceDeadline: Date? = nil, armedAt: Date? = nil, skipping: Date? = nil,
                phoneQuiet: Date? = nil, phoneRings: Bool = true,
                phoneDelayMinutes: Int = defaultPhoneDelayMinutes, pattern: SmartWakePattern = .steady) {
        self.isOn = isOn
        self.minuteOfDay = min(max(minuteOfDay, 0), 24 * 60 - 1)
        self.windowMinutes = min(max(windowMinutes, 0), 60)
        self.weekdays = weekdays.filter { (1...7).contains($0) }
        self.onceDeadline = onceDeadline
        self.armedAt = armedAt
        self.skipping = skipping
        self.phoneQuiet = phoneQuiet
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
                  armedAt: try saved.decodeIfPresent(Date.self, forKey: .armedAt),
                  skipping: try saved.decodeIfPresent(Date.self, forKey: .skipping),
                  phoneQuiet: try saved.decodeIfPresent(Date.self, forKey: .phoneQuiet),
                  phoneRings: try saved.decodeIfPresent(Bool.self, forKey: .phoneRings) ?? true,
                  phoneDelayMinutes: try saved.decodeIfPresent(Int.self, forKey: .phoneDelayMinutes)
                      ?? Self.defaultPhoneDelayMinutes,
                  pattern: pattern ?? .steady)
    }

    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    // MARK: Saving a change

    /// What to keep after the person changed `old` into this. Turning it on, another time or other days make a
    /// new alarm: its one deadline is fixed now, and nothing is skipped any more. Any other change, such as the
    /// vibration, leaves today as it was: someone who said "I'm up" doesn't hear the iPhone again for it. Only a longer
    /// window counts as armed anew: it may have begun already, and whoever chose it is awake.
    public func saved(over old: SmartWakeSettings, at now: Date, calendar: Calendar) -> SmartWakeSettings {
        guard isOn != old.isOn || minuteOfDay != old.minuteOfDay || weekdays != old.weekdays else {
            var copy = self
            copy.onceDeadline = old.onceDeadline
            copy.armedAt = isOn && windowMinutes > old.windowMinutes ? now : old.armedAt
            copy.skipping = old.skipping
            copy.phoneQuiet = old.phoneQuiet
            return copy
        }
        return armed(at: now, calendar: calendar)
    }

    /// A new alarm: its one deadline fixed when it has no weekdays (the next time the clock shows
    /// `minuteOfDay`), and no morning skipped. Also for a change of time zone.
    public func armed(at now: Date, calendar: Calendar) -> SmartWakeSettings {
        var copy = self
        copy.onceDeadline = isOn && weekdays.isEmpty ? nextClockTime(after: now, calendar: calendar) : nil
        copy.armedAt = isOn ? now : nil
        copy.skipping = nil
        copy.phoneQuiet = nil
        return copy
    }

    /// Nothing rings any more for `deadline`; every other morning stays.
    public func skipped(_ deadline: Date) -> SmartWakeSettings {
        var copy = self
        copy.skipping = deadline
        return copy
    }

    /// What rang once, or was skipped, counts as over this long after its last ring would have come.
    static let spentAfter: TimeInterval = 120

    /// The same settings without what is over: a skipped or a quiet morning that has passed, and an alarm for one
    /// morning once that morning has rung.
    public func tidied(at now: Date) -> SmartWakeSettings {
        var copy = self
        let rests = TimeInterval(phoneDelayMinutes * 60) + Self.spentAfter
        if let skipping, now >= skipping.addingTimeInterval(rests) { copy.skipping = nil }
        if let phoneQuiet, now >= phoneQuiet.addingTimeInterval(rests) { copy.phoneQuiet = nil }
        if isOn, weekdays.isEmpty, let onceDeadline, now >= onceDeadline.addingTimeInterval(rests) {
            copy.isOn = false
            copy.onceDeadline = nil
            copy.skipping = nil
            copy.phoneQuiet = nil
        }
        return copy
    }

    // MARK: When it rings

    public func isSkipped(_ deadline: Date, calendar: Calendar) -> Bool {
        skipping.map { calendar.isDate($0, inSameDayAs: deadline) } ?? false
    }

    /// The iPhone stays quiet for `deadline`; the strap doesn't.
    public func isPhoneQuiet(_ deadline: Date, calendar: Calendar) -> Bool {
        phoneQuiet.map { calendar.isDate($0, inSameDayAs: deadline) } ?? false
    }

    /// The first deadline strictly after `now` that isn't skipped; nil when the alarm is off or spent.
    public func nextOccurrence(after now: Date, calendar: Calendar) -> SmartWakeOccurrence? {
        guard isOn else { return nil }
        guard !weekdays.isEmpty else {
            guard let onceDeadline, onceDeadline > now, !isSkipped(onceDeadline, calendar: calendar) else { return nil }
            return SmartWakeOccurrence(deadline: onceDeadline, windowMinutes: windowMinutes)
        }
        var cursor = now
        // Fifteen steps reach the same weekday next week even when today's time has just passed, and the
        // week after when that one is skipped.
        for _ in 0..<15 {
            guard let candidate = nextClockTime(after: cursor, calendar: calendar) else { return nil }
            if weekdays.contains(calendar.component(.weekday, from: candidate)), !isSkipped(candidate, calendar: calendar) {
                return SmartWakeOccurrence(deadline: candidate, windowMinutes: windowMinutes)
            }
            cursor = candidate
        }
        return nil
    }

    /// The next deadlines that aren't skipped, soonest first.
    public func occurrences(after now: Date, count: Int, calendar: Calendar) -> [SmartWakeOccurrence] {
        var found: [SmartWakeOccurrence] = []
        while found.count < count,
              let next = nextOccurrence(after: found.last?.deadline ?? now, calendar: calendar) { found.append(next) }
        return found
    }

    /// The skipped deadline while it is still to come; nil when nothing is skipped or it has passed.
    public func skippedDeadline(after now: Date, calendar: Calendar) -> Date? {
        guard isOn, let skipping else { return nil }
        if weekdays.isEmpty { return onceDeadline.flatMap { $0 > now && isSkipped($0, calendar: calendar) ? $0 : nil } }
        guard let time = nextClockTime(after: calendar.startOfDay(for: skipping).addingTimeInterval(-1), calendar: calendar),
              time > now, weekdays.contains(calendar.component(.weekday, from: time)) else { return nil }
        return time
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
    /// The app may start following the strap this long before the deadline. Longer would keep the strap from
    /// its usual syncs through the evening.
    public static let nightLength: TimeInterval = 10 * 3600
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
