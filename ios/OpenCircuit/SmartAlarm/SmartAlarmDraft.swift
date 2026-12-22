import Foundation
import OpenCircuitKit

/// What the edit sheet starts with, and what it says about a choice before it is saved.
enum SmartAlarmDraft {
    /// The saved alarm. The first one is for weekdays, at the wake time of the sleep schedule when that is on.
    static func start(_ s: SmartAlarmSnapshot, schedule: ManualSleepSchedule) -> SmartWakeSettings {
        guard !s.wasEverSaved else { return s.settings }
        return SmartWakeSettings(minuteOfDay: schedule.enabled ? schedule.wakeMinutes : 7 * 60, weekdays: Set(2...6))
    }

    /// Reads the manual sleep schedule without calling `UserDefaults.register(defaults:)`, which posts
    /// `UserDefaults.didChangeNotification` and would invalidate every `@AppStorage` view when called from a view's init.
    static func sleepSchedule(_ defaults: UserDefaults = .standard) -> ManualSleepSchedule {
        ManualSleepSchedule(
            enabled: defaults.bool(forKey: SleepScheduleDefaults.enabled),
            bedMinutes: defaults.object(forKey: SleepScheduleDefaults.bedMinutes) as? Int ?? SleepScheduleDefaults.defaultBedMinutes,
            wakeMinutes: defaults.object(forKey: SleepScheduleDefaults.wakeMinutes) as? Int ?? SleepScheduleDefaults.defaultWakeMinutes
        )
    }

    // MARK: Time

    /// The wheel needs a date and only its time counts. On this one no clock is changed, so it can show every time.
    static func date(of minuteOfDay: Int, calendar: Calendar = .current) -> Date {
        let day = Date(timeIntervalSinceReferenceDate: 0)
        return calendar.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: day) ?? day
    }

    static func minuteOfDay(of date: Date, calendar: Calendar = .current) -> Int {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }

    // MARK: Days

    /// `Calendar` weekdays, from the calendar's own first day.
    static func week(_ calendar: Calendar = .current) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    /// "Weekdays", "Sunday", "Mon, Wed, and Fri".
    static func daysText(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        if weekdays.isEmpty { return String(localized: "Once") }
        if weekdays.count == 7 { return String(localized: "Every day") }
        if weekdays == Set(2...6) { return String(localized: "Weekdays") }
        if weekdays == Set([1, 7]) { return String(localized: "Weekends") }
        let names = weekdays.count == 1 ? calendar.standaloneWeekdaySymbols : calendar.shortStandaloneWeekdaySymbols
        let text = week(calendar).filter { weekdays.contains($0) }.map { names[$0 - 1] }.formatted()
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// "Tue, Dec 22".
    static func dayText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    // MARK: What Save would do

    /// The days, the next date and how long until then: this is where a wrong day, or the wrong half of the day, shows
    /// while it can still be put right. More than a day ahead the clock time says that better than a count of hours.
    static func coming(_ draft: SmartWakeSettings, over saved: SmartWakeSettings, at now: Date,
                       calendar: Calendar = .current) -> String {
        var wanted = draft
        wanted.isOn = true
        let days = daysText(draft.weekdays, calendar: calendar)
        guard let next = wanted.saved(over: saved, at: now, calendar: calendar)
            .nextOccurrence(after: now, calendar: calendar) else { return joined(days + ".") }
        let date = dayText(next.deadline)
        let minutes = SmartAlarmDialModel.minutes(from: now, to: next.deadline)
        let wait = SleepNeedText.duration(minutes)
        if draft.weekdays.isEmpty { return joined(String(localized: "Once, \(date), in \(wait).")) }
        if minutes < 24 * 60 { return joined(String(localized: "\(days). The next one is \(date), in \(wait).")) }
        let clock = SmartAlarmNotice.clock(next.deadline)
        return joined(days + ". " + String(localized: "The next one is \(date), at \(clock)."))
    }

    /// The full stop of an abbreviation ("Min.", "seg.") is the sentence's too.
    private static func joined(_ text: String) -> String { text.replacingOccurrences(of: "..", with: ".") }

    static func choice(_ windowMinutes: Int) -> String {
        switch windowMinutes {
        case 0: return String(localized: "Only on time")
        case ...15: return String(localized: "Up to 15 min")
        default: return String(localized: "Up to 30 min")
        }
    }

    /// What an earlier vibration costs, from the replay in `docs/SMART_WAKE.md`.
    static func cost(windowMinutes: Int, at clock: String) -> String {
        switch windowMinutes {
        case 0: return String(localized: "The strap vibrates at \(clock), never before.")
        case ...15: return String(localized: "On nights of 26 people recorded in a sleep lab, wearing a smartwatch, this alarm would have vibrated early on half of the mornings, for about 8 minutes less sleep each time. Yours may differ.")
        default: return String(localized: "On nights of 26 people recorded in a sleep lab, wearing a smartwatch, this alarm would have vibrated early on 3 in 4 mornings, for about 18 minutes less sleep each time. Yours may differ.")
        }
    }

    /// What the iPhone's part can and can't do.
    static func phoneNote(rings: Bool, _ s: SmartAlarmSnapshot) -> String {
        guard rings else { return String(localized: "Then only the strap can wake you. If it doesn't, nothing else goes off.") }
        let note = s.phoneIsRealAlarm
            ? String(localized: "Even in silent mode, at the volume your iPhone uses for alarms. It stays silent if OpenCircuit is hidden or locked with Face ID.")
            : notificationNote
        guard iOSWillAsk(s) else { return note }
        return note + " " + String(localized: "When you save, iOS asks for your permission.")
    }

    /// Before iOS 26 no app can set a real alarm.
    static var notificationNote: String {
        String(localized: "With a notification, which silent mode or a Focus can mute. From iOS 26 on it goes off like a real alarm. Keep an alarm in the Clock app too.")
    }

    /// Nothing but this alarm asks for real alarms, so before the first one iOS was never asked. Notifications may
    /// have been allowed for something else.
    private static func iOSWillAsk(_ s: SmartAlarmSnapshot) -> Bool {
        s.phoneState == .notAllowed(.notAsked) || (!s.wasEverSaved && s.phoneIsRealAlarm)
    }
}
