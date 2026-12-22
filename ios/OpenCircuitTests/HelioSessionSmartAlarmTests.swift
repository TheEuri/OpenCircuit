import XCTest
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

// The strap's side of the smart wake alarm, end to end against the simulated strap with the Zepp app on the same
// link (`StrapNightRig`). The machines underneath have their own tests: `StrapNightHeartRateTests` and
// `StrapCallPlayerTests`.

// MARK: - The night's heart rate

@MainActor
final class HelioSessionSmartAlarmTests: XCTestCase {
    private var rig: StrapNightRig!
    private var session: HelioSession { rig.session }
    private var isMeasuring: Bool { StrapLiveHeartRate(session: rig.session).measuring }

    override func setUp() async throws { rig = StrapNightRig("stream") }
    override func tearDown() async throws {
        rig.close()
        rig = nil
    }

    func testTheStreamRunsUntilItIsStopped() {
        rig.connect()
        XCTAssertEqual(session.nightStream, .off)
        XCTAssertTrue(session.startNightHeartRate())
        XCTAssertEqual(session.nightStream, .starting, "nothing has arrived yet")
        XCTAssertTrue(rig.nightStop.owed, "a process that ends from here on owes the stop")

        rig.pass(600)   // far past a Measure's 90 s
        XCTAssertEqual(session.nightStream, .reading)
        XCTAssertEqual(rig.readings.count, 600)
        XCTAssertEqual(session.nightStreamReport, StrapNightStreamReport(readings: 600, longestSilence: 1))
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.strap.failures, [])

        session.stopNightHeartRate()
        XCTAssertEqual(session.nightStream, .off)
        XCTAssertEqual(rig.strap.heartRateCommands.last, ZeppHeartRateControl.stop)
        XCTAssertFalse(rig.transport.hearsHeartRate)
        XCTAssertFalse(rig.nightStop.owed)
        rig.pass(60)
        XCTAssertEqual(rig.readings.count, 600)
        XCTAssertEqual(rig.starts, 1, "nothing starts it again")
    }

    func testAskingAgainEverySecondCostsNothing() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(10)
        let sent = rig.strap.receivedEndpoints.count
        for _ in 0..<100 { XCTAssertTrue(session.startNightHeartRate()) }
        XCTAssertEqual(rig.strap.receivedEndpoints.count, sent)
        XCTAssertEqual(rig.transport.heartRateEnables, 1)
    }

    /// After a suspension the wake-up a frame brings may be the only code that runs.
    func testFramesAloneKeepTheStreamRunning() {
        rig.connect()
        session.startNightHeartRate()
        for _ in 0..<120 {
            rig.now = rig.now.addingTimeInterval(1)
            rig.link.deliver(rig.strap.advance(to: rig.now))
            rig.transport.drain()
        }
        XCTAssertEqual(rig.readings.count, 120)
        XCTAssertEqual(rig.count(ZeppHeartRateControl.keepRunning), 120)
        XCTAssertEqual(rig.starts, 1)
    }

    func testASilentStrapIsStartedAgainAndAskedForItsBattery() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        let lastFrame = rig.now
        rig.strap.heartRate = { _ in nil }
        rig.pass(1.75)
        XCTAssertEqual(rig.extraTime.begun, 0)
        rig.pass(0.25)                       // 2 s of silence
        XCTAssertTrue(rig.extraTime.isHeld, "nothing else keeps the app awake now")
        XCTAssertEqual(rig.starts, 1)
        rig.pass(1)                          // 3 s
        XCTAssertEqual(rig.starts, 2)
        XCTAssertEqual(rig.transport.heartRateEnables, 2, "and the notification with it")
        XCTAssertEqual(session.nightStream, .silent(since: lastFrame))
        let asked = rig.batteryRequests
        rig.pass(3)                          // 6 s
        XCTAssertEqual(rig.batteryRequests, asked + 1, "the strap answers this one, which wakes the app")
        rig.pass(5)                          // 11 s
        XCTAssertEqual(rig.starts, 3)
        rig.pass(5)                          // 16 s
        XCTAssertEqual(rig.batteryRequests, asked + 2)

        rig.strap.heartRate = { _ in 52 }
        rig.pass(1)
        XCTAssertEqual(session.nightStream, .reading)
        XCTAssertFalse(rig.extraTime.isHeld)
        XCTAssertEqual(session.nightStreamReport.restarts, 2)
        XCTAssertEqual(session.nightStreamReport.longestSilence, 17)
        XCTAssertEqual(rig.stops, 0)
    }

    /// Off the wrist the strap goes on sending frames, with nothing in them. Starting again would change nothing.
    func testAStrapOffTheWristIsReportedAndLeftAlone() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        let firstEmpty = rig.now.addingTimeInterval(1)
        rig.strap.heartRate = { _ in 0x00 }
        rig.pass(30)
        XCTAssertEqual(session.nightStream, .noReading(since: firstEmpty))
        rig.strap.heartRate = { _ in 0xff }
        rig.pass(30)
        XCTAssertEqual(session.nightStream, .noReading(since: firstEmpty))
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.extraTime.begun, 0)
        XCTAssertEqual(rig.readings.count, 5, "the alarm never sees a placeholder")
        rig.strap.heartRate = { _ in 61 }
        rig.pass(1)
        XCTAssertEqual(session.nightStream, .reading)
        XCTAssertEqual(rig.readings.last, 61)
    }

    /// Somebody charged the strap. It doesn't say so by itself, and without the stream nothing else asks.
    func testTheBatteryIsReadWhenTheAlarmAsks() {
        rig.strap.batteryReply[2] = 18
        rig.strap.batteryReply[3] = 0x00
        rig.connect(settle: false)
        session.readBattery()
        XCTAssertEqual(rig.batteryRequests, 0, "a setup reads it anyway")
        rig.transport.drain()
        XCTAssertEqual(rig.batteryRequests, 1)
        XCTAssertEqual(session.batteryPercent, 18)

        rig.strap.batteryReply[2] = 70
        rig.strap.batteryReply[3] = 0x01
        rig.pass(600)
        XCTAssertEqual(session.batteryPercent, 18)
        rig.link.zeppLogsIn()
        session.readBattery()
        rig.transport.drain()
        XCTAssertEqual(session.batteryPercent, 70, "also after a login of Zepp's")
        XCTAssertTrue(session.charging)

        rig.transport.holdsHistoryBack = true
        session.syncHistory(manual: true)
        let asked = rig.batteryRequests
        session.readBattery()
        XCTAssertEqual(rig.batteryRequests, asked, "a sync asks at its end")
        rig.drop()
        session.readBattery()
        XCTAssertEqual(rig.batteryRequests, asked)
    }

    // MARK: Leaving the app, and the process ending

    func testLeavingTheAppLeavesTheStreamRunning() {
        rig.connect()
        session.startNightHeartRate()
        session.startLiveHeartRate(duration: 90)
        rig.pass(5)
        session.appDidEnterBackground()
        XCTAssertFalse(isMeasuring, "what was on the screen ends")
        rig.pass(120)
        XCTAssertEqual(session.nightStream, .reading)
        XCTAssertEqual(rig.readings.count, 125)
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.stops, 0)
    }

    func testAStreamLeftOnByAnEarlierProcessIsStoppedOnce() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.endProcess()
        rig.connect()
        XCTAssertEqual(rig.stops, 1)
        XCTAssertFalse(rig.strap.isStreaming)
        XCTAssertFalse(rig.nightStop.owed)
        rig.endProcess()
        rig.connect()
        XCTAssertEqual(rig.stops, 1)
    }

    /// In the middle of the night the alarm is about to start the stream again: a stop would only get in its way.
    func testNothingIsStoppedWhileTheNightHoldsTheStrap() {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.endProcess()
        rig.connect()
        XCTAssertEqual(rig.stops, 0)
        XCTAssertTrue(session.startNightHeartRate())
        rig.pass(5)
        XCTAssertEqual(session.nightStream, .reading)
        session.stopNightHeartRate()
        rig.hold.release()
        XCTAssertEqual(rig.stops, 1)
        XCTAssertFalse(rig.nightStop.owed)
    }

    func testADroppedLinkEndsTheWishAndOwesTheStop() {
        rig.connect()
        session.startNightHeartRate()
        rig.strap.heartRate = { _ in nil }
        rig.pass(2.5)
        XCTAssertTrue(rig.extraTime.isHeld)
        rig.drop()
        XCTAssertEqual(session.nightStream, .off)
        XCTAssertFalse(rig.extraTime.isHeld)
        XCTAssertFalse(session.startNightHeartRate(), "the next connection is a new object")
        rig.connect()
        XCTAssertEqual(rig.stops, 1)
    }

    // MARK: Sharing the stream

    func testARunningMeasureIsTakenOver() {
        rig.connect()
        session.startLiveHeartRate(duration: StrapLiveHeartRate.duration)
        rig.pass(10)
        XCTAssertTrue(session.startNightHeartRate())
        XCTAssertEqual(rig.starts, 1, "taken over, not started again")
        rig.pass(79.75)
        XCTAssertTrue(isMeasuring, "the screen goes on to its usual end")
        rig.pass(0.25)
        XCTAssertFalse(isMeasuring)
        rig.pass(60)
        XCTAssertEqual(rig.readings.count, 140)
        XCTAssertEqual(rig.stops, 0)
        XCTAssertEqual(session.nightStream, .reading)
    }

    func testAMeasureOverTheNightShowsItsReadingsAndLeavesTheStream() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        let live = StrapLiveHeartRate(session: session)
        live.toggle()
        XCTAssertTrue(live.measuring)
        XCTAssertNil(live.liveHR, "a measurement shows only readings of its own")
        rig.pass(1)
        XCTAssertEqual(live.liveHR, 55)
        rig.pass(89)
        XCTAssertFalse(live.measuring, "over after its usual 90 s")
        live.toggle()
        XCTAssertTrue(live.measuring)
        live.toggle()
        XCTAssertFalse(live.measuring, "or stopped by hand")
        rig.pass(10)
        XCTAssertEqual(rig.readings.count, 105)
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.stops, 0)
    }

    func testAMeasureOverTheNightThatSeesNothingSaysSo() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.strap.heartRate = { _ in 0xff }
        session.startLiveHeartRate(duration: StrapLiveHeartRate.duration)
        rig.pass(30)
        XCTAssertFalse(isMeasuring)
        XCTAssertTrue(session.measureEndedWithoutReading)
        XCTAssertEqual(rig.stops, 0, "the night's stream isn't the Measure's to stop")
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)
    }

    func testStoppingTheNightLeavesAMeasureOnTheScreenRunning() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        session.startLiveHeartRate(duration: StrapLiveHeartRate.duration)
        rig.pass(5)
        session.stopNightHeartRate()
        XCTAssertEqual(session.nightStream, .off)
        XCTAssertTrue(isMeasuring)
        XCTAssertEqual(rig.stops, 0)
        rig.pass(84.75)
        XCTAssertTrue(isMeasuring)
        XCTAssertEqual(rig.readings.count, 10, "the alarm hears nothing of it any more")
        rig.pass(0.25)
        XCTAssertFalse(isMeasuring)
        XCTAssertEqual(rig.stops, 1)
        XCTAssertFalse(rig.nightStop.owed)
    }

    func testAWorkoutTakesTheStreamAndGivesItBack() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        session.startWorkoutHeartRate()
        XCTAssertEqual(session.liveHeartRateOwner, .workout)
        XCTAssertEqual(session.nightStream, .waiting)
        rig.pass(30) { XCTAssertFalse(self.session.startNightHeartRate(), "asked every second, and changes nothing") }
        XCTAssertEqual(rig.readings.count, 5)
        XCTAssertEqual(session.liveHeartRateOwner, .workout)

        session.stopWorkoutHeartRate()
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake, "back at once, not at the next ask")
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 10)
        XCTAssertEqual(rig.starts, 1)
        XCTAssertEqual(rig.stops, 0)
        XCTAssertEqual(session.nightStreamReport.longestSilence, 1, "the workout's time is no silence")
    }

    func testAWishDuringAWorkoutStartsWhenItEnds() {
        rig.connect()
        session.startWorkoutHeartRate()
        XCTAssertFalse(session.startNightHeartRate())
        rig.pass(5)
        session.stopWorkoutHeartRate()
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 5)

        // Withdrawn during the next one: it ends as it always did.
        session.startWorkoutHeartRate()
        session.stopNightHeartRate()
        XCTAssertEqual(rig.stops, 0)
        session.stopWorkoutHeartRate()
        XCTAssertEqual(rig.stops, 1)
        XCTAssertFalse(rig.nightStop.owed)
    }

    /// "Live heart rate when the app opens" must not start over the night, nor stop it on leaving.
    func testLiveHeartRateOnOpenLeavesTheNightAlone() {
        rig.connect()
        session.activationSyncWasDecided()
        let driver = StrapAutoLiveDriver(session: session)
        let coordinator = AutoLiveHeartRateCoordinator(defaults: rig.defaults)
        coordinator.activate(choice: .helioStrap, driver: driver, now: rig.now)
        XCTAssertTrue(isMeasuring, "without a night it starts, as always")

        rig.pass(5)
        session.startNightHeartRate()        // takes over the very stream it started
        XCTAssertEqual(driver.owner, .smartWake)
        coordinator.leftForeground(driver: driver)
        XCTAssertEqual(rig.stops, 0)
        rig.pass(5)
        XCTAssertEqual(session.nightStream, .reading)

        session.stopNightHeartRate()
        session.stopLiveHeartRate()
        rig.takeHold(window: 3600, deadline: 7200)
        let starts = rig.starts
        coordinator.activate(choice: .helioStrap, driver: driver, now: rig.now)
        XCTAssertEqual(driver.owner, .smartWake, "the night has the strap, although its stream hasn't started yet")
        XCTAssertEqual(rig.starts, starts)
    }

    // MARK: The wish

    func testAWishDuringASetupStartsWhenItIsDone() {
        rig.connect(settle: false)
        XCTAssertFalse(session.startNightHeartRate())
        XCTAssertEqual(session.nightStream, .waiting)
        rig.transport.drain()
        XCTAssertEqual(session.nightStream, .starting)
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 5)
    }

    func testASyncInFrontPausesTheStreamAndBringsItBack() {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.transport.holdsHistoryBack = true
        session.syncHistory(manual: true)
        XCTAssertEqual(session.phase, .syncing)
        XCTAssertEqual(rig.stops, 1)
        XCTAssertTrue(rig.strap.fetchStarts.isEmpty, "the stream stops first")
        rig.pass(5)
        XCTAssertEqual(session.nightStream, .waiting)
        XCTAssertFalse(session.startNightHeartRate(), "asked every second, it waits for the sync's end")
        XCTAssertEqual(session.phase, .syncing)

        rig.transport.holdsHistoryBack = false
        rig.pass(0.25)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.lastSyncResult?.interrupted, false)
        XCTAssertEqual(rig.starts, 2, "by itself, the moment the sync is done")
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 10)
        XCTAssertEqual(session.nightStreamReport.longestSilence, 1, "a pause it asked for is no silence")
    }

    func testASyncThatFailsBringsTheStreamBackToo() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.transport.holdsHistoryBack = true
        session.syncHistory(manual: true)
        rig.pass(HelioSession.syncStallTimeout + 1)
        XCTAssertEqual(session.lastSyncResult?.interrupted, true)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)
        XCTAssertEqual(rig.starts, 2)
    }

    /// The person taps "sync" at bedtime and locks the phone: only the stream would keep the app running.
    func testLockingThePhoneDuringASyncEndsItAndTheNightGoesOn() {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.transport.holdsHistoryBack = true
        session.syncHistory(manual: true)
        rig.pass(3)
        session.appDidEnterBackground()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.lastSyncResult?.interrupted, true)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake, "in the same call: there may be no next one")
        XCTAssertTrue(rig.strap.fetchAcks.allSatisfy { $0 == 0x09 }, "whatever wasn't fetched stays on the strap")
        XCTAssertEqual(rig.sleep(600), 0, "and the app is never suspended")
        XCTAssertEqual(session.nightStream, .reading)
    }

    func testAWishDuringASyncStartsWhenItEnds() {
        rig.connect(autoSync: true, settle: false)
        rig.transport.holdsHistoryBack = true
        rig.transport.drain()
        XCTAssertEqual(session.phase, .syncing)
        XCTAssertFalse(session.startNightHeartRate())
        XCTAssertEqual(session.nightStream, .waiting)
        rig.transport.holdsHistoryBack = false
        rig.pass(0.25)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)
    }

    func testAWishOffTheScreenDoesNotWaitForASync() {
        rig.connect(inBackground: true, autoSync: true, settle: false)
        rig.transport.holdsHistoryBack = true
        rig.transport.drain()
        XCTAssertEqual(session.phase, .syncing)
        XCTAssertTrue(session.startNightHeartRate())
        XCTAssertEqual(session.phase, .ready)
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 5)
    }

    // MARK: Syncs during the night

    func testInTheWindowASyncWaitsForTheAlarm() {
        rig.takeHold(window: -60, deadline: 1200)
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        session.syncHistory(manual: true)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.syncStatus, "Syncs after the alarm")
        XCTAssertEqual(rig.stops, 0)

        session.stopNightHeartRate()
        rig.hold.release()
        session.syncHistory(manual: false)
        XCTAssertEqual(session.phase, .syncing)
        rig.pass(1)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(rig.strap.fetchStarts.isEmpty)
        XCTAssertNil(session.liveHeartRateOwner)
    }

    func testASyncGivesWayWhenTheWindowBegins() {
        rig.takeHold(window: 10, deadline: 1800)
        rig.connect()
        session.startNightHeartRate()
        rig.transport.holdsHistoryBack = true
        session.syncHistory(manual: true)
        rig.pass(9.75)
        XCTAssertEqual(session.phase, .syncing)
        rig.pass(0.25)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)
    }

    func testOffTheScreenNoSyncRunsDuringTheNight() {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect(inBackground: true, autoSync: true)
        XCTAssertEqual(session.phase, .ready)
        session.syncHistory(manual: false)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(rig.strap.fetchStarts.isEmpty)
        rig.hold.release()
        session.syncHistory(manual: false)
        XCTAssertEqual(session.phase, .syncing, "the one it held back")
    }

    // MARK: Eight hours

    /// From bedtime to the wake-up time with the app off the screen, one second at a time, as iOS would run it. The
    /// strap falls silent twice: for 5 s and for a minute.
    func testEightHoursWithoutASuspension() {
        let night = 8 * 3600
        rig.takeHold(window: TimeInterval(night - 1800), deadline: TimeInterval(night))
        rig.connect()
        session.startNightHeartRate()
        session.appDidEnterBackground()
        let bedtime = rig.now
        rig.strap.heartRate = { date in
            let second = date.timeIntervalSince(bedtime)
            let isSilent = (3600..<3605).contains(second) || (14_400..<14_460).contains(second)
            return isSilent ? nil : 54
        }
        let suspended = rig.sleep(night)
        XCTAssertEqual(suspended, 0)
        XCTAssertEqual(rig.readings.count, night - 65)
        XCTAssertEqual(session.nightStream, .reading)
        let report = session.nightStreamReport
        XCTAssertEqual(report.readings, night - 65)
        XCTAssertEqual(report.longestSilence, 61)
        XCTAssertEqual(report.restarts, 7, "one in the short silence, six in the long one")
        XCTAssertEqual(rig.extraTime.begun, 2)
        XCTAssertFalse(rig.extraTime.isHeld)
        XCTAssertEqual(rig.stops, 0)
        XCTAssertTrue(rig.strap.fetchStarts.isEmpty)
        XCTAssertGreaterThan(rig.batteryRequests, 15, "read again through the night")
        XCTAssertEqual(rig.strap.failures, [])
    }

    /// iOS takes the extra time back after half a minute. The next silence of the night gets it all the same.
    func testASilenceThatOutlastsTheExtraTimeLeavesTheNextOneItsOwn() {
        rig.connect(inBackground: true)
        session.startNightHeartRate()
        rig.sleep(5)
        rig.strap.heartRate = { _ in nil }
        rig.sleep(60)
        XCTAssertEqual(rig.extraTime.begun, 1, "one silence, one allowance")
        XCTAssertFalse(rig.extraTime.isHeld, "and iOS has it back")
        rig.strap.heartRate = { _ in 52 }
        rig.sleep(60)
        XCTAssertEqual(session.nightStream, .reading)

        rig.strap.heartRate = { _ in nil }
        rig.sleep(5)
        XCTAssertEqual(rig.extraTime.begun, 2)
        XCTAssertTrue(rig.extraTime.isHeld)
        rig.strap.heartRate = { _ in 52 }
        rig.sleep(5)
        XCTAssertFalse(rig.extraTime.isHeld, "given back with the first reading")
    }

    /// Nothing can wake the app while a strap answers nothing at all. Whatever arrives next starts the stream first.
    func testAStrapThatAnswersNothingIsTakenUpAgainWithItsFirstWord() {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect(inBackground: true)
        session.startNightHeartRate()
        rig.sleep(60)
        rig.strap.heartRate = { _ in nil }
        rig.strap.losesReply = { _, _ in true }
        XCTAssertGreaterThan(rig.sleep(300), 200, "no extra time lasts that long")
        XCTAssertFalse(rig.strap.isStreaming, "without its keep-alive the stream has ended")

        rig.strap.heartRate = { _ in 50 }
        rig.strap.losesReply = nil
        let starts = rig.starts
        rig.link.deliver(rig.strap.ping())
        XCTAssertEqual(rig.sleep(10), 0)
        XCTAssertEqual(rig.strap.pingAnswers, 1)
        XCTAssertEqual(rig.starts, starts + 1)
        XCTAssertEqual(session.nightStream, .reading)
    }

    // MARK: The clock

    func testTheClockIsSentAgainWhenTheTimeZoneChanges() throws {
        rig.connect()
        XCTAssertEqual(rig.strap.timeSetCount, 1)
        rig.zone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        session.sendClockAgain()
        XCTAssertEqual(rig.strap.timeSetCount, 2)
        XCTAssertEqual(rig.strap.lastTimeSet?.last, 0xf4, "three hours behind, in quarter-hours")
        rig.transport.drain()
        XCTAssertTrue(session.clockSet)
        XCTAssertEqual(session.phase, .ready, "and nothing else of the setup")
    }

    func testTheNightChecksTheClockBeforeItStarts() throws {
        rig.zone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        rig.now = Date(timeIntervalSince1970: 1_792_886_400)       // 2026-10-25T00:00Z, an hour before summer time ends
        rig.connect()
        XCTAssertEqual(rig.strap.lastTimeSet?.last, 8)
        session.startNightHeartRate()
        session.stopNightHeartRate()
        XCTAssertEqual(rig.strap.timeSetCount, 1, "nothing has changed")

        rig.now = rig.now.addingTimeInterval(2 * 3600)
        session.startNightHeartRate()
        XCTAssertEqual(rig.strap.timeSetCount, 2, "the same zone, another offset")
        XCTAssertEqual(rig.strap.lastTimeSet?.last, 4)
        rig.pass(5)
        session.stopNightHeartRate()
        session.startNightHeartRate()
        XCTAssertEqual(rig.strap.timeSetCount, 2)
    }

    func testAClockChangeDuringASetupIsMadeUpForAtItsEnd() throws {
        rig.connect(settle: false)
        for _ in 0..<200 where rig.strap.timeSetCount == 0 { rig.transport.drain(1) }
        XCTAssertEqual(session.phase, .settingUp)
        rig.zone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        session.sendClockAgain()
        XCTAssertEqual(rig.strap.timeSetCount, 1, "its own turn is still going on")
        rig.transport.drain()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(rig.strap.timeSetCount, 2)
        XCTAssertEqual(rig.strap.lastTimeSet?.last, 36)
    }

    // MARK: The strap's own alarms

    func testTheAlarmHearsOfTheSetupReadAlsoWhenItComesLate() async {
        var early = 0
        rig.connect(settle: false)
        session.onSmartAlarmSetupRead = { early += 1 }
        rig.transport.drain()
        XCTAssertEqual(early, 1)

        rig.endProcess()
        rig.connect()
        var late = 0
        session.onSmartAlarmSetupRead = { late += 1 }
        XCTAssertEqual(late, 0, "a turn later: whoever listens may not be done yet")
        await rig.settle()
        XCTAssertEqual(late, 1)
        session.onSmartAlarmSetupRead = { late += 1 }
        await rig.settle()
        XCTAssertEqual(late, 1, "once per connection")
    }

    func testTheAlarmSeesTheEditorsEventsNextToTheOthers() {
        rig.connect()
        var other: [ZeppAlarmEditor.Event] = [], alarm: [ZeppAlarmEditor.Event] = []
        session.alarmEventObserver = { other.append($0) }
        session.smartAlarmEditorObserver = { alarm.append($0) }
        session.readAlarms()
        rig.transport.drain()
        XCTAssertEqual(alarm.count, 1)
        XCTAssertEqual(alarm, other)
    }
}

// MARK: - Logging in on a shared link

@MainActor
final class HelioSessionSmartAlarmLoginTests: XCTestCase {
    private var rig: StrapNightRig!
    private var session: HelioSession { rig.session }

    override func setUp() async throws { rig = StrapNightRig("login") }
    override func tearDown() async throws {
        rig.close()
        rig = nil
    }

    // MARK: A key this strap has accepted before

    func testAKnownKeyRefusedOnceIsTriedAgain() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1
        rig.connect()
        XCTAssertEqual(session.phase, .authenticating)
        rig.pass(1.75)
        XCTAssertEqual(rig.strap.loginCount, 0, "not at once: the other app would come back at the same moment")
        rig.pass(0.25)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(rig.keys.isRejected)
        XCTAssertNil(session.loginTrouble)
        XCTAssertTrue(rig.events.contains(.authenticated))
        XCTAssertFalse(rig.events.contains(.keyRefusedByStrap))
    }

    func testAKnownKeyRefusedInTheBackgroundIsNeverStoredAsRejected() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 3
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect(inBackground: true)
        XCTAssertTrue(rig.extraTime.isHeld, "a night without a login has no stream to keep the app awake")
        XCTAssertEqual(rig.sleep(10), 0)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(rig.keys.isRejected)
        XCTAssertFalse(rig.extraTime.isHeld)
    }

    /// A connect in front passes over straps that refuse the key. Not over the one that took it before.
    func testAKnownStrapIsNotPassedOverInTheSearch() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1
        rig.connect(settle: false)
        session.passesWrongKeyOn = true
        rig.transport.drain()
        XCTAssertFalse(rig.events.contains(.keyRefusedByStrap))
        rig.pass(2)
        XCTAssertEqual(session.phase, .ready)
    }

    func testAKnownKeyRefusedForGoodIsNeverGivenUp() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect()
        rig.pass(600)
        XCTAssertEqual(session.phase, .authenticating)
        XCTAssertFalse(rig.keys.isRejected)
        XCTAssertEqual(session.loginTrouble, .refused, "the screens say so")
        let tries = 1000 - rig.strap.loginsToRefuse
        XCTAssertGreaterThan(tries, 5)
        XCTAssertLessThan(tries, 15, "further and further apart")

        rig.strap.loginsToRefuse = 0
        XCTAssertTrue(rig.pass(atMost: HelioSession.longestLoginPause + 1) { self.session.phase == .ready })
        XCTAssertNil(session.loginTrouble)
    }

    /// The session never ends as busy over it. After a while the screens say that the strap is.
    func testAKnownKeyThatGetsNoAnswerIsTriedOnAndOn() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        rig.connect()
        rig.pass(45)
        XCTAssertNil(session.loginTrouble, "Zepp may just be logging in too")
        rig.pass(15)
        XCTAssertEqual(session.phase, .authenticating)
        XCTAssertEqual(session.loginTrouble, .unanswered)
        XCTAssertNil(session.busyReason)
        rig.strap.losesReply = nil
        XCTAssertTrue(rig.pass(atMost: 30) { self.session.phase == .ready })
        XCTAssertNil(session.loginTrouble)
    }

    /// By now the tries are minutes apart.
    func testOpeningTheAppTriesAtOnce() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect(inBackground: true)
        rig.pass(120)
        XCTAssertEqual(session.loginTrouble, .refused)
        let left = rig.strap.loginsToRefuse
        session.appDidBecomeActive()
        XCTAssertEqual(session.loginTrouble, .refused, "said until a login works")
        rig.transport.drain()
        XCTAssertEqual(rig.strap.loginsToRefuse, left - 1)
        XCTAssertEqual(session.loginTrouble, .refused)

        rig.strap.loginsToRefuse = 0
        session.appDidEnterBackground()
        session.appDidBecomeActive()
        rig.transport.drain()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(session.loginTrouble)
    }

    func testARejectionStoredForAnotherStrapDoesNotStopAKnownOne() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.keys.isRejected = true
        rig.connect()
        XCTAssertEqual(session.phase, .ready)
    }

    // MARK: Any other key: as it always was

    func testAnUnknownKeyIsRefusedForGood() {
        rig.strap.loginsToRefuse = 1
        rig.connect()
        XCTAssertEqual(session.phase, .keyRejected)
        XCTAssertTrue(rig.keys.isRejected)
        rig.pass(60)
        XCTAssertEqual(rig.strap.loginCount, 0, "never tried again")
    }

    func testAnUnknownKeyThatGetsNoAnswerIsBusy() {
        rig.keys.acceptedBy = "5B1E4C2A-0000-4000-8000-0000000000FF"     // another strap took it
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        rig.connect()
        rig.pass(HelioSession.authTimeout)
        XCTAssertEqual(session.phase, .strapBusy)
        XCTAssertEqual(session.busyReason, .authTimeout)
    }

    func testTheKeyCountsAsAcceptedAfterAnAnswerOnlyItCouldRead() {
        rig.connect()
        XCTAssertEqual(rig.keys.acceptedBy, StrapNightRig.strapID)
        XCTAssertFalse(session.motorNeedsLogin)
    }

    /// Zepp logs in while this app's own first login is on its way, and the strap's yes to Zepp looks like one to us.
    func testAnotherAppsYesIsNotOurs() {
        rig.connectWhileZeppLogsIn()
        rig.pass(20)                                     // setup's questions to the motor and the settings time out
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(rig.keys.acceptedBy, "nothing has shown that the key is good")
        XCTAssertTrue(session.motorNeedsLogin)

        XCTAssertTrue(session.startNightHeartRate(), "heart rate needs no login")
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 5)
        var works: Bool?
        session.logInAgain { works = $0 }
        rig.pass(3)
        XCTAssertEqual(works, true)
        XCTAssertEqual(rig.keys.acceptedBy, StrapNightRig.strapID)
        XCTAssertFalse(session.motorNeedsLogin)
    }

    // MARK: Again, on the live link

    func testLoggingInAgainDisturbsNothing() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        rig.zeppLogsInUnheard()
        var works: Bool?
        session.logInAgain { works = $0 }
        XCTAssertNil(works)
        XCTAssertEqual(session.phase, .ready)
        rig.pass(1)
        XCTAssertEqual(works, true)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(rig.strap.timeSetCount, 1, "no second setup")
        XCTAssertTrue(rig.strap.fetchStarts.isEmpty, "and no sync")
        XCTAssertEqual(rig.starts, 2, "the stream is started again, should the login have ended it")
        rig.pass(5)
        XCTAssertEqual(rig.readings.count, 11)
        XCTAssertEqual(session.nightStreamReport.logins, 1)
        XCTAssertFalse(rig.extraTime.isHeld)
        XCTAssertEqual(rig.strap.failures, [])
    }

    /// Two apps taking the strap back from each other would go on all night.
    func testZeppsLoginsAreCountedAndNotAnswered() {
        rig.connect()
        session.startNightHeartRate()
        rig.pass(5)
        for _ in 0..<3 {
            rig.link.zeppLogsIn()
            rig.pass(60)
        }
        XCTAssertEqual(session.nightStreamReport.otherLogins, 3)
        XCTAssertEqual(session.nightStreamReport.logins, 0)
        XCTAssertEqual(rig.strap.loginCount, 4)
        XCTAssertTrue(session.motorNeedsLogin)
        XCTAssertTrue(rig.link.zepp.isLoggedIn)
        XCTAssertEqual(rig.readings.count, 185, "heart rate goes on for both")
        XCTAssertEqual(rig.events.filter { $0 == .otherAppLoggedIn }.count, 3)
    }

    func testTwoLoginsAtTheSameMomentAreToldApart() {
        rig.connect()
        var works: Bool?
        session.logInAgain { works = $0 }
        rig.link.zeppLogsIn()                            // before the strap's answer to ours is read
        rig.pass(1)
        XCTAssertEqual(works, false, "its yes was Zepp's")
        XCTAssertTrue(session.motorNeedsLogin)

        works = nil
        session.logInAgain { works = $0 }
        rig.pass(1)
        XCTAssertNil(works, "after a pause")
        rig.pass(2)
        XCTAssertEqual(works, true)
    }

    func testAskedTwiceItLogsInOnce() {
        rig.connect()
        var heard: [Bool] = []
        session.logInAgain { heard.append($0) }
        session.logInAgain { heard.append($0) }
        rig.pass(1)
        XCTAssertEqual(heard, [true, true])
        XCTAssertEqual(rig.strap.loginCount, 2)
    }

    func testADroppedLinkAnswersWhoeverWaitsForALogin() {
        rig.connect()
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        var works: Bool?
        session.logInAgain { works = $0 }
        rig.pass(1)
        XCTAssertNil(works)
        rig.drop()
        XCTAssertEqual(works, false)
        XCTAssertFalse(rig.extraTime.isHeld)
        session.logInAgain { works = $0 }
        XCTAssertEqual(works, false, "at once: there is no link")
    }

    // MARK: Does a call work?

    func testACheckOnALiveLoginAsksOnce() async {
        rig.connect()
        let check = await rig.begin { await $0.checkCallWorks() }
        rig.pass(1)
        let works = await check.value
        XCTAssertTrue(works)
        XCTAssertEqual(rig.motor, [0x01, 0x01], "setup's question, and this one: it never vibrates")
        XCTAssertEqual(rig.strap.loginCount, 1)
    }

    func testACheckOnADeadLoginLogsIn() async {
        rig.connect()
        rig.zeppLogsInUnheard()
        let check = await rig.begin { await $0.checkCallWorks() }
        rig.pass(2.75)
        XCTAssertEqual(rig.strap.loginCount, 2, "nobody heard Zepp log in, so the silence has to tell")
        rig.pass(0.5)
        let works = await check.value
        XCTAssertTrue(works)
        XCTAssertEqual(rig.strap.loginCount, 3)
        XCTAssertFalse(session.motorNeedsLogin)
    }

    func testAStrapThatAnswersNothingAboutItsMotorIsSaidToBeDeaf() async {
        rig.connect()
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.findDevice }
        let check = await rig.begin { await $0.checkCallWorks() }
        rig.pass(30)
        let works = await check.value
        XCTAssertFalse(works)
        XCTAssertEqual(rig.strap.loginCount, 4, "three more tries")
    }

    func testTwoChecksShareOneAnswer() async {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(0.25)
        let first = await rig.begin { await $0.checkCallWorks() }
        let second = await rig.begin { await $0.checkCallWorks() }
        rig.pass(2)
        let answers = [await first.value, await second.value]
        XCTAssertEqual(answers, [true, true])
        XCTAssertEqual(rig.strap.loginCount, 3, "ours, Zepp's, and one for both")
    }

    func testACheckWithoutALinkIsFalse() async {
        rig.connect()
        rig.drop()
        let works = await session.checkCallWorks()
        XCTAssertFalse(works)
    }
}
