import Foundation

/// One stretch of vibration, in seconds from the start of the call.
public struct SmartWakePulse: Equatable, Sendable {
    public let start: TimeInterval
    public let length: TimeInterval
    public var end: TimeInterval { start + length }

    public init(start: TimeInterval, length: TimeInterval) {
        self.start = start
        self.length = length
    }
}

/// How the strap vibrates to wake someone.
///
/// The strap has no strength setting, so a pattern is only when it vibrates. Both patterns start at full
/// strength: a touch too weak to wake breaks sleep without waking (`docs/SMART_WAKE.md`). Both last just
/// under a minute, because nearly everyone who wakes to an alarm has done so by then, and both keep starting
/// again, because people wake to the start of a signal.
public enum SmartWakePattern: String, Codable, CaseIterable, Sendable {
    /// Six seconds on, one second off. While it is on, the strap repeats its own "find me" vibration.
    case steady
    /// Half a second on, half a second off, in the same runs: the only wrist pattern whose effect on sleeping
    /// people has been measured (Attali 2020). Whether this strap's motor keeps up is for the wrist to say.
    case pulsed

    /// Both patterns come in runs of this length. The strap must answer at least once in each.
    public static let runLength: TimeInterval = 6
    private static let run = runLength
    private static let pause: TimeInterval = 1
    private static let runs = 8

    /// The whole call.
    public var call: [SmartWakePulse] { (0..<Self.runs).flatMap(pulses) }
    /// The first run alone, to feel it on the wrist.
    public var sample: [SmartWakePulse] { pulses(inRun: 0) }

    private func pulses(inRun index: Int) -> [SmartWakePulse] {
        let start = TimeInterval(index) * (Self.run + Self.pause)
        switch self {
        case .pulsed:
            return (0..<Int(Self.run)).map { SmartWakePulse(start: start + TimeInterval($0), length: 0.5) }
        case .steady:
            return [SmartWakePulse(start: start, length: Self.run)]
        }
    }
}
