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

    // MARK: The call

    func testAJumpInsideTheWindowCallsOnceWithinSeconds() throws {
        var night = SmartWakeNight(occurrence: occurrence())
        let commands = listen(&night, from: 3600, to: 500) { $0 > 600 ? 52 : 68 }
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?.0, .call)
        XCTAssertGreaterThan(try XCTUnwrap(commands.first?.1), 585)
        XCTAssertEqual(night.phase, .calling)
        XCTAssertEqual(night.morning.reason, .heartRate)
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
        XCTAssertNil(night.strapSaidAwake(at: before(300)))
        XCTAssertEqual(night.tick(at: deadline), .end)
        XCTAssertEqual(night.morning.outcome, .deadlineOnly)
    }

    func testTheStrapsOwnReportCallsInsideTheWindowOnly() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertNil(night.strapSaidAwake(at: before(1000)))
        XCTAssertEqual(night.strapSaidAwake(at: before(700)), .call)
        XCTAssertNil(night.strapSaidAwake(at: before(699)), "already calling")
        XCTAssertEqual(night.morning.reason, .strapSaidAwake)
    }

    func testAnUnansweredCallIsRecordedAndMayBeTriedAgainAfterAMinute() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertEqual(night.strapSaidAwake(at: before(800)), .call)
        XCTAssertNil(night.callEnded(at: before(790)))
        XCTAssertEqual(night.phase, .listening)
        XCTAssertNil(night.strapSaidAwake(at: before(760)), "too soon")
        XCTAssertEqual(night.strapSaidAwake(at: before(730)), .call)
        XCTAssertNil(night.callEnded(at: before(720)))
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
        XCTAssertNil(night.strapSaidAwake(at: before(700)))
    }

    func testBeingUpDuringTheCallStopsItFirst() {
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertEqual(night.strapSaidAwake(at: before(700)), .call)
        night.callAnswered(at: before(699))
        XCTAssertEqual(night.personIsAwake(at: before(690)), .stopCall)
        XCTAssertEqual(night.callEnded(at: before(689)), .end)
        XCTAssertEqual(night.morning.outcome, .calledEarly(at: before(699)))
        XCTAssertEqual(night.morning.confirmedAt, before(690))
    }

    // MARK: Relaunches and long sleeps of the app

    func testARelaunchedNightDoesNotCallTwice() {
        var first = SmartWakeNight(occurrence: occurrence())
        XCTAssertEqual(first.strapSaidAwake(at: before(700)), .call)
        first.callAnswered(at: before(699))
        var second = SmartWakeNight(occurrence: occurrence(), resuming: first.morning)
        XCTAssertEqual(second.phase, .over)
        XCTAssertNil(second.strapSaidAwake(at: before(600)))
    }

    func testARelaunchedNightKeepsListeningWhenNothingHappenedYet() {
        var first = SmartWakeNight(occurrence: occurrence())
        first.batteryRead(64)
        _ = listen(&first, from: 1000, to: 800)
        var second = SmartWakeNight(occurrence: occurrence(), resuming: first.morning)
        XCTAssertEqual(second.phase, .listening)
        XCTAssertEqual(second.morning.batteryAtStart, 64)
        XCTAssertEqual(second.morning.heardSeconds, first.morning.heardSeconds)
        XCTAssertEqual(second.strapSaidAwake(at: before(600)), .call)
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
        var night = SmartWakeNight(occurrence: occurrence())
        XCTAssertEqual(night.strapSaidAwake(at: before(100)), .call)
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
        var night = SmartWakeNight(occurrence: occurrence(30))
        XCTAssertEqual(night.strapSaidAwake(at: before(1700)), .call)
        night.callAnswered(at: before(1699))
        night.batteryRead(80)
        var morning = night.morning
        morning.feeling = 4
        XCTAssertEqual(try JSONDecoder().decode(SmartWakeMorning.self, from: JSONEncoder().encode(morning)), morning)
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
