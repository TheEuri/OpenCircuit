import Foundation
import OpenCircuitKit

/// What is kept about the nights: the record of the one in progress, the last mornings, and for a week each
/// night's own file with its readings and events. No server gets any of it. The files stay out of the iPhone's
/// backups; the mornings are among the app's settings, which are part of them.
@MainActor
final class SmartAlarmNights {
    static let tonightKey = "smartAlarm.tonight.v1"
    static let expectedKey = "smartAlarm.expected.v1"
    static let morningsKey = "smartAlarm.mornings.v1"
    static let morningsKept = 60
    static let filesKept = 7
    /// Lines wait in memory this long: an app that is ended loses at most half a minute.
    private static let linesHeld = 30

    private let defaults: UserDefaults
    private let folder: URL
    private var file: URL?
    private var held = ""
    private var heldLines = 0

    init(defaults: UserDefaults = .standard, folder: URL? = nil) {
        self.defaults = defaults
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "SmartAlarm", directoryHint: .isDirectory)
    }

    // MARK: Records

    /// Tonight's record so far: how an app that iOS ended knows whether it called already.
    var tonight: SmartWakeMorning? {
        get { defaults.data(forKey: Self.tonightKey).flatMap { try? JSONDecoder().decode(SmartWakeMorning.self, from: $0) } }
        set {
            if let newValue {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.tonightKey)
            } else {
                defaults.removeObject(forKey: Self.tonightKey)
            }
        }
    }

    /// The next morning as last planned: when its time has passed and there is no record of it, nobody followed it.
    var expected: SmartWakeOccurrence? {
        get { defaults.data(forKey: Self.expectedKey).flatMap { try? JSONDecoder().decode(SmartWakeOccurrence.self, from: $0) } }
        set {
            guard newValue != expected else { return }
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.expectedKey)
        }
    }

    /// Newest first.
    private(set) var mornings: [SmartWakeMorning] {
        get { defaults.data(forKey: Self.morningsKey).flatMap { try? JSONDecoder().decode([SmartWakeMorning].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.morningsKey) }
    }

    /// One record for each deadline; a later one replaces it.
    func keep(_ morning: SmartWakeMorning) {
        var all = mornings.filter { $0.deadline != morning.deadline }
        all.append(morning)
        mornings = Array(all.sorted { $0.deadline > $1.deadline }.prefix(Self.morningsKept))
    }

    // MARK: The night's file

    /// Also when no new night comes: the alarm is off, or never early any more.
    func removeOld(at now: Date) {
        let oldest = Self.fileName(now.addingTimeInterval(TimeInterval(-Self.filesKept * 86_400)))
        for old in files where old.lastPathComponent < oldest { try? FileManager.default.removeItem(at: old) }
    }

    /// Goes on with the file of this deadline when there is one.
    func open(_ deadline: Date) {
        flush()
        let url = folder.appending(path: Self.fileName(deadline))
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var inside = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? inside.setResourceValues(values)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            for old in files.dropFirst(Self.filesKept) { try? FileManager.default.removeItem(at: old) }
        }
        file = url
    }

    func close() {
        flush()
        file = nil
    }

    func add(bpm: Int, at time: Date) {
        guard file != nil else { return }
        held += SmartWakeNightLog.line(bpm: bpm, at: time)
        heldLines += 1
        if heldLines >= Self.linesHeld { flush() }
    }

    /// - Parameter event: machine text. Never a name, a key or an identifier.
    func add(event: String, at time: Date) {
        smartAlarmLog.notice("\(event, privacy: .public)")
        guard file != nil else { return }
        held += SmartWakeNightLog.line(event: event, at: time)
        flush()
    }

    func readings(of deadline: Date, since start: Date) -> [(bpm: Int, at: Date)] {
        guard let text = try? String(contentsOf: folder.appending(path: Self.fileName(deadline)), encoding: .utf8) else { return [] }
        return SmartWakeNightLog.readings(in: text, since: start)
    }

    /// The files that are kept, newest first, to share.
    var files: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("night-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func flush() {
        guard let file, !held.isEmpty else { return }
        let text = held
        held = ""
        heldLines = 0
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } catch {
            smartAlarmLog.error("night file not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func fileName(_ deadline: Date) -> String {
        "night-\(MachineFormat.dateFormatter("yyyy-MM-dd-HHmm").string(from: deadline)).txt"
    }
}
