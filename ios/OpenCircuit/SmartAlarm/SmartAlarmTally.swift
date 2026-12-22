import Foundation
import OpenCircuitKit

/// The last mornings, counted. It says what happened, never whether that was good: a handful of mornings can't show it.
struct SmartAlarmTally: Equatable {
    /// The strap vibrated early…
    private(set) var early = 0
    /// …by this many minutes on average.
    private(set) var minutesEarly = 0
    private(set) var waited = 0
    private(set) var upFirst = 0
    /// Told not to vibrate early.
    private(set) var onlyOnTime = 0
    private(set) var notFollowed = 0
    /// What kept the app from following, the commonest first.
    private(set) var problems: [SmartWakeProblem] = []
    /// The strap's battery for one night that was followed: the median, in percent.
    private(set) var battery: Int?

    /// - Parameter mornings: newest first.
    init(_ mornings: [SmartWakeMorning]) {
        var minutes: [Int] = [], causes: [SmartWakeProblem] = [], used: [Int] = []
        for morning in mornings {
            switch morning.outcome {
            case .calledEarly(let time): minutes.append(SmartAlarmMornings.minutesEarly(time, of: morning))
            case .waited: waited += 1
            case .wasUp: upFirst += 1
            case .deadlineOnly: onlyOnTime += 1
            case .couldNotFollow(let problem): causes.append(problem)
            }
            if case .couldNotFollow = morning.outcome { continue }
            // Charged during the night: the difference says nothing.
            if let start = morning.batteryAtStart, let end = morning.batteryAtEnd, end <= start { used.append(start - end) }
        }
        early = minutes.count
        if !minutes.isEmpty { minutesEarly = Int((Double(minutes.reduce(0, +)) / Double(minutes.count)).rounded()) }
        notFollowed = causes.count
        for cause in causes where !problems.contains(cause) { problems.append(cause) }
        let counts = Dictionary(grouping: causes) { $0 }.mapValues(\.count)
        problems = problems.enumerated().sorted { one, other in
            let times = counts[one.element] ?? 0, otherTimes = counts[other.element] ?? 0
            return times == otherTimes ? one.offset < other.offset : times > otherTimes
        }.map(\.element)
        if !used.isEmpty {
            let sorted = used.sorted(), middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2) ? Double(sorted[middle - 1] + sorted[middle]) / 2 : Double(sorted[middle])
            battery = Int(median.rounded())
        }
    }
}

/// The last four weeks at a glance: one place for each calendar day, oldest first.
struct SmartAlarmStrip: Equatable {
    enum Mark: Equatable {
        case early(minutes: Int)
        /// It went off at its time, or the person was up before.
        case onTime
        case notFollowed
    }

    static let days = 28
    /// nil: no alarm that day.
    private(set) var marks = [Mark?](repeating: nil, count: SmartAlarmStrip.days)
    let firstDay: Date
    /// A mark this early has the full length.
    private(set) var longest = SmartWakeSettings.defaultWindowMinutes

    init(_ mornings: [SmartWakeMorning], until now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        firstDay = calendar.date(byAdding: .day, value: 1 - Self.days, to: today) ?? today
        for morning in mornings.reversed() {
            let day = calendar.startOfDay(for: morning.deadline)
            guard let place = calendar.dateComponents([.day], from: firstDay, to: day).day, marks.indices.contains(place) else { continue }
            switch morning.outcome {
            case .calledEarly(let time): marks[place] = .early(minutes: SmartAlarmMornings.minutesEarly(time, of: morning))
            case .waited, .wasUp, .deadlineOnly: marks[place] = .onTime
            case .couldNotFollow: marks[place] = .notFollowed
            }
            longest = max(longest, morning.windowMinutes)
        }
    }
}

/// The words for one past morning, and what is kept about it.
enum SmartAlarmMornings {
    /// Counted as in the dial and in the story: the first minute before the set time is 1.
    static func minutesEarly(_ time: Date, of morning: SmartWakeMorning) -> Int {
        max(1, SmartAlarmDialModel.minutes(from: time, to: morning.deadline))
    }

    /// "Today", or "Tue, Dec 22".
    static func day(_ morning: SmartWakeMorning, now: Date, calendar: Calendar = .current) -> String {
        calendar.isDate(morning.deadline, inSameDayAs: now) ? String(localized: "Today") : SmartAlarmDraft.dayText(morning.deadline)
    }

    /// What happened, short enough for the end of a row.
    static func result(_ morning: SmartWakeMorning) -> String {
        switch morning.outcome {
        case .calledEarly(let time): return String(localized: "Vibrated at \(SmartAlarmNotice.clock(time))")
        case .waited: return String(localized: "Waited")
        case .wasUp: return String(localized: "Up first")
        case .deadlineOnly: return String(localized: "Only at the set time")
        case .couldNotFollow: return String(localized: "Not followed")
        }
    }

    static func cause(_ problem: SmartWakeProblem) -> String {
        switch problem {
        case .strapAway: return String(localized: "Strap out of reach.")
        case .noHeartRate: return String(localized: "No heart rate from the strap.")
        case .lowBattery: return String(localized: "Strap battery too low.")
        case .notRunning: return String(localized: "OpenCircuit didn't get to follow the night.")
        case .strapDidNotAnswer: return String(localized: "The strap didn't answer.")
        }
    }

    /// The story of a morning that is no news any more: told as at its own set time, but with the weekday, because it
    /// isn't "today" now. The iPhone's part isn't in the record, so the dial leaves it out.
    static func story(_ morning: SmartWakeMorning, calendar: Calendar = .current) -> SmartAlarmStory {
        var s = SmartAlarmSnapshot()
        s.wasEverSaved = true
        s.settings.phoneRings = false
        s.mornings = [morning]
        var story = SmartAlarmStory.tell(s, at: morning.deadline, calendar: calendar)
        if morning.outcome == .deadlineOnly {
            story.centre = .init(eyebrow: String(localized: "Alarm for"), time: morning.deadline)
            story.headline = .init(text: String(localized: "Only at the set time"))
            story.detail = String(localized: "As you chose.")
            story.dial = SmartAlarmDialModel(deadline: morning.deadline, windowMinutes: 0, record: morning, over: morning.deadline,
                                             calendar: calendar)
        }
        if case .calledEarly = morning.outcome { return story }
        story.centre.tail = SmartAlarmStory.weekday(morning.deadline)
        return story
    }

    /// How much of the window the app heard, in minutes: "14 of 15". With an early vibration the window ended there. nil
    /// without a window.
    static func followed(_ morning: SmartWakeMorning) -> (minutes: Int, of: Int)? {
        guard morning.windowMinutes > 0 else { return nil }
        let start = morning.deadline.addingTimeInterval(-TimeInterval(morning.windowMinutes * 60))
        let end = min(morning.calledAt ?? morning.confirmedAt ?? morning.deadline, morning.deadline)
        guard end > start else { return nil }
        let all = max(1, Int((end.timeIntervalSince(start) / 60).rounded()))
        return (Int((morning.coverage * Double(all)).rounded()), all)
    }

    /// The night's record, while it is still kept.
    @MainActor
    static func file(of morning: SmartWakeMorning, in files: [URL]) -> URL? {
        let name = SmartAlarmNights.fileName(morning.deadline)
        return files.first { $0.lastPathComponent == name }
    }
}
