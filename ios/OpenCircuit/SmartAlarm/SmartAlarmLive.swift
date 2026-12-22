import SwiftUI

/// Feeds a view with the alarm as it is right now: again whenever the controller has news, and at every full minute,
/// because the words depend on the time. Draws nothing while the ring is the device in use.
struct SmartAlarmLive<Content: View>: View {
    private let content: (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content
    private let choice: ActiveDeviceChoiceStore
    private let makeAlarm: @MainActor () -> SmartAlarmController

    @Environment(\.scenePhase) private var scenePhase
    @State private var minute = Date()

    /// The tests bring their own choice and alarm.
    init(choice: ActiveDeviceChoiceStore? = nil, alarm: (@MainActor () -> SmartAlarmController)? = nil,
         @ViewBuilder content: @escaping (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content) {
        self.choice = choice ?? .shared
        makeAlarm = alarm ?? { .shared }
        self.content = content
    }

    var body: some View {
        // Observed, unlike `SmartAlarmController.inUse`: what this feeds comes and goes with the strap.
        if choice.isHelio {
            let alarm = makeAlarm()
            // `minute` only makes this run again; the moment itself is now.
            content(alarm.snapshot, alarm.actions,
                    SmartAlarmMoment(now: max(minute, Date()), isSettling: SmartAlarmArrival.shared.isSettling))
                .task(id: scenePhase) {
                    // The app stays awake all night: nobody looks at it then.
                    while scenePhase == .active, !Task.isCancelled {
                        minute = Date()
                        let left = 60 - minute.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                        try? await Task.sleep(for: .seconds(left + 0.05))
                    }
                }
        }
    }
}

/// When a view is drawn: the time, and whether the app has only just come to the front.
struct SmartAlarmMoment: Equatable {
    var now: Date
    var isSettling = false
}
