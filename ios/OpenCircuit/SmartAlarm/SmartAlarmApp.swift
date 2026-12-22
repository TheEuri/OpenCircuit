import AppIntents
import Foundation
import OpenCircuitKit
import UIKit

// Where the alarm meets the app: the real environment, and the few lines other files call.

extension SmartAlarmController.Environment {
    @MainActor
    static func live() -> Self {
        Self(strapInUse: { ActiveDeviceChoiceStore.persisted() == .helioStrap && HelioConnection.hasSavedStrap },
             bedtime: {
                 let schedule = ManualSleepSchedule.fromDefaults()
                 return schedule.enabled ? schedule.bedMinutes : nil
             },
             slot: { SmartAlarmStrapSlot(name: $0) }, sounder: sounder(), awake: SmartAlarmSilence(), noticeCenter: SmartAlarmSystemNotices(), nights: SmartAlarmNights(),
             syncAfterNight: {
                 guard let session = HelioConnection.shared.session, session.ready, !session.syncing else { return }
                 session.syncHistory(manual: false)
             },
             reconnect: { HelioConnection.shared.reconnectNow() },
             link: {
                 let connection = HelioConnection.shared
                 return HelioStatus.from(connection: connection.state, phase: connection.session?.phase, hasKey: true,
                                         keyRejected: HelioKeyStore.shared.isRejected, hasSavedStrap: true,
                                         endedBusy: connection.endedBusy, loginTrouble: connection.session?.loginTrouble).kind
             },
             phoneBattery: {
                 let device = UIDevice.current
                 device.isBatteryMonitoringEnabled = true
                 guard device.batteryState == .unplugged, device.batteryLevel >= 0 else { return nil }
                 return Int((device.batteryLevel * 100).rounded())
             })
    }

    @MainActor
    private static func sounder() -> any SmartAlarmSounder {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return SmartAlarmKitSounder() }
        #endif
        return SmartAlarmNotificationSounder()
    }
}

extension SmartAlarmController {
    /// The alarm, when the strap is the device in use. With the ring chosen it is never created.
    static var inUse: SmartAlarmController? {
        ActiveDeviceChoiceStore.persisted() == .helioStrap ? shared : nil
    }

    /// How long a wake waits for the strap: the Shortcuts actions' own limit (`WearableShortcuts.reachTimeout`).
    private static let reachTimeout: TimeInterval = 15

    /// For a wake that ends as soon as its caller returns (Sleep Focus, a Shortcut): the night starts now, or as
    /// soon as the strap answers, for at most a quarter of a minute. From then on the app stays awake by itself.
    func getReady(_ reason: String) async {
        refresh(reason)
        let deadline = Date().addingTimeInterval(Self.reachTimeout)
        while night == nil, wantsNightNow, Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
    }

    /// A night could run right now.
    var wantsNightNow: Bool {
        let now = env.clock()
        return env.strapInUse() && settings.phoneQuiet == nil
            && current(at: now).map { $0.windowMinutes > 0 && $0.isNight(at: now) } == true
    }

    /// What the Shortcuts action answers after `getReady`. It may be all the person looks at in the evening, so what
    /// keeps the alarm from going off comes before what is ready.
    var readiness: String {
        guard let next = current(at: env.clock()) else { return String(localized: "The smart wake alarm is off.") }
        let time = SmartAlarmNotice.clock(next.deadline)
        guard strapCovers || (isSetSomewhere && next.windowMinutes > 0) else {
            let copy = SmartAlarmNotice.evening(deadline: next.deadline, isOnStrap: false, isOnPhone: isSetSomewhere).copy
            return "\(copy.title). \(copy.body)"
        }
        guard next.windowMinutes > 0 else { return String(localized: "The strap vibrates at \(time), never before.") }
        guard night != nil else {
            return wantsNightNow ? String(localized: "The strap isn't connected. The \(time) alarm is still set.")
                : String(localized: "Too early for the \(time) alarm. Run this in the 10 hours before it.")
        }
        if isStrapCharging { return String(localized: "Put the strap on") + ". " + String(localized: "It's charging.") }
        if let battery = strapBattery, battery < Self.lowestBattery {
            return String(localized: "Charge the strap") + ". "
                + String(localized: "It's at \(String(battery))%. Below 20% the app stops following, to leave battery for the \(time) alarm.")
        }
        return String(localized: "Ready. The \(time) alarm can also vibrate a little earlier.")
    }
}

/// The alarm's own Shortcuts action, for an automation every evening ("Time of Day", or when Sleep Focus turns
/// on): the early call works without opening the app. It discloses nothing but the alarm the person set.
struct FollowTonightIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Smart Wake Alarm Ready"
    static let description = IntentDescription(
        "Starts following your night for the smart wake alarm, without opening OpenCircuit. Use it in an automation that runs every evening at bedtime.",
        categoryName: "Wearable",
        searchKeywords: ["alarm", "wake", "smart", "strap", "sleep"])

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    static let openAppWhenRun = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let alarm = SmartAlarmController.inUse else {
            return .result(dialog: IntentDialog(stringLiteral: String(localized: "The smart wake alarm is off.")))
        }
        await alarm.getReady("shortcut")
        return .result(dialog: IntentDialog(stringLiteral: alarm.readiness))
    }
}
