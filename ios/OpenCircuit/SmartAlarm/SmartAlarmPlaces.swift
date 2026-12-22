import OpenCircuitKit
import SwiftUI
import UserNotifications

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

    /// A plain tap on one of the alarm's own notices. Its button says something else.
    static func leadsToPage(_ identifier: String, action: String) -> Bool {
        action == UNNotificationDefaultActionIdentifier && identifier.hasPrefix(SmartAlarmNotice.prefix)
    }

    /// The alarm as `SmartAlarmFeed` would show it, for a decision outside a view's body. nil while the ring is in use.
    @MainActor
    static var current: (snapshot: SmartAlarmSnapshot, now: Date)? {
        #if DEBUG && targetEnvironment(simulator)
        if let demo = SmartAlarmDemo.requested { return (demo.snapshot, demo.moment.now) }
        #endif
        return SmartAlarmController.inUse.map { ($0.snapshot, Date()) }
    }
}

// MARK: - Coming to the app

/// The app coming to the front, told once for every place that shows the alarm.
@MainActor
@Observable
final class SmartAlarmArrival {
    static let shared = SmartAlarmArrival()

    /// Bluetooth may still be connecting, which is no trouble yet. One answer for the whole app: a card that warns must
    /// not open a page that says "Connecting…".
    private(set) var isSettling = true
    /// Someone tapped one of the alarm's notices.
    private(set) var isPageWanted = false

    /// The alarm's page keeps one, and shows it here while it is on screen.
    final class Mark {}
    @ObservationIgnored weak var pageOnScreen: Mark?

    @ObservationIgnored private var isAway = true
    @ObservationIgnored private var followsLink = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private let settlingTime: Duration

    init(settlingTime: Duration = .seconds(30)) { self.settlingTime = settlingTime }

    /// True when the person has just started the app or come back to it, unless a link chose what they see. Behind
    /// Control Center or a system alert the app stays in use.
    func phaseChanged(to phase: ScenePhase) -> Bool {
        switch phase {
        case .background:
            isAway = true
            settling?.cancel()
            // From now on, so that the first look back finds it.
            isSettling = true
            return false
        case .active where isAway:
            isAway = false
            settling = Task {
                try? await Task.sleep(for: self.settlingTime)
                if !Task.isCancelled { self.isSettling = false }
            }
            let isOwnWay = !followsLink
            followsLink = false
            return isOwnWay
        default:
            return false
        }
    }

    /// iOS hands a link over before the app is in front.
    func linkOpened() { if isAway { followsLink = true } }

    func noticeTapped() { isPageWanted = true }
    func pageOpened() { isPageWanted = false }
}

// MARK: - What it shows

/// `SmartAlarmLive`, or in a screenshot the made-up state it asks for.
struct SmartAlarmFeed<Content: View>: View {
    private let content: (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content

    init(@ViewBuilder content: @escaping (SmartAlarmSnapshot, SmartAlarmActions, SmartAlarmMoment) -> Content) {
        self.content = content
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let demo = SmartAlarmDemo.requested {
            content(demo.snapshot, SmartAlarmActions(), demo.moment)
        } else {
            SmartAlarmLive(content: content)
        }
        #else
        SmartAlarmLive(content: content)
        #endif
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
    private let arrival: SmartAlarmArrival

    @Environment(\.scenePhase) private var scenePhase
    /// The last morning whose page opened by itself.
    @AppStorage("smartAlarm.opened.v1") private var opened = 0.0

    init(today: Binding<SmartAlarmStory?>, arrival: SmartAlarmArrival? = nil, open: @escaping () -> Void) {
        _today = today
        self.arrival = arrival ?? .shared
        self.open = open
    }

    var body: some View {
        Color.clear
            .overlay {
                SmartAlarmFeed { snapshot, _, moment in
                    Color.clear.onChange(of: onToday(snapshot, moment), initial: true) { _, story in today = story }
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if arrival.phaseChanged(to: phase) { openInItsTime() }
            }
            .onChange(of: arrival.isPageWanted, initial: true) { _, isWanted in
                guard isWanted else { return }
                arrival.pageOpened()
                show()
            }
    }

    private func onToday(_ snapshot: SmartAlarmSnapshot, _ moment: SmartAlarmMoment) -> SmartAlarmStory? {
        guard SmartAlarmPlaces.isOnToday(snapshot, at: moment.now) else { return nil }
        return .tell(snapshot, at: moment.now, isSettling: moment.isSettling)
    }

    /// Whoever opens the app around the wake-up time wants this page. Once for each morning: whoever goes back isn't
    /// sent there again.
    private func openInItsTime() {
        let last = Date(timeIntervalSinceReferenceDate: opened)
        guard let (snapshot, now) = SmartAlarmPlaces.current,
              let deadline = SmartAlarmPlaces.opens(snapshot, at: now, lastOpened: last) else { return }
        opened = deadline.timeIntervalSinceReferenceDate
        show()
    }

    /// Whoever left the page open finds it as it was, on its own tab.
    private func show() { if arrival.pageOnScreen == nil { open() } }
}
