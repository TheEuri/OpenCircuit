import XCTest
@testable import OpenCircuitKit

final class WakeMomentDetectorTests: XCTestCase {
    // MARK: Against the reference

    /// Eight stretches of real nights, with the answer worked out by two other implementations (the
    /// Python one the rule was measured with, and a second one written from the description alone).
    private struct Golden: Decodable {
        struct Case: Decodable {
            let pessoa: String
            let t: [Double]
            let bpm: [Int]
            let prazo: Double
            let janela: Double
            let disparo: Double?
            let salto: Double?
            let limiar: Double?
        }
        let fonte: String
        let casos: [Case]
    }

    func testEveryRealNightAgreesWithTheReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "wake-moment-golden", withExtension: "json"))
        let golden = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
        XCTAssertTrue(golden.fonte.contains("10.13026/hmhs-py35"), "the data's licence asks for its credit")
        XCTAssertEqual(golden.casos.count, 8)
        XCTAssertEqual(golden.casos.filter { $0.disparo == nil }.count, 2)
        for night in golden.casos {
            var detector = WakeMomentDetector()
            var found: WakeMomentDetector.Assessment?
            for (time, bpm) in zip(night.t, night.bpm) {
                let assessment = detector.add(bpm: bpm, at: time)
                if found == nil, assessment.isWakeMoment, time >= night.prazo - night.janela, time < night.prazo {
                    found = assessment
                }
            }
            XCTAssertEqual(found?.time, night.disparo, night.pessoa)
            if let found, let jump = night.salto, let threshold = night.limiar {
                XCTAssertEqual(try XCTUnwrap(found.jump), jump, accuracy: 0.001, night.pessoa)
                XCTAssertEqual(found.threshold, threshold, accuracy: 0.001, night.pessoa)
            }
        }
    }

    // MARK: What fires and what doesn't

    /// Feeds one reading a second and returns the times called a wake moment.
    private func moments(_ detector: inout WakeMomentDetector, from start: Int = 0, seconds: Int,
                         bpm: (Int) -> Int) -> [Int] {
        (start..<(start + seconds)).filter { detector.add(bpm: bpm($0), at: TimeInterval($0)).isWakeMoment }
    }

    func testAFlatNightNeverFires() {
        var detector = WakeMomentDetector()
        XCTAssertEqual(moments(&detector, seconds: 2 * 3600) { _ in 52 }, [])
        XCTAssertEqual(detector.lastAssessment?.jump, 0)
        XCTAssertEqual(detector.readingsHeld, 5401, "an hour and a half of readings, however long the night")
    }

    func testASlowDriftNeverFires() {
        var detector = WakeMomentDetector()
        XCTAssertEqual(moments(&detector, seconds: 1800) { _ in 52 }, [])
        XCTAssertEqual(moments(&detector, from: 1800, seconds: 600) { 52 + ($0 - 1800) * 12 / 600 }, [])
    }

    func testAJumpFiresWithinSeconds() throws {
        var detector = WakeMomentDetector()
        let fired = moments(&detector, seconds: 660) { $0 < 600 ? 52 : 67 }
        XCTAssertLessThanOrEqual(try XCTUnwrap(fired.first), 615)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(fired.first), 600)
    }

    func testOneWildReadingIsNotAJump() {
        var detector = WakeMomentDetector()
        XCTAssertEqual(moments(&detector, seconds: 1800) { $0 == 1500 ? 112 : 52 }, [])
    }

    func testARestlessSleeperNeedsABiggerJump() throws {
        var still = WakeMomentDetector(), restless = WakeMomentDetector()
        _ = moments(&still, seconds: 3600) { _ in 52 }
        // Swings of up to 2 bpm that last longer than the ten seconds "now" averages over.
        let swing = [0, 2, -2, 1, -1, 2, 0, -2, 1, -1]
        _ = moments(&restless, seconds: 3600) { 52 + swing[($0 / 20) % swing.count] }
        XCTAssertEqual(try XCTUnwrap(still.lastAssessment).threshold, 8)
        XCTAssertGreaterThan(try XCTUnwrap(restless.lastAssessment).threshold, 8)
        XCTAssertLessThanOrEqual(try XCTUnwrap(restless.lastAssessment).threshold, 12)
    }

    // MARK: Not enough data

    func testNothingIsJudgedBeforeThereIsABaseline() {
        var detector = WakeMomentDetector()
        XCTAssertFalse(detector.isReady)
        XCTAssertEqual(moments(&detector, seconds: 200) { $0 < 100 ? 50 : 120 }, [])
        XCTAssertFalse(detector.isReady)
        _ = moments(&detector, from: 200, seconds: 20) { _ in 120 }
        XCTAssertTrue(detector.isReady)
    }

    func testTheThresholdStaysAtItsHighestUntilThereIsHistory() throws {
        var detector = WakeMomentDetector()
        _ = moments(&detector, seconds: 1200) { _ in 52 }
        XCTAssertEqual(try XCTUnwrap(detector.lastAssessment).threshold, 12)
        _ = moments(&detector, from: 1200, seconds: 120) { _ in 52 }
        XCTAssertEqual(try XCTUnwrap(detector.lastAssessment).threshold, 8)
    }

    func testAfterALongSilenceTheBaselineIsBuiltAgain() {
        var detector = WakeMomentDetector()
        _ = moments(&detector, seconds: 900) { _ in 52 }
        XCTAssertTrue(detector.isReady)
        // Ten minutes without a reading, then a much faster heart: nothing recent to compare it with.
        XCTAssertEqual(moments(&detector, from: 1500, seconds: 200) { _ in 75 }, [])
        XCTAssertFalse(detector.isReady)
        _ = moments(&detector, from: 1700, seconds: 60) { _ in 75 }
        XCTAssertTrue(detector.isReady)
    }

    // MARK: Bad input

    func testBadReadingsChangeNothing() {
        var detector = WakeMomentDetector()
        _ = moments(&detector, seconds: 600) { _ in 52 }
        let before = detector.lastAssessment
        for (bpm, time) in [(0, 600), (255, 601), (120, 599), (120, 10), (120, TimeInterval.nan), (120, .infinity)] {
            XCTAssertFalse(detector.add(bpm: bpm, at: time).isWakeMoment)
            XCTAssertEqual(detector.lastAssessment, before)
        }
        XCTAssertEqual(detector.add(bpm: 52, at: 602).jump, 0)
    }

    func testABadFirstReadingIsHarmless() {
        var detector = WakeMomentDetector()
        XCTAssertFalse(detector.add(bpm: 0, at: 0).isWakeMoment)
        XCTAssertNil(detector.lastAssessment)
        XCTAssertNil(detector.add(bpm: 60, at: 1).jump)
    }

    func testResetForgetsTheNight() {
        var detector = WakeMomentDetector()
        _ = moments(&detector, seconds: 1800) { _ in 52 }
        detector.reset()
        XCTAssertNil(detector.lastAssessment)
        XCTAssertFalse(detector.isReady)
        XCTAssertEqual(detector.add(bpm: 60, at: 5).threshold, 12)
    }
}
