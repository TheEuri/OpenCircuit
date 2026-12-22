import Foundation

/// The night's own record as text: one line for each reading and each event, so a file cut off half way
/// still reads. It stays on the iPhone unless the person shares it.
///
/// It serves two purposes: an app iOS ended during the night gets back what is usual for this person
/// (`SmartWakeNight.recall`), and a morning that went wrong can be looked into.
public enum SmartWakeNightLog {
    /// Tenths of a second: two readings never share a time.
    public static func line(bpm: Int, at time: Date) -> String {
        "h \(stamp(time)) \(bpm)\n"
    }

    /// - Parameter event: machine text, one line.
    public static func line(event: String, at time: Date) -> String {
        "e \(stamp(time)) \(event.replacingOccurrences(of: "\n", with: " "))\n"
    }

    /// The readings from `start` on, in the order they were written. A line that makes no sense is skipped.
    public static func readings(in text: String, since start: Date) -> [(bpm: Int, at: Date)] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == "h", let seconds = Double(parts[1]), let bpm = Int(parts[2]),
                  seconds >= start.timeIntervalSince1970 else { return nil }
            return (bpm, Date(timeIntervalSince1970: seconds))
        }
    }

    private static func stamp(_ time: Date) -> String {
        let tenths = Int((time.timeIntervalSince1970 * 10).rounded())
        return "\(tenths / 10).\(tenths % 10)"
    }
}
