import Foundation
import OpenCircuitKit
import ZeppKit

/// What the smart wake alarm needs from one connection to the strap. `HelioSession` is the real one; tests
/// use a fake. A new connection is a new object, so everything here is about this connection only.
///
/// The official Zepp app shares the strap's link and may log in at any moment, which silently ends this
/// app's own login. Heart rate and alarms keep working without it; vibrating doesn't. So nothing here
/// reports a vibration the strap didn't answer.
@MainActor
protocol SmartAlarmStrap: AnyObject {
    /// Which strap this is: the owner of the alarm slot.
    var identityID: String { get }
    /// Logged in and set up, with the link up.
    var ready: Bool { get }
    var isLinkConnected: Bool { get }
    /// The strap's battery in percent, as last read.
    var batteryPercent: Int? { get }

    // MARK: The night's heart rate

    /// This connection can stream heart rate at all.
    var canStreamHeartRate: Bool { get }
    /// Every valid reading of the night's stream, as it arrives.
    var nightHeartRateObserver: (@MainActor (Int, Date) -> Void)? { get set }
    /// Keeps the night's heart-rate stream running: starts it, takes over a Measure, or does nothing when it
    /// already runs. Safe to call at any time. It has no time limit, survives the app leaving the screen,
    /// and restarts by itself when the strap falls silent. False when it can't run right now (not ready, no
    /// stream on this connection, or a workout owns it).
    @discardableResult func startNightHeartRate() -> Bool
    /// Stops the stream only if the night owns it.
    func stopNightHeartRate()
    /// Counts for the night's log. Never a heart-rate value.
    var nightStreamReport: StrapNightStreamReport { get }

    // MARK: Vibrating

    /// Asks the strap something only a live login can read, logging in again when nothing sensible comes
    /// back. True once the strap answered: a call sent now will be understood. Never vibrates.
    func checkCallWorks() async -> Bool
    /// Plays `pulses` on the strap. Each pulse is confirmed by the strap; when one isn't, the app logs in
    /// again once and goes on. `onFirstAnswer` runs when the strap confirms the first one. Returns when the
    /// pattern ends, `stopCall()` is called, the link drops, or the strap can't be made to answer.
    func playCall(_ pulses: [SmartWakePulse], onFirstAnswer: @escaping @MainActor (Date) -> Void) async -> StrapCallResult
    /// Ends the call that is playing, if any, and makes sure the motor is off.
    func stopCall()

    // MARK: The strap's own alarms

    /// The strap's list as read on this connection, and the gate for changing it.
    var alarmEditor: ZeppAlarmEditor? { get }
    /// Every alarm editor event, next to the ones other parts of the app listen to.
    var smartAlarmEditorObserver: (@MainActor (ZeppAlarmEditor.Event) -> Void)? { get set }
    /// Called when setup has read the strap's alarms, once per connection, after the clock was set.
    var onSmartAlarmSetupRead: (@MainActor () -> Void)? { get set }
    func readAlarms()
    @discardableResult func addAlarm(hour: UInt8, minute: UInt8, days: ZeppAlarmDays, quiet: Bool) -> String?
    @discardableResult func replaceAlarm(_ alarm: ZeppAlarm, quiet: Bool) -> String?
    @discardableResult func deleteAlarm(slot: UInt8, quiet: Bool) -> String?
}

/// What the night's stream went through on this connection.
struct StrapNightStreamReport: Equatable, Sendable {
    /// Valid readings.
    var readings = 0
    /// Times the stream was started again after a silence.
    var restarts = 0
    /// The longest silence between two readings, in seconds.
    var longestSilence: TimeInterval = 0
    /// Times the app logged in again on this link.
    var logins = 0
}

/// How a call went, as far as the strap told.
struct StrapCallResult: Equatable, Sendable {
    /// Pulses sent, and pulses the strap confirmed.
    var sent = 0
    var answered = 0
    /// Logins needed along the way.
    var logins = 0
    /// Why it ended.
    var end: End = .finished

    enum End: Equatable, Sendable {
        /// Played to its last pulse.
        case finished
        /// `stopCall()`.
        case stopped
        /// The strap stopped answering, also after logging in again.
        case noAnswer
        /// The link dropped, or there was none.
        case linkLost
    }
}

/// What a connection tells the smart wake alarm. `HelioConnection` calls it; `SmartAlarmController` listens.
@MainActor
protocol SmartAlarmStrapListener: AnyObject {
    /// This connection finished its setup. Also called on a listener that registers while one is ready.
    func strapIsReady(_ strap: any SmartAlarmStrap)
    /// The link dropped, or the app let go of it.
    func strapIsGone()
    /// The strap reported that the person woke up.
    func strapSaidAwake()
}
