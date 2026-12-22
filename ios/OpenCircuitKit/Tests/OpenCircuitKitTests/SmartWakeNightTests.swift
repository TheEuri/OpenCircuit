import XCTest
@testable import OpenCircuitKit

final class SmartWakeNightTests: XCTestCase {
    private let deadline = Date(timeIntervalSinceReferenceDate: 820_000_800)
    private func occurrence(_ window: Int = 15) -> SmartWakeOccurrence {
        SmartWakeOccurrence(deadline: deadline, windowMinutes: window)
    }
    /// Seconds before the deadline.
    private func before(_ seconds: TimeInterval) -> Date { deadline.addingTimeInterval(-seconds) }

    /// One reading a second from `from` to `to` seconds before the deadline; returns the commands and when.
    private func listen(_ night: inout SmartWakeNight, from: Int, to: Int,
                        bpm: (Int) -> Int = { _ in 52 }) -> [(SmartWakeNight.Command, Int)] {
        stride(from: from, to: to, by: -1).compactMap { left in
            night.heartRate(bpm(left), at: before(TimeInterval(left))).map { ($0, left) }
        }
    }

    /// A quiet hour that ends in a jump `jumpAt` seconds before the deadline; the commands of the last stretch.
    private func called(jumpAt: Int, window: Int = 15) -> SmartWakeNight {
        var night = SmartWakeNight(occurrence: occurrence(window))
        for left in stride(from: jumpAt + 3000, to: 0, by: -1) {
            if night.heartRate(left > jumpAt ? 52 : 70, at: before(TimeInterval(left))) == .call { break }
        }
        return night
    }

    // MARK: The call

    func testAJumpInsideTheWindowCallsOnceWithinSeconds() throws {
        var night = SmartWakeNight(occurrence: occurrence())
        let commands = listen(&night, from: 3600, to: 500) { $0 > 600 ? 52 : 68 }
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?.0, .call)
        XCTAssertGreaterThan(try XCTUnwrap(commands.first?.1), 585)
        XCTAssertEqual(night.phase, .calling)
        XCTAssertEqual(night.morning.usualHeartRate, 52)
        XCTAssertGreaterThan(try XCTUnwrap(night.morning.risenHeartRate), 59)
        XCTAssertNil(night.morning.calledAt, "not until the strap answers")

        night.callAnswered(at: before(594))
        XCTAssertEqual(night.morning.calledAt, before(594))
        XCTAssertEqual(night.callEnded(at: before(540)), .end)
        XCTAssertEqual(night.phase, .over)
        XCTAssertEqual(night.morning.outcome, .calledEarly(at: before(594)))
        XCTAssertTrue(listen(&night, from: 500, to: 0) { $0 > 300 ? 52 : 90 }.isEmpty, "one call a night")
        XCTAssertNil(night.tick(at: deadline))
    }

    func testNothingCallsOutsideTheWindow() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertTrue(listen(&night, from: 3600, to: 901) { $0 > 1200 ? 52 : 75 }.isEmpty, "a jump before the window")
        var late = SmartWakeNight(occurrence: occurrence())
        XCTAssertTrue(listen(&late, from: 1800, to: 0) { $0 > 85 ? 52 : 75 }.isEmpty, "a jump right before the deadline")
        XCTAssertEqual(late.tick(at: deadline), .end)
        XCTAssertEqual(late.morning.outcome, .waited)
    }

    func testAWindowOfZeroNeverCalls() {
        var night = SmartWakeNight(occurrence: occurrence(0))
        XCTAssertTrue(listen(&night, from: 1800, to: 0) { $0 > 600 ? 52 : 90 }.isEmpty)
        XCTAssertEqual(night.tick(at: deadline), .end)
        XCTAssertEqual(night.morning.outcome, .deadlineOnly)
    }

    /// Set at 6:50 for 7:00: the person is awake, and their heart rate says so.
    func testNobodyIsCalledRightAfterMakingTheAlarm() {
        for (armedBefore, expected) in [(600, 0), (1800, 1), (2400, 1)] {
            var night = SmartWakeNight(occurrence: occurrence(), armedAt: before(TimeInterval(armedBefore)))
            let commands = listen(&night, from: 3600, to: 0) { $0 > 500 ? 52 : 80 }
            XCTAssertEqual(commands.count, expected, "made \(armedBefore) s before the deadline")
        }
    }

    func testAnUnansweredCallIsRecordedAndMayBeTriedAgainAfterAMinute() throws {
        var night = called(jumpAt: 800)
        XCTAssertEqual(night.phase, .calling)
        XCTAssertNil(night.callEnded(at: before(780)))
        XCTAssertEqual(night.phase, .listening)
        // The heart rate falls back and jumps again.
        let again = listen(&night, from: 779, to: 95) { $0 > 700 ? 52 : ($0 > 400 ? 53 : 75) }
        XCTAssertEqual(again.count, 1)
        XCTAssertLessThan(try XCTUnwrap(again.first?.1), 720)
        XCTAssertNil(night.callEnded(at: before(90)))
        XCTAssertEqual(night.tick(at: deadline), .end)
        XCTAssertEqual(night.morning.unansweredCalls, 2)
        XCTAssertEqual(night.morning.outcome, .couldNotFollow(.strapDidNotAnswer), "said, never hidden")
    }

    // MARK: The person

    func testBeingUpBeforeTheCallEndsTheNight() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertEqual(night.personIsAwake(at: before(1200)), .end)
        XCTAssertNil(night.personIsAwake(at: before(1100)))
        XCTAssertEqual(night.morning.confirmedAt, before(1200), "the first answer counts")
        XCTAssertEqual(night.morning.outcome, .wasUp(at: before(1200)))
        XCTAssertTrue(listen(&night, from: 900, to: 0) { $0 > 500 ? 52 : 80 }.isEmpty)
    }

    func testBeingUpDuringTheCallStopsItFirst() {
        var night = called(jumpAt: 700)
        night.callAnswered(at: before(690))
        XCTAssertEqual(night.personIsAwake(at: before(680)), .stopCall)
        XCTAssertEqual(night.callEnded(at: before(679)), .end)
        XCTAssertEqual(night.morning.outcome, .calledEarly(at: before(690)))
        XCTAssertEqual(night.morning.confirmedAt, before(680))
    }

    // MARK: Relaunches and long sleeps of the app

    func testARelaunchedNightDoesNotCallTwice() {
        var first = called(jumpAt: 700)
        first.callAnswered(at: before(690))
        var second = SmartWakeNight(occurrence: occurrence(), resuming: first.morning)
        XCTAssertEqual(second.phase, .over)
        XCTAssertTrue(listen(&second, from: 680, to: 0) { $0 > 300 ? 52 : 80 }.isEmpty)
    }

    func testARelaunchedNightKeepsListeningWhenNothingHappenedYet() {
        var first = SmartWakeNight(occurrence: occurrence())
        first.batteryRead(64)
        _ = listen(&first, from: 1000, to: 800)
        let second = SmartWakeNight(occurrence: occurrence(), resuming: first.morning)
        XCTAssertEqual(second.phase, .listening)
        XCTAssertEqual(second.morning.batteryAtStart, 64)
        XCTAssertEqual(second.morning.heardSeconds, first.morning.heardSeconds)
    }

    /// Ended and started again half a minute before the jump: with the kept readings it still sees it.
    func testKeptReadingsRebuildTheUsualHeartRate() {
        let kept = stride(from: 4000, to: 630, by: -1).map { (bpm: 52, at: before(TimeInterval($0))) }
        var night = SmartWakeNight(occurrence: occurrence())
        night.recall(kept)
        XCTAssertTrue(night.isReady)
        XCTAssertEqual(night.morning.heardSeconds, 0)
        XCTAssertEqual(listen(&night, from: 600, to: 100) { $0 > 590 ? 52 : 70 }.count, 1)
        var forgetful = SmartWakeNight(occurrence: occurrence())
        XCTAssertTrue(listen(&forgetful, from: 600, to: 500) { $0 > 590 ? 52 : 70 }.isEmpty)
    }

    /// Kept readings that hold a jump of their own, inside the window, still call nobody.
    func testKeptReadingsCallNobody() {
        var night = SmartWakeNight(occurrence: occurrence())
        night.recall(stride(from: 3000, to: 500, by: -1).map { (bpm: $0 > 600 ? 52 : 70, at: before(TimeInterval($0))) })
        XCTAssertEqual(night.phase, .listening)
    }

    func testARecordOfAnotherMorningIsNotResumed() {
        var other = SmartWakeMorning(deadline: deadline.addingTimeInterval(-86_400), windowMinutes: 15)
        other.calledAt = deadline.addingTimeInterval(-86_800)
        XCTAssertEqual(SmartWakeNight(occurrence: occurrence(), resuming: other).phase, .listening)
    }

    func testWakingUpLongAfterTheDeadlineJustEnds() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertNil(night.tick(at: before(1)))
        XCTAssertEqual(night.tick(at: deadline.addingTimeInterval(7200)), .end)
        XCTAssertNil(night.tick(at: deadline.addingTimeInterval(7201)))
        XCTAssertEqual(night.morning.outcome, .couldNotFollow(.notRunning))
    }

    func testACallFrozenPastTheDeadlineIsStopped() {
        var night = called(jumpAt: 120)
        XCTAssertEqual(night.phase, .calling)
        XCTAssertEqual(night.tick(at: deadline.addingTimeInterval(30)), .stopCall)
    }

    // MARK: What it can and can't say it saw

    func testCoverageCountsOnlyWhatWasHeardInTheWindow() {
        var night = SmartWakeNight(occurrence: occurrence())
        _ = listen(&night, from: 2000, to: 450)      // silent for the second half of the window
        XCTAssertEqual(night.morning.heardSeconds, 449, accuracy: 6)
        night.lost(.strapAway)
        XCTAssertEqual(night.tick(at: deadline), .end)
        XCTAssertEqual(night.morning.outcome, .couldNotFollow(.strapAway))
    }

    func testASilenceIsNotCountedAsHeard() {
        var night = SmartWakeNight(occurrence: occurrence())
        _ = night.heartRate(52, at: before(899))
        _ = night.heartRate(52, at: before(100))
        XCTAssertLessThanOrEqual(night.morning.heardSeconds, 6)
    }

    func testAProblemIsForgottenWhenReadingsComeBack() {
        var night = SmartWakeNight(occurrence: occurrence())
        night.lost(.noHeartRate)
        _ = listen(&night, from: 1000, to: 0)
        XCTAssertNil(night.morning.problem)
        XCTAssertEqual(night.tick(at: deadline), .end)
        XCTAssertEqual(night.morning.outcome, .waited)
        XCTAssertEqual(night.morning.coverage, 1, accuracy: 0.02)
    }

    func testAMorningSurvivesBeingSaved() throws {
        var night = called(jumpAt: 1700, window: 30)
        night.callAnswered(at: before(1690))
        night.batteryRead(80)
        XCTAssertNotNil(night.morning.calledAt)
        XCTAssertEqual(try JSONDecoder().decode(SmartWakeMorning.self, from: JSONEncoder().encode(night.morning)), night.morning)
    }

    // MARK: The last hour, minute by minute

    func testEachMinuteOfTheLastHourKeepsItsMean() {
        var night = SmartWakeNight(occurrence: occurrence())
        // 50 in odd minutes before the deadline, 60 in even ones; nothing between 20 and 10 minutes before.
        for left in stride(from: 4000, to: 0, by: -1) where !(600..<1200).contains(left) {
            _ = night.heartRate((left / 60) % 2 == 0 ? 60 : 50, at: before(TimeInterval(left)))
        }
        let minutes = night.morning.minutes
        XCTAssertEqual(minutes.count, 60)
        XCTAssertEqual(minutes.last, 60, "the minute right before the deadline")
        XCTAssertEqual(minutes[58], 50)
        XCTAssertEqual(minutes[0], 50, "an hour before")
        XCTAssertEqual(Array(minutes[41...48]), Array(repeating: 0, count: 8), "a silence stays a silence")
    }

    func testTheMinutesEndWithTheCall() {
        var night = called(jumpAt: 700)
        night.callAnswered(at: before(690))
        _ = night.callEnded(at: before(640))
        _ = listen(&night, from: 600, to: 0)
        XCTAssertGreaterThan(night.morning.minutes[48], 0)
        XCTAssertEqual(Array(night.morning.minutes[50...]), Array(repeating: 0, count: 10))
    }

    func testKeptReadingsRebuildTheMinutes() {
        let kept = stride(from: 5400, to: 1800, by: -1).map { (bpm: 54, at: before(TimeInterval($0))) }
        var night = SmartWakeNight(occurrence: occurrence())
        night.recall(kept)
        XCTAssertEqual(night.morning.minutes.filter { $0 == 54 }.count, 30)
        var odd = SmartWakeNight(occurrence: occurrence())
        _ = odd.heartRate(255, at: before(30))
        XCTAssertTrue(odd.morning.minutes.isEmpty, "255 is no heart rate")
    }

    // MARK: Real nights

    private struct Golden: Decodable {
        struct Case: Decodable { let t: [Double]; let bpm: [Int]; let prazo: Double; let janela: Double; let disparo: Double? }
        let casos: [Case]
    }

    /// The whole night machine on the detector's golden nights: it calls exactly when the reference says.
    func testRealNightsCallWhenTheReferenceSays() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "wake-moment-golden", withExtension: "json"))
        for item in try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url)).casos {
            let start = deadline.addingTimeInterval(-item.prazo)
            var night = SmartWakeNight(occurrence: SmartWakeOccurrence(deadline: deadline, windowMinutes: Int(item.janela / 60)))
            let called = zip(item.t, item.bpm).first { night.heartRate($0.1, at: start.addingTimeInterval($0.0)) == .call }
            let expected = item.disparo.flatMap { $0 <= item.prazo - SmartWakeOccurrence.quietBeforeDeadline ? $0 : nil }
            XCTAssertEqual(called?.0, expected)
        }
    }
}
