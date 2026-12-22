import Foundation

/// What kept the app from choosing a moment.
public enum SmartWakeProblem: String, Codable, Equatable, Sendable {
    /// The app wasn't running, or never got to start the night.
    case notRunning
    /// The strap was out of reach.
    case strapAway
    /// The strap's battery was too low to be followed and still vibrate at the deadline.
    case lowBattery
    /// The strap was connected but gave no heart rate: not worn, or too loose.
    case noHeartRate
    /// The app tried to vibrate the strap and got no answer.
    case strapDidNotAnswer
}

/// What happened on one morning, as far as the app can know it. It records what the app did and saw,
/// never what it did to the person: the strap doesn't tell the phone that its own alarm rang.
public struct SmartWakeMorning: Codable, Equatable, Identifiable, Sendable {
    public let deadline: Date
    public let windowMinutes: Int
    /// The strap answered the first vibration of an early call.
    public var calledAt: Date?
    /// The heart rate before and during the jump that caused the call.
    public var usualHeartRate: Int?
    public var risenHeartRate: Int?
    /// Seconds of the window with a fresh heart-rate reading.
    public var heardSeconds: Double
    /// Calls the strap never answered.
    public var unansweredCalls: Int
    /// What was wrong when it was last wrong inside the window; nil once readings are back.
    public var problem: SmartWakeProblem?
    /// Since when, as far as that is known.
    public var problemSince: Date?
    /// The person said they were up.
    public var confirmedAt: Date?
    /// The strap's battery when the night began and when it ended, in percent.
    public var batteryAtStart: Int?
    public var batteryAtEnd: Int?
    /// The mean heart rate of each minute of the last hour before the deadline, oldest first; 0 where nothing
    /// was heard. Empty when nobody listened. It ends with the call: nothing is followed after it.
    public var minutes: [Int]

    public var id: Date { deadline }

    public init(deadline: Date, windowMinutes: Int, problem: SmartWakeProblem? = nil) {
        self.deadline = deadline
        self.windowMinutes = windowMinutes
        self.problem = problem
        heardSeconds = 0
        unansweredCalls = 0
        minutes = []
    }

    public static let minutesKept = 60

    /// Where a moment belongs in `minutes`; nil outside the last hour.
    static func minute(of time: Date, before deadline: Date) -> Int? {
        let left = deadline.timeIntervalSince(time)
        guard left > 0, left < TimeInterval(minutesKept * 60) else { return nil }
        return minutesKept - 1 - Int(left / 60)
    }

    mutating func note(bpm: Int, inMinute index: Int) {
        if minutes.count != Self.minutesKept { minutes = Array(repeating: 0, count: Self.minutesKept) }
        minutes[index] = bpm
    }

    public enum Outcome: Equatable, Sendable {
        /// The strap vibrated before the deadline.
        case calledEarly(at: Date)
        /// The person was up before the app had a reason to call.
        case wasUp(at: Date)
        /// It listened and saw no clear moment, so the deadline did the job.
        case waited
        /// It was told not to call early.
        case deadlineOnly
        /// It couldn't choose a moment, and why.
        case couldNotFollow(SmartWakeProblem)
    }

    /// Below this share of the window with readings, "no clear moment" would be a guess.
    public static let leastCoverage = 0.5

    /// Share of the window the app could follow, up to the call when there was one.
    public var coverage: Double {
        guard windowMinutes > 0 else { return 0 }
        let start = deadline.addingTimeInterval(-TimeInterval(windowMinutes * 60))
        let end = min(calledAt ?? confirmedAt ?? deadline, deadline)
        let length = end.timeIntervalSince(start)
        return length > 0 ? min(heardSeconds / length, 1) : 0
    }

    public var outcome: Outcome {
        if let calledAt { return .calledEarly(at: calledAt) }
        if let confirmedAt, confirmedAt < deadline { return .wasUp(at: confirmedAt) }
        if windowMinutes == 0 { return .deadlineOnly }
        if unansweredCalls > 0 { return .couldNotFollow(.strapDidNotAnswer) }
        if coverage < Self.leastCoverage { return .couldNotFollow(problem ?? .notRunning) }
        return .waited
    }
}
