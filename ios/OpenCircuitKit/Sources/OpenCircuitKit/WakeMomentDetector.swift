import Foundation

/// Finds the moment a sleeper starts to stir, from heart rate alone.
///
/// One reading in, one `Assessment` out. The rule: the last few seconds of heart rate jump well above
/// the median of the previous five minutes. Such a jump is what an arousal looks like from the wrist.
/// It says nothing about sleep stages, and nothing here claims to know them.
///
/// Where the rule comes from (`docs/SMART_WAKE.md` holds the numbers and their limits): it was replayed on
/// a public dataset of 26 people who slept with a heart-rate watch while a lab scored their sleep. The
/// jump found the person awake or in N1 within 30 s in about half of the 30-minute windows, and in a third
/// of the 15-minute ones, against about one in five for a fixed time. A trained model did no better. Live
/// movement would help a little, but this strap reports movement by the minute, and late. The numbers in
/// `Parameters` are OpenCircuit's own, chosen on that dataset; they are not published figures.
///
/// Pure: no clock, no I/O, no text for people. Times are seconds from any fixed origin.
public struct WakeMomentDetector: Sendable {
    public struct Parameters: Equatable, Sendable {
        /// "Now" is the mean of the readings this recent, in seconds.
        public var currentSpan: TimeInterval = 10
        /// Fewest readings that mean can rest on.
        public var minimumCurrentReadings = 2
        /// The baseline is the median of the readings between these two ages, in seconds. It leaves out
        /// the last half minute, so a jump is never compared with itself.
        public var baselineOldest: TimeInterval = 330
        public var baselineNewest: TimeInterval = 30
        /// Fewest readings, and shortest stretch in seconds, that median can rest on.
        public var minimumBaselineReadings = 24
        public var minimumBaselineStretch: TimeInterval = 180
        /// How far back the sleeper's own restlessness is measured, in seconds.
        public var spreadSpan: TimeInterval = 5400
        /// Least history, in seconds and in readings, before that measure is used.
        public var minimumSpreadStretch: TimeInterval = 1200
        public var minimumSpreadReadings = 24
        /// The measure is refreshed this often, in seconds.
        public var spreadRefresh: TimeInterval = 60
        /// A jump must be this many times the sleeper's usual wobble…
        public var spreadMultiplier = 6.0
        /// …but is never asked to be smaller than the first or larger than the second, in bpm.
        public var smallestJump = 8.0
        public var largestJump = 12.0

        public init() {}
    }

    public struct Assessment: Equatable, Sendable {
        /// The time of the reading this describes.
        public let time: TimeInterval
        /// Mean bpm of the last few seconds; nil without enough readings.
        public let current: Double?
        /// Median bpm of the minutes before; nil without enough readings.
        public let baseline: Double?
        /// `current - baseline`; nil when either is.
        public let jump: Double?
        /// The jump, in bpm, that counts as stirring for this sleeper right now.
        public let threshold: Double
        /// The jump reached the threshold.
        public let isWakeMoment: Bool

        fileprivate var withoutMoment: Assessment {
            Assessment(time: time, current: current, baseline: baseline, jump: jump, threshold: threshold,
                       isWakeMoment: false)
        }
    }

    /// Readings outside this range are sensor noise, not a sleeper's heart.
    public static let plausibleHeartRate = 30...220

    public let parameters: Parameters
    /// What the newest accepted reading said.
    public private(set) var lastAssessment: Assessment?

    private struct Reading: Sendable {
        let time: TimeInterval
        let bpm: Double
        let jump: Double?
    }

    /// Accepted readings, oldest first, no older than the rule needs.
    private var readings: [Reading] = []
    private var threshold: Double
    private var thresholdDueAt = -TimeInterval.infinity

    public init(parameters: Parameters = Parameters()) {
        self.parameters = parameters
        threshold = parameters.largestJump
    }

    /// The baseline exists: a jump can be seen from here on.
    public var isReady: Bool { lastAssessment?.jump != nil }

    /// How many readings are kept (tests check that a long night doesn't grow it).
    var readingsHeld: Int { readings.count }

    /// Takes one reading. Implausible, repeated and out-of-order readings are ignored: they return the
    /// last assessment, never as a wake moment, and change nothing.
    @discardableResult
    public mutating func add(bpm: Int, at time: TimeInterval) -> Assessment {
        guard Self.plausibleHeartRate.contains(bpm), time.isFinite,
              readings.last.map({ time > $0.time }) ?? true else {
            return lastAssessment?.withoutMoment
                ?? Assessment(time: time, current: nil, baseline: nil, jump: nil, threshold: threshold,
                              isWakeMoment: false)
        }
        readings.removeFirst(firstIndex(notBefore: time - max(parameters.spreadSpan, parameters.baselineOldest)))

        let current = currentMean(adding: Double(bpm), at: time)
        let baseline = baselineMedian(at: time)
        let jump = current.flatMap { now in baseline.map { now - $0 } }
        if time >= thresholdDueAt {
            threshold = personalThreshold(at: time)
            thresholdDueAt = time + parameters.spreadRefresh
        }
        readings.append(Reading(time: time, bpm: Double(bpm), jump: jump))

        let assessment = Assessment(time: time, current: current, baseline: baseline, jump: jump,
                                    threshold: threshold, isWakeMoment: jump.map { $0 >= threshold } ?? false)
        lastAssessment = assessment
        return assessment
    }

    /// Forgets everything, as if no reading had ever arrived.
    public mutating func reset() {
        self = WakeMomentDetector(parameters: parameters)
    }

    // MARK: The three numbers

    private func currentMean(adding bpm: Double, at time: TimeInterval) -> Double? {
        let recent = readings[firstIndex(notBefore: time - parameters.currentSpan)...]
        guard recent.count + 1 >= parameters.minimumCurrentReadings else { return nil }
        return recent.reduce(bpm) { $0 + $1.bpm } / Double(recent.count + 1)
    }

    private func baselineMedian(at time: TimeInterval) -> Double? {
        let from = firstIndex(notBefore: time - parameters.baselineOldest)
        let to = firstIndex(after: time - parameters.baselineNewest)
        guard to - from >= max(parameters.minimumBaselineReadings, 1),
              readings[to - 1].time - readings[from].time >= parameters.minimumBaselineStretch else { return nil }
        return Self.median(readings[from..<to].map(\.bpm))
    }

    /// A multiple of the sleeper's usual wobble (a robust standard deviation of the jumps so far), held
    /// between the smallest and the largest jump. The largest until there is enough history: early on,
    /// only a clear jump counts.
    private func personalThreshold(at time: TimeInterval) -> Double {
        let history = readings[firstIndex(notBefore: time - parameters.spreadSpan)...]
        let jumps = history.compactMap { $0.jump.map(abs) }
        guard let first = history.first, time - first.time >= parameters.minimumSpreadStretch,
              jumps.count >= max(parameters.minimumSpreadReadings, 1) else { return parameters.largestJump }
        let wobble = max(1, 1.4826 * Self.median(jumps))
        return min(parameters.largestJump, max(parameters.smallestJump, parameters.spreadMultiplier * wobble))
    }

    // MARK: Helpers

    /// Index of the first reading at or after `time` (`readings` is sorted by time).
    private func firstIndex(notBefore time: TimeInterval) -> Int { partition { $0 < time } }

    /// Index of the first reading strictly after `time`.
    private func firstIndex(after time: TimeInterval) -> Int { partition { $0 <= time } }

    private func partition(_ isEarlier: (TimeInterval) -> Bool) -> Int {
        var low = 0, high = readings.count
        while low < high {
            let middle = (low + high) / 2
            if isEarlier(readings[middle].time) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Of a non-empty list; the mean of the two middle values when the count is even.
    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
