import Foundation
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

// Stand-ins for the strap, the iPhone's alarms, the silence and the notifications, for the smart wake alarm's
// tests. None of them knows the time: the test moves one clock for all.

@MainActor
final class FakeAlarmStrap: SmartAlarmStrap {
    let identityID = "strap"
    var ready = true
    var isLinkConnected = true
    var batteryPercent: Int? = 80
    var charging = false
    var clockOffset: Int?
    private(set) var batteryReads = 0
    let canStreamHeartRate = true
    var nightHeartRateObserver: (@MainActor (Int, Date) -> Void)?
    var nightStream: StrapNightStream = .off
    var nightStreamReport = StrapNightStreamReport()
    private(set) var isStreaming = false
    private(set) var loginChecks = 0
    private(set) var calls: [[SmartWakePulse]] = []
    private(set) var stops = 0
    /// False: the strap never answers a vibration.
    var answers = true
    private let clock: () -> Date
    private var playing: CheckedContinuation<StrapCallResult, Never>?

    init(clock: @escaping () -> Date) { self.clock = clock }

    @discardableResult func startNightHeartRate() -> Bool {
        if !isStreaming { nightStream = .reading }
        isStreaming = true
        return true
    }

    func stopNightHeartRate() {
        isStreaming = false
        nightStream = .off
    }

    func readBattery() { batteryReads += 1 }

    func checkCallWorks() async -> Bool {
        loginChecks += 1
        return true
    }

    /// Plays until `finishCall` or `stopCall`.
    func playCall(_ pulses: [SmartWakePulse], onFirstAnswer: @escaping @MainActor (Date) -> Void) async -> StrapCallResult {
        calls.append(pulses)
        guard answers else { return StrapCallResult(sent: pulses.count, end: .noAnswer) }
        onFirstAnswer(clock())
        return await withCheckedContinuation { playing = $0 }
    }

    func finishCall(_ end: StrapCallResult.End = .finished) {
        playing?.resume(returning: StrapCallResult(sent: 8, answered: 8, end: end))
        playing = nil
    }

    func stopCall() {
        stops += 1
        finishCall(.stopped)
    }

    /// Out of reach: the connection and everything on it is over.
    func drop() {
        ready = false
        isLinkConnected = false
        stopNightHeartRate()
        finishCall(.linkLost)
    }

    var alarmEditor: ZeppAlarmEditor? { nil }
    var smartAlarmEditorObserver: (@MainActor (ZeppAlarmEditor.Event) -> Void)?
    var onSmartAlarmSetupRead: (@MainActor () -> Void)?
    func readAlarms() {}
    func addAlarm(hour: UInt8, minute: UInt8, days: ZeppAlarmDays, quiet: Bool) -> String? { nil }
    func replaceAlarm(_ alarm: ZeppAlarm, quiet: Bool) -> String? { nil }
    func deleteAlarm(slot: UInt8, quiet: Bool) -> String? { nil }
}

/// The alarm on the strap, without the strap's language: it takes every wish as soon as a strap is there.
@MainActor
final class FakeAlarmSlot: SmartAlarmSlot {
    private(set) var state: SmartAlarmStrapSlot.State = .none
    private(set) var held: SmartWakeStrapAlarm?
    var isWorking = false
    var onChange: (@MainActor () -> Void)?
    private(set) var wanted: SmartWakeStrapAlarm?
    /// Every different wish, oldest first.
    private(set) var wishes: [SmartWakeStrapAlarm?] = []
    private(set) var checks = 0
    /// False: the strap keeps what it has, and confirms nothing.
    var confirms = true
    /// Its ten places hold other alarms.
    var isFull = false
    private var isAttached = false
    private var quietUntil: Date?
    private let clock: () -> Date

    init(clock: @escaping () -> Date) { self.clock = clock }

    func want(_ alarm: SmartWakeStrapAlarm?, quietUntil: Date?, expires: Date?) {
        self.quietUntil = quietUntil
        if wishes.isEmpty ? alarm != nil : alarm != wanted { wishes.append(alarm) }
        wanted = alarm
        settle()
    }

    func check() { checks += 1 }
    func writeAgain() { settle() }

    func attach(to strap: any SmartAlarmStrap) {
        isAttached = true
        settle()
    }

    func detach() {
        isAttached = false
        settle()
    }

    func tick(at now: Date) { settle() }
    func editorSaid(_ event: ZeppAlarmEditor.Event) {}
    func setupRead() {}

    /// Someone changed the strap's list elsewhere.
    func change(to alarm: SmartWakeStrapAlarm?) {
        confirms = false
        held = alarm
        state = .changedElsewhere
        onChange?()
    }

    private func settle() {
        let before = (state, held)
        if held == wanted {
            state = wanted == nil ? .none : .saved(checkedAt: clock())
        } else if !isAttached || quietUntil.map({ clock() < $0 }) == true {
            state = .waitingForStrap
        } else if isFull, held == nil {
            state = .noFreeSlot
        } else if confirms {
            held = wanted
            state = wanted == nil ? .none : .saved(checkedAt: clock())
        } else if state != .changedElsewhere {
            state = .notConfirmed
        }
        if case .saved = before.0, case .saved = state, before.1 == held { return }
        if before.0 != state || before.1 != held { onChange?() }
    }
}

@MainActor
final class FakeSounder: SmartAlarmSounder {
    struct Refused: Error {}
    let isRealAlarm = true
    var answer: SmartAlarmPhonePermission = .allowed
    var refuses = false
    var isMute = false
    var sounding: Set<UUID> = []
    private(set) var alarms: [UUID: SmartWakePhoneAlarm.When] = [:]
    /// "+" for an alarm added, "-" for one removed, in order.
    private(set) var log = ""
    /// Called before iOS gets an alarm.
    var onAdd: ((UUID) -> Void)?

    var whens: Set<SmartWakePhoneAlarm.When> { Set(alarms.values) }

    func permission() async -> SmartAlarmPhonePermission { answer }
    func askPermission() async -> SmartAlarmPhonePermission {
        if answer == .notAsked { answer = .allowed }
        return answer
    }
    func stored() async -> [UUID: Bool]? {
        isMute ? nil : alarms.reduce(into: [:]) { $0[$1.key] = sounding.contains($1.key) }
    }
    func add(_ alarm: SmartWakePhoneAlarm) async throws {
        onAdd?(alarm.id)
        if refuses { throw Refused() }
        alarms[alarm.id] = alarm.when
        log += "+"
    }
    func remove(_ id: UUID) async {
        alarms[id] = nil
        sounding.remove(id)
        log += "-"
    }
    /// As iOS does with a one-time alarm someone stopped, or one nobody here knows.
    func forget(_ id: UUID) { alarms[id] = nil }
    func plant(_ when: SmartWakePhoneAlarm.When) { alarms[UUID()] = when }
}

@MainActor
final class FakeAwake: SmartAlarmKeepingAwake {
    private(set) var isOn = false
    private(set) var restarts = 0
    func start() { isOn = true }
    func check() {}
    func stop() { isOn = false }
}

@MainActor
final class FakeNoticeCenter: SmartAlarmNoticeCenter {
    private(set) var dated: [String: (notice: SmartAlarmNotice, at: Date)] = [:]
    private(set) var posted: [SmartAlarmNotice] = []
    private(set) var onLockScreen: Set<String> = []
    var answer: SmartAlarmPhonePermission = .allowed
    func permission() async -> SmartAlarmPhonePermission { answer }
    func askPermission() async -> SmartAlarmPhonePermission {
        if answer == .notAsked { answer = .allowed }
        return answer
    }
    func add(_ notice: SmartAlarmNotice, at date: Date?) async {
        // iOS throws away what it gets from an app that may not notify.
        guard answer == .allowed else { return }
        if let date { dated[notice.identifier] = (notice, date) } else { addBeforeExit(notice) }
    }
    func addBeforeExit(_ notice: SmartAlarmNotice) {
        guard answer == .allowed else { return }
        posted.append(notice)
        onLockScreen.insert(notice.identifier)
    }
    func waiting() async -> Set<String> { Set(dated.keys) }
    func remove(_ identifiers: Set<String>) {
        identifiers.forEach { dated[$0] = nil }
        onLockScreen.subtract(identifiers)
    }
}
