// DEBUG SIMULATOR-ONLY: `-OCDemoScreen smart-alarm | smart-alarm-edit | smart-alarm-test | smart-alarm-how |
// smart-alarm-mornings` with `-OCDemoSmartAlarmState <state>`, so every state of the alarm can be reviewed by
// screenshot, and `smart-alarm-cards` for the card in all of them. SYNTHETIC: no strap, no alarm, nothing read or
// written.

#if DEBUG && targetEnvironment(simulator)
import OpenCircuitKit
import SwiftUI

enum SmartAlarmDemo {
    static let stateKey = "OCDemoSmartAlarmState"
    static var state: State? { UserDefaults.standard.string(forKey: stateKey).flatMap(State.init) }
    /// The state asked for on the command line, for the places in the app that show the alarm.
    static var requested: (snapshot: SmartAlarmSnapshot, moment: SmartAlarmMoment)? {
        DemoData.isRequested ? state.map { snapshot($0) } : nil
    }

    /// What `-OCDemoScreen` shows for an id of the alarm's; nil for any other.
    @MainActor
    static func screen(_ id: String) -> AnyView? {
        switch id {
        case "smart-alarm":
            let demo = snapshot(state ?? .evening)
            return AnyView(SmartAlarmScreen(snapshot: demo.snapshot, actions: SmartAlarmActions(), moment: demo.moment).tint(Theme.accent))
        case "smart-alarm-cards": return AnyView(cards)
        default: return id.hasPrefix("smart-alarm") ? sheet(id) : nil
        }
    }

    /// Sheets that already wrap their body in a `NavigationStack`, so `DemoScreenModifier` doesn't nest a second one.
    static func bringsOwnNavigationStack(_ id: String) -> Bool {
        id == "smart-alarm-edit" || id == "smart-alarm-how" || id.hasPrefix("smart-alarm-test")
    }

    @MainActor
    private static var cards: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(State.allCases, id: \.self) { state in
                    let demo = snapshot(state)
                    SmartAlarmCard(story: .tell(demo.snapshot, at: demo.moment.now))
                }
            }
            .padding(16)
        }
        .background(Theme.pageBackground)
    }

    enum State: String, CaseIterable {
        case evening, untested, charging, nothing, skipped, searching, vibrating, vibrated, up, silent, due
        case morning, waited, lost, off, first
    }

    /// Weekdays and Sunday at seven, fifteen minutes, both devices set and tested: tomorrow is always covered.
    static func snapshot(_ state: State, today: Date = Date(), calendar: Calendar = .current)
        -> (snapshot: SmartAlarmSnapshot, moment: SmartAlarmMoment) {
        let midnight = calendar.startOfDay(for: today)
        func at(_ days: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: days, to: midnight) ?? midnight
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        var s = SmartAlarmSnapshot()
        s.wasEverSaved = true
        s.settings = SmartWakeSettings(isOn: true, weekdays: Set(1...7), armedAt: at(-20, 12))
        s.strapState = .saved(checkedAt: at(0, 21, 12))
        s.strapHolds = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: Set(1...7))
        s.strapCovers = true
        s.phoneState = .ready
        s.battery = 62
        s.isConnected = true
        s.link = .ready
        s.lastRehearsal = .init(at: at(-20, 13), feltStrap: true, heardPhone: true)
        s.mornings = mornings(before: at(1, 0), calendar: calendar)

        // The evening before, unless the state is about the morning: then today's alarm is the one meant.
        var now = at(0, 22, 41)
        s.next = SmartWakeOccurrence(deadline: at(1, 7), windowMinutes: 15)
        s.tonight = .following
        let seven = at(0, 7), call = at(0, 6, 47)
        func morning(_ hour: Int, _ minute: Int, next: Date) {
            now = at(0, hour, minute)
            s.mornings = mornings(before: midnight, calendar: calendar)
            s.strapState = .saved(checkedAt: at(-1, 23, 12))
            s.next = SmartWakeOccurrence(deadline: next, windowMinutes: 15)
        }
        switch state {
        case .evening: break
        case .untested:
            s.lastRehearsal = nil
            s.mornings = []
            s.tonight = .starting
        case .charging: s.isCharging = true
        case .nothing:
            s.strapState = .waitingForStrap
            s.strapHolds = nil
            s.strapCovers = false
            s.isConnected = false
            s.phoneState = .notAllowed(.denied)
            s.tonight = .strapAway(since: nil)
        case .skipped:
            s.skipped = at(1, 7)
            s.settings.skipping = at(1, 7)
            s.next = SmartWakeOccurrence(deadline: at(2, 7), windowMinutes: 15)
            s.tonight = .later(from: at(1, 21))
        case .searching:
            morning(6, 52, next: seven)
            s.night = record(seven, minutes: heartRate(until: 52))
        case .vibrating, .vibrated:
            morning(6, state == .vibrating ? 47 : 51, next: seven)
            s.night = called(seven, at: call)
            s.tonight = state == .vibrating ? .calling : .called(at: call)
        case .up, .silent:
            morning(6, 51, next: state == .up ? seven : at(1, 7))
            var record = called(seven, at: call)
            record.confirmedAt = at(0, 6, 50)
            s.mornings.insert(record, at: 0)
            s.settings.phoneQuiet = seven
            s.tonight = .over
            if state == .silent {
                s.settings.skipping = seven
                s.skipped = seven
            }
        case .due:
            morning(7, 1, next: seven)
            s.tonight = .over
        case .morning, .waited, .lost:
            morning(8, 5, next: at(1, 7))
            s.tonight = .later(from: at(0, 21))
            s.strapState = .saved(checkedAt: at(0, 7, 5))
            switch state {
            case .morning: s.mornings.insert(called(seven, at: call), at: 0)
            case .waited: s.mornings.insert(record(seven, minutes: heartRate(until: 60)), at: 0)
            default:
                var record = SmartWakeMorning(deadline: seven, windowMinutes: 15, problem: .strapAway)
                record.problemSince = at(0, 3, 12)
                s.mornings.insert(record, at: 0)
            }
        case .off:
            s.settings.isOn = false
            s.next = nil
            s.strapState = .none
            s.strapHolds = nil
            s.strapCovers = false
            s.phoneState = .off
            s.tonight = .off
        case .first:
            s = SmartAlarmSnapshot()
        }
        return (s, SmartAlarmMoment(now: now))
    }

    // MARK: Mornings

    /// Six weeks of them, newest first: about half with an early vibration, as the recordings suggest.
    static func mornings(before today: Date, calendar: Calendar = .current) -> [SmartWakeMorning] {
        (1...42).compactMap { back -> SmartWakeMorning? in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today),
                  let deadline = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: day) else { return nil }
            var morning: SmartWakeMorning
            switch back % 9 {
            case 0: return nil   // no alarm that day
            case 5:
                morning = SmartWakeMorning(deadline: deadline, windowMinutes: 15, problem: back % 2 == 0 ? .strapAway : .noHeartRate)
                morning.problemSince = deadline.addingTimeInterval(-3.8 * 3600)
            case 1, 3, 6, 8:
                morning = called(deadline, at: deadline.addingTimeInterval(-60 * Double(3 + back * 5 % 12)))
            default:
                morning = record(deadline, minutes: heartRate(until: 60))
            }
            morning.batteryAtStart = 88 - back % 30
            morning.batteryAtEnd = 88 - back % 30 - 7 - back % 4
            return morning
        }
    }

    private static func called(_ deadline: Date, at time: Date) -> SmartWakeMorning {
        let minute = 60 - Int((deadline.timeIntervalSince(time) / 60).rounded(.up))
        var morning = record(deadline, minutes: heartRate(until: minute + 1, risingTo: 66))
        morning.calledAt = time
        morning.usualHeartRate = 52
        morning.risenHeartRate = 66
        return morning
    }

    private static func record(_ deadline: Date, minutes: [Int]) -> SmartWakeMorning {
        var morning = SmartWakeMorning(deadline: deadline, windowMinutes: 15)
        morning.minutes = minutes
        morning.heardSeconds = 60 * Double(minutes[45...].filter { $0 > 0 }.count)
        return morning
    }

    /// The last hour of a night, one value a minute: about 52, drifting and swinging a little.
    private static func heartRate(until end: Int, risingTo top: Int? = nil) -> [Int] {
        (0..<60).map { minute in
            guard minute < end else { return 0 }
            let x = Double(minute)
            let drift = 2.4 * sin(x / 5.5), ripple = 1.6 * sin(x / 2.1 + 1), turn = minute % 13 == 4 ? 4.0 : 0.0
            let calm = Int((52 + drift + ripple + turn).rounded())
            guard let top else { return calm }
            switch end - minute {
            case 1: return top
            case 2: return (calm + top) / 2
            default: return calm
            }
        }
    }
}
#endif
