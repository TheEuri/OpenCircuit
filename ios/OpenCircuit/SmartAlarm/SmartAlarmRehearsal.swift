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
        /// nil: the iPhone has no part in the alarm, so it has none here either.
        let phoneAt: Date?
        /// The last of its alarms.
        var lastAt: Date { phoneAt ?? strapAt }
    }

    enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for the strap to confirm its alarm.
        case preparing(Plan)
        /// Set on both; the person can lock the iPhone.
        case waiting(Plan)
        /// The strap didn't confirm in time. Nothing goes off.
        case failed
        /// Nor now: the strap's ten places for alarms are taken, and the test needs one of its own.
        case strapFull
        /// All of it has gone off: what did the person notice?
        case asking(Plan)
    }

    struct Answer: Codable, Equatable, Sendable {
        let at: Date
        let feltStrap: Bool
        /// nil: it wasn't part of the test.
        let heardPhone: Bool?
        var isGood: Bool { feltStrap && heardPhone != false }
    }

    private(set) var phase: Phase = .idle
    private(set) var lastAnswer: Answer?
    /// Its alarms are still to go off, or its alarm on the strap still has to go.
    var isRunning: Bool {
        switch phase {
        case .preparing, .waiting: return true
        case .idle, .failed, .strapFull, .asking: return slot.isWorking
        }
    }

    let slot: any SmartAlarmSlot
    @ObservationIgnored private let phone: SmartAlarmPhone
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var plan: Plan? { didSet { store() } }
    @ObservationIgnored private var failedAt: Date?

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
    /// After that nobody knows any more how it went, or still waits for it.
    private static let remembered: TimeInterval = 1800

    init(slot: any SmartAlarmSlot, phone: SmartAlarmPhone, defaults: UserDefaults, clock: @escaping () -> Date) {
        self.slot = slot
        self.phone = phone
        self.defaults = defaults
        self.clock = clock
        lastAnswer = defaults.data(forKey: Self.answerKey).flatMap { try? JSONDecoder().decode(Answer.self, from: $0) }
        // The app was ended in the middle: ask what happened, while the person still knows.
        if let left = defaults.data(forKey: Self.planKey).flatMap({ try? JSONDecoder().decode(Plan.self, from: $0) }),
           clock().timeIntervalSince(left.lastAt) < Self.remembered {
            plan = left
            phase = .waiting(left)
        }
    }

    static func plan(at now: Date, withPhone: Bool = true) -> Plan {
        let earliest = now.addingTimeInterval(leastNotice).timeIntervalSinceReferenceDate
        let strapAt = Date(timeIntervalSinceReferenceDate: (earliest / 60).rounded(.up) * 60)
        return Plan(strapAt: strapAt, phoneAt: withPhone ? strapAt.addingTimeInterval(phoneDelay) : nil)
    }

    /// - Parameter withPhone: the iPhone goes off for the real alarm too, and iOS allows it.
    func start(withPhone: Bool, calendar: Calendar = .current) {
        let next = Self.plan(at: clock(), withPhone: withPhone)
        failedAt = nil
        plan = next
        phase = .preparing(next)
        let at = calendar.dateComponents([.hour, .minute], from: next.strapAt)
        slot.want(SmartWakeStrapAlarm(minuteOfDay: (at.hour ?? 0) * 60 + (at.minute ?? 0), weekdays: []), quietUntil: nil,
                  expires: next.strapAt.addingTimeInterval(-Self.lastWrite))
        let sounds: Set<SmartWakePhoneAlarm.When> = next.phoneAt.map { [.once($0)] } ?? []
        phone.want(sounds, for: .rehearsal, silencing: true)
        tick(at: clock())
    }

    func cancel() {
        phone.want([], for: .rehearsal, silencing: true)
        slot.want(nil, quietUntil: nil, expires: nil)
        plan = nil
        failedAt = nil
        phase = .idle
    }

    /// - Parameter heardPhone: nil when the plan had no iPhone.
    func answer(feltStrap: Bool, heardPhone: Bool?) {
        let answer = Answer(at: clock(), feltStrap: feltStrap, heardPhone: heardPhone)
        lastAnswer = answer
        defaults.set(try? JSONEncoder().encode(answer), forKey: Self.answerKey)
        cancel()
    }

    func tick(at now: Date) {
        slot.tick(at: now)
        if let last = plan?.lastAt ?? failedAt, now.timeIntervalSince(last) >= Self.remembered { return cancel() }
        guard let plan else { return }
        if case .preparing = phase {
            switch slot.state {
            case .saved: phase = .waiting(plan)
            case .noFreeSlot: return fail(.strapFull, at: now)
            default: if now >= plan.strapAt.addingTimeInterval(-Self.lastWrite) { return fail(.failed, at: now) }
            }
        }
        let strapIsQuiet = plan.strapAt.addingTimeInterval(Self.strapIsQuietAfter)
        if now >= strapIsQuiet { slot.want(nil, quietUntil: nil, expires: nil) }
        let asksAt = plan.phoneAt?.addingTimeInterval(Self.askAfterPhone) ?? strapIsQuiet
        if case .waiting = phase, now >= asksAt { phase = .asking(plan) }
    }

    private func fail(_ how: Phase, at now: Date) {
        cancel()
        phase = how
        failedAt = now
    }

    private func store() {
        if let plan {
            defaults.set(try? JSONEncoder().encode(plan), forKey: Self.planKey)
        } else {
            defaults.removeObject(forKey: Self.planKey)
        }
    }
}
