import Foundation
import Observation
import OpenCircuitKit
import UIKit
import ZeppKit

/// The smart wake alarm of the Helio Strap.
///
/// ══ TWO PROMISES, KEPT APART ══
///
/// 1. At the wake-up time something always goes off. The alarm is stored on the strap (`SmartAlarmStrapSlot`)
///    and on the iPhone (`SmartAlarmPhone`) when the person saves it. Both work with this app closed, and what
///    happens during the night can't take either away.
/// 2. A little earlier, if the heart rate shows the sleeper stirring, the strap vibrates (`SmartWakeNight`).
///    This part needs the app running all night, so it can fail, and then the first promise does its job.
///
/// `refresh(_:)` is the one way in. It reads the settings and the clock and puts everything in line with them:
/// safe to call at any time, from any wake, as often as wanted.
@MainActor
@Observable
final class SmartAlarmController {
    static let shared = SmartAlarmController(.live())

    /// What the alarm takes from the app and from iOS, so the tests can bring their own.
    struct Environment {
        var defaults: UserDefaults = .standard
        var clock: () -> Date = Date.init
        var calendar: () -> Calendar = { .current }
        /// The strap is the device in use, and one was connected before.
        var strapInUse: @MainActor () -> Bool
        /// The bedtime the person told the app, in minutes since midnight.
        var bedtime: () -> Int?
        /// The strap's own alarms: "main", and "rehearsal" for one of its own.
        var slot: @MainActor (String) -> any SmartAlarmSlot
        var sounder: any SmartAlarmSounder
        var awake: any SmartAlarmKeepingAwake
        var noticeCenter: any SmartAlarmNoticeCenter
        var nights: SmartAlarmNights
        /// Fetches what the night held back.
        var syncAfterNight: @MainActor () -> Void
        var reconnect: @MainActor () -> Void = {}
        /// What the app's other screens say about the strap's connection.
        var link: @MainActor () -> HelioStatus.Kind? = { nil }
        /// The iPhone's battery in percent; nil while it charges, and when iOS doesn't say.
        var phoneBattery: @MainActor () -> Int? = { nil }
        /// Tests move the time themselves.
        var ticksByItself = true
    }

    enum Key {
        static let settings = "smartAlarm.settings.v1"
        static let strapCovers = "smartAlarm.strapCovers.v1"
        static let timeZone = "smartAlarm.timeZone.v1"
        static let strapOffset = "smartAlarm.strapOffset.v1"
    }

    /// Below this the strap isn't followed: what is left must still vibrate at the wake-up time.
    nonisolated static let lowestBattery = 20
    /// Followed again once it was charged a little, not at the first percent.
    static let chargedEnough = 25
    /// The login is checked this long before the window, so the first vibration isn't the one that finds it dead.
    static let checkBeforeWindow: TimeInterval = 60
    /// The night ends this long after the iPhone's alarm. Until then the app stays awake (`waitsForStrap`).
    static let afterPhoneRang: TimeInterval = 75
    /// The held-back sync gets this long before the app may be suspended.
    static let timeForSync: TimeInterval = 120
    /// The strap needs a skipped weekday back once its time has passed. Worth staying awake for when it is this
    /// near; otherwise the next time the app runs does it, days before it matters.
    static let worthWaiting: TimeInterval = 2 * 3600
    /// A silence this long is worth saying.
    static let silenceToMention: TimeInterval = 60
    /// So is a stream that waits this long for its turn. A sync takes minutes; a workout nobody ended takes all night.
    static let waitToMention: TimeInterval = 600
    /// The night's stream asks for the strap's battery by itself. Without it, this often.
    private static let batteryInterval: TimeInterval = 300
    /// The detector looks back this far (`WakeMomentDetector.Parameters.spreadSpan`).
    private static let recallSpan: TimeInterval = 5400
    private static let refreshInterval: TimeInterval = 30

    // MARK: State

    private(set) var settings: SmartWakeSettings
    /// Tonight as the screens show it. The night itself changes every second; this only when there is news.
    private(set) var tonight: SmartAlarmTonight = .off
    /// The night in progress as far as it is known, once a minute and whenever something happened.
    private(set) var record: SmartWakeMorning?
    /// The last mornings, newest first.
    private(set) var mornings: [SmartWakeMorning]
    private(set) var strapBattery: Int?
    private(set) var phoneBattery: Int?
    private(set) var link: HelioStatus.Kind?
    private(set) var isStrapCharging = false
    private(set) var isStrapConnected = false
    /// The strap confirmed that it goes off at the next deadline, so the iPhone comes second.
    private(set) var strapCovers: Bool
    /// "Try it" is vibrating right now.
    private(set) var isTrying = false
    /// iOS doesn't show this app's notifications: no reminder in the evening, no "I'm up" button.
    private(set) var isMuted = false

    let slot: any SmartAlarmSlot
    let phone: SmartAlarmPhone
    let notices: SmartAlarmNotices
    let rehearsal: SmartAlarmRehearsal

    @ObservationIgnored let env: Environment
    @ObservationIgnored let hold: SmartAlarmLinkHold
    @ObservationIgnored private(set) var night: SmartWakeNight?
    @ObservationIgnored private weak var strap: (any SmartAlarmStrap)?
    /// The night wants heart rate. False once it called, or while the battery is too low.
    @ObservationIgnored private var isFollowing = false
    @ObservationIgnored private var hasCheckedLogin = false
    @ObservationIgnored private var hasCheckedSlot = false
    @ObservationIgnored private var lastReadingAt: Date?
    /// Since when this connection has been asked for heart rate.
    @ObservationIgnored private var askedAt = Date.distantPast
    @ObservationIgnored private var batteryAskedAt = Date.distantPast
    @ObservationIgnored private var savedMinute = 0
    @ObservationIgnored private var stayAwakeUntil = Date.distantPast
    @ObservationIgnored private var isInFront = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(_ env: Environment) {
        self.env = env
        hold = SmartAlarmLinkHold(env.defaults)
        settings = Self.savedSettings(env.defaults) ?? SmartWakeSettings()
        strapCovers = env.defaults.bool(forKey: Key.strapCovers)
        mornings = env.nights.mornings
        slot = env.slot("main")
        phone = SmartAlarmPhone(sounder: env.sounder, defaults: env.defaults, clock: env.clock, calendar: env.calendar)
        notices = SmartAlarmNotices(center: env.noticeCenter)
        rehearsal = SmartAlarmRehearsal(slot: env.slot("rehearsal"), phone: phone, defaults: env.defaults, clock: env.clock)
        slot.onChange = { [weak self] in self?.slotChanged() }
        // Tonight's reminder says where the alarm is saved.
        phone.onChange = { [weak self] in self.map { $0.planNotices(at: $0.env.clock()) } }
    }

    /// What was saved last, for code that only needs to know when the next morning is.
    nonisolated static func savedSettings(_ defaults: UserDefaults) -> SmartWakeSettings? {
        defaults.data(forKey: Key.settings).flatMap { try? JSONDecoder().decode(SmartWakeSettings.self, from: $0) }
    }

    // MARK: Ways in

    /// At launch, before Bluetooth is touched and only with the strap chosen: a night in progress must hold the
    /// link before a reconnect could start a sync.
    func appLaunched() {
        HelioConnection.smartAlarmListener = self
        observeClock()
        env.nights.removeOld(at: env.clock())
        refresh("launch")
    }

    func cameToFront() {
        isInFront = true
        // Someone who opens the app has noticed the vibration. The wake-up time stands.
        if night?.phase == .calling, night?.morning.calledAt != nil { strap?.stopCall() }
        rehearsal.tick(at: env.clock())
        phone.check()
        // The strap's list may have been changed in Zepp since, and it doesn't say so.
        slot.check()
        readBattery(at: env.clock())
        refresh("app opened")
        Task { await checkNotices() }
    }

    /// The person may have changed it in Settings.
    func checkNotices() async {
        let hasChanged = await notices.check()
        let muted = notices.permission.map { $0 != .allowed } ?? false
        if muted != isMuted { isMuted = muted }
        if hasChanged { planNotices(at: env.clock()) }
    }

    func askForNotices() async -> SmartAlarmPhonePermission {
        let answer = await notices.askPermission()
        await checkNotices()
        planNotices(at: env.clock())
        return answer
    }

    func leftFront() {
        isInFront = false
        refresh("app left the screen")
    }

    /// The person changed something. Unlike everything else, this may silence an alarm that is going off.
    func save(_ changed: SmartWakeSettings) {
        settings = changed.saved(over: settings, at: env.clock(), calendar: env.calendar())
        personChangedSomething("settings saved")
    }

    /// Nothing goes off on that one morning: the next one unless told otherwise.
    func skip(_ deadline: Date? = nil) {
        guard let target = deadline ?? current(at: env.clock())?.deadline else { return }
        settings = settings.skipped(target)
        notices.clear(target)
        personChangedSomething("skipped")
    }

    /// Takes a skip or an "I'm up" back, as long as its morning is still to come. Whoever does that is awake right
    /// now, so it counts as making the alarm anew: no early call in the next minutes.
    func unskip() {
        for taken in [settings.skipping, settings.phoneQuiet].compactMap({ $0 }) {
            guard var morning = mornings.first(where: { env.calendar().isDate($0.deadline, inSameDayAs: taken) }) else { continue }
            morning.confirmedAt = nil
            keep(morning)
        }
        settings.skipping = nil
        settings.phoneQuiet = nil
        settings.armedAt = env.clock()
        personChangedSomething("not skipped any more")
    }

    /// "I'm up": no early call any more, and the iPhone stays quiet this morning. The strap still vibrates at the
    /// wake-up time: one tap by someone half asleep must not silence everything. `skip` does that, a second tap
    /// that only the app offers.
    /// - Parameter deadline: the morning a notification's button belongs to. Pressed on another day it does nothing.
    func iAmAwake(deadline: Date? = nil) {
        let now = env.clock()
        guard let target = current(at: now)?.deadline, deadline == nil || deadline == target else { return }
        if night?.occurrence.deadline == target {
            let command = night?.personIsAwake(at: now)
            perform(command, at: now)
        } else {
            // A night that iOS ended with the app: what it saw stays on the record.
            let left = env.nights.tonight.flatMap { $0.deadline == target ? $0 : nil }
            var morning = left ?? mornings.first { $0.deadline == target }
                ?? SmartWakeMorning(deadline: target, windowMinutes: settings.windowMinutes, problem: .notRunning)
            if morning.confirmedAt == nil { morning.confirmedAt = now }
            keep(morning)
            if left != nil { letGo() }
        }
        settings.phoneQuiet = target
        notices.clear(target)
        personChangedSomething("up")
    }

    /// The same from a notification, where iOS suspends the app again as soon as this returns.
    func iAmAwakeFromNotice(deadline: Date) async {
        iAmAwake(deadline: deadline)
        await phone.settled()
    }

    /// The person said so, and hasn't taken it back.
    private func isUp(for deadline: Date) -> Bool {
        if let night, night.occurrence.deadline == deadline, night.morning.confirmedAt != nil { return true }
        return mornings.first { $0.deadline == deadline }?.confirmedAt != nil
    }

    /// The device in use is about to change to the ring. The strap goes on by itself, so its alarm must go now
    /// or as soon as it is back; the iPhone's goes at once.
    func strapIsPutAside() {
        guard settings.isOn else { return }
        settings.isOn = false
        personChangedSomething("another device chosen")
    }

    /// Everything in line with the settings and the clock.
    /// - Parameter reason: machine text, for the night's record.
    func refresh(_ reason: String) {
        let now = env.clock()
        lastRefresh = now
        guard env.strapInUse() else { return stopEverything(at: now) }
        // With the settings as they were: a skipped morning isn't one that nobody followed.
        settlePast(at: now)
        let tidied = settings.tidied(at: now)
        if tidied != settings {
            settings = tidied
            store()
        }
        planAlarms(at: now, byPerson: false)
        runNight(at: now, reason: reason)
        planNotices(at: now)
        keepRunning(at: now)
    }

    /// Once a second while there is something to follow.
    func tick() {
        let now = env.clock()
        slot.tick(at: now)
        rehearsal.tick(at: now)
        if night != nil { followNight(at: now) }
        if isInFront || !isFollowing, now.timeIntervalSince(batteryAskedAt) >= Self.batteryInterval { readBattery(at: now) }
        if now.timeIntervalSince(lastRefresh) >= Self.refreshInterval { refresh("clock") }
        showStrap()
        keepRunning(at: now)
    }

    // MARK: The two alarms

    /// The deadline that is under way or comes next. It is under way until the iPhone has gone off for it.
    func current(at now: Date) -> SmartWakeOccurrence? {
        settings.nextOccurrence(after: now.addingTimeInterval(-restsAfterDeadline), calendar: env.calendar())
    }

    private var restsAfterDeadline: TimeInterval {
        TimeInterval((settings.phoneRings ? settings.phoneDelayMinutes : 0) * 60) + Self.afterPhoneRang
    }

    /// The strap is known to go off then, and by the right clock: one that was set before the clocks change, or in
    /// another time zone, goes off an hour or more away from the wake-up time.
    private func isOnStrap(_ deadline: Date) -> Bool {
        hasOnStrap(deadline) && clockFits(deadline)
    }

    private func hasOnStrap(_ deadline: Date) -> Bool {
        slot.held?.covers(deadline, of: settings, calendar: env.calendar()) ?? false
    }

    private func clockFits(_ deadline: Date) -> Bool {
        guard let offset = env.defaults.object(forKey: Key.strapOffset) as? Int else { return true }
        return offset == env.calendar().timeZone.secondsFromGMT(for: deadline)
    }

    /// The strap has the alarm for `current`, but its clock will be wrong by then.
    var strapClockIsOff: Bool {
        current(at: env.clock()).map { hasOnStrap($0.deadline) && !clockFits($0.deadline) } ?? false
    }

    private func planAlarms(at now: Date, byPerson: Bool) {
        let calendar = env.calendar()
        if let offset = strap?.clockOffset, offset != env.defaults.object(forKey: Key.strapOffset) as? Int {
            env.defaults.set(offset, forKey: Key.strapOffset)
        }
        slot.want(SmartWakeStrapPlan.wanted(for: settings, at: now, calendar: calendar),
                  quietUntil: SmartWakeStrapPlan.quietUntil(for: settings, at: now, calendar: calendar),
                  expires: settings.weekdays.isEmpty ? settings.onceDeadline : nil)
        // From a minute before the deadline until the iPhone went off, only the person may change its alarms.
        guard byPerson || !SmartWakePhonePlan.isUnderWay(for: settings, at: now, calendar: calendar) else { return }
        let coming = settings.occurrences(after: now, count: 7, calendar: calendar).map(\.deadline)
        if let next = coming.first {
            let covers = isOnStrap(next)
            if covers != strapCovers {
                strapCovers = covers
                env.defaults.set(covers, forKey: Key.strapCovers)
            }
        }
        // Of each weekday the first one decides.
        let days = Dictionary(coming.map { (calendar.component(.weekday, from: $0), isOnStrap($0)) }, uniquingKeysWith: { first, _ in first })
        phone.want(SmartWakePhonePlan.wanted(for: settings, strapHasNext: strapCovers, strapDays: Set(days.filter { $0.value }.keys),
                                             at: now, calendar: calendar),
                   for: .alarm, silencing: byPerson)
    }

    /// The iPhone may sound, as far as iOS has said.
    private var isOnPhone: Bool { settings.phoneRings && phone.isWilling }
    /// Something goes off at the wake-up time, on the strap or on the iPhone.
    var isSetSomewhere: Bool { strapCovers || isOnPhone }

    private func slotChanged() {
        let now = env.clock()
        env.nights.add(event: "strap alarm: \(slot.state)", at: now)
        planAlarms(at: now, byPerson: false)
        planNotices(at: now)
        keepRunning(at: now)
    }

    private func planNotices(at now: Date) {
        let calendar = env.calendar()
        var wanted: [(notice: SmartAlarmNotice, at: Date)] = []
        for reminder in SmartWakeReminderPlan.reminders(for: settings, bedtime: env.bedtime(), isOnStrap: { isOnStrap($0) }, at: now,
                                                        calendar: calendar)
        where reminder.deadline != night?.occurrence.deadline {
            wanted.append((.evening(deadline: reminder.deadline, isOnStrap: isOnStrap(reminder.deadline), isOnPhone: isOnPhone),
                           reminder.at))
        }
        // Between the strap's alarm and the iPhone's there is time to say "I'm up".
        if isOnPhone, settings.phoneDelayMinutes > 0 {
            let coming = settings.occurrences(after: now, count: 7, calendar: calendar).map(\.deadline)
            for deadline in coming where !settings.isPhoneQuiet(deadline, calendar: calendar)
                && (deadline == coming.first ? strapCovers : isOnStrap(deadline)) {
                let phoneAt = deadline.addingTimeInterval(TimeInterval(settings.phoneDelayMinutes * 60))
                wanted.append((.deadline(deadline: deadline, phoneAt: phoneAt), deadline))
            }
        }
        notices.plan(wanted)
    }

    private func personChangedSomething(_ what: String) {
        let now = env.clock()
        store()
        env.nights.add(event: what, at: now)
        planAlarms(at: now, byPerson: true)
        refresh(what)
    }

    private func store() {
        env.defaults.set(try? JSONEncoder().encode(settings), forKey: Key.settings)
        env.defaults.set(env.calendar().timeZone.identifier, forKey: Key.timeZone)
    }

    // MARK: The night

    /// What the past left open: a night whose app was ended, and the mornings the app never ran for.
    private func settlePast(at now: Date) {
        guard night == nil else { return }
        let next = current(at: now)
        if let left = env.nights.tonight, left.deadline != next?.deadline || next?.windowMinutes == 0 {
            letGo()
            // Skipped or moved before anything happened, it leaves no record.
            if now >= left.deadline || left.calledAt != nil || left.confirmedAt != nil { keep(left) }
        }
        if let expected = env.nights.expected, now >= expected.deadline.addingTimeInterval(restsAfterDeadline) {
            let later = settings.occurrences(after: expected.deadline, count: SmartAlarmNights.morningsKept, calendar: env.calendar())
            for missed in [expected] + later where now >= missed.deadline.addingTimeInterval(restsAfterDeadline)
                && !mornings.contains(where: { $0.deadline == missed.deadline }) {
                keep(SmartWakeMorning(deadline: missed.deadline, windowMinutes: missed.windowMinutes, problem: .notRunning))
            }
        }
        env.nights.expected = next.flatMap { $0.windowMinutes > 0 ? $0 : nil }
    }

    /// Nobody goes on with the night that iOS ended with the app.
    private func letGo() {
        env.nights.tonight = nil
        hold.release()
    }

    private func runNight(at now: Date, reason: String) {
        let next = current(at: now)
        if let running = night?.occurrence, running != next || isUp(for: running.deadline) { closeNight(at: now, reason: reason) }
        if night == nil, let next, next.windowMinutes > 0, next.isNight(at: now), !isUp(for: next.deadline),
           let strap, strap.ready {
            startNight(next, on: strap, at: now, reason: reason)
        }
        showTonight(at: now)
    }

    private func startNight(_ occurrence: SmartWakeOccurrence, on strap: any SmartAlarmStrap, at now: Date, reason: String) {
        env.nights.open(occurrence.deadline)
        // Also a night the person ended and took back: the strap doesn't vibrate early twice.
        let earlier = env.nights.tonight ?? mornings.first { $0.deadline == occurrence.deadline }
        var starting = SmartWakeNight(occurrence: occurrence, armedAt: settings.armedAt, resuming: earlier)
        starting.recall(env.nights.readings(of: occurrence.deadline, since: now.addingTimeInterval(-Self.recallSpan)))
        let isReady = starting.isReady
        night = starting
        noteRecord()
        hold.take(.init(until: occurrence.deadline.addingTimeInterval(restsAfterDeadline), windowStart: occurrence.windowStart,
                        deadline: occurrence.deadline))
        env.awake.start()
        slot.check()
        readBattery(at: now)
        hasCheckedLogin = false
        hasCheckedSlot = false
        lastReadingAt = nil
        savedMinute = 0
        isFollowing = starting.phase != .over
        env.nights.add(event: "night started (\(reason)), window \(occurrence.windowMinutes) min, earlier readings: \(isReady)",
                       at: now)
        follow(strap)
    }

    /// Asks this connection for the night's heart rate.
    private func follow(_ strap: any SmartAlarmStrap) {
        guard night != nil, isFollowing else { return }
        askedAt = env.clock()
        strap.nightHeartRateObserver = { [weak self] bpm, at in self?.heartRate(bpm, at: at) }
        strap.startNightHeartRate()
    }

    private func stopFollowing() {
        guard isFollowing else { return }
        isFollowing = false
        strap?.stopNightHeartRate()
        strap?.nightHeartRateObserver = nil
    }

    private func heartRate(_ bpm: Int, at time: Date) {
        guard night != nil else { return }
        if lastReadingAt == nil { env.nights.add(event: "first reading", at: time) }
        lastReadingAt = time
        env.nights.add(bpm: bpm, at: time)
        // Changed in place: the night carries an hour and a half of readings.
        let command = night?.heartRate(bpm, at: time)
        perform(command, at: time)
        showTonight(at: time)
    }

    private func followNight(at now: Date) {
        let command = night?.tick(at: now)
        perform(command, at: now)
        guard let occurrence = night?.occurrence else { return }
        noteBattery(at: now)
        if isFollowing, let strap {
            strap.startNightHeartRate()
            checkBeforeWindow(strap, occurrence: occurrence, at: now)
        }
        noteProblem(at: now)
        // Once a minute is enough: a night is rebuilt from it only after iOS ended the app.
        let minute = Int(now.timeIntervalSinceReferenceDate / 60)
        if minute != savedMinute {
            savedMinute = minute
            noteRecord()
        }
        showTonight(at: now)
    }

    /// Right before the window: does the strap still understand this app, and does it still hold its alarm?
    private func checkBeforeWindow(_ strap: any SmartAlarmStrap, occurrence: SmartWakeOccurrence, at now: Date) {
        guard now >= occurrence.windowStart.addingTimeInterval(-Self.checkBeforeWindow), now < occurrence.lastCall else { return }
        if !hasCheckedSlot {
            hasCheckedSlot = true
            slot.check()
        }
        if !hasCheckedLogin, strap.isLinkConnected {
            hasCheckedLogin = true
            Task { [weak self] in
                let works = await strap.checkCallWorks()
                guard let self else { return }
                self.env.nights.add(event: "the strap understands this app: \(works)", at: self.env.clock())
            }
        }
    }

    private func noteBattery(at now: Date) {
        guard let percent = strap?.batteryPercent else { return }
        if percent != night?.morning.batteryAtEnd { env.nights.add(event: "strap battery \(percent)", at: now) }
        showStrap()
        night?.batteryRead(percent)
        guard night?.phase == .listening else { return }
        if percent < Self.lowestBattery {
            night?.lost(.lowBattery, since: now)
            if isFollowing { env.nights.add(event: "battery too low to follow", at: now) }
            stopFollowing()
        } else if percent >= Self.chargedEnough, !isFollowing, let strap {
            isFollowing = true
            env.nights.add(event: "charged enough to follow", at: now)
            follow(strap)
        }
    }

    private func noteProblem(at now: Date) {
        guard isFollowing, night?.phase == .listening else { return }
        guard let strap, strap.isLinkConnected else {
            night?.lost(.strapAway, since: lastReadingAt)
            return
        }
        if let silence = Self.silence(strap.nightStream), now.timeIntervalSince(silence.since) >= Self.silenceToMention {
            night?.lost(.noHeartRate, since: silence.since)
        } else if let since = waitingSince(at: now) {
            night?.lost(.noHeartRate, since: since)
        }
    }

    /// Since when nothing has been heard although the stream has nothing to say about it: a workout or a sync has it,
    /// or this strap can't stream at all. nil while that is short.
    private func waitingSince(at now: Date) -> Date? {
        let since = max(lastReadingAt ?? .distantPast, askedAt)
        return now.timeIntervalSince(since) >= Self.waitToMention ? since : nil
    }

    private func readBattery(at now: Date) {
        guard let strap else { return }
        batteryAskedAt = now
        strap.readBattery()
    }

    /// Since when no heart rate arrives, and whether the strap sends anything at all.
    private static func silence(_ stream: StrapNightStream) -> (since: Date, isAnswering: Bool)? {
        switch stream {
        case .noReading(let since): return (since, true)
        case .silent(let since): return (since, false)
        case .off, .waiting, .starting, .reading: return nil
        }
    }

    // MARK: Commands of the night

    private func perform(_ command: SmartWakeNight.Command?, at now: Date) {
        guard let command else { return }
        switch command {
        case .call: call(at: now)
        case .stopCall: strap?.stopCall()
        case .end: endListening(at: now)
        }
    }

    private func call(at now: Date) {
        env.nights.add(event: "the heart rate jumped: calling", at: now)
        guard let strap else { return callEnded(StrapCallResult(end: .linkLost)) }
        let pulses = settings.pattern.call
        Task { [weak self] in
            let result = await strap.playCall(pulses) { [weak self] at in self?.callAnswered(at: at) }
            self?.callEnded(result)
        }
    }

    private func callAnswered(at time: Date) {
        night?.callAnswered(at: time)
        noteRecord()
        env.nights.add(event: "the strap answered", at: time)
        if let deadline = night?.occurrence.deadline {
            notices.post(.called(at: time, deadline: deadline, isStillSet: isSetSomewhere))
        }
        showTonight(at: time)
    }

    private func callEnded(_ result: StrapCallResult) {
        let now = env.clock()
        env.nights.add(event: "call ended: \(result.end), \(result.answered) of \(result.sent) answered, \(result.logins) logins",
                       at: now)
        let command = night?.callEnded(at: now)
        perform(command, at: now)
        noteRecord()
        showTonight(at: now)
    }

    /// Nothing more to listen for. The night itself goes on, with the app awake, until the iPhone has gone off.
    private func endListening(at now: Date) {
        stopFollowing()
        guard let morning = night?.morning else { return }
        noteRecord()
        env.nights.add(event: "listening ended, \(Int(morning.heardSeconds)) s of the window heard", at: now)
        keep(morning)
    }

    /// What this connection brought. The next one counts from zero.
    private func noteStream(at now: Date) {
        guard night != nil, let report = strap?.nightStreamReport else { return }
        env.nights.add(event: Self.streamLogLine(report), at: now)
    }

    private static func streamLogLine(_ report: StrapNightStreamReport) -> String {
        let silence = Int(report.longestSilence)
        return "stream: \(report.readings) readings, \(report.restarts) restarts, longest silence \(silence) s, "
            + "\(report.logins) logins, \(report.otherLogins) by another app"
    }

    /// The morning is over, answered, or no longer wanted.
    private func closeNight(at now: Date, reason: String) {
        guard let deadline = night?.occurrence.deadline, let morning = night?.morning else { return }
        if night?.phase == .calling { strap?.stopCall() }
        // A night the person changed before anything happened leaves no record.
        let isOver = now >= deadline || morning.calledAt != nil || morning.confirmedAt != nil
        if isOver { keep(morning) }
        noteStream(at: now)
        env.nights.add(event: "night closed (\(reason)), silence restarted \(env.awake.restarts) times", at: now)
        stopFollowing()
        night = nil
        hold.release()
        env.nights.tonight = nil
        record = nil
        env.nights.close()
        notices.clear(deadline)
        guard isOver else { return }
        stayAwakeUntil = now.addingTimeInterval(Self.timeForSync)
        if let change = SmartWakeStrapPlan.nextChange(for: settings, at: now, calendar: env.calendar()),
           change.timeIntervalSince(now) < Self.worthWaiting {
            stayAwakeUntil = max(stayAwakeUntil, change.addingTimeInterval(Self.timeForSync))
        }
        env.syncAfterNight()
    }

    /// What is known of the running night, for the screens and for an app that iOS ends.
    private func noteRecord() {
        guard let morning = night?.morning else { return }
        env.nights.tonight = morning
        if record != morning { record = morning }
    }

    private func keep(_ morning: SmartWakeMorning) {
        env.nights.keep(morning)
        mornings = env.nights.mornings
    }

    // MARK: Staying awake

    /// From the evening on, an app that runs goes on running, also without the strap: the night begins, or the alarm is
    /// stored, the moment the strap is there. The iPhone's alarm needs it too. iOS's alarms were reported many minutes
    /// late on iPhones that had been idle for hours (Apple Developer Forums, thread 846063).
    private func waitsForStrap(at now: Date) -> Bool {
        guard night == nil, let next = current(at: now), now >= next.nightStart, env.strapInUse() else { return false }
        // Never early, and safe on the strap: that alarm needs no app.
        guard next.windowMinutes > 0 || !strapCovers else { return false }
        return !isUp(for: next.deadline)
    }

    private func keepRunning(at now: Date) {
        let staysAwake = night != nil || waitsForStrap(at: now) || rehearsal.isRunning || now < stayAwakeUntil
        if staysAwake { env.awake.start() } else { env.awake.stop() }

        let needsTicks = staysAwake || slot.isWorking || (isInFront && settings.isOn)
        if !needsTicks {
            loop?.cancel()
            loop = nil
        } else if loop == nil, env.ticksByItself {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { return }
                    self.tick()
                }
            }
        }
    }

    private func stopEverything(at now: Date) {
        if night != nil { closeNight(at: now, reason: "device-changed") }
        if hold.times != nil { hold.release() }
        stayAwakeUntil = .distantPast
        env.awake.stop()
        loop?.cancel()
        loop = nil
        if tonight != .off { tonight = .off }
    }

    /// The app is being closed. iOS gives a moment for this, not a promise.
    /// - Returns: something for the strap was just sent and needs that moment.
    @discardableResult func appWillTerminate() -> Bool {
        guard let deadline = night?.occurrence.deadline, night?.phase != .over else { return false }
        env.nights.add(event: "the app is being closed", at: env.clock())
        // Closed to make it stop, perhaps: left alone, the strap would go on by itself.
        let isCalling = night?.phase == .calling
        if isCalling { strap?.stopCall() }
        // It did vibrate early, and the notice about that is there already.
        guard night?.morning.calledAt == nil else { return isCalling }
        notices.postBeforeExit(.closed(deadline: deadline, isStillSet: isSetSomewhere))
        return isCalling
    }

    // MARK: Clock changes

    private func observeClock() {
        guard observers.isEmpty else { return }
        for name in [Notification.Name.NSSystemTimeZoneDidChange, UIApplication.significantTimeChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clockChanged() }
            })
        }
        clockChanged()
    }

    /// In another time zone, seven o'clock is another moment. A weekly alarm moves by itself, on the iPhone and,
    /// once its clock is set again, on the strap; the one deadline of a one-time alarm has to be worked out anew.
    func clockChanged() {
        guard let known = env.defaults.string(forKey: Key.timeZone), known != env.calendar().timeZone.identifier else { return }
        let now = env.clock()
        // One that went off while the app wasn't running is over, not due again.
        if settings.isOn, settings.weekdays.isEmpty, settings.skipping == nil, let once = settings.onceDeadline, once > now {
            settings = settings.armed(at: now, calendar: env.calendar())
        }
        store()
        refresh("another time zone")
    }

    // MARK: Trying it out

    /// The first seconds of the call, on the wrist. False when the strap didn't answer.
    func tryOnStrap(_ pattern: SmartWakePattern? = nil) async -> Bool {
        guard let strap, strap.ready, !isTrying, night?.phase != .calling else { return false }
        isTrying = true
        defer { isTrying = false }
        return await strap.playCall((pattern ?? settings.pattern).sample) { _ in }.answered > 0
    }

    nonisolated static let phoneTestDelay: TimeInterval = 10

    /// The iPhone's alarm in ten seconds: time to lock it and to switch it to silent. Returns when it sounds.
    func tryOnPhone() -> Date {
        let at = env.clock().addingTimeInterval(Self.phoneTestDelay)
        phone.want([.once(at)], for: .test, silencing: true)
        return at
    }

    /// The link is opened anew. Only for a strap that isn't followed right now: a night in progress has its own way back.
    func reconnect() {
        guard strap?.isLinkConnected != true else { return }
        env.nights.add(event: "reconnect asked for", at: env.clock())
        env.reconnect()
    }

    /// As the alarm itself: an iPhone that would stay silent in the morning has no part in it.
    func startRehearsal() {
        rehearsal.start(withPhone: settings.phoneRings && phone.permission == .allowed, calendar: env.calendar())
        refresh("rehearsal")
    }

    func cancelRehearsal() {
        rehearsal.cancel()
        refresh("rehearsal cancelled")
    }

    // MARK: What the screens show

    private func showStrap() {
        if let percent = strap?.batteryPercent, percent != strapBattery { strapBattery = percent }
        // The strap says it only when asked. On the wrist and being read, it isn't on its charger any more.
        let charging = strap?.charging == true && strap?.nightStream != .reading, connected = strap?.isLinkConnected ?? false
        if charging != isStrapCharging { isStrapCharging = charging }
        if connected != isStrapConnected { isStrapConnected = connected }
        let phone = env.phoneBattery(), link = env.link()
        if phone != phoneBattery { phoneBattery = phone }
        if link != self.link { self.link = link }
    }

    private func showTonight(at now: Date) {
        showStrap()
        let shown = tonightNow(at: now)
        if shown != tonight { tonight = shown }
    }

    private func tonightNow(at now: Date) -> SmartAlarmTonight {
        guard let next = current(at: now), next.windowMinutes > 0 else { return .off }
        guard let phase = night?.phase else {
            if isUp(for: next.deadline) || now >= next.deadline { return .over }
            return next.isNight(at: now) ? .strapAway(since: nil) : .later(from: next.nightStart)
        }
        switch phase {
        case .calling:
            return .calling
        case .over:
            if let calledAt = night?.morning.calledAt { return .called(at: calledAt) }
            return .over
        case .listening:
            guard isFollowing else { return .lowBattery }
            guard let strap, strap.isLinkConnected else { return .strapAway(since: lastReadingAt) }
            if let silence = Self.silence(strap.nightStream), now.timeIntervalSince(silence.since) >= Self.silenceToMention {
                return silence.isAnswering ? .notWorn(since: silence.since) : .noHeartRate(since: silence.since)
            }
            if let since = waitingSince(at: now) { return .noHeartRate(since: since) }
            return lastReadingAt == nil ? .starting : .following
        }
    }
}

/// Where the part of the alarm that needs the app stands tonight.
enum SmartAlarmTonight: Equatable, Sendable {
    /// The alarm is off, or never early.
    case off
    /// It can begin from this time on.
    case later(from: Date)
    /// The heart rate was asked for; nothing has arrived yet.
    case starting
    /// Heart rate is arriving.
    case following
    /// The strap answers, but without a heart rate: not on the wrist, or too loose.
    case notWorn(since: Date)
    case noHeartRate(since: Date)
    /// Out of reach. nil: since before this evening began.
    case strapAway(since: Date?)
    case lowBattery
    case calling
    case called(at: Date)
    /// The wake-up time has come, or the person is up.
    case over
}

// MARK: - The strap speaks

extension SmartAlarmController: SmartAlarmStrapListener {
    func strapIsReady(_ strap: any SmartAlarmStrap) {
        self.strap = strap
        strap.smartAlarmEditorObserver = { [weak self] event in
            self?.slot.editorSaid(event)
            self?.rehearsal.slot.editorSaid(event)
        }
        strap.onSmartAlarmSetupRead = { [weak self] in
            self?.slot.setupRead()
            self?.rehearsal.slot.setupRead()
        }
        slot.attach(to: strap)
        rehearsal.slot.attach(to: strap)
        if night != nil { env.nights.add(event: "strap ready", at: env.clock()) }
        follow(strap)
        refresh("strap ready")
    }

    func strapIsGone() {
        slot.detach()
        rehearsal.slot.detach()
        noteStream(at: env.clock())
        strap = nil
        if night != nil {
            night?.lost(.strapAway, since: lastReadingAt)
            env.nights.add(event: "strap gone", at: env.clock())
        }
        refresh("strap gone")
    }

    func strapSaidAwake() {
        guard night != nil else { return }
        env.nights.add(event: "the strap says awake", at: env.clock())
    }

    func strapSpoke() {
        refresh("the strap said something")
    }
}
