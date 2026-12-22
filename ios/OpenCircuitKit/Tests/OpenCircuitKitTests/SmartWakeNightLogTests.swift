import XCTest
@testable import OpenCircuitKit

final class SmartWakeNightLogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_766_400_000)

    func testReadingsComeBackInOrder() {
        var text = SmartWakeNightLog.line(event: "night started\nby a wake", at: start)
        for second in 0..<5 {
            text += SmartWakeNightLog.line(bpm: 50 + second, at: start.addingTimeInterval(TimeInterval(second) + 0.44))
        }
        XCTAssertEqual(text.split(separator: "\n").count, 6, "one line each")
        let all = SmartWakeNightLog.readings(in: text, since: start)
        XCTAssertEqual(all.map(\.bpm), [50, 51, 52, 53, 54])
        XCTAssertEqual(all[0].at.timeIntervalSince(start), 0.4, accuracy: 0.001)
        XCTAssertEqual(SmartWakeNightLog.readings(in: text, since: start.addingTimeInterval(3)).map(\.bpm), [53, 54])
    }

    func testAFileCutOffHalfWayStillReads() {
        let whole = SmartWakeNightLog.line(bpm: 50, at: start) + SmartWakeNightLog.line(bpm: 51, at: start.addingTimeInterval(1))
        XCTAssertEqual(SmartWakeNightLog.readings(in: String(whole.dropLast(5)), since: start).map(\.bpm), [50])
        XCTAssertEqual(SmartWakeNightLog.readings(in: "h x 50\nh 1766400001.0\n\nnonsense\nh 1766400002.0 51 9\nh 1766400003.0 52\n",
                                                  since: start).map(\.bpm), [52])
    }
}
