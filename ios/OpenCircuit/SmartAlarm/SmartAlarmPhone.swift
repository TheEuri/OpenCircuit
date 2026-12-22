import Foundation
import Observation
import OpenCircuitKit
import SwiftUI
import UserNotifications
import os
#if canImport(AlarmKit)
import AlarmKit
#endif

let smartAlarmLog = Logger(subsystem: "com.standardsoftwaresolutions.opencircuit", category: "smart-alarm")

/// Whether iOS lets this app sound an alarm.
enum SmartAlarmPhonePermission: Equatable, Sendable {
    case notAsked
    case allowed
    case denied

    init(_ status: UNAuthorizationStatus, isEnough: Bool) {
        switch status {
        // Provisional: iOS delivers them quietly, without a sound and only in the list, and still asks when told to.
        case .notDetermined, .provisional: self = .notAsked
        case .authorized, .ephemeral: self = isEnough ? .allowed : .denied
        case .denied: self = .denied
        @unknown default: self = .denied
        }
    }
}

/// What can sound an alarm on this iPhone at a set time with no app running: iOS's own alarms from iOS 26
/// on, a notification before.
@MainActor
protocol SmartAlarmSounder: AnyObject {
    /// It sounds in Silent mode and through a Focus. A notification doesn't.
    var isRealAlarm: Bool { get }
    func permission() async -> SmartAlarmPhonePermission
    /// Shows iOS's question when it was never asked. Only from a screen.
    func askPermission() async -> SmartAlarmPhonePermission
    /// The alarms iOS holds for this app, and whether each is going off now; nil when iOS doesn't say.
    func stored() async -> [UUID: Bool]?
    func add(_ alarm: SmartWakePhoneAlarm) async throws
    /// Removes it, and silences it when it is going off.
    func remove(_ id: UUID) async
}

/// Keeps the iPhone's alarms equal to what the plan asks for (`SmartWakePhonePlan`).
///
/// iOS rings them with no app running, so this runs only when something changes. Three rules protect the
/// person's morning: the new alarm is in place before the old one goes; an alarm that is going off is
/// silenced only by the person; and an identifier is stored before iOS gets it, so an app ended half way
/// never leaves an alarm nobody can remove.
@MainActor
@Observable
final class SmartAlarmPhone {
    /// Whose alarm it is. Each has its own list, so one never removes another's.
    enum Purpose: String, Codable, CaseIterable, Sendable {
        case alarm
        case rehearsal
        /// "Hear it now", in a few seconds.
        case test
    }

    enum State: Equatable, Sendable {
        /// Nothing wanted.
        case off
        case saving
        /// iOS holds exactly the alarms that are wanted.
        case ready
        /// iOS hasn't been asked, or said no.
        case notAllowed(SmartAlarmPhonePermission)
        /// iOS refused an alarm.
        case failed
    }

    private(set) var states: [Purpose: State] = [:]
    /// As last read; `check()` reads it again.
    private(set) var permission: SmartAlarmPhonePermission = .notAsked
    var isRealAlarm: Bool { sounder.isRealAlarm }
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    @ObservationIgnored private let sounder: any SmartAlarmSounder
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private var wanted: [Purpose: Set<SmartWakePhoneAlarm.When>] = [:]
    /// Purposes whose old alarms the person wants gone at once, also one that is going off.
    @ObservationIgnored private var silencing: Set<Purpose> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var hasMore = false

    static let key = "smartAlarm.phoneAlarms.v1"
    private struct Saved: Codable {
        let purpose: Purpose
        let alarm: SmartWakePhoneAlarm
    }

    init(sounder: any SmartAlarmSounder, defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init,
         calendar: @escaping () -> Calendar = { .current }) {
        self.sounder = sounder
        self.defaults = defaults
        self.clock = clock
        self.calendar = calendar
    }

    func state(of purpose: Purpose) -> State { states[purpose] ?? .off }

    /// Nothing is known to keep iOS from sounding the person's alarm.
    var isWilling: Bool {
        switch state(of: .alarm) {
        case .notAllowed, .failed: return false
        case .off, .saving, .ready: return true
        }
    }

    /// The iPhone should hold exactly these alarms.
    /// - Parameter silencing: the person asked for it, so an alarm no longer wanted goes even while it sounds.
    func want(_ alarms: Set<SmartWakePhoneAlarm.When>, for purpose: Purpose, silencing: Bool = false) {
        if silencing { self.silencing.insert(purpose) }
        // After a no, asking again may work: the person may have allowed it in Settings without coming back here.
        let wasRefused: Bool
        switch state(of: purpose) {
        case .failed, .notAllowed: wasRefused = true
        case .off, .saving, .ready: wasRefused = false
        }
        guard silencing || wanted[purpose] != alarms || wasRefused else { return }
        wanted[purpose] = alarms
        settle()
    }

    /// Compares with iOS again: the person may have changed the permission in Settings.
    func check() { settle() }

    func askPermission() async -> SmartAlarmPhonePermission {
        permission = await sounder.askPermission()
        settle()
        return permission
    }

    /// Everything asked for so far has been given to iOS.
    func settled() async { await worker?.value }

    // MARK: Working through the changes, one at a time

    private func settle() {
        hasMore = true
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, self.hasMore {
                self.hasMore = false
                await self.settleOnce()
            }
            self?.worker = nil
        }
    }

    private func settleOnce() async {
        permission = await sounder.permission()
        guard let held = await sounder.stored() else {
            for (purpose, alarms) in wanted where !alarms.isEmpty { set(.failed, for: purpose) }
            return
        }
        // What iOS no longer holds went off and was stopped, or never got there.
        var saved = load().filter { held[$0.alarm.id] != nil }
        store(saved)
        // An alarm of this app that no list knows: an app ended between the two. Never one that sounds.
        for (id, isSounding) in held where !isSounding && !saved.contains(where: { $0.alarm.id == id }) {
            await sounder.remove(id)
        }

        for purpose in Purpose.allCases {
            let mine = saved.filter { $0.purpose == purpose }.map(\.alarm)
            guard let alarms = wanted[purpose] else {
                // Started around the wake-up time, when nobody touches the alarms: what iOS holds still goes off.
                if !mine.isEmpty { set(permission == .allowed ? .ready : .notAllowed(permission), for: purpose) }
                continue
            }
            let changes = SmartWakePhonePlan.changes(from: mine, to: alarms, at: clock())
            let byPerson = silencing.contains(purpose)
            var next = State.ready
            if permission == .allowed {
                if !changes.isEmpty { set(.saving, for: purpose) }
                for when in changes.add {
                    let alarm = SmartWakePhoneAlarm(when: when)
                    saved.append(Saved(purpose: purpose, alarm: alarm))
                    store(saved)
                    do {
                        try await sounder.add(alarm)
                    } catch {
                        smartAlarmLog.error("iPhone alarm refused: \(error.localizedDescription, privacy: .public)")
                        saved.removeAll { $0.alarm.id == alarm.id }
                        store(saved)
                        next = .failed
                    }
                }
            } else if !alarms.isEmpty {
                next = .notAllowed(permission)
            }
            for alarm in changes.remove {
                let isSounding = held[alarm.id] != false
                // The old ones stay when a new one was refused: one alarm too many is the safe side. Only what the
                // person wants quiet goes all the same: the one that is sounding, and a skipped morning's.
                let goes = next == .failed
                    ? byPerson && (isSounding || SmartWakePhonePlan.isSkipped(alarm.when, in: alarms, at: clock(), calendar: calendar()))
                    : byPerson || !isSounding
                guard goes else { continue }
                await sounder.remove(alarm.id)
                saved.removeAll { $0.alarm.id == alarm.id }
                store(saved)
            }
            silencing.remove(purpose)
            set(alarms.isEmpty ? .off : next, for: purpose)
        }
    }

    private func set(_ state: State, for purpose: Purpose) {
        guard states[purpose] != state else { return }
        states[purpose] = state
        onChange?()
    }

    private func load() -> [Saved] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
    }

    private func store(_ saved: [Saved]) {
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
    }
}

// MARK: - iOS 26 and later: the system's own alarms

enum SmartAlarmPhoneCopy {
    /// The alarm's title on the Lock Screen.
    static let title: LocalizedStringResource = "Time to wake up."
    static let stop: LocalizedStringResource = "Stop"
}

#if canImport(AlarmKit)
@available(iOS 26.0, *)
private struct SmartAlarmMetadata: AlarmMetadata {}

@available(iOS 26.0, *)
@MainActor
final class SmartAlarmKitSounder: SmartAlarmSounder {
    let isRealAlarm = true
    private var manager: AlarmManager { .shared }

    init() {
        if manager.authorizationState == .authorized { SmartAlarmNotificationSounder.removeAll() }
    }

    func permission() async -> SmartAlarmPhonePermission {
        switch manager.authorizationState {
        case .notDetermined: return .notAsked
        case .authorized: return .allowed
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    func askPermission() async -> SmartAlarmPhonePermission {
        if manager.authorizationState == .notDetermined { _ = try? await manager.requestAuthorization() }
        let answer = await permission()
        if answer == .allowed { SmartAlarmNotificationSounder.removeAll() }
        return answer
    }

    func stored() async -> [UUID: Bool]? {
        guard let alarms = try? manager.alarms else { return nil }
        return Dictionary(alarms.map { ($0.id, $0.state == .alerting) }, uniquingKeysWith: { first, _ in first })
    }

    func add(_ alarm: SmartWakePhoneAlarm) async throws {
        _ = try await manager.schedule(id: alarm.id, configuration: .alarm(schedule: Self.schedule(alarm.when),
                                                                           attributes: Self.attributes()))
    }

    func remove(_ id: UUID) async {
        // Stopping only works on one that is going off, and deletes a one-time alarm by itself.
        try? manager.stop(id: id)
        try? manager.cancel(id: id)
    }

    static func schedule(_ when: SmartWakePhoneAlarm.When, at now: Date = Date()) -> Alarm.Schedule {
        switch when {
        case .once(let date):
            // Tomorrow morning's follows the iPhone into another time zone, as the weekly ones do. A date further off
            // can't be said like that, and one only minutes away was reported to land on the next day.
            let ahead = date.timeIntervalSince(now), at = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
            guard ahead > 600, ahead < 86_400, at.second == 0, let hour = at.hour, let minute = at.minute else { return .fixed(date) }
            return .relative(.init(time: .init(hour: hour, minute: minute), repeats: .never))
        case .weekly(let weekday, let minuteOfDay):
            return .relative(.init(time: .init(hour: minuteOfDay / 60, minute: minuteOfDay % 60),
                                   repeats: .weekly([day(weekday)])))
        }
    }

    /// `Calendar` counts 1 (Sunday) to 7 (Saturday).
    private static func day(_ weekday: Int) -> Locale.Weekday {
        let days: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        return days[(weekday - 1) % 7]
    }

    private static func attributes() -> AlarmAttributes<SmartAlarmMetadata> {
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: SmartAlarmPhoneCopy.title)
        } else {
            alert = AlarmPresentation.Alert(title: SmartAlarmPhoneCopy.title,
                                            stopButton: AlarmButton(text: SmartAlarmPhoneCopy.stop, textColor: .white,
                                                                    systemImageName: "stop.fill"))
        }
        return AlarmAttributes<SmartAlarmMetadata>(presentation: AlarmPresentation(alert: alert), tintColor: Theme.sleep)
    }
}
#endif

// MARK: - Before iOS 26: a notification

/// Silent mode and a Focus can mute it, and it sounds only once, for half a minute. The screens say so.
@MainActor
final class SmartAlarmNotificationSounder: SmartAlarmSounder {
    let isRealAlarm = false
    nonisolated static let prefix = "smartAlarm.phone."
    private var center: UNUserNotificationCenter { .current() }

    /// What was left by an iPhone updated to iOS 26: it repeats every week, and nothing else knows it any more.
    nonisolated static func removeAll() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ours = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            if !ours.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ours) }
        }
    }

    /// Half a minute instead of iOS's second or two. iOS looks for it by name in this folder; when it couldn't be
    /// written, the usual sound has to do.
    private static let sound: UNNotificationSound = {
        let name = "smart-alarm-1.wav", files = FileManager.default
        guard let folder = files.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Sounds") else { return .default }
        let file = folder.appendingPathComponent(name)
        if !files.fileExists(atPath: file.path) {
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                // Readable while the iPhone is locked.
                try SmartWakeTone.wav().write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                smartAlarmLog.error("alarm sound not written: \(error.localizedDescription, privacy: .public)")
                return .default
            }
        }
        return UNNotificationSound(named: UNNotificationSoundName(name))
    }()

    /// Without its sound a notification wakes nobody.
    func permission() async -> SmartAlarmPhonePermission {
        let settings = await center.notificationSettings()
        return .init(settings.authorizationStatus, isEnough: settings.soundSetting == .enabled)
    }

    func askPermission() async -> SmartAlarmPhonePermission {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await permission()
    }

    func stored() async -> [UUID: Bool]? {
        let ids = await center.pendingNotificationRequests().map(\.identifier)
        return Dictionary(ids.compactMap { id in
            id.hasPrefix(Self.prefix) ? UUID(uuidString: String(id.dropFirst(Self.prefix.count))).map { ($0, false) } : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    func add(_ alarm: SmartWakePhoneAlarm) async throws {
        let content = UNMutableNotificationContent()
        content.title = String(localized: SmartAlarmPhoneCopy.title)
        content.sound = Self.sound
        try await center.add(UNNotificationRequest(identifier: Self.prefix + alarm.id.uuidString, content: content,
                                                   trigger: Self.trigger(alarm.when)))
    }

    static func trigger(_ when: SmartWakePhoneAlarm.When) -> UNCalendarNotificationTrigger {
        switch when {
        case .once(let date):
            return UNCalendarNotificationTrigger(
                dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date),
                repeats: false)
        case .weekly(let weekday, let minuteOfDay):
            return UNCalendarNotificationTrigger(
                dateMatching: DateComponents(hour: minuteOfDay / 60, minute: minuteOfDay % 60, weekday: weekday),
                repeats: true)
        }
    }

    func remove(_ id: UUID) async {
        center.removePendingNotificationRequests(withIdentifiers: [Self.prefix + id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [Self.prefix + id.uuidString])
    }
}
