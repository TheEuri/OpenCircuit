import SwiftUI

/// Feeds a view with the alarm as it is right now: again whenever the controller has news, and at every full minute,
/// because the words depend on the time. Draws nothing while the ring is the device in use.
struct SmartAlarmLive<Content: View>: View {
    private let content: (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content

    @Environment(\.scenePhase) private var scenePhase
    @State private var minute = Date()
    @State private var isSettling = true

    /// In the first seconds Bluetooth may still be connecting, which is no trouble yet.
    static var settlingTime: Duration { .seconds(30) }

    init(@ViewBuilder content: @escaping (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content) {
        self.content = content
    }

    var body: some View {
        if let alarm = SmartAlarmController.inUse {
            // `minute` only makes this run again; the moment itself is now.
            content(alarm.snapshot, alarm.actions, SmartAlarmMoment(now: max(minute, Date()), isSettling: isSettling))
                .task(id: scenePhase) {
                    // The app stays awake all night: nobody looks at it then.
                    while scenePhase == .active, !Task.isCancelled {
                        minute = Date()
                        let left = 60 - minute.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                        try? await Task.sleep(for: .seconds(left + 0.05))
                    }
                }
                .task {
                    try? await Task.sleep(for: Self.settlingTime)
                    isSettling = false
                }
        }
    }
}

/// When a view is drawn: the time, and whether it has only just appeared.
struct SmartAlarmMoment: Equatable {
    var now: Date
    var isSettling = false
}
