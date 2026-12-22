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
    /// The strap's battery in percent, as last read, and whether it was charging then.
    var batteryPercent: Int? { get }
    var charging: Bool { get }
    /// Asks for both again; the strap doesn't say by itself that they changed.
    func readBattery()
    /// The time difference its clock was last set to, in seconds from GMT; nil when it didn't confirm one.
    var clockOffset: Int? { get }

    // MARK: The night's heart rate

    /// This connection can stream heart rate at all.
    var canStreamHeartRate: Bool { get }
    /// Every valid reading of the night's stream, as it arrives.
    var nightHeartRateObserver: (@MainActor (Int, Date) -> Void)? { get set }
    /// Asks for the night's heart-rate stream until `stopNightHeartRate()`. The wish is remembered: when the
    /// stream can't run now (a sync, a workout, a setup still going on), it starts by itself as soon as it
    /// can, also with the app off the screen. It has no time limit, takes over a Measure, and starts again
    /// when the strap falls silent. Cheap when nothing changes, so it may be called every second.
    /// True when the stream is running now.
    @discardableResult func startNightHeartRate() -> Bool
    /// Withdraws the wish, and stops the stream if the night owns it.
    func stopNightHeartRate()
    var nightStream: StrapNightStream { get }
    /// Counts for the night's log. Never a heart-rate value.
    var nightStreamReport: StrapNightStreamReport { get }

    // MARK: Vibrating

    /// Asks the strap something only a live login can read, logging in again when nothing sensible comes
    /// back. True once the strap answered: a call sent now will be understood. Never vibrates.
    func checkCallWorks() async -> Bool
    /// Plays `pulses` on the strap, on time whether or not it answers. The strap confirms each start; a whole
    /// run (`SmartWakePattern.runLength`) without a valid answer means this app's login is dead, so it logs in
    /// again and goes on with the next run. `onFirstAnswer` runs at the first valid answer. Returns when the
    /// pattern ends, `stopCall()` is called, the strap stops by itself, the link drops, or the strap can't be
    /// made to answer. Sends nothing in the quiet minute around the alarm's own time (`SmartAlarmLinkHold`).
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

extension SmartAlarmStrap {
    var charging: Bool { false }
    var clockOffset: Int? { nil }
    func readBattery() {}
}

/// What the night's heart-rate stream is doing on this connection.
enum StrapNightStream: Equatable, Sendable {
    /// Not asked for.
    case off
    /// Asked for, and waiting for something else on the strap to finish (or for its setup).
    case waiting
    /// Started; nothing has arrived yet.
    case starting
    case reading
    /// Frames arrive without a heart rate: the strap isn't on a wrist, or too loose.
    case noReading(since: Date)
    /// Nothing arrives.
    case silent(since: Date)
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
    /// Times another app (Zepp) logged in on it.
    var otherLogins = 0
}

/// How a call went, as far as the strap told.
struct StrapCallResult: Equatable, Sendable {
    /// Starts sent, and starts the strap confirmed.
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
        /// The strap ended it by itself. Whether a tap on it does that is unknown.
        case stoppedOnStrap
        /// The strap stopped answering, also after logging in again.
        case noAnswer
        /// The link dropped, or there was none.
        case linkLost
    }
}

/// The alarm stored on the strap itself, as its owner uses it. `SmartAlarmStrapSlot` is the real one.
@MainActor
protocol SmartAlarmSlot: AnyObject {
    var state: SmartAlarmStrapSlot.State { get }
    /// What the strap confirmed last. It goes off, whatever is wanted meanwhile.
    var held: SmartWakeStrapAlarm? { get }
    /// A change is on its way to a connected strap, so `tick(at:)` is needed.
    var isWorking: Bool { get }
    var onChange: (@MainActor () -> Void)? { get set }
    /// The alarm the strap should hold; nil: none of ours. Nothing is written before `quietUntil`, and a one-time
    /// alarm not at all from `expires` on.
    func want(_ alarm: SmartWakeStrapAlarm?, quietUntil: Date?, expires: Date?)
    /// Reads the strap's list again.
    func check()
    /// The person asked to store it once more.
    func writeAgain()
    func attach(to strap: any SmartAlarmStrap)
    func detach()
    func tick(at now: Date)
    func editorSaid(_ event: ZeppAlarmEditor.Event)
    func setupRead()
}

extension SmartAlarmStrapSlot: SmartAlarmSlot {}

/// What a connection tells the smart wake alarm. `HelioConnection` calls it; `SmartAlarmController` listens.
@MainActor
protocol SmartAlarmStrapListener: AnyObject {
    /// This connection finished its setup. Also called on a listener that registers while one is ready.
    func strapIsReady(_ strap: any SmartAlarmStrap)
    /// The link dropped, or the app let go of it.
    func strapIsGone()
    /// The strap reported that the person woke up. It carries no time and may come late, so it is only logged.
    func strapSaidAwake()
    /// Something arrived that nobody asked for, so the app is running right now: a chance to start the night.
    /// At most once a minute, and not while the night's stream runs.
    func strapSpoke()
}
