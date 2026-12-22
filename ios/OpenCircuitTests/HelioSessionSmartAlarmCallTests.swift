import XCTest
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

/// Vibrating for the smart wake alarm with the Zepp app on the same link (`StrapNightRig`). The strap counts what it
/// could read; whatever was sealed with a login that Zepp has ended is noise to it.
@MainActor
final class HelioSessionSmartAlarmCallTests: XCTestCase {
    private var rig: StrapNightRig!
    private var session: HelioSession { rig.session }

    private var result: StrapCallResult?
    private var firstAnswer: Date?
    private var calledAt = Date.distantPast
    private var motorBefore = 0

    override func setUp() async throws { rig = StrapNightRig("call") }
    override func tearDown() async throws {
        rig.close()
        rig = nil
    }

    private func call(_ pulses: [SmartWakePulse]) {
        result = nil
        firstAnswer = nil
        calledAt = rig.now
        motorBefore = rig.motor.count
        session.startCall(pulses, onFirstAnswer: { [unowned self] at in self.firstAnswer = at },
                          done: { [unowned self] result in self.result = result })
    }

    private func sinceCall(_ date: Date?) -> TimeInterval? { date?.timeIntervalSince(calledAt) }

    /// What the strap has read on the motor's endpoint since the call began.
    private var heard: [UInt8] { Array(rig.motor.dropFirst(motorBefore)) }

    /// When it got each start, from the beginning of the call.
    private var starts: [TimeInterval] {
        zip(heard, rig.strap.findTimes.dropFirst(motorBefore)).filter { $0.0 == 0x03 }
            .map { $0.1.timeIntervalSince(calledAt) }
    }

    /// Everything sent on the motor's endpoint, readable or not.
    private var motorTraffic: Int { rig.motor.count + rig.strap.unreadableMessages }

    // MARK: The whole call

    func testEveryPulseIsOnTimeAndConfirmed() {
        for pattern in SmartWakePattern.allCases {
            rig.connect()
            call(pattern.call)
            XCTAssertTrue(session.isCalling)
            XCTAssertTrue(rig.extraTime.isHeld)
            rig.pass(60)
            let count = pattern.call.count
            XCTAssertEqual(result, StrapCallResult(sent: count, answered: count, logins: 0, end: .finished), "\(pattern)")
            XCTAssertEqual(starts, pattern.call.map(\.start), "\(pattern)")
            XCTAssertEqual(sinceCall(firstAnswer), 0.25)
            XCTAssertEqual(Array(heard.suffix(2)), [0x06, 0x01], "stopped, and asked whether it understood")
            XCTAssertFalse(rig.strap.isBuzzing)
            XCTAssertFalse(session.isCalling)
            XCTAssertFalse(rig.extraTime.isHeld)
            XCTAssertFalse(rig.findState.callOwesStop)
        }
        XCTAssertEqual(rig.strap.failures, [])
    }

    func testTheNightsStreamGoesOnDuringACall() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        call(SmartWakePattern.pulsed.call)
        rig.pass(60)
        XCTAssertEqual(result?.answered, 48)
        XCTAssertEqual(rig.readings.count, 65)
        XCTAssertEqual(rig.starts, 1)
    }

    func testPlayCallReturnsWhenThePatternEnds() async {
        rig.connect()
        let pattern = SmartWakePattern.pulsed
        var answered: Date?
        let start = rig.now
        let playing = await rig.begin { await $0.playCall(pattern.sample) { answered = $0 } }
        rig.pass(6)
        let result = await playing.value
        XCTAssertEqual(result, StrapCallResult(sent: 6, answered: 6, logins: 0, end: .finished))
        XCTAssertEqual(answered?.timeIntervalSince(start), 0.25)
    }

    func testCancellingWhoeverWaitsStopsTheCall() async {
        rig.connect()
        let pattern = SmartWakePattern.steady
        let playing = await rig.begin { await $0.playCall(pattern.call) { _ in } }
        rig.pass(3)
        XCTAssertTrue(rig.strap.isBuzzing)
        playing.cancel()
        await rig.settle()
        let result = await playing.value
        XCTAssertEqual(result.end, .stopped)
        rig.pass(1)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(session.isCalling)
    }

    // MARK: Zepp logs in

    /// Nobody heard it (iOS had suspended the app, say). The first run without an answer tells.
    func testZeppLoggingInUnheardCostsOneRun() {
        rig.connect()
        rig.zeppLogsInUnheard()
        call(SmartWakePattern.pulsed.call)
        rig.pass(60)
        XCTAssertEqual(result, StrapCallResult(sent: 48, answered: 42, logins: 1, end: .finished))
        XCTAssertEqual(starts, SmartWakePattern.pulsed.call.dropFirst(6).map(\.start), "the rhythm goes on")
        XCTAssertEqual(sinceCall(firstAnswer), 7)
        XCTAssertEqual(rig.strap.loginCount, 3)
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    func testZeppLoggingInOneSecondBeforeTheCallCostsNothingButAMoment() {
        rig.connect()
        session.startNightHeartRate()
        session.appDidEnterBackground()
        rig.pass(60)
        rig.link.zeppLogsIn()
        rig.pass(1)
        XCTAssertEqual(session.nightStreamReport.otherLogins, 1)
        call(SmartWakePattern.pulsed.call)
        rig.pass(60)
        XCTAssertEqual(result, StrapCallResult(sent: 48, answered: 48, logins: 1, end: .finished))
        XCTAssertEqual(starts, SmartWakePattern.pulsed.call.map { $0.start + 0.25 })
        XCTAssertEqual(rig.readings.count, 121)
    }

    func testZeppLoggingInDuringAPulse() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        rig.link.zeppLogsIn()
        rig.pass(60)
        XCTAssertEqual(result, StrapCallResult(sent: 9, answered: 9, logins: 1, end: .finished))
        XCTAssertEqual(Array(heard.prefix(5)), [0x03, 0x01, 0x06, 0x03, 0x06],
                       "the login is proved, the old pulse stopped, and what is left of it played")
        XCTAssertEqual(starts, [0, 4.25, 7, 14, 21, 28, 35, 42, 49])
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    /// The last stop goes out unread. The motor would run on until somebody noticed.
    func testZeppLoggingInDuringTheLastPulseStillEndsQuietly() {
        rig.connect()
        call(SmartWakePattern.steady.sample)
        rig.pass(5.5)
        rig.link.zeppLogsIn()
        rig.pass(1)
        XCTAssertEqual(result, StrapCallResult(sent: 1, answered: 1, logins: 0, end: .finished))
        XCTAssertTrue(rig.strap.isBuzzing)
        XCTAssertTrue(session.isCalling)
        rig.pass(0.5)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(session.isCalling)
    }

    /// Two logins at the same moment spoil each other. The next run has one of its own.
    func testALoginThatZeppSpoilsIsTriedAgainInTheNextRun() {
        rig.connect()
        rig.zeppLogsInUnheard()
        call(SmartWakePattern.pulsed.call)
        var isSpoiled = false
        rig.inTheAir = { [unowned self] in
            guard !isSpoiled, self.session.nightStreamReport.logins == 1 else { return }
            isSpoiled = true
            self.rig.link.zeppLogsIn()
        }
        rig.pass(60)
        XCTAssertTrue(isSpoiled)
        XCTAssertEqual(result, StrapCallResult(sent: 48, answered: 36, logins: 2, end: .finished))
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    // MARK: Nobody answers

    func testACallNobodyAnswersSaysSoAndKeepsTryingToStop() {
        rig.connect()
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.findDevice }
        call(SmartWakePattern.pulsed.call)
        rig.pass(atMost: 60) { self.result != nil }
        XCTAssertEqual(sinceCall(rig.now), 26.5)
        XCTAssertEqual(result, StrapCallResult(sent: 18, answered: 0, logins: 3, end: .noAnswer))
        XCTAssertNil(firstAnswer)
        rig.pass(4)
        XCTAssertFalse(session.isCalling)
        XCTAssertTrue(rig.findState.callOwesStop)
        XCTAssertTrue(rig.defaults.bool(forKey: HelioFindState.stopOwedKey), "also for the next process")

        rig.strap.losesReply = nil
        rig.pass(20)
        XCTAssertFalse(rig.findState.callOwesStop)
        XCTAssertEqual(rig.motor.last, 0x06)
        XCTAssertFalse(rig.defaults.bool(forKey: HelioFindState.stopOwedKey))
    }

    func testAStrapThatNeverAnswersIsLeftAloneInTheEnd() {
        rig.connect()
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.findDevice }
        call(SmartWakePattern.steady.sample)
        rig.pass(120)
        let logins = rig.strap.loginCount
        XCTAssertLessThan(logins, 12)
        rig.pass(600)
        XCTAssertEqual(rig.strap.loginCount, logins)
        XCTAssertTrue(rig.findState.callOwesStop, "the next connection still owes it the stop")
    }

    // MARK: Ending early

    func testStoppingTheCall() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        session.stopCall()
        XCTAssertEqual(result, StrapCallResult(sent: 1, answered: 1, logins: 0, end: .stopped), "said at once")
        rig.pass(10)
        XCTAssertEqual(heard, [0x03, 0x06, 0x01])
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(session.isCalling)
        session.stopCall()
        XCTAssertEqual(heard.count, 3, "there is nothing left to stop")
    }

    func testTheStrapStoppingByItselfEndsTheCall() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        rig.link.deliver(rig.strap.stopsBuzzingByItself())
        rig.pass(10)
        XCTAssertEqual(result, StrapCallResult(sent: 1, answered: 1, logins: 0, end: .stoppedOnStrap))
        XCTAssertEqual(heard, [0x03, 0x06, 0x01])
    }

    /// Sealed for Zepp's login it is noise here, and noise ends nothing.
    func testAMessageForZeppIsNotBelieved() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        rig.zeppLogsInUnheard()
        rig.link.deliver(rig.strap.stopsBuzzingByItself())
        rig.pass(0.25)
        XCTAssertNil(result)
        XCTAssertTrue(session.motorNeedsLogin, "but it tells who the strap is talking to")
        rig.pass(60)
        XCTAssertEqual(result, StrapCallResult(sent: 9, answered: 9, logins: 1, end: .finished),
                       "without waiting for a run nobody answers")
    }

    func testANewCallTakesOverFromTheOneThatPlays() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(1)
        var second: StrapCallResult?
        session.startCall(SmartWakePattern.steady.sample, done: { second = $0 })
        XCTAssertEqual(result?.end, .stopped)
        rig.pass(10)
        XCTAssertEqual(second, StrapCallResult(sent: 1, answered: 1, logins: 0, end: .finished))
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    func testACallThatCannotBePlayedSaysWhy() {
        rig.connect()
        rig.drop()
        call(SmartWakePattern.steady.call)
        XCTAssertEqual(result?.end, .linkLost)

        rig.strap.services.removeAll { $0.endpoint == ZeppEndpoint.findDevice }
        rig.connect()
        call(SmartWakePattern.steady.call)
        XCTAssertEqual(result?.end, .noAnswer, "this strap has no motor to offer")
    }

    // MARK: The motor is never left running

    func testALinkThatDropsDuringAPulseOwesTheStopToTheNextConnection() {
        for restarts in [false, true] {
            rig.connect()
            call(SmartWakePattern.steady.call)
            rig.pass(3)
            rig.drop()
            XCTAssertEqual(result, StrapCallResult(sent: 1, answered: 1, logins: 0, end: .linkLost))
            XCTAssertFalse(rig.extraTime.isHeld)
            XCTAssertTrue(rig.strap.isBuzzing)
            XCTAssertTrue(rig.defaults.bool(forKey: HelioFindState.stopOwedKey))
            if restarts { rig.endProcess() }
            motorBefore = rig.motor.count
            rig.connect()
            XCTAssertEqual(heard, [0x06, 0x01], "before anything else, the process ending in between or not")
            XCTAssertFalse(rig.strap.isBuzzing)
            XCTAssertFalse(rig.defaults.bool(forKey: HelioFindState.stopOwedKey))
        }
    }

    func testAnOwedStopThatZeppsLoginSwallowsIsSentAgain() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        rig.drop()
        rig.connectWhileZeppLogsIn()
        rig.pass(14)
        XCTAssertTrue(rig.strap.isBuzzing, "it went out, and the strap couldn't read it")
        rig.pass(10)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    // MARK: Around the strap's own alarm

    func testNothingAboutTheMotorIsSentAroundTheStrapsOwnAlarm() async {
        rig.takeHold(window: 0, deadline: 60)            // quiet from 40 s to 130 s
        rig.connect()
        call(SmartWakePattern.pulsed.call)
        rig.pass(atMost: 60) { self.result != nil }
        XCTAssertEqual(result?.end, .stopped)
        XCTAssertEqual(sinceCall(rig.now), 30, "early enough to see to its last stop")
        rig.pass(10)
        XCTAssertFalse(rig.strap.isBuzzing)
        let traffic = motorTraffic
        rig.pass(20)
        XCTAssertNotNil(session.buzz())
        XCTAssertNotNil(session.startFind())
        call(SmartWakePattern.pulsed.call)
        XCTAssertEqual(result, StrapCallResult(end: .stopped))
        let works = await session.checkCallWorks()
        XCTAssertFalse(works)
        rig.link.zeppLogsIn()
        rig.pass(69.75)
        XCTAssertEqual(motorTraffic, traffic)
        rig.pass(0.25)
        XCTAssertNil(session.buzz(), "and then it's free again")
        rig.pass(1)
        XCTAssertTrue(rig.strap.isBuzzing)
        rig.pass(3)
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    func testAStopOwedAtAReconnectWaitsForTheQuietMinuteToEnd() {
        rig.takeHold(window: 0, deadline: 60)
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(3)
        rig.drop()
        rig.now = rig.now.addingTimeInterval(42)         // 45 s
        let traffic = motorTraffic
        rig.connect()
        XCTAssertEqual(session.phase, .ready, "everything else of the setup is done")
        rig.pass(84.75)
        XCTAssertEqual(motorTraffic, traffic)
        motorBefore = rig.motor.count
        rig.pass(0.25)                                   // 130 s
        XCTAssertEqual(heard, [0x06, 0x01])
        XCTAssertFalse(rig.strap.isBuzzing)
    }

    /// "Only on time" has no night that holds the strap, but the strap's own alarm goes off all the same.
    func testTheQuietMinuteNeedsNoNight() throws {
        rig.connect()
        let alarm = SmartWakeSettings(isOn: true, windowMinutes: 0, onceDeadline: rig.now.addingTimeInterval(60))
        rig.defaults.set(try JSONEncoder().encode(alarm), forKey: SmartAlarmController.Key.settings)
        call(SmartWakePattern.steady.call)
        rig.pass(60)
        XCTAssertEqual(result?.end, .stopped, "in time for it")
        let before = motorTraffic
        XCTAssertNotNil(session.buzz())
        XCTAssertNotNil(session.startFind())
        rig.pass(69)
        XCTAssertEqual(motorTraffic, before)
        rig.pass(2)
        XCTAssertNil(session.buzz())
    }

    // MARK: The person's own find and buzz

    func testFindAndBuzzWaitForACallToEnd() {
        rig.connect()
        call(SmartWakePattern.steady.call)
        rig.pass(1)
        XCTAssertNotNil(session.startFind())
        XCTAssertNotNil(session.buzz())
        rig.pass(1)
        XCTAssertEqual(heard, [0x03])
        session.stopCall()
        rig.pass(1)
        XCTAssertNil(session.buzz())
    }

    func testACallEndsAFind() {
        rig.connect()
        XCTAssertNil(session.startFind())
        rig.pass(1)
        call(SmartWakePattern.steady.sample)
        XCTAssertFalse(session.isFinding)
        rig.pass(10)
        XCTAssertEqual(heard, [0x06, 0x03, 0x06, 0x01])
        XCTAssertEqual(result?.end, .finished)
    }

    func testABuzzAfterZeppsLoginLogsInFirst() {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(2)
        XCTAssertNil(session.buzz())
        XCTAssertTrue(session.isFinding, "the screen shows it at once")
        rig.pass(0.25)
        XCTAssertTrue(rig.strap.isBuzzing)
        rig.pass(3)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(session.isFinding)
        XCTAssertEqual(rig.strap.loginCount, 3)
    }

    /// The button shows it as running from the first moment, so a login that leads nowhere has to be said.
    func testAFindOrABuzzThatGetsNoLoginSaysSo() throws {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(2)
        for start in [{ $0.startFind() }, { $0.buzz() }] as [@MainActor (HelioSession) -> String?] {
            rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
            XCTAssertNil(start(session))
            XCTAssertNil(session.motorNotice, "a new try")
            XCTAssertTrue(rig.pass(atMost: 10) { !self.session.isFinding })
            XCTAssertEqual(session.motorNotice, "Your Amazfit Helio Strap looks busy with another phone or app. It didn't vibrate.")
        }
        XCTAssertFalse(rig.motor.contains(0x03))

        rig.strap.losesReply = nil
        XCTAssertNil(session.startFind())
        XCTAssertTrue(rig.pass(atMost: 5) { self.rig.strap.isBuzzing })
        XCTAssertNil(session.motorNotice)

        // Both screens show it.
        let screens = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenCircuit/Helio/HelioDeviceInfoView.swift"), encoding: .utf8)
        XCTAssertTrue(screens.contains("buzzError ?? session.motorNotice"))
        XCTAssertTrue(screens.contains("error ?? session?.motorNotice"))
    }

    func testLeavingTheFindScreenTakesItsNoticeAlong() {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(2)
        rig.strap.loginsToRefuse = 1
        XCTAssertNil(session.startFind())
        XCTAssertTrue(rig.pass(atMost: 5) { self.session.motorNotice != nil })
        session.stopFind()
        XCTAssertNil(session.motorNotice)
    }

    func testLeavingTheFindScreenWhileItLogsInStartsNothing() {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(0.25)
        XCTAssertNil(session.startFind())
        session.stopFind()
        XCTAssertFalse(session.isFinding)
        rig.pass(5)
        XCTAssertFalse(rig.motor.contains(0x03))
        XCTAssertNil(session.motorNotice, "nobody is waiting for it any more")
    }

    func testAFindsStopThatZeppsLoginSwallowsIsSentAgain() {
        rig.connect()
        XCTAssertNil(session.startFind())
        rig.pass(1)
        rig.link.zeppLogsIn()
        rig.pass(0.25)
        session.stopFind()
        XCTAssertTrue(rig.strap.isBuzzing, "it couldn't read that")
        rig.pass(3)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(rig.findState.callOwesStop)
    }

    /// That stop and the next buzz wait for the same login.
    func testAnOwedStopGoesOutBeforeTheBuzzThatComesAfterIt() {
        rig.connect()
        XCTAssertNil(session.startFind())
        rig.pass(1)
        rig.link.zeppLogsIn()
        rig.pass(0.25)
        session.stopFind()
        XCTAssertNil(session.buzz())
        XCTAssertTrue(rig.pass(atMost: 5) { !self.session.motorWaitsForLogin })
        XCTAssertEqual(rig.motor.suffix(2), [0x06, 0x03])
        XCTAssertTrue(rig.strap.isBuzzing, "the buzz is felt")
        rig.pass(3)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(rig.findState.callOwesStop)
    }
}
