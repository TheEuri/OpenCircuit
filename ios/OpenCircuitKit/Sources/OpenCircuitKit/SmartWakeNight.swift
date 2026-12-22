import Foundation

/// One night of the smart wake alarm, as a value: what the strap says goes in, at most one command comes
/// out. It owns no timer, no connection and no alarm.
///
/// It has no command for the deadline on purpose. The deadline is stored on the strap and on the iPhone
/// before the night begins, and nothing that runs at night may touch it.
public struct SmartWakeNight: Sendable {
    public enum Phase: Equatable, Sendable {
        /// Following the heart rate, before or inside the window.
        case listening
        /// A call is being played on the strap.
        case calling
        /// Nothing left to do for this deadline.
        case over
    }

    public enum Command: Equatable, Sendable {
        /// Vibrate the strap now.
        case call
        /// Stop the vibration that is playing; `callEnded` follows.
        case stopCall
        /// Let go of the strap: stop the stream, release the link, keep the record.
        case end
    }

    /// After a call the strap didn't answer, the next one waits at least this long.
    public static let pauseAfterUnansweredCall: TimeInterval = 60
    /// Nobody is called this soon after making the alarm: they are awake, with the phone in their hand, and a
    /// jump in heart rate is certain.
    public static let quietAfterArming: TimeInterval = 20 * 60
    /// A reading stands for at most this many seconds of the window.
    static let readingCovers: TimeInterval = 5

    public let occurrence: SmartWakeOccurrence
    /// What is known so far. Save it whenever it changes: `init(occurrence:resuming:)` rebuilds the night.
    public private(set) var morning: SmartWakeMorning
    public private(set) var phase: Phase

    private var detector = WakeMomentDetector()
    private var lastReadingAt: Date?
    private var callAllowedFrom: Date
    /// The minute that is being averaged for `morning.minutes`.
    private var minute = (index: -1, sum: 0, count: 0)

    /// - Parameters:
    ///   - armedAt: when the person made this alarm (`SmartWakeSettings.armedAt`).
    ///   - saved: the record of this same deadline, when the app was ended and started again during the
    ///     night. A night that already called, or whose person is up, stays over.
    public init(occurrence: SmartWakeOccurrence, armedAt: Date? = nil, resuming saved: SmartWakeMorning? = nil) {
        self.occurrence = occurrence
        let saved = saved.flatMap { $0.deadline == occurrence.deadline ? $0 : nil }
        morning = saved ?? SmartWakeMorning(deadline: occurrence.deadline, windowMinutes: occurrence.windowMinutes)
        phase = morning.calledAt != nil || morning.confirmedAt != nil ? .over : .listening
        callAllowedFrom = max(occurrence.windowStart, armedAt.map { $0.addingTimeInterval(Self.quietAfterArming) } ?? .distantPast)
    }

    /// Readings from earlier tonight, oldest first, kept by an app that was ended: they rebuild what is usual
    /// for this person, and the last hour's record. They call nobody.
    public mutating func recall(_ readings: [(bpm: Int, at: Date)]) {
        for reading in readings {
            detector.add(bpm: reading.bpm, at: reading.at.timeIntervalSinceReferenceDate)
            noteMinute(reading.bpm, at: reading.at)
        }
    }

    /// Enough heart rate has arrived to notice a jump.
    public var isReady: Bool { detector.isReady }
    /// What the newest reading said, for the diagnostics.
    public var lastAssessment: WakeMomentDetector.Assessment? { detector.lastAssessment }

    // MARK: What the strap says

    public mutating func heartRate(_ bpm: Int, at now: Date) -> Command? {
        guard phase != .over else { return nil }
        let assessment = detector.add(bpm: bpm, at: now.timeIntervalSinceReferenceDate)
        noteReading(at: now)
        noteMinute(bpm, at: now)
        guard assessment.isWakeMoment, canCall(at: now) else { return nil }
        morning.usualHeartRate = assessment.baseline.map { Int($0.rounded()) }
        morning.risenHeartRate = assessment.current.map { Int($0.rounded()) }
        phase = .calling
        return .call
    }

    /// Something keeps the strap from being followed right now. Cleared by the next reading.
    public mutating func lost(_ problem: SmartWakeProblem, since: Date? = nil) {
        guard phase != .over else { return }
        if morning.problem != problem { morning.problemSince = since }
        morning.problem = problem
    }

    public mutating func batteryRead(_ percent: Int) {
        if morning.batteryAtStart == nil { morning.batteryAtStart = percent }
        morning.batteryAtEnd = percent
    }

    // MARK: The call

    /// The strap confirmed a vibration of the running call.
    public mutating func callAnswered(at now: Date) {
        guard phase == .calling, morning.calledAt == nil else { return }
        morning.calledAt = now
    }

    /// The call is over: played to its end, stopped, or given up for lack of an answer.
    public mutating func callEnded(at now: Date) -> Command? {
        guard phase == .calling else { return nil }
        if morning.calledAt != nil || morning.confirmedAt != nil {
            phase = .over
            return .end
        }
        morning.unansweredCalls += 1
        callAllowedFrom = now.addingTimeInterval(Self.pauseAfterUnansweredCall)
        phase = .listening
        return nil
    }

    // MARK: The person and the clock

    /// The person said they are up.
    public mutating func personIsAwake(at now: Date) -> Command? {
        if morning.confirmedAt == nil { morning.confirmedAt = now }
        switch phase {
        case .listening:
            phase = .over
            return .end
        case .calling:
            return .stopCall
        case .over:
            return nil
        }
    }

    /// Call about once a second, and whenever the app gets to run.
    public mutating func tick(at now: Date) -> Command? {
        guard now >= occurrence.deadline else { return nil }
        switch phase {
        case .listening:
            phase = .over
            return .end
        case .calling:
            // Only after a long suspension: a call starts too early to reach the deadline by itself.
            return .stopCall
        case .over:
            return nil
        }
    }

    // MARK: Helpers

    private func canCall(at now: Date) -> Bool {
        phase == .listening && occurrence.allowsCall(at: now) && now >= callAllowedFrom
    }

    private mutating func noteReading(at now: Date) {
        morning.problem = nil
        morning.problemSince = nil
        defer { lastReadingAt = now }
        guard now > occurrence.windowStart, now <= occurrence.deadline else { return }
        let from = max(lastReadingAt ?? .distantPast, occurrence.windowStart)
        morning.heardSeconds += min(max(now.timeIntervalSince(from), 0), Self.readingCovers)
    }

    private mutating func noteMinute(_ bpm: Int, at time: Date) {
        guard WakeMomentDetector.plausibleHeartRate.contains(bpm),
              let index = SmartWakeMorning.minute(of: time, before: occurrence.deadline) else { return }
        if minute.index != index { minute = (index, 0, 0) }
        minute.sum += bpm
        minute.count += 1
        morning.note(bpm: Int((Double(minute.sum) / Double(minute.count)).rounded()), inMinute: index)
    }
}
