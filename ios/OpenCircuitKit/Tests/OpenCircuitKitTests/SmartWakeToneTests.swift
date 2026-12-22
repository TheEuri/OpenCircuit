import XCTest
@testable import OpenCircuitKit

final class SmartWakeToneTests: XCTestCase {
    private let samples = SmartWakeTone.samples()
    private var rate: Double { Double(SmartWakeTone.sampleRate) }

    /// How strong one frequency is in a stretch of the sound.
    private func strength(of frequency: Double, from start: Double, to end: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        for index in Int(start * rate)..<Int(end * rate) {
            let angle = 2 * Double.pi * frequency * Double(index) / rate
            real += samples[index] * cos(angle)
            imaginary += samples[index] * sin(angle)
        }
        return (real * real + imaginary * imaginary).squareRoot() / ((end - start) * rate)
    }

    func testItFitsWhatIOSPlays() {
        XCTAssertLessThan(Double(samples.count) / rate, 30, "anything longer plays as the default sound")
        XCTAssertGreaterThan(Double(samples.count) / rate, 25)
        XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 2, 1)
    }

    func testItIsAtFullVolumeAtOnce() {
        XCTAssertGreaterThan(samples[..<Int(0.05 * rate)].map(abs).max() ?? 0, 0.9)
    }

    /// The pitches and the overtones that woke sleepers most easily: a square wave has the odd ones only.
    func testItsNotesAreLowAndRich() {
        for (note, start) in [(SmartWakeTone.high, 0.05), (SmartWakeTone.low, 0.55), (SmartWakeTone.high, 1.55)] {
            let base = strength(of: note, from: start, to: start + 0.2)
            XCTAssertGreaterThan(base, 0.2)
            XCTAssertEqual(strength(of: note * 3, from: start, to: start + 0.2) / base, 1 / 3, accuracy: 0.05)
            XCTAssertLessThan(strength(of: note * 2, from: start, to: start + 0.2) / base, 0.05)
        }
    }

    func testItKeepsStartingAgain() {
        let rests = stride(from: 0.0, to: 28.5, by: 0.05).filter { time in
            samples[Int(time * rate)..<Int((time + 0.05) * rate)].allSatisfy { abs($0) < 0.001 }
        }
        XCTAssertGreaterThan(rests.count, 100, "it isn't one long tone")
        XCTAssertGreaterThan(samples[Int(29 * rate - 2.9 * rate)...].map(abs).max() ?? 0, 0.9, "it goes on to the end")
    }

    func testTheFileIsAWav() {
        let file = SmartWakeTone.wav()
        XCTAssertEqual(file.count, 44 + samples.count * 2)
        XCTAssertEqual(String(decoding: file[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: file[8..<16], as: UTF8.self), "WAVEfmt ")
        XCTAssertEqual(String(decoding: file[36..<40], as: UTF8.self), "data")
        let size = file[40..<44].reversed().reduce(0) { $0 << 8 | Int($1) }
        XCTAssertEqual(size, samples.count * 2)
    }
}
