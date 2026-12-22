import Foundation

/// The iPhone's alarm sound where iOS has no alarms for other apps (before iOS 26). A notification's usual sound is
/// over in a second or two, which wakes nobody.
///
/// Square waves of 400 and 520 Hz woke sleepers at lower volumes than higher or purer sounds (Bruck 2009,
/// `docs/SMART_WAKE.md`), so these are two notes at those pitches, with a square wave's overtones and at full volume from the
/// start. The little figure they play is OpenCircuit's own: the study played single tones.
public enum SmartWakeTone {
    public static let sampleRate = 22_050
    /// iOS plays its default sound instead of one that lasts longer than 30 seconds.
    public static let length: TimeInterval = 29

    struct Note: Equatable {
        /// Seconds into the figure.
        let start: TimeInterval
        let length: TimeInterval
        /// In hertz.
        let pitch: Double
    }

    static let low = 392.0, high = 523.25
    /// Four notes and a rest. People mostly wake to the start of a sound, so it keeps starting again.
    static let figure = [Note(start: 0, length: 0.34, pitch: high), Note(start: 0.5, length: 0.34, pitch: low),
                         Note(start: 1, length: 0.34, pitch: high), Note(start: 1.5, length: 0.6, pitch: high)]
    static let figureLength: TimeInterval = 2.9

    /// One channel, from -1 to 1.
    static func samples() -> [Double] {
        let rate = Double(sampleRate)
        var figureSamples = [Double](repeating: 0, count: Int(figureLength * rate))
        for note in figure {
            let first = Int(note.start * rate), count = Int(note.length * rate)
            for index in 0..<count {
                let time = Double(index) / rate
                figureSamples[first + index] = wave(note.pitch, at: time) * envelope(at: time, of: note.length)
            }
        }
        let peak = figureSamples.map(abs).max() ?? 1
        let scaled = figureSamples.map { $0 / peak * 0.97 }
        return (0..<Int(length * rate)).map { scaled[$0 % scaled.count] }
    }

    /// A square wave from its own overtones, so that nothing above what the file can hold folds back as noise.
    private static func wave(_ pitch: Double, at time: TimeInterval) -> Double {
        var sum = 0.0, overtone = 1.0
        while pitch * overtone < 9_000 {
            sum += sin(2 * .pi * pitch * overtone * time) / overtone
            overtone += 2
        }
        return sum
    }

    /// No click at either end of a note.
    private static func envelope(at time: TimeInterval, of length: TimeInterval) -> Double {
        min(1, time / 0.008, (length - time) / 0.05)
    }

    /// A WAV file: 16 bits, one channel.
    public static func wav() -> Data {
        let sound = samples()
        var file = Data()
        func append<Number: FixedWidthInteger>(_ number: Number) { withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) } }
        let bytes = UInt32(sound.count * 2)
        file.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        file.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        file.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in sound { append(Int16(sample * Double(Int16.max))) }
        return file
    }
}
