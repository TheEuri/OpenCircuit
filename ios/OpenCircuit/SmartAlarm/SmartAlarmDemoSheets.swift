// DEBUG SIMULATOR-ONLY: the screens that open from the alarm's page, for `-OCDemoScreen`. SYNTHETIC, like the page's own
// states in `SmartAlarmDemo`: nothing is saved, nothing goes off.

#if DEBUG && targetEnvironment(simulator)
import OpenCircuitKit
import SwiftUI

extension SmartAlarmDemo {
    /// - Parameter id: `smart-alarm-edit`, `-first-time`, `-how`, `-mornings`, `-morning`, `-test` and its steps
    ///   (`-preparing`, `-waiting`, `-failed`, `-full`, `-asking`, `-result`, `-no-strap`, `-no-phone`), each also with
    ///   `-alone` at the end: the iPhone is switched off in the alarm. nil for any other.
    @MainActor
    static func sheet(_ id: String) -> AnyView? {
        guard id.hasPrefix("smart-alarm-") else { return nil }
        let made = snapshot(state ?? .evening)
        var s = made.snapshot
        let now = made.moment.now, actions = SmartAlarmActions()

        let isAlone = id.hasSuffix("-alone")
        let step = id.replacingOccurrences(of: "smart-alarm-test", with: "").replacingOccurrences(of: "-alone", with: "")
        if id.hasPrefix("smart-alarm-test") {
            if isAlone { s.settings.phoneRings = false }
            let plan = SmartAlarmRehearsal.plan(at: now, withPhone: !isAlone)
            var result: SmartAlarmTestResult?
            switch step {
            case "": break
            case "-preparing": s.rehearsal = .preparing(plan)
            case "-waiting": s.rehearsal = .waiting(plan)
            case "-failed": s.rehearsal = .failed
            case "-full": s.rehearsal = .strapFull
            case "-asking": s.rehearsal = .asking(plan)
            case "-result": result = .init(plan: plan, feltStrap: true, heardPhone: isAlone ? nil : true)
            case "-no-strap": result = .init(plan: plan, feltStrap: false, heardPhone: isAlone ? nil : true)
            case "-no-phone": result = .init(plan: plan, feltStrap: true, heardPhone: false)
            default: return nil
            }
            return AnyView(SmartAlarmTestSheet(snapshot: s, actions: actions, now: now, result: result))
        }

        switch id {
        case "smart-alarm-edit": return AnyView(SmartAlarmEditSheet(snapshot: s, actions: actions, now: now))
        case "smart-alarm-how": return AnyView(SmartAlarmHowSheet(settings: s.settings))
        case "smart-alarm-first-time":
            let story = SmartAlarmStory.tell(SmartAlarmSnapshot(), at: now)
            return AnyView(SmartAlarmFirstTimeView(dial: story.dial, choose: {})
                .navigationTitle("Smart wake alarm").navigationBarTitleDisplayMode(.inline))
        case "smart-alarm-mornings":
            return AnyView(SmartAlarmMorningsView(mornings: s.mornings, files: { [] }, now: now))
        case "smart-alarm-morning":
            guard let morning = s.mornings.first else { return nil }
            let file = URL.temporaryDirectory.appending(path: SmartAlarmNights.fileName(morning.deadline))
            return AnyView(SmartAlarmMorningPage(morning: morning, files: { [file] }, now: now))
        default: return nil
        }
    }
}
#endif
