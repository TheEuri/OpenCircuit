import Foundation
import OpenCircuitKit
import ZeppKit

// The strap's side of the smart wake alarm: the night's heart-rate stream, vibrating, and logging in again.
// The decisions are in two pure machines, `StrapNightHeartRate` and `StrapCallPlayer`; this file moves bytes and
// time between them and the session. `HelioSession` calls in here from short hooks marked "smart wake alarm".
//
// The official Zepp app stays open on the same iPhone and shares the strap's link. Whoever logs in last is the
// one the strap understands (ZEPP_PROTOCOL.md §4), and the other app isn't told. Heart rate, battery, clock and
// alarms are plaintext on this strap (§3.5) and go on regardless. The motor (`0x001A`) is encrypted, so:
//   • an answer from it counts only with a valid checksum: anything else was meant for the other app;
//   • Zepp's logins are seen as they happen (`StrapLoginWatch`) and only remembered, never answered: two apps
//     taking the strap back from each other would go on for ever;
//   • this app logs in again when the motor is needed, on the live link, with nothing else interrupted.

/// The `04 00` owed after a night whose stream this app never got to stop: the process ended or the link dropped
/// with it on. As `StrapWorkoutOrphanStop`, for the night.
struct StrapNightStop {
    nonisolated static let key = "smartAlarm.nightStopOwed.v1"
    let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var owed: Bool {
        get { defaults.bool(forKey: Self.key) }
        nonmutating set { if newValue { defaults.set(true, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) } }
    }
}

/// What the smart wake alarm keeps on a session, in one place.
struct StrapSmartWakeState {
    var night = StrapNightHeartRate()

    // The login
    var watch = StrapLoginWatch()
    /// The strap understands another app's login by now, or never understood this one.
    var loginIsDead = false
    /// Something only this connection's key could decrypt has arrived.
    var keyIsProved = false
    var openLogin: OpenLogin?
    var nextLoginAt = Date.distantPast
    /// Tries of this connection's first login that failed, and how many of them the strap refused.
    var failedLogins = 0
    var refusedLogins = 0
    var retryLoginAt: Date?
    var retryNeedsNotify = false

    // Vibrating
    var player: StrapCallPlayer?
    var call: Call?
    var callCount = 0
    var check: Check?
    /// Tries to get a stop through that the last call couldn't prove.
    var stopTries = 0
    var nextStopTryAt = Date.distantPast
    /// Setup met the quiet minute: its questions to `0x001A` wait.
    var motorSetupWaits = false
    /// Setup sent a stop owed since an earlier connection.
    var setupSentStop = false

    // The clock and the alarm list
    var clockSent: (zone: String, offset: Int)?
    var clockReplyDue = false
    var setupReadDue = false

    var timer: Task<Void, Never>?
    var timerAt: Date?

    /// A login of ours on the live link, from the wish for it to the answer that proves it.
    struct OpenLogin {
        enum Stage { case waiting, handshake, proving }
        var stage = Stage.waiting
        /// When this stage gives up (or, waiting, goes on).
        var deadline: Date
        /// The handshake runs on a copy of the session's link, which goes on working meanwhile and is replaced
        /// only once the strap says yes.
        var link: ZeppLink?
        var waiters: [@MainActor (Bool) -> Void]
    }

    struct Call {
        let id: Int
        var onFirstAnswer: (@MainActor (Date) -> Void)?
        var done: (@MainActor (StrapCallResult) -> Void)?
    }

    struct Check {
        var deadline: Date?
        var loginsLeft = StrapCallPlayer.loginsPerCall
        var waiters: [@MainActor (Bool) -> Void]
    }
}

/// What this side of a session reads from outside, so tests can replace it.
struct StrapSmartWakeEnvironment {
    var hold = SmartAlarmLinkHold()
    var nightStop = StrapNightStop()
    var timeZone: () -> TimeZone = { .autoupdatingCurrent }
    /// Before logging in again after a refusal, at random: two apps that spoiled each other's login must not
    /// both come back at the same moment.
    var loginPause: () -> TimeInterval = { .random(in: 1...3) }
}

// MARK: - The night's heart rate (§7.1)

extension HelioSession: SmartAlarmStrap {

    var nightStreamReport: StrapNightStreamReport { smartWake.night.report }

    /// The night has the stream, wants it, or is about to: nothing that starts by itself may take it.
    var nightHoldsStream: Bool {
        nightStream != .off || liveHeartRateOwner == .smartWake || smartWakeEnvironment.hold.holds(at: clock())
    }

    @discardableResult
    func startNightHeartRate() -> Bool {
        if liveHeartRateOwner == .smartWake, smartWake.night.isWanted { return true }
        guard isLinkConnected else { return false }
        smartWake.night.want()
        sendClockIfZoneChanged()
        endSyncInTheWay()
        resumeNight()
        return liveHeartRateOwner == .smartWake
    }

    func stopNightHeartRate() {
        smartWake.night.withdraw()
        if liveHeartRateOwner == .smartWake {
            if measureShowsNight {
                // A Measure is still on the screen: the stream is its own again, to its usual end.
                measureShowsNight = false
                liveHeartRateOwner = .measure
                liveHRKeepAliveAt = clock()
                perform(smartWake.night.paused())
            } else {
                endNightStream()
            }
        }
        sendOwedNightStop()
        showNight()
    }

    /// Starts the night's stream when it is wanted and nothing else has the strap. Called wherever something
    /// that had it is done.
    func resumeNight() {
        defer { showNight() }
        guard smartWake.night.isWanted, isLinkConnected, phase == .ready, canStreamHeartRate,
              liveHeartRateOwner != .workout, liveHeartRateOwner != .smartWake else { return }
        // Before the start, so a process that ends right after it still owes the stop.
        smartWakeEnvironment.nightStop.owed = true
        if liveHeartRateRunning {
            // A Measure is taken over, not started again, and shows the night's readings to its usual end.
            measureShowsNight = true
            liveHRKeepAliveAt = nil
        } else {
            sendHeartRateStart()
            liveHeartRateRunning = true
        }
        liveHeartRateOwner = .smartWake
        smartWake.night.started(now: clock())
    }

    /// `2A37` while the night owns the stream.
    func receivedNightFrame(_ measurement: ZeppHeartRateMeasurement, now: Date) {
        let bpm = measurement.beatsPerMinute
        let isReading = LiveHR.validBPM.contains(bpm)
        perform(smartWake.night.frame(hasReading: isReading, now: now))
        showNight()
        if measureShowsNight {
            if isReading {
                liveMeasureReport.validFrames += 1
                liveHR = bpm
                liveHRAt = now
            } else {
                liveMeasureReport.droppedFrames += 1
            }
        }
        guard isReading else { return }
        rrIntervalsReceived += measurement.rrIntervals.count
        nightHeartRateObserver?(bpm, now)
    }

    func tickNight(now: Date) {
        if measureShowsNight, let started = liveMeasureStartedAt {
            let isOver = liveHREndsAt.map { now >= $0 } ?? false
            if liveHR == nil, isOver || now.timeIntervalSince(started) >= Self.measureNoReadingTimeout {
                endMeasureWithoutReading(now: now, started: started)
            } else if isOver {
                stopLiveHeartRate()
            }
        }
        perform(smartWake.night.tick(now: now))
        showNight()
    }

    /// A sync gives way to the night at once off the screen, where only the stream keeps iOS from suspending the
    /// app, and in the window, where seconds count. What it hasn't fetched yet stays on the strap.
    func endSyncInTheWay() {
        guard smartWake.night.isWanted, phase == .syncing,
              appInBackground || smartWakeEnvironment.hold.isInWindow(at: clock()) else { return }
        helioLog.notice("helio: sync ended early for the smart wake alarm")
        stopSyncForTeardown()
    }

    /// Plaintext, so it needs no live login. Not during a sync, which asks at its own end.
    func readBattery() {
        guard isLinkConnected, phase == .ready, services?.contains(ZeppEndpoint.battery) == true else { return }
        send(ZeppEndpoint.battery, ZeppBatteryStatus.request)
    }

    // MARK: Sharing the stream

    /// A Measure while the night's stream runs shows its readings for the usual time. The stream isn't touched.
    func showNightAsMeasure(duration: TimeInterval) {
        guard !measureShowsNight else { return }
        liveMeasureStarts += 1
        liveHR = nil
        liveHRAt = nil
        measureEndedWithoutReading = false
        measureNoReadingCause = nil
        liveMeasureReport = StrapLiveMeasureReport()
        let now = clock()
        liveMeasureStartedAt = now
        liveHREndsAt = now.addingTimeInterval(duration)
        measureShowsNight = true
    }

    func endMeasureOverNight() {
        measureShowsNight = false
        liveMeasureStartedAt = nil
        liveHREndsAt = nil
    }

    /// A workout takes the stream as it runs. The wish stands, and the night has it back when the workout ends.
    func nightGivesStreamToWorkout() {
        endMeasureOverNight()
        liveMeasureReport = StrapLiveMeasureReport()
        liveHRKeepAliveAt = clock()
        perform(smartWake.night.paused())
        showNight()
    }

    /// The workout is done with the stream. true: the night goes on with it, and nothing is sent.
    func nightTakesStreamBack() -> Bool {
        guard smartWake.night.isWanted, isLinkConnected, phase == .ready else { return false }
        smartWakeEnvironment.nightStop.owed = true
        workoutStreamBeganAt = nil
        liveHRKeepAliveAt = nil
        liveHREndsAt = nil
        liveHRStartedAt = nil
        liveHeartRateOwner = .smartWake
        smartWake.night.started(now: clock())
        showNight()
        return true
    }

    // MARK: Syncs

    /// A stream that the activation sync mustn't cut: a workout's or a Measure's, but not the night's alone.
    var streamKeepsSyncOut: Bool {
        liveHeartRateRunning && (liveHeartRateOwner != .smartWake || measureShowsNight)
    }

    /// While the alarm holds the strap, a sync runs only in front and only outside the window: it takes the
    /// night's stream away for as long as it lasts, and that stream is what keeps the app awake.
    func smartAlarmAllowsSync(manual: Bool) -> Bool {
        let hold = smartWakeEnvironment.hold
        let now = clock()
        guard hold.holds(at: now), appInBackground || hold.isInWindow(at: now) else { return true }
        if manual { syncStatus = String(localized: "Syncs after the alarm") }
        helioLog.notice("helio: sync deferred, the smart wake alarm holds the link")
        return false
    }

    /// A sync starts now. The stream comes back the moment it ends, whichever way (`finishFetch`).
    func nightMakesRoomForSync() {
        guard liveHeartRateOwner == .smartWake else { return }
        endNightStream()
        showNight()
    }

    // MARK: Bytes

    /// `04 00`, for a sync or for good. Not for a Measure over it, which ends with it.
    private func endNightStream() {
        endMeasureOverNight()
        liveHeartRateRunning = false
        liveHeartRateOwner = nil
        liveHRStoppedAt = clock()
        send(ZeppEndpoint.heartRate, ZeppHeartRateControl.stop)
        smartWakeEnvironment.nightStop.owed = false
        transport?.setNotify(.heartRateMeasurement, enabled: false)
        perform(smartWake.night.paused())
    }

    /// The stop an earlier night never got to send. Not while the hold stands: the alarm is about to start the
    /// stream again, and does so by itself.
    func sendOwedNightStop() {
        guard smartWakeEnvironment.nightStop.owed, isLinkConnected, isAuthenticated, !liveHeartRateRunning,
              !smartWake.night.isWanted, !smartWakeEnvironment.hold.holds(at: clock()) else { return }
        if canStreamHeartRate {
            send(ZeppEndpoint.heartRate, ZeppHeartRateControl.stop)
            helioLog.notice("helio: sent the 04 00 owed since a night that was cut short")
        }
        smartWakeEnvironment.nightStop.owed = false
    }

    private func sendHeartRateStart() {
        noteHeartRateNotifyRequested()
        transport?.setNotify(.heartRateMeasurement, enabled: true)
        send(ZeppEndpoint.heartRate, ZeppHeartRateControl.start)
    }

    private func perform(_ commands: [StrapNightHeartRate.Command]) {
        for command in commands {
            switch command {
            case .keepRunning:
                send(ZeppEndpoint.heartRate, ZeppHeartRateControl.keepRunning)
            case .startAgain:
                helioLog.notice("helio: the night's heart rate went silent; starting it again")
                sendHeartRateStart()
            case .askBattery:
                readBattery()
            case .holdAwake:
                if !extraTime.hold(.silence, expired: { [weak self] in self?.silenceOutlastsExtraTime() }) {
                    silenceOutlastsExtraTime()
                }
            case .letGo:
                extraTime.letGo(.silence)
            }
        }
    }

    /// iOS took the time back, or had none to give. This silence asks for no more, and it stops standing in the way of
    /// the next one, which has a claim to its own.
    private func silenceOutlastsExtraTime() {
        extraTime.letGo(.silence)
        smartWake.night.extraTimeEnded()
    }

    /// Published only when it changes: the stream has a frame every second.
    private func showNight() {
        let state = smartWake.night.state
        if nightStream != state { nightStream = state }
    }
}

// MARK: - Logging in again (§4)

extension HelioSession {
    /// How long a login on the live link may take before it counts as unanswered.
    static let loginTimeout: TimeInterval = 5
    /// Tries of a connection's first login at the usual pause before the pauses grow, up to the longest one.
    static let quickLoginTries = 5
    static let longestLoginPause: TimeInterval = 300

    var canVibrate: Bool { controlCapabilities.isSupported(.findDevice) }

    /// The motor won't understand this app without a new login.
    var motorNeedsLogin: Bool {
        smartWake.loginIsDead && link?.transport.isEncrypted(endpoint: ZeppEndpoint.findDevice) == true
    }

    /// Logs in again without dropping anything: the phase stays, setup and syncs don't run again, a stream goes
    /// on. `done(true)` only once the strap has answered something under the new login. One at a time: whoever
    /// asks meanwhile hears the same outcome.
    func logInAgain(_ done: @escaping @MainActor (Bool) -> Void) {
        let now = clock()
        guard ready, link != nil, services != nil, canVibrate, !smartWakeEnvironment.hold.isQuiet(at: now) else {
            return done(false)
        }
        guard smartWake.openLogin == nil else {
            smartWake.openLogin?.waiters.append(done)
            return
        }
        smartWake.loginIsDead = true   // whoever asks for a new one has given this one up
        extraTime.hold(.login)
        smartWake.openLogin = .init(deadline: max(now, smartWake.nextLoginAt), waiters: [done])
        goOnLoggingIn(now: now)
        scheduleSmartWake()
    }

    private func goOnLoggingIn(now: Date) {
        guard let login = smartWake.openLogin, now >= login.deadline else { return }
        switch login.stage {
        case .waiting: shakeHands(now: now)
        case .handshake, .proving: endLogin(proved: false)
        }
    }

    private func shakeHands(now: Date) {
        guard var fresh = link, let services else { return endLogin(proved: false) }
        helioLog.notice("helio: logging in again on the live link")
        let out = fresh.startAuthentication()
        // It starts over with the default encryption table, which isn't this strap's (§3.5).
        fresh.apply(servicesList: services)
        smartWake.openLogin?.stage = .handshake
        smartWake.openLogin?.deadline = now.addingTimeInterval(Self.loginTimeout)
        smartWake.openLogin?.link = fresh
        smartWake.night.report.logins += 1
        performLogin(out)
    }

    /// A notification on the chunked channel, after the session's own link has read it.
    func continueLogin(_ bytes: [UInt8]) {
        guard smartWake.openLogin?.link != nil, let out = smartWake.openLogin?.link?.receive(bytes) else { return }
        performLogin(out)
        scheduleSmartWake()
    }

    private func performLogin(_ out: ZeppLink.Output) {
        // The chunk acks are the session link's: it hears the same notifications.
        for write in out.writes where write.characteristic == .chunkedWrite { transport?.write(write) }
        for event in out.events {
            switch event {
            case .authenticated:
                loginAccepted()
            case .authenticationFailed(let failure):
                helioLog.notice("helio: login on the live link failed (\(String(describing: failure), privacy: .public))")
                endLogin(proved: false)
            case .message, .deviceChunkAck, .droppedChunk, .undecryptable:
                break
            }
        }
    }

    /// The strap said yes. Or another app's yes came while this one waited: a login reply doesn't say whose it
    /// is. Only an answer under the new key tells.
    private func loginAccepted() {
        guard var fresh = smartWake.openLogin?.link else { return }
        if let length = link?.transport.maxWriteLength { fresh.setMaxWriteLength(length) }
        link = fresh
        smartWake.openLogin?.link = nil
        smartWake.openLogin?.stage = .proving
        smartWake.openLogin?.deadline = clock().addingTimeInterval(StrapCallPlayer.proofTimeout)
        // SPEC-GAP: whether a login ends the heart-rate stream isn't specified, so it is started again.
        if liveHeartRateRunning { send(ZeppEndpoint.heartRate, ZeppHeartRateControl.start) }
        send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.capabilitiesRequest)
    }

    private func endLogin(proved: Bool) {
        guard let login = smartWake.openLogin else { return }
        smartWake.openLogin = nil
        smartWake.loginIsDead = !proved
        if !proved { smartWake.nextLoginAt = clock().addingTimeInterval(smartWakeEnvironment.loginPause()) }
        extraTime.letGo(.login)
        helioLog.notice("helio: login on the live link \(proved ? "works" : "didn't work", privacy: .public)")
        for done in login.waiters { done(proved) }
        scheduleSmartWake()
    }

    // MARK: What the strap says about it

    /// A notification on the chunked channel, before the session's own link reads it: a login reply that no
    /// login of ours is waiting for is another app's.
    func watchLogins(_ bytes: [UInt8]) {
        for command in smartWake.watch.replies(in: bytes) {
            switch (smartWake.openLogin?.link?.authenticator.state ?? link?.authenticator.state, command) {
            case (.awaitingPublicKeyReply?, ZeppAuthenticator.publicKeyCommand),
                 (.awaitingSessionReply?, ZeppAuthenticator.sessionCommand):
                break   // ours, as far as anyone can tell
            default:
                otherAppLogsIn(command: command)
            }
        }
    }

    private func otherAppLogsIn(command: UInt8) {
        let now = clock()
        if command == ZeppAuthenticator.publicKeyCommand {
            smartWake.night.report.otherLogins += 1
            helioLog.notice("helio: another app logged in on the strap")
            onEvent(.otherAppLoggedIn)
        }
        switch smartWake.openLogin?.stage {
        case .handshake?:
            return   // whichever of the two spoiled the other, the strap's answer to ours will say
        case .proving?:
            endLogin(proved: false)
        case .waiting?, nil:
            break
        }
        loginDied(now: now)
    }

    /// The strap understands another app now.
    private func loginDied(now: Date) {
        smartWake.loginIsDead = true
        smartWake.nextLoginAt = max(smartWake.nextLoginAt, now.addingTimeInterval(StrapCallPlayer.otherLoginPause))
        feedCall { $0.otherLogin(now: now) }
    }

    /// Every decoded message, before anything acts on it. false: nobody may.
    func smartWakeHears(_ message: ZeppMessage) -> Bool {
        let isReadable = message.trailerCRCMatches ?? !message.wasEncrypted
        guard message.endpoint == ZeppEndpoint.findDevice else {
            if message.wasEncrypted, isReadable { loginIsAlive() }
            return true
        }
        guard isReadable else {
            // Meant for another app's login. Acting on it would be acting on noise.
            helioLog.notice("helio: an answer on 0x001a this login can't read")
            if smartWake.openLogin == nil { loginDied(now: clock()) }   // else a new one is on its way already
            return false
        }
        let provesLogin = smartWake.openLogin?.stage == .proving
        if message.wasEncrypted {
            loginIsAlive()
        } else if provesLogin {
            endLogin(proved: true)   // a strap whose motor needs no login, so nothing about the key
        }
        if smartWake.check?.deadline != nil { endCheck(true) }
        let now = clock()
        switch ZeppFindDeviceMessage.parse(message.payload) {
        case .startAcknowledged?:
            feedCall { $0.answered(now: now) }
        case .stoppedByStrap?:
            feedCall { $0.strapStopped(now: now) }
        case .capabilities?, .malformedCapabilities?:
            // The answer that proves a login was asked for before the player's own question.
            if !provesLogin { feedCall { $0.proved(now: now) } }
        case .findPhoneRequested?, .findPhoneEnded?, .findPhoneMode?, nil:
            break
        }
        return true
    }

    private func loginIsAlive() {
        smartWake.loginIsDead = false
        if !smartWake.keyIsProved {
            smartWake.keyIsProved = true
            keyStore?.noteAccepted(by: identityID)
        }
        // First: right behind the find or the buzz that waited for this login, it would cut that off.
        sendOwedCallStop()
        if smartWake.openLogin?.stage == .proving { endLogin(proved: true) }
    }

    // MARK: The first login of a connection

    /// How the logins with a key this strap accepted before go on failing.
    enum LoginTrouble: Equatable {
        /// The strap says no: it may have a new key by now (paired again in Zepp, or reset).
        case refused
        /// It says nothing: another phone may hold it.
        case unanswered
    }

    /// This connection's login failed. A key this strap has accepted before isn't a bad key now: two apps that
    /// log in together spoil each other's login, and the strap's answer to that is the same as to a wrong key.
    /// So nothing is stored, dropped or given up, and another try is on its way. false: any other key, which
    /// keeps the handling it always had.
    func triesLoginAgain(refused: Bool = false, notifyFailed: Bool = false) -> Bool {
        guard phase == .authenticating, isLinkConnected, link != nil,
              keyStore?.wasAccepted(by: identityID) == true else { return false }
        authDeadline = nil
        smartWake.failedLogins += 1
        if refused { smartWake.refusedLogins += 1 }
        // Said from here on, until a login works.
        let trouble: LoginTrouble? = smartWake.refusedLogins >= Self.quickLoginTries ? .refused
            : smartWake.failedLogins >= Self.quickLoginTries ? .unanswered : nil
        if loginTrouble != trouble { loginTrouble = trouble }
        let growing = smartWake.failedLogins - Self.quickLoginTries
        let pause = growing <= 0 ? smartWakeEnvironment.loginPause()
            : min(Self.longestLoginPause, 5 * pow(2, Double(min(growing, 10))))
        smartWake.retryNeedsNotify = notifyFailed
        smartWake.retryLoginAt = clock().addingTimeInterval(pause)
        if smartWakeEnvironment.hold.holds(at: clock()) { extraTime.hold(.login) }
        helioLog.notice("helio: login failed with a key this strap knows (refused \(refused, privacy: .public)); trying again in \(Int(pause.rounded()), privacy: .public) s")
        scheduleSmartWake()
        return true
    }

    private func retryLogin() {
        smartWake.retryLoginAt = nil
        guard phase == .authenticating, isLinkConnected, let transport else { return }
        authDeadline = clock().addingTimeInterval(Self.authTimeout)
        // On again in any case: a login nobody answered may be one whose answer had no way back.
        transport.setNotify(.chunkedRead, enabled: true)
        if smartWake.retryNeedsNotify {
            notifyPurpose = .auth
            pendingNotify = [.chunkedRead]
        } else {
            startAuthentication()
        }
    }

    /// Somebody needs the strap now (the app was opened, a background run, a Shortcut), so the next try doesn't wait
    /// out a pause that has grown to minutes. The first tries come soon enough by themselves.
    func retryLoginNow() {
        guard loginTrouble != nil, smartWake.retryLoginAt != nil else { return }
        retryLogin()
        scheduleSmartWake()
    }

    /// The same trouble for whoever can't wait: nil while a try is under way, because that one may work.
    var loginTroubleForNow: LoginTrouble? { smartWake.retryLoginAt == nil ? nil : loginTrouble }

    /// The strap is here, but hasn't taken a login on this connection yet.
    var isStillTryingToLogIn: Bool { phase == .authenticating && smartWake.failedLogins > 0 }

    /// The strap said yes to this connection's login.
    func firstLoginAccepted() {
        smartWake.retryLoginAt = nil
        smartWake.failedLogins = 0
        smartWake.refusedLogins = 0
        if loginTrouble != nil { loginTrouble = nil }
        extraTime.letGo(.login)
    }
}

// MARK: - Vibrating (§11)

extension HelioSession {

    /// A call is going, or its last stop is still being proved: the motor is its own.
    var isCalling: Bool { smartWake.player != nil }

    func checkCallWorks() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            checkCall { done.resume(returning: $0) }
        }
    }

    func playCall(_ pulses: [SmartWakePulse],
                  onFirstAnswer: @escaping @MainActor (Date) -> Void) async -> StrapCallResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<StrapCallResult, Never>) in
                startCall(pulses, onFirstAnswer: onFirstAnswer) { done.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopCall() }
        }
    }

    func stopCall() {
        let now = clock()
        feedCall { $0.stop(now: now) }
    }

    /// `playCall` without the waiting.
    func startCall(_ pulses: [SmartWakePulse], onFirstAnswer: @escaping @MainActor (Date) -> Void = { _ in },
                   done: @escaping @MainActor (StrapCallResult) -> Void) {
        let now = clock()
        guard ready else { return done(StrapCallResult(end: .linkLost)) }
        guard canVibrate else { return done(StrapCallResult(end: .noAnswer)) }
        stopCall()                          // one call at a time: the new one wins
        endCheck(!motorNeedsLogin)          // it finds out by itself from here on
        stopFind()
        smartWake.callCount += 1
        smartWake.call = .init(id: smartWake.callCount, onFirstAnswer: onFirstAnswer, done: done)
        smartWake.player = StrapCallPlayer(pulses, quietAt: smartWakeEnvironment.hold.quietMinute(after: now),
                                           owesStop: findState.callOwesStop)
        helioLog.notice("helio: call START (\(pulses.count, privacy: .public) pulse(s))")
        extraTime.hold(.call)
        let loginIsDead = motorNeedsLogin
        feedCall { $0.begin(now: now, loginIsDead: loginIsDead) }
    }

    private func feedCall(_ step: (inout StrapCallPlayer) -> StrapCallPlayer.Output) {
        guard var player = smartWake.player else { return }
        let out = step(&player)
        smartWake.player = player
        // Kept before anything goes out, also for the next process: a start whose stop never made it is owed one.
        if findState.callOwesStop != player.owesStop {
            findState.callOwesStop = player.owesStop
            findState.persist()
        }
        for command in out.commands {
            switch command {
            case .startMotor: send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.start)
            case .stopMotor: send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.stop)
            case .ask: send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.capabilitiesRequest)
            case .logIn: logInForCall()
            }
        }
        if let at = out.firstAnswer {
            let tell = smartWake.call?.onFirstAnswer
            smartWake.call?.onFirstAnswer = nil
            tell?(at)
        }
        if let result = out.result {
            helioLog.notice("helio: call ended (\(String(describing: result.end), privacy: .public)): \(result.sent, privacy: .public) sent, \(result.answered, privacy: .public) answered, \(result.logins, privacy: .public) login(s)")
            let done = smartWake.call?.done
            smartWake.call?.done = nil
            done?(result)
        }
        if smartWake.player?.isOver == true {
            smartWake.player = nil
            smartWake.stopTries = 0
            smartWake.nextStopTryAt = clock().addingTimeInterval(StrapNightHeartRate.tryEvery)
            extraTime.letGo(.call)
        }
        scheduleSmartWake()
    }

    private func logInForCall() {
        let id = smartWake.callCount
        logInAgain { [weak self] proved in
            guard let self, self.smartWake.callCount == id else { return }
            let now = self.clock()
            self.feedCall { $0.loggedIn(proved, now: now) }
        }
    }

    /// The `06` a call couldn't prove, on the same connection, now that the strap understands this app again.
    private func sendOwedCallStop() {
        guard findState.callOwesStop, smartWake.player == nil, !smartWakeEnvironment.hold.isQuiet(at: clock()) else { return }
        send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.stop)
        findState.callOwesStop = false
        findState.persist()
        helioLog.notice("helio: sent the stop owed since the last call")
    }

    // MARK: Does it work?

    private func checkCall(_ done: @escaping @MainActor (Bool) -> Void) {
        let now = clock()
        guard ready, canVibrate, !smartWakeEnvironment.hold.isQuiet(at: now) else { return done(false) }
        guard smartWake.player == nil else { return done(!motorNeedsLogin) }
        guard smartWake.check == nil else {
            smartWake.check?.waiters.append(done)
            return
        }
        smartWake.check = .init(waiters: [done])
        if motorNeedsLogin {
            logInForCheck()
        } else {
            smartWake.check?.deadline = now.addingTimeInterval(StrapCallPlayer.proofTimeout)
            send(ZeppEndpoint.findDevice, ZeppFindDeviceCommand.capabilitiesRequest)
            scheduleSmartWake()
        }
    }

    private func logInForCheck() {
        smartWake.check?.deadline = nil
        smartWake.check?.loginsLeft -= 1
        logInAgain { [weak self] proved in
            guard let self, let check = self.smartWake.check else { return }
            if proved || check.loginsLeft <= 0 { self.endCheck(proved) } else { self.logInForCheck() }
        }
    }

    private func endCheck(_ works: Bool) {
        guard let check = smartWake.check else { return }
        smartWake.check = nil
        for done in check.waiters { done(works) }
    }

    // MARK: The person's own find and buzz

    /// Why they can't have the motor right now, or nil.
    var motorIsTaken: String? {
        if isCalling { return Self.describe(ZeppFindDevice.Error.alreadyActive) }
        let now = clock()
        let hold = smartWakeEnvironment.hold
        // A buzz (2 s) and its stop have to fit in before the quiet minute.
        guard hold.isQuiet(at: now) || hold.isQuiet(at: now.addingTimeInterval(4)) else { return nil }
        return String(localized: "The strap's own alarm is about to go off, so nothing else vibrates it now. Try again in two minutes.")
    }

    /// The strap understands another app's login by now: log in first, and `start` then. false: no need. The screen
    /// shows it as running meanwhile, so `motorNotice` says it when nothing starts after all.
    func waitsForLogin(_ start: @escaping @MainActor (HelioSession) -> String?) -> Bool {
        motorNotice = nil
        guard ready, canVibrate, motorNeedsLogin else { return false }
        guard !motorWaitsForLogin else { return true }
        motorWaitsForLogin = true
        logInAgain { [weak self] proved in
            // Stopped (or the screen left) meanwhile: then nothing starts late.
            guard let self, self.motorWaitsForLogin else { return }
            self.motorWaitsForLogin = false
            self.motorNotice = proved ? start(self) : Self.didNotVibrate
        }
        return true
    }

    /// What Shortcuts says about it.
    private static var didNotVibrate: String {
        WearableShortcuts.sentence(.busy, ActiveDeviceChoice.helioStrap.inlineName) + String(localized: " It didn't vibrate.")
    }

    /// A find's or a buzz's stop that went out while the strap understood another app's login: nobody heard it, so
    /// it goes out again after a new one (`getOwedStopThrough`).
    func oweUnheardStop(_ messages: [ZeppControlMessage]) {
        guard motorNeedsLogin, messages.contains(where: { $0.payload == ZeppFindDeviceCommand.stop }) else { return }
        findState.callOwesStop = true
        findState.persist()
        smartWake.stopTries = 0
    }

    /// Setup's questions to `0x001A` (and a stop owed since the last connection) wait for the quiet minute to
    /// end.
    func motorSetupMustWait() -> Bool {
        smartWake.motorSetupWaits = smartWakeEnvironment.hold.isQuiet(at: clock())
        return smartWake.motorSetupWaits
    }

    /// The last word before a message leaves: nothing about vibrating around the strap's own alarm, not even a
    /// stop. Nobody knows whether a stop would silence the alarm too.
    func isKeptQuiet(_ endpoint: UInt16) -> Bool {
        endpoint == ZeppEndpoint.findDevice && smartWakeEnvironment.hold.isQuiet(at: clock())
    }
}

// MARK: - The clock, the alarm list, time

extension HelioSession {

    /// Setup is done.
    func smartWakeIsReady() {
        // Setup asked things only a live login has answered. Nothing readable came back: another app logged in
        // meanwhile, or the "yes" this login got was the other one's.
        if canVibrate, !smartWake.keyIsProved, !smartWake.motorSetupWaits { smartWake.loginIsDead = true }
        keepUnheardStopOwed()
        sendClockIfZoneChanged()
        resumeNight()
        onReady?()
    }

    /// Setup sent a stop owed since an earlier connection to a strap that didn't understand it.
    private func keepUnheardStopOwed() {
        guard smartWake.setupSentStop, motorNeedsLogin else { return }
        findState.callOwesStop = true
        findState.persist()
    }

    func noteClockSent() {
        let zone = smartWakeEnvironment.timeZone()
        smartWake.clockSent = (zone.identifier, zone.secondsFromGMT(for: clock()))
    }

    /// The strap goes by the clock it was given until it gets another one, also through a night the clocks change.
    var clockOffset: Int? { clockSet ? smartWake.clockSent?.offset : nil }

    /// The system reported a new time zone or a significant time change. The strap's own alarms go by the clock
    /// it was last given, and a link held all night brings no new setup to set it.
    func sendClockAgain() {
        guard ready else { return }   // a setup still running sets it, or compares it at its end
        let now = clock()
        let zone = smartWakeEnvironment.timeZone()
        if services?.contains(ZeppEndpoint.time) == true {
            smartWake.clockReplyDue = true
            send(ZeppEndpoint.time, ZeppTimeCommand.setTime(now, timeZone: zone))
        } else if transport?.has(.currentTime) == true {
            transport?.write(ZeppWrite(.currentTime, ZeppTimeCommand.currentTimeBytes(now, timeZone: zone)))
        } else {
            return
        }
        noteClockSent()
        helioLog.notice("helio: clock sent again")
    }

    private func sendClockIfZoneChanged() {
        guard let sent = smartWake.clockSent else { return }
        let zone = smartWakeEnvironment.timeZone()
        if sent.zone != zone.identifier || sent.offset != zone.secondsFromGMT(for: clock()) { sendClockAgain() }
    }

    /// Setup has read the strap's alarms.
    func smartWakeHasAlarms() {
        smartWake.setupReadDue = true
        guard let tell = onSmartAlarmSetupRead else { return }   // told once somebody listens
        smartWake.setupReadDue = false
        tell()
    }

    /// Somebody listens now. The alarm meets this session only once it is ready, after the read, so it is told
    /// then, a turn later: it may still be setting the session up.
    func tellLateSetupRead() {
        guard smartWake.setupReadDue, onSmartAlarmSetupRead != nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.smartWake.setupReadDue, self.isLinkConnected, let tell = self.onSmartAlarmSetupRead else { return }
            self.smartWake.setupReadDue = false
            tell()
        }
    }

    /// The link dropped: whoever waits for something hears so, and an unproved stop goes to the next connection.
    func smartWakeLostLink() {
        smartWake.night.withdraw()
        perform(smartWake.night.paused())
        endMeasureOverNight()
        feedCall { $0.linkLost() }
        endLogin(proved: false)
        endCheck(false)
        findState.carryCallStop()
        motorWaitsForLogin = false
        smartWake.retryLoginAt = nil
        smartWake.timer?.cancel()
        extraTime.letGoOfAll()
        showNight()
    }

    /// A person's disconnect, or a teardown: the stream and the call end while the link is still up.
    func smartWakeLetsGo() {
        stopNightHeartRate()
        stopCall()
    }

    // MARK: Time

    /// How long the session's own clock may sleep: a second is enough in the background with only the night's
    /// stream to look after.
    var tickPause: Duration {
        let onlyTheNight = appInBackground && liveHeartRateOwner == .smartWake && phase == .ready
            && nextSmartWakeDeadline == nil && !isFinding && alarmEditor?.nextDeadline == nil
            && settingsEditor?.nextDeadline == nil && workoutMode.nextDeadline == nil
        return .milliseconds(onlyTheNight ? 1000 : 250)
    }

    private var nextSmartWakeDeadline: Date? {
        [smartWake.player?.nextDeadline, smartWake.openLogin?.deadline, smartWake.check?.deadline, smartWake.retryLoginAt]
            .compactMap { $0 }.min()
    }

    /// Everything here that is due. The session's own clock calls it, and a timer of its own at exact times: a
    /// half-second pulse can't wait for the next 250 ms.
    func tickSmartWake(now: Date) {
        if let at = smartWake.retryLoginAt, now >= at { retryLogin() }
        goOnLoggingIn(now: now)
        if let deadline = smartWake.check?.deadline, now >= deadline {
            // Nothing readable came back: the strap doesn't understand this login.
            smartWake.loginIsDead = true
            logInForCheck()
        }
        if let deadline = smartWake.player?.nextDeadline, now >= deadline { feedCall { $0.tick(now: now) } }
        guard ready else { return }
        endSyncInTheWay()
        // Also when whatever had the strap ended in a way that told nobody.
        if smartWake.night.isWanted, !smartWake.night.isRunning { resumeNight() }
        let hold = smartWakeEnvironment.hold
        if findState.machine.isBuzzing, hold.isQuiet(at: now.addingTimeInterval(2)) { stopFind() }
        guard smartWake.motorSetupWaits || findState.callOwesStop, !hold.isQuiet(at: now) else { return }
        if smartWake.motorSetupWaits {
            smartWake.motorSetupWaits = false
            performFind(findState.machine.connected(controlCapabilities))
            keepUnheardStopOwed()
        }
        if findState.callOwesStop, smartWake.player == nil { getOwedStopThrough(now: now) }
    }

    /// The motor must never be left running: the last call couldn't prove its stop, so log in until it can. A
    /// strap that never answers is left alone after a minute; the next connection still owes it the stop.
    private func getOwedStopThrough(now: Date) {
        guard motorNeedsLogin else { return sendOwedCallStop() }
        guard smartWake.openLogin == nil, now >= smartWake.nextStopTryAt, smartWake.stopTries < 6 else { return }
        smartWake.stopTries += 1
        smartWake.nextStopTryAt = now.addingTimeInterval(10)
        logInAgain { _ in }   // the answer that proves it also sends the stop
    }

    private func scheduleSmartWake() {
        let next = autoTick ? nextSmartWakeDeadline : nil
        guard next != smartWake.timerAt else { return }
        smartWake.timer?.cancel()
        smartWake.timer = nil
        smartWake.timerAt = next
        guard let next else { return }
        let wait = max(0.01, next.timeIntervalSince(clock()))   // never a busy loop, whatever a deadline says
        smartWake.timer = Task { [weak self] in
            try? await ContinuousClock().sleep(until: .now.advanced(by: .seconds(wait)), tolerance: .zero)
            guard !Task.isCancelled, let self else { return }
            self.smartWake.timerAt = nil
            self.tickSmartWake(now: self.clock())
            self.scheduleSmartWake()
        }
    }
}
