import Foundation

/// The night's heart-rate stream for the smart wake alarm (ZEPP_PROTOCOL.md §7.1), as a pure state machine with
/// injected time: whether it is wanted, what keeps it running, what to try when nothing arrives, and what to
/// tell the alarm. `HelioSession` gives it frames and time and does what it answers.
///
/// Two silences, never mixed up:
/// - **Nothing arrives**: start the stream again and ask for the battery, in turn. The strap answers the
///   second one even when the stream is gone, and in the background each answer is a few more seconds to run.
/// - **Frames without a reading** (§9 row 5: the strap is off the wrist, or loose): the stream works, so it is
///   left alone and only reported.
// SPEC-GAP: §7.1 doesn't say whether the strap ever ends a stream by itself, nor whether `04 01` alone brings
// one back once something else turned the notification off. A new start therefore enables both again.
struct StrapNightHeartRate {

    enum Command: Equatable {
        /// `04 02`.
        case keepRunning
        /// The notification on again, then `04 01`.
        case startAgain
        /// `03` on `0x0029`.
        case askBattery
        /// Nothing arrives, so nothing keeps iOS from suspending the app: ask for extra time, and give it back.
        case holdAwake
        case letGo
    }

    static let keepRunningEvery: TimeInterval = 1
    static let holdAwakeAfter: TimeInterval = 2
    static let startAgainAfter: TimeInterval = 3
    static let askBatteryAfter: TimeInterval = 6
    static let tryEvery: TimeInterval = 5
    /// Not a word and not a tick for this long: iOS had suspended the app.
    static let suspendedAfter: TimeInterval = 5
    /// The stream costs the strap battery it needs in the morning, so the level is read again all night.
    static let batteryEvery: TimeInterval = 30 * 60
    /// Timers and frames never land exactly on the second.
    private static let slack: TimeInterval = 0.1

    /// Asked for, until it is withdrawn: a sync, a workout or a setup only makes it wait.
    private(set) var isWanted = false
    private(set) var isRunning = false
    /// This connection's counts. The session adds the logins.
    var report = StrapNightStreamReport()

    /// Seconds this machine has seen pass. The phone's clock can be set back under it (a network correction);
    /// measured against that, nothing would be due until the clock had caught up.
    private var elapsed: TimeInterval = 0
    private var lastNow: Date?

    /// Of the last frame, or of the start while there is none.
    private var lastFrame: (at: Date, elapsed: TimeInterval) = (.distantPast, 0)
    /// Of the first frame without a reading since the last one with.
    private var emptySince: (at: Date, elapsed: TimeInterval)?
    private var hasReading = false
    private var lastReadingAt: TimeInterval?
    private var keepRunningAt: TimeInterval = 0
    private var batteryAt: TimeInterval = 0
    private var tryAt: TimeInterval = 0
    /// Tries since the last frame: a start, the battery, a start, …
    private var tries = 0
    private var isHeldAwake = false
    /// iOS took the extra time back during this silence. It isn't asked again before a frame arrives.
    private var extraTimeSpent = false

    // MARK: The wish

    mutating func want() { isWanted = true }

    mutating func withdraw() { isWanted = false }

    /// The stream is on its way (or taken over from a Measure or a workout).
    mutating func started(now: Date) {
        follow(now)
        isRunning = true
        hasReading = false
        emptySince = nil
        lastReadingAt = nil
        lastFrame = (now, elapsed)
        keepRunningAt = elapsed
        batteryAt = elapsed + Self.batteryEvery
        rest()
    }

    /// Something else has the strap now, or the link is gone. Its time isn't counted as a silence.
    mutating func paused() -> [Command] {
        isRunning = false
        lastReadingAt = nil
        return letGo()
    }

    // MARK: Inputs

    /// A frame of the stream. It also keeps the stream going: after a suspension, the wake-up it brings may be
    /// the only code that runs.
    mutating func frame(hasReading valid: Bool, now: Date) -> [Command] {
        guard isRunning else { return [] }
        follow(now)
        lastFrame = (now, elapsed)
        rest()
        var out = letGo()
        extraTimeSpent = false
        if valid {
            noteSilence()
            lastReadingAt = elapsed
            hasReading = true
            emptySince = nil
            report.readings += 1
        } else if emptySince == nil {
            emptySince = (now, elapsed)
        }
        if isDue(keepRunningAt) { out.append(keepRunning()) }
        return out
    }

    mutating func tick(now: Date) -> [Command] {
        guard isRunning else { return [] }
        let before = elapsed
        follow(now)
        noteSilence()
        if elapsed - before > Self.suspendedAfter {
            // Without its `04 02` the stream has ended by now: start it first, whatever would have come next.
            tries = 0
            tryAt = elapsed
        }
        var out = [Command]()
        let silence = elapsed - lastFrame.elapsed
        if silence >= Self.holdAwakeAfter - Self.slack, !isHeldAwake, !extraTimeSpent {
            isHeldAwake = true
            out.append(.holdAwake)
        }
        if isDue(tryAt) {
            if tries.isMultiple(of: 2) {
                report.restarts += 1
                keepRunningAt = elapsed + Self.keepRunningEvery
                out.append(.startAgain)
                // Without extra time only an answer keeps the app running, so every try asks for one.
                if extraTimeSpent { out.append(.askBattery) }
            } else {
                out.append(.askBattery)
            }
            tryAt = tries == 0 ? max(lastFrame.elapsed + Self.askBatteryAfter, elapsed + 1) : elapsed + Self.tryEvery
            tries += 1
        }
        if isDue(keepRunningAt) { out.append(keepRunning()) }
        if isDue(batteryAt), !out.contains(.askBattery) { out.append(.askBattery) }
        if out.contains(.askBattery) { batteryAt = elapsed + Self.batteryEvery }
        return out
    }

    /// iOS ended the extra time.
    mutating func extraTimeEnded() {
        guard isHeldAwake else { return }
        isHeldAwake = false
        extraTimeSpent = true
    }

    // MARK: What it is doing

    /// A silence, of either kind, is told once it has lasted long enough to act on.
    var state: StrapNightStream {
        guard isWanted else { return .off }
        guard isRunning else { return .waiting }
        let told = Self.startAgainAfter - Self.slack
        if elapsed - lastFrame.elapsed >= told { return .silent(since: lastFrame.at) }
        if let emptySince, elapsed - emptySince.elapsed >= told { return .noReading(since: emptySince.at) }
        return hasReading ? .reading : .starting
    }

    // MARK: Helpers

    private mutating func follow(_ now: Date) {
        if let lastNow { elapsed += max(0, now.timeIntervalSince(lastNow)) }
        lastNow = now
    }

    private func isDue(_ time: TimeInterval) -> Bool { elapsed >= time - Self.slack }

    private mutating func keepRunning() -> Command {
        keepRunningAt = elapsed + Self.keepRunningEvery
        return .keepRunning
    }

    /// Nothing to try until the next silence.
    private mutating func rest() {
        tries = 0
        tryAt = elapsed + Self.startAgainAfter
    }

    /// Between two readings, or since the last one.
    private mutating func noteSilence() {
        guard let lastReadingAt else { return }
        report.longestSilence = max(report.longestSilence, elapsed - lastReadingAt)
    }

    private mutating func letGo() -> [Command] {
        guard isHeldAwake else { return [] }
        isHeldAwake = false
        return [.letGo]
    }
}
