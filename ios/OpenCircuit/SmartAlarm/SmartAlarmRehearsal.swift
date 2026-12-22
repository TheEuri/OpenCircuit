import Foundation
import Observation
import OpenCircuitKit

/// A rehearsal of the morning, a few minutes from now: the strap's own alarm, then the iPhone's, with the
/// iPhone locked and silent as at night. The person says what they noticed. Nothing else can tell whether a
/// vibration is strong enough for them, or whether iOS lets the alarm through on their iPhone.
///
/// It uses the same parts as the real alarm, in a slot and a list of its own: the real alarm stays as it is.
@MainActor
@Observable
final class SmartAlarmRehearsal {
    struct Plan: Codable, Equatable, Sendable {
        let strapAt: Date
        let phoneAt: Date
    }

    enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for the strap to confirm its alarm.
        case preparing(Plan)
        /// Set on both; the person can lock the iPhone.
        case waiting(Plan)
        /// The strap didn't confirm in time. Nothing goes off.
        case failed
        /// Both have gone off: what did the person notice?
        case asking(Plan)
    }

    struct Answer: Codable, Equatable, Sendable {
        let at: Date
        let feltStrap: Bool
        let heardPhone: Bool
        var isGood: Bool { feltStrap && heardPhone }
    }

    private(set) var phase: Phase = .idle
    private(set) var lastAnswer: Answer?
    /// Its alarms are still to go off, or its alarm on the strap still has to go.
    var isRunning: Bool {
        switch phase {
        case .preparing, .waiting: return true
        case .idle, .failed, .asking: return slot.isWorking
        }
    }

    let slot: any SmartAlarmSlot
    @ObservationIgnored private let phone: SmartAlarmPhone
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var plan: Plan? { didSet { store() } }

    static let planKey = "smartAlarm.rehearsal.v1"
    static let answerKey = "smartAlarm.rehearsalAnswer.v1"
    /// The strap's alarms have no seconds: the next full minute that leaves this much time to store it.
    static let leastNotice: TimeInterval = 75
    static let phoneDelay: TimeInterval = 60
    /// Too late to store an alarm for a minute that is about to begin.
    private static let lastWrite: TimeInterval = 10
    /// The strap vibrates for up to a minute; its alarm goes after that.
    private static let strapIsQuietAfter: TimeInterval = 70
    private static let askAfterPhone: TimeInterval = 15
    private static let remembered: TimeInterval = 1800

    init(slot: any SmartAlarmSlot, phone: SmartAlarmPhone, defaults: UserDefaults, clock: @escaping () -> Date) {
        self.slot = slot
        self.phone = phone
        self.defaults = defaults
        self.clock = clock
        lastAnswer = defaults.data(forKey: Self.answerKey).flatMap { try? JSONDecoder().decode(Answer.self, from: $0) }
        // The app was ended in the middle: ask what happened, while the person still knows.
        if let left = defaults.data(forKey: Self.planKey).flatMap({ try? JSONDecoder().decode(Plan.self, from: $0) }),
           clock().timeIntervalSince(left.phoneAt) < Self.remembered {
            plan = left
            phase = .waiting(left)
        }
    }

    static func plan(at now: Date) -> Plan {
        let earliest = now.addingTimeInterval(leastNotice).timeIntervalSinceReferenceDate
        let strapAt = Date(timeIntervalSinceReferenceDate: (earliest / 60).rounded(.up) * 60)
        return Plan(strapAt: strapAt, phoneAt: strapAt.addingTimeInterval(phoneDelay))
    }

    func start(calendar: Calendar = .current) {
        let next = Self.plan(at: clock())
        plan = next
        phase = .preparing(next)
        let at = calendar.dateComponents([.hour, .minute], from: next.strapAt)
        slot.want(SmartWakeStrapAlarm(minuteOfDay: (at.hour ?? 0) * 60 + (at.minute ?? 0), weekdays: []), quietUntil: nil,
                  expires: next.strapAt.addingTimeInterval(-Self.lastWrite))
        phone.want([.once(next.phoneAt)], for: .rehearsal, silencing: true)
        tick(at: clock())
    }

    func cancel() {
        phone.want([], for: .rehearsal, silencing: true)
        slot.want(nil, quietUntil: nil, expires: nil)
        plan = nil
        phase = .idle
    }

    func answer(feltStrap: Bool, heardPhone: Bool) {
        let answer = Answer(at: clock(), feltStrap: feltStrap, heardPhone: heardPhone)
        lastAnswer = answer
        defaults.set(try? JSONEncoder().encode(answer), forKey: Self.answerKey)
        cancel()
    }

    func tick(at now: Date) {
        slot.tick(at: now)
        guard let plan else { return }
        if case .preparing = phase {
            if case .saved = slot.state {
                phase = .waiting(plan)
            } else if now >= plan.strapAt.addingTimeInterval(-Self.lastWrite) {
                cancel()
                phase = .failed
                return
            }
        }
        if now >= plan.strapAt.addingTimeInterval(Self.strapIsQuietAfter) { slot.want(nil, quietUntil: nil, expires: nil) }
        if case .waiting = phase, now >= plan.phoneAt.addingTimeInterval(Self.askAfterPhone) { phase = .asking(plan) }
    }

    private func store() {
        if let plan {
            defaults.set(try? JSONEncoder().encode(plan), forKey: Self.planKey)
        } else {
            defaults.removeObject(forKey: Self.planKey)
        }
    }
}
