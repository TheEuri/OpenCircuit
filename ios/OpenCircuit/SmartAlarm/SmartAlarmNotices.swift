import Foundation
import OpenCircuitKit
import UserNotifications

/// What the smart wake alarm says outside the app. Every text is made here, so the tests can check that each
/// one can be read in full (`NotificationBudget`).
enum SmartAlarmNotice: Equatable {
    /// In the evening, for a night that hasn't begun by itself.
    case evening(deadline: Date, isOnStrap: Bool = true, isOnPhone: Bool = true)
    /// At the wake-up time: the strap is vibrating, the iPhone comes at `phoneAt`.
    case deadline(deadline: Date, phoneAt: Date)
    /// The strap vibrated before the wake-up time. `isStillSet`: something goes off then, too.
    case called(at: Date, deadline: Date, isStillSet: Bool = true)
    /// The app was closed during the night.
    case closed(deadline: Date, isStillSet: Bool = true)

    static let prefix = "smartAlarm.notice."
    /// The category that carries the "I'm up" button.
    static let awakeCategory = "smartAlarm.awake"
    static let awakeAction = "smartAlarm.awake.action"
    static let deadlineKey = "deadline"

    var deadline: Date {
        switch self {
        case .evening(let deadline, _, _), .deadline(let deadline, _), .called(_, let deadline, _), .closed(let deadline, _):
            return deadline
        }
    }

    private var kind: String {
        switch self {
        case .evening: return "evening"
        case .deadline: return "deadline"
        case .called: return "called"
        case .closed: return "closed"
        }
    }

    /// One of each kind for each morning; a second one replaces the first.
    var identifier: String { "\(Self.prefix)\(kind).\(Int(deadline.timeIntervalSince1970))" }

    var copy: (title: String, body: String) {
        let alarm = Self.clock(deadline)
        // Changed or deleted on the strap during the night, with the iPhone told to stay silent.
        let nothing = String(localized: "Nothing will go off at \(alarm)") + "."
        switch self {
        case .evening(deadline: _, isOnStrap: true, isOnPhone: _):
            return (String(localized: "The \(alarm) alarm is saved"),
                    String(localized: "Open OpenCircuit once so it can also vibrate a little earlier. If it doesn't open, refresh it in AltStore."))
        case .evening(deadline: _, isOnStrap: _, isOnPhone: let isOnPhone):
            return (isOnPhone ? String(localized: "The \(alarm) alarm is only on the iPhone")
                              : String(localized: "The \(alarm) alarm isn't saved yet"),
                    String(localized: "Open OpenCircuit near the strap to save it there. If it doesn't open, refresh it in AltStore."))
        case .deadline(_, let phoneAt):
            return (String(localized: "\(alarm), time to wake up"),
                    String(localized: "The iPhone goes off at \(Self.clock(phoneAt)). Hold here to cancel it."))
        case .called(let at, _, let isStillSet):
            return (String(localized: "The strap vibrated at \(Self.clock(at))"),
                    isStillSet ? String(localized: "Your heart rate rose. The \(alarm) alarm is still on. Already up? Hold here.") : nothing)
        case .closed(_, let isStillSet):
            return (String(localized: "OpenCircuit was closed"),
                    isStillSet ? String(localized: "It won't vibrate early tonight. The \(alarm) alarm is still on. To follow the night again, open the app.")
                        : nothing)
        }
    }

    /// The two in the morning have the button. Only the one in the evening has a sound: in the morning the strap
    /// and the iPhone's alarm wake, and nobody is woken at night to read that the app was closed.
    var content: UNNotificationContent {
        let content = UNMutableNotificationContent()
        let copy = self.copy
        content.title = copy.title
        content.body = copy.body
        content.userInfo = [Self.deadlineKey: deadline.timeIntervalSince1970]
        switch self {
        case .evening:
            content.sound = .default
        case .deadline, .called:
            content.categoryIdentifier = Self.awakeCategory
        case .closed:
            break
        }
        return content
    }

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: awakeCategory,
                               // Works on a locked iPhone: it only silences this morning's alarms.
                               actions: [UNNotificationAction(identifier: awakeAction, title: String(localized: "I'm up"))],
                               intentIdentifiers: [], options: [])
    }

    /// The morning an "I'm up" button belongs to; nil for any other notification or tap.
    static func awakeDeadline(action: String, userInfo: [AnyHashable: Any]) -> Date? {
        guard action == awakeAction, let seconds = userInfo[deadlineKey] as? TimeInterval else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}

/// Where the notices go: iOS, or a list in the tests.
@MainActor
protocol SmartAlarmNoticeCenter: AnyObject {
    func permission() async -> SmartAlarmPhonePermission
    func askPermission() async -> SmartAlarmPhonePermission
    /// - Parameter date: nil for now.
    func add(_ notice: SmartAlarmNotice, at date: Date?) async
    /// Hands it over before the app ends, without waiting for anything else.
    func addBeforeExit(_ notice: SmartAlarmNotice)
    /// The identifiers of notices that wait for their time.
    func waiting() async -> Set<String>
    /// Also takes them off the Lock Screen when they are there.
    func remove(_ identifiers: Set<String>)
}

/// Keeps the dated notices in line with the plan, and posts the others.
@MainActor
final class SmartAlarmNotices {
    private struct Planned: Equatable {
        let notice: SmartAlarmNotice
        let at: Date
    }

    private let center: any SmartAlarmNoticeCenter
    /// As last read; nil before the first look.
    private(set) var permission: SmartAlarmPhonePermission?
    /// What iOS was given last, so that asking for the same again costs nothing.
    private var planned: [String: Planned]?
    private var worker: Task<Void, Never>?

    init(center: any SmartAlarmNoticeCenter) { self.center = center }

    /// Reads the permission again.
    /// - Returns: iOS threw away what it was given while it said no, so everything has to be planned anew.
    func check() async -> Bool {
        let before = permission, answer = await center.permission()
        permission = answer
        guard answer == .allowed, let before, before != .allowed else { return false }
        planned = nil
        return true
    }

    func askPermission() async -> SmartAlarmPhonePermission {
        let answer = await center.askPermission()
        permission = answer
        planned = nil   // what was refused before can be added now
        return answer
    }

    /// Exactly these wait for their time from now on.
    func plan(_ notices: [(notice: SmartAlarmNotice, at: Date)]) {
        let wanted = Dictionary(notices.map { ($0.notice.identifier, Planned(notice: $0.notice, at: $0.at)) },
                                uniquingKeysWith: { first, _ in first })
        guard wanted != planned else { return }
        planned = wanted
        enqueue { center in
            center.remove(await center.waiting().subtracting(wanted.keys))
            for (notice, at) in notices { await center.add(notice, at: at) }
        }
    }

    func post(_ notice: SmartAlarmNotice) {
        enqueue { await $0.add(notice, at: nil) }
    }

    func postBeforeExit(_ notice: SmartAlarmNotice) { center.addBeforeExit(notice) }

    /// This morning is over, or answered: nothing about it stays on the Lock Screen.
    func clear(_ deadline: Date) {
        let kinds: [SmartAlarmNotice] = [.evening(deadline: deadline), .deadline(deadline: deadline, phoneAt: deadline),
                                         .called(at: deadline, deadline: deadline), .closed(deadline: deadline)]
        let ids = Set(kinds.map(\.identifier))
        planned = planned?.filter { !ids.contains($0.key) }
        enqueue { $0.remove(ids) }
    }

    /// Everything asked for so far has been handed over.
    func settled() async { await worker?.value }

    private func enqueue(_ work: @escaping @MainActor (any SmartAlarmNoticeCenter) async -> Void) {
        worker = Task { [previous = worker, center] in
            await previous?.value
            await work(center)
        }
    }
}

@MainActor
final class SmartAlarmSystemNotices: SmartAlarmNoticeCenter {
    private var center: UNUserNotificationCenter { .current() }

    func permission() async -> SmartAlarmPhonePermission {
        let settings = await center.notificationSettings()
        return .init(settings.authorizationStatus, isEnough: settings.alertSetting == .enabled || settings.lockScreenSetting == .enabled)
    }

    func askPermission() async -> SmartAlarmPhonePermission {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await permission()
    }

    func add(_ notice: SmartAlarmNotice, at date: Date?) async {
        try? await center.add(Self.request(notice, at: date))
    }

    func addBeforeExit(_ notice: SmartAlarmNotice) {
        let handedOver = DispatchSemaphore(value: 0)
        center.add(Self.request(notice, at: nil)) { _ in handedOver.signal() }
        _ = handedOver.wait(timeout: .now() + 1)
    }

    private static func request(_ notice: SmartAlarmNotice, at date: Date?) -> UNNotificationRequest {
        let trigger = date.map {
            UNCalendarNotificationTrigger(
                dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0),
                repeats: false)
        }
        return UNNotificationRequest(identifier: notice.identifier, content: notice.content, trigger: trigger)
    }

    func waiting() async -> Set<String> {
        Set(await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(SmartAlarmNotice.prefix) })
    }

    func remove(_ identifiers: Set<String>) {
        center.removePendingNotificationRequests(withIdentifiers: Array(identifiers))
        center.removeDeliveredNotifications(withIdentifiers: Array(identifiers))
    }
}
