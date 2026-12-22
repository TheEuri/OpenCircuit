import XCTest
import OpenCircuitKit
@testable import OpenCircuit

/// The night's heart-rate stream without a session: what keeps it going, what a silence leads to, and what the
/// alarm is told.
final class StrapNightHeartRateTests: XCTestCase {
    private var night = StrapNightHeartRate()

    /// Seconds after bedtime.
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_789_941_600 + seconds) }

    private func start() {
        night.want()
        night.started(now: at(0))
    }

    /// A tick every second, without a frame. What it asked for, apart from the keep-alive.
    private func silence(from first: Int, to last: Int) -> [String] {
        (first...last).flatMap { second in
            night.tick(now: at(TimeInterval(second))).filter { $0 != .keepRunning }.map { "\(second) \($0)" }
        }
    }

    func testTheKeepAliveGoesOutOnceASecondFromATickOrAFrame() {
        start()
        XCTAssertEqual(night.tick(now: at(0.25)), [.keepRunning], "right after the start")
        XCTAssertEqual(night.tick(now: at(0.5)), [])
        XCTAssertEqual(night.frame(hasReading: true, now: at(1)), [], "not a quarter of a second early")
        XCTAssertEqual(night.tick(now: at(1.25)), [.keepRunning])
        XCTAssertEqual(night.frame(hasReading: true, now: at(2.2)), [.keepRunning], "close enough")
        XCTAssertEqual(night.frame(hasReading: false, now: at(3.2)), [.keepRunning], "also without a reading")
    }

    func testNothingIsAskedForWhenItDoesNotRun() {
        XCTAssertEqual(night.tick(now: at(10)), [])
        night.want()
        XCTAssertEqual(night.tick(now: at(20)), [])
        XCTAssertEqual(night.frame(hasReading: true, now: at(21)), [])
        XCTAssertEqual(night.report, StrapNightStreamReport())
    }

    func testASilenceStartsTheStreamAndAsksForTheBatteryInTurn() {
        start()
        _ = night.frame(hasReading: true, now: at(1))
        XCTAssertEqual(silence(from: 2, to: 32),
                       ["3 holdAwake", "4 startAgain", "7 askBattery", "12 startAgain", "17 askBattery", "22 startAgain",
                        "27 askBattery", "32 startAgain"])
        XCTAssertEqual(night.state, .silent(since: at(1)))
        XCTAssertEqual(night.report.restarts, 4)

        night.extraTimeEnded()
        XCTAssertEqual(silence(from: 33, to: 53),
                       ["37 askBattery", "42 startAgain", "42 askBattery", "47 askBattery", "52 startAgain", "52 askBattery"],
                       "without extra time every try asks for an answer, and it isn't asked for twice")

        XCTAssertEqual(night.frame(hasReading: true, now: at(54)), [.keepRunning], "there is no extra time left to give back")
        XCTAssertEqual(night.state, .reading)
        XCTAssertEqual(night.report.longestSilence, 53)
        XCTAssertEqual(silence(from: 55, to: 57), ["56 holdAwake", "57 startAgain"], "the next silence begins afresh")
        XCTAssertEqual(night.frame(hasReading: true, now: at(58)), [.letGo, .keepRunning])
    }

    func testAStreamThatNeverSentAnythingIsASilenceToo() {
        start()
        XCTAssertEqual(silence(from: 1, to: 3), ["2 holdAwake", "3 startAgain"])
        XCTAssertEqual(night.state, .silent(since: at(0)))
    }

    /// After a suspension the strap has long ended the stream: the first thing to do is to start it.
    func testTheFirstTickAfterASuspensionStartsTheStream() {
        start()
        _ = night.frame(hasReading: true, now: at(1))
        XCTAssertEqual(silence(from: 2, to: 8), ["3 holdAwake", "4 startAgain", "7 askBattery"])
        XCTAssertEqual(silence(from: 60, to: 60), ["60 startAgain"], "a second one, although the battery's turn came next")
        XCTAssertEqual(silence(from: 61, to: 62), ["61 askBattery"])
    }

    func testFramesWithoutAReadingAreReportedAndNothingElse() {
        start()
        _ = night.frame(hasReading: true, now: at(1))
        for second in 2...60 {
            XCTAssertEqual(night.tick(now: at(TimeInterval(second) - 0.5)).filter { $0 != .keepRunning }, [])
            _ = night.frame(hasReading: false, now: at(TimeInterval(second)))
            if second < 5 { XCTAssertEqual(night.state, .reading, "a missed beat or two is nothing") }
        }
        XCTAssertEqual(night.state, .noReading(since: at(2)))
        XCTAssertEqual(night.report.restarts, 0)
        _ = night.frame(hasReading: true, now: at(61))
        XCTAssertEqual(night.state, .reading)
        XCTAssertEqual(night.report, StrapNightStreamReport(readings: 2, longestSilence: 60))
    }

    func testTheBatteryIsReadAgainEveryHalfHour() {
        start()
        var asked: [Int] = []
        for second in 1...4000 {
            _ = night.frame(hasReading: true, now: at(TimeInterval(second)))
            if night.tick(now: at(TimeInterval(second) + 0.5)).contains(.askBattery) { asked.append(second) }
        }
        XCTAssertEqual(asked, [1800, 3600])
        XCTAssertEqual(night.report.restarts, 0)
    }

    /// The phone's clock can be set back in the night (a network correction, not a time zone).
    func testAClockSetBackStopsNothing() {
        start()
        for second in 1...10 { _ = night.frame(hasReading: true, now: at(TimeInterval(second))) }
        var kept = 0
        for second in 1...60 {
            let now = at(TimeInterval(second) - 3600)
            if night.frame(hasReading: true, now: now).contains(.keepRunning) { kept += 1 }
        }
        XCTAssertGreaterThanOrEqual(kept, 58)
        XCTAssertEqual(night.state, .reading)
        XCTAssertLessThanOrEqual(night.report.longestSilence, 1)
    }

    func testWhatTheAlarmIsTold() {
        XCTAssertEqual(night.state, .off)
        night.want()
        XCTAssertEqual(night.state, .waiting)
        night.started(now: at(0))
        XCTAssertEqual(night.state, .starting)
        _ = night.frame(hasReading: false, now: at(1))
        XCTAssertEqual(night.state, .starting, "a strap that has just begun to measure")
        _ = night.frame(hasReading: true, now: at(2))
        XCTAssertEqual(night.state, .reading)
        XCTAssertEqual(night.paused(), [])
        XCTAssertEqual(night.state, .waiting, "a sync or a workout has the strap")
        night.started(now: at(100))
        XCTAssertEqual(night.state, .starting)
        _ = night.frame(hasReading: true, now: at(101))
        XCTAssertEqual(night.report.longestSilence, 0, "a pause isn't a silence")
        _ = night.paused()
        night.withdraw()
        XCTAssertEqual(night.state, .off)
    }

    func testAPauseGivesTheExtraTimeBack() {
        start()
        XCTAssertEqual(silence(from: 1, to: 2), ["2 holdAwake"])
        XCTAssertEqual(night.paused(), [.letGo])
        XCTAssertEqual(night.paused(), [])
    }
}

/// One allowance of extra time from iOS, shared by everything that needs it.
@MainActor
final class StrapExtraTimeTests: XCTestCase {
    private var begun = 0
    private var ended: [Int] = []
    private var expire: (@MainActor () -> Void)?
    private var given = true

    private func make() -> StrapExtraTime {
        StrapExtraTime(StrapExtraTime.Source(
            begin: { [unowned self] expired in
                self.begun += 1
                self.expire = expired
                return self.given ? self.begun : nil
            },
            end: { [unowned self] token in self.ended.append(token) }))
    }

    func testOneAllowanceServesEveryReason() {
        let time = make()
        XCTAssertTrue(time.hold(.call))
        XCTAssertTrue(time.hold(.login))
        XCTAssertTrue(time.hold(.call), "asked for twice, held once")
        XCTAssertEqual(begun, 1)
        time.letGo(.call)
        XCTAssertEqual(ended, [], "the login still needs it")
        time.letGo(.login)
        XCTAssertEqual(ended, [1])
        time.letGo(.login)
        XCTAssertEqual(ended, [1])
    }

    func testWhenIosEndsItEverybodyHearsAndItIsGivenBackFirst() {
        let time = make()
        var told = 0
        time.hold(.silence) { [unowned self] in
            told += 1
            XCTAssertEqual(self.ended, [1], "iOS terminates an app that keeps it")
        }
        expire?()
        XCTAssertEqual(told, 1)
        XCTAssertFalse(time.hold(.silence), "the same silence gets no more")
        XCTAssertEqual(begun, 1)
        XCTAssertTrue(time.hold(.call), "a call that starts later asks again")
        XCTAssertEqual(begun, 2)
        time.letGoOfAll()
        XCTAssertEqual(ended, [1, 2])
    }

    func testNoneGivenIsSaid() {
        given = false
        let time = make()
        XCTAssertFalse(time.hold(.silence))
        time.letGo(.silence)
        XCTAssertEqual(ended, [])
    }
}
