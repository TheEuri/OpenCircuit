import OpenCircuitKit
import SwiftUI

// Where the alarm shows up: its card on the Sleep tab, the same card on Today while its night lasts, and its page,
// which opens by itself around the wake-up time.

enum SmartAlarmPlaces {
    /// From ten hours before the wake-up time until the iPhone has gone off.
    static func isOnToday(_ s: SmartAlarmSnapshot, at now: Date) -> Bool {
        guard let next = s.next else { return false }
        return now >= next.nightStart && now < end(of: next, s)
    }

    /// The morning whose page opens now: from the start of the window until the iPhone has gone off, once.
    static func opens(_ s: SmartAlarmSnapshot, at now: Date, lastOpened: Date?) -> Date? {
        guard let next = s.next, now >= next.windowStart, now < end(of: next, s), next.deadline != lastOpened else { return nil }
        return next.deadline
    }

    private static func end(of next: SmartWakeOccurrence, _ s: SmartAlarmSnapshot) -> Date { s.phoneAt ?? next.deadline }

    /// The seconds in which Bluetooth may still be connecting belong to the app, not to each view: a card that warns
    /// must not open a page that says "Connecting…".
    static func settled(_ moment: SmartAlarmMoment, firstShown: Date) -> SmartAlarmMoment {
        let seconds = TimeInterval(SmartAlarmLive<EmptyView>.settlingTime.components.seconds)
        return SmartAlarmMoment(now: moment.now, isSettling: moment.isSettling && moment.now < firstShown.addingTimeInterval(seconds))
    }

    /// When the alarm was first on screen since the app started: `SmartAlarmWatch` is there from the first moment.
    @MainActor static let firstShown = Date()
}

/// `SmartAlarmLive`, or in a screenshot the made-up state it asks for.
struct SmartAlarmFeed<Content: View>: View {
    private let content: (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content

    init(@ViewBuilder content: @escaping (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content) {
        self.content = content
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        if DemoData.isRequested, let state = SmartAlarmDemo.state {
            let demo = SmartAlarmDemo.snapshot(state)
            content(demo.snapshot, SmartAlarmActions(), demo.moment)
        } else {
            live
        }
        #else
        live
        #endif
    }

    private var live: some View {
        SmartAlarmLive { snapshot, actions, moment in
            content(snapshot, actions, SmartAlarmPlaces.settled(moment, firstShown: SmartAlarmPlaces.firstShown))
        }
    }
}

/// The card on the Sleep tab. Nothing while the ring is the device in use.
struct SmartAlarmSleepCard: View {
    var body: some View {
        SmartAlarmFeed { snapshot, _, moment in
            DetailLink { SmartAlarmView() } label: {
                SmartAlarmCard(story: .tell(snapshot, at: moment.now, isSettling: moment.isSettling))
            }
            .buttonStyle(.plain)
        }
    }
}

/// The card on Today. `story` is nil outside the alarm's night.
struct SmartAlarmTodayRow: View {
    let story: SmartAlarmStory?
    let open: () -> Void

    var body: some View {
        TodayCollapsibleRow(isShown: story != nil) {
            if let story {
                Button(action: open) { SmartAlarmCard(story: story) }.buttonStyle(.plain)
            }
        }
    }
}

/// Sits behind the whole app, so it works whichever tab is showing. It tells Today what to show, because a collapsed
/// row of a list may not exist and couldn't find out by itself, and it opens the alarm's page.
struct SmartAlarmWatch: View {
    @Binding var today: SmartAlarmStory?
    let open: () -> Void

    var body: some View {
        SmartAlarmFeed { snapshot, _, moment in
            Color.clear
                .onChange(of: onToday(snapshot, moment), initial: true) { _, story in today = story }
                .modifier(OpensByItself(snapshot: snapshot, now: moment.now, open: open))
        }
    }

    private func onToday(_ snapshot: SmartAlarmSnapshot, _ moment: SmartAlarmMoment) -> SmartAlarmStory? {
        guard SmartAlarmPlaces.isOnToday(snapshot, at: moment.now) else { return nil }
        return .tell(snapshot, at: moment.now, isSettling: moment.isSettling)
    }
}

/// Whoever opens the app around the wake-up time wants this page. Only on coming to the front, never while the app
/// is in use, and once for each morning: whoever goes back isn't sent there again.
private struct OpensByItself: ViewModifier {
    let snapshot: SmartAlarmSnapshot
    let now: Date
    let open: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("smartAlarm.opened.v1") private var opened = 0.0

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase, initial: true) { _, phase in
            let last = Date(timeIntervalSinceReferenceDate: opened)
            guard phase == .active, let deadline = SmartAlarmPlaces.opens(snapshot, at: now, lastOpened: last) else { return }
            opened = deadline.timeIntervalSinceReferenceDate
            open()
        }
    }
}
