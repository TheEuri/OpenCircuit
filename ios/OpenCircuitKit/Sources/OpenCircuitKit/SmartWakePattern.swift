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
/// under a minute, because nearly everyone who wakes to an alarm has done so by then.
public enum SmartWakePattern: String, Codable, CaseIterable, Sendable {
    /// Half a second on, half a second off, in runs of six seconds with one second between runs: the only
    /// wrist pattern whose effect on sleeping people has been measured (Attali 2020).
    case pulsed
    /// Six seconds on, one second off. It still starts again and again: people wake to the start of a signal.
    case steady

    private static let run: TimeInterval = 6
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
