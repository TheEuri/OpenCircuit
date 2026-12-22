import Foundation
import OpenCircuitKit

/// Everything the screens show, as plain values. The controller fills it with what it knows; previews, demo
/// screens and tests make their own. Nothing in it is a promise: what was checked says when.
struct SmartAlarmSnapshot: Equatable {
    /// An alarm was saved here once, also when it is off now.
    var wasEverSaved = false
    var settings = SmartWakeSettings()
    /// The deadline that is under way or comes next; nil when nothing is set.
    var next: SmartWakeOccurrence?
    /// A skipped morning that is still to come.
    var skipped: Date?
    /// The strap goes off then all the same: it hasn't heard yet that the morning is skipped, that its day was taken
    /// out or that the alarm is off.
    var strapStillGoesOff: Date?

    /// The strap's own alarm.
    var strapState: SmartAlarmStrapSlot.State = .none
    /// What the strap confirmed last. While a change waits for the strap, this still goes off.
    var strapHolds: SmartWakeStrapAlarm?
    /// It goes off at `next`, so the iPhone comes `phoneDelayMinutes` later. Otherwise the iPhone doesn't wait.
    var strapCovers = false
    /// It has the alarm for `next`, but its clock will be wrong by then.
    var strapClockIsOff = false
    var phoneState: SmartAlarmPhone.State = .off
    /// False before iOS 26: Silent mode or a Focus can mute it.
    var phoneIsRealAlarm = true
    /// iOS doesn't show the app's notifications.
    var isMuted = false

    /// The early call, which needs the app.
    var tonight: SmartAlarmTonight = .off
    /// The night in progress, as far as it is known.
    var night: SmartWakeMorning?
    var battery: Int?
    var isCharging = false
    var isConnected = false
    /// What the app's other screens say about the connection.
    var link: HelioStatus.Kind?
    /// The iPhone's own; nil while it charges.
    var phoneBattery: Int?

    /// The last mornings, newest first.
    var mornings: [SmartWakeMorning] = []
    var rehearsal: SmartAlarmRehearsal.Phase = .idle
    var lastRehearsal: SmartAlarmRehearsal.Answer?
    /// "Try it" is vibrating right now.
    var isTrying = false

    /// The iPhone waits only for a strap that goes off.
    var phoneDelay: TimeInterval { strapCovers ? TimeInterval(settings.phoneDelayMinutes * 60) : 0 }

    /// When the iPhone sounds for `next`; nil when it won't.
    var phoneAt: Date? {
        guard settings.phoneRings, let next else { return nil }
        return next.deadline.addingTimeInterval(phoneDelay)
    }
}

/// What the person can do on those screens.
@MainActor
struct SmartAlarmActions {
    var save: (SmartWakeSettings) -> Void = { _ in }
    /// Nothing goes off on the next morning.
    var skipNext: () -> Void = {}
    var unskip: () -> Void = {}
    var iAmAwake: () -> Void = {}
    /// The strap's alarm is gone, changed or was never confirmed: store it again.
    var writeAgain: () -> Void = {}
    /// Looks for a strap that isn't connected.
    var reconnect: () -> Void = {}
    /// Six seconds on the wrist. False when the strap didn't answer.
    var tryOnStrap: () async -> Bool = { true }
    /// The iPhone's alarm, ten seconds from now. Returns when it sounds.
    var tryOnPhone: () -> Date = { Date().addingTimeInterval(SmartAlarmController.phoneTestDelay) }
    var startRehearsal: () -> Void = {}
    var cancelRehearsal: () -> Void = {}
    /// Felt the strap, heard the iPhone; nil when it wasn't part of the test.
    var answerRehearsal: (Bool, Bool?) -> Void = { _, _ in }
    /// iOS's question for alarms, then for notifications. Each shows once; later it returns the answer.
    var askForAlarms: () async -> SmartAlarmPhonePermission = { .allowed }
    var askForNotices: () async -> SmartAlarmPhonePermission = { .allowed }
    /// The files of the last nights, newest first, to share.
    var nightFiles: () -> [URL] = { [] }
}

extension SmartAlarmController {
    var snapshot: SmartAlarmSnapshot {
        let now = env.clock(), calendar = env.calendar()
        return SmartAlarmSnapshot(
            wasEverSaved: env.defaults.data(forKey: Key.settings) != nil, settings: settings, next: current(at: now),
            skipped: settings.skippedDeadline(after: now, calendar: calendar),
            strapStillGoesOff: slot.held.flatMap { SmartWakeStrapPlan.unwanted(from: $0, for: settings, at: now, calendar: calendar) },
            strapState: slot.state, strapHolds: slot.held, strapCovers: strapCovers, strapClockIsOff: strapClockIsOff,
            phoneState: phone.state(of: .alarm), phoneIsRealAlarm: phone.isRealAlarm, isMuted: isMuted,
            tonight: tonight, night: record, battery: strapBattery, isCharging: isStrapCharging,
            isConnected: isStrapConnected, link: link, phoneBattery: phoneBattery, mornings: mornings,
            rehearsal: rehearsal.phase, lastRehearsal: rehearsal.lastAnswer, isTrying: isTrying)
    }

    var actions: SmartAlarmActions {
        SmartAlarmActions(
            save: { self.save($0) },
            skipNext: { self.skip() },
            unskip: { self.unskip() },
            iAmAwake: { self.iAmAwake() },
            writeAgain: { self.slot.writeAgain() },
            reconnect: { self.reconnect() },
            tryOnStrap: { await self.tryOnStrap() },
            tryOnPhone: { self.tryOnPhone() },
            startRehearsal: { self.startRehearsal() },
            cancelRehearsal: { self.cancelRehearsal() },
            answerRehearsal: { self.rehearsal.answer(feltStrap: $0, heardPhone: $1) },
            askForAlarms: { await self.phone.askPermission() },
            askForNotices: { await self.askForNotices() },
            nightFiles: { self.env.nights.files })
    }
}
