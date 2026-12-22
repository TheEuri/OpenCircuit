import Foundation
import Observation
import OpenCircuitKit
import ZeppKit

// The alarm the strap itself keeps for the smart wake alarm: it goes off with no phone and no app
// (ZEPP_PROTOCOL.md §12). The same problem as Shortcuts' alarm (`Helio/StrapWakeAlarm.swift`) for another owner,
// and the same three parts:
// - `SmartAlarmSlotRecord`: what is wanted, and what the strap holds of it. Stored before anything is sent.
// - `SmartAlarmSlotPlanner`: pure. What the strap's list says about the record, and the one write that is missing.
// - `SmartAlarmStrapSlot`: does that on a connection, and reports only what the strap's own list showed.
//
// §15.1 says nothing is written at session setup. The exception is the one of decision 52b: a change the person made
// while the strap was away goes out at the next connection. It touches one slot, and only ever our own.

// MARK: - The record

/// What one alarm of ours should be, and what the strap holds of it.
struct SmartAlarmSlotRecord: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var alarm: SmartWakeStrapAlarm
        /// For an alarm that rings once: from then on it is over.
        var expires: Date?

        func isOver(at now: Date) -> Bool { expires.map { now >= $0 } ?? false }
    }

    enum Progress: Codable, Equatable {
        /// Still to be written.
        case due
        /// Still to be written, but the strap's ten slots hold other alarms.
        case noFreeSlot
        /// The strap took it. Its list hasn't shown it yet.
        case taken
        /// The strap's list has exactly this, as of `readAt`.
        case seen
        /// The list had it before, and says otherwise now. Only the person puts it back.
        case gone
        /// The strap took it, but its list doesn't bear that out. Only the person tries again.
        case unconfirmed
    }

    struct Wish: Codable, Equatable {
        /// nil: none of ours.
        var entry: Entry?
        /// Nothing is written before then.
        var quietUntil: Date?
        var progress: Progress = .due
    }

    /// The slot with our alarm in it.
    struct Owned: Codable, Equatable {
        let slot: UInt8
        /// As the strap's list last showed it.
        var held: Entry?
        /// Sent since then.
        var sent: Entry?
        /// Something was sent since then, and no list has told what became of it: the slot may hold `held`, `sent`
        /// or nothing.
        var isInDoubt = false

        /// The slot as the list shows it now; nil once it holds something that isn't ours. Switched off elsewhere,
        /// ours stays ours: its time and its days tell.
        func showing(_ alarm: ZeppAlarm) -> Owned? {
            guard !alarm.smartWake else { return nil }
            let shown = SmartWakeStrapAlarm(alarm)
            // `held` first. One that rang already can look just like the one sent after it: taken for the old one it
            // is written once more, taken for the new one it might never ring.
            let known = [held, sent].compactMap { $0 }
            let match = known.first { $0.alarm == shown } ?? known.first { $0.alarm.isSameAlarm(as: shown) }
            return match.map { Owned(slot: slot, held: Entry(alarm: shown, expires: $0.expires)) }
        }
    }

    /// `HelioSession.identityID`. What is known about one strap says nothing about another.
    var strapID: String?
    var wish = Wish()
    var owned: Owned?
    /// When the strap's list was last read.
    var readAt: Date?
    /// Its clock was set on that connection. Without that, nobody knows when it rings.
    var isClockSet = true

    /// Nothing wanted, and nothing of ours on the strap.
    var isEmpty: Bool { wish.entry == nil && owned == nil }
    /// Something has to be written, or deleted.
    var isDue: Bool { wish.progress == .due && !isEmpty }

    /// By the list last read, the strap has what is wanted.
    func isFulfilled(at now: Date) -> Bool {
        guard readAt != nil, let wanted = wish.entry else { return false }
        // Wanted switched off, for a skipped morning: where there is nothing, nothing goes off.
        guard let owned else { return !wanted.alarm.isEnabled }
        // One that rang already is no use for another morning, whatever its slot says.
        guard !owned.isInDoubt, let held = owned.held, !held.isOver(at: now) else { return false }
        return held.alarm == wanted.alarm
    }

    /// An alarm that rings once is no longer wanted when its time has come: written later, it would ring a day late.
    func tidied(at now: Date) -> SmartAlarmSlotRecord {
        guard let entry = wish.entry, entry.isOver(at: now) else { return self }
        var copy = self
        copy.wish = Wish(quietUntil: wish.quietUntil)
        return copy
    }

    // MARK: Storage

    static func key(_ name: String) -> String { "smartAlarm.strapSlot.\(name).v1" }

    static func load(_ name: String, from defaults: UserDefaults) -> SmartAlarmSlotRecord? {
        defaults.data(forKey: key(name)).flatMap { try? JSONDecoder().decode(SmartAlarmSlotRecord.self, from: $0) }
    }

    func save(_ name: String, to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(name))
    }
}

extension SmartWakeStrapAlarm {
    /// `Calendar` counts Sunday as 1; the strap has Monday as bit 0 (§12.3).
    init(_ alarm: ZeppAlarm) {
        let bits = (0..<7).filter { alarm.days.rawValue & (1 << UInt8($0)) != 0 }
        self.init(minuteOfDay: Int(alarm.hour) * 60 + Int(alarm.minute), weekdays: Set(bits.map { ($0 + 1) % 7 + 1 }),
                  isEnabled: alarm.isEnabled)
    }

    func inSlot(_ slot: UInt8) -> ZeppAlarm {
        var days: UInt8 = 0
        for weekday in weekdays { days |= 1 << UInt8((weekday + 5) % 7) }
        return ZeppAlarm(slot: slot, hour: UInt8(clamping: hour), minute: UInt8(clamping: minute),
                         days: ZeppAlarmDays(rawValue: days), isEnabled: isEnabled)
    }

    /// The same alarm, switched on or off. One for a single morning that is off may have rung, and the strap may have
    /// written any days into it then (§13.5).
    fileprivate func isSameAlarm(as shown: SmartWakeStrapAlarm) -> Bool {
        minuteOfDay == shown.minuteOfDay && (weekdays == shown.weekdays || (weekdays.isEmpty && !shown.isEnabled))
    }
}

// MARK: - The planner

/// The rules, without a strap, a clock or storage.
enum SmartAlarmSlotPlanner {
    enum Write: Equatable {
        /// In the lowest free slot, the one the editor takes (`ZeppAlarmEditor.add`).
        case add(ZeppAlarm)
        case replace(ZeppAlarm)
        case delete(slot: UInt8)

        var slot: UInt8 {
            switch self {
            case .add(let alarm), .replace(let alarm): return alarm.slot
            case .delete(let slot): return slot
            }
        }
    }

    /// What the strap's list says about our slot and our wish.
    /// - Parameter shortcutsSlot: the slot that holds Shortcuts' alarm. It is never ours, however much it looks like it.
    static func reading(_ alarms: [ZeppAlarm], of record: SmartAlarmSlotRecord, isClockSet: Bool, shortcutsSlot: UInt8?,
                        at now: Date) -> SmartAlarmSlotRecord {
        var next = record
        next.readAt = now
        next.isClockSet = isClockSet
        if let owned = record.owned {
            let shown = alarms.first { $0.slot == owned.slot }
            next.owned = owned.slot == shortcutsSlot ? nil : shown.flatMap { owned.showing($0) }
        }
        // Nothing wanted: whatever is still there of ours is due to go.
        guard let wanted = record.wish.entry else { return next }
        if next.isFulfilled(at: now) {
            next.owned?.held = wanted
            next.wish.progress = .seen
            return next
        }
        switch record.wish.progress {
        case .due, .noFreeSlot:
            let isFull = next.owned == nil && alarms.count >= Int(ZeppAlarm.slotCount)
            next.wish.progress = isFull ? .noFreeSlot : .due
        case .taken:
            // Ours still there as it was: replacing it once more uses no other slot. Nothing of ours there: added
            // again at every connection, an alarm the strap stores in some way of its own would fill all ten.
            next.wish.progress = next.owned == nil ? .unconfirmed : .due
        case .seen:
            next.wish.progress = .gone
        case .gone, .unconfirmed:
            break
        }
        return next
    }

    /// The same, for the list that answers a write of our own. What our slot holds then is ours, also when the strap
    /// made something else of what was sent, so the next write goes to that slot and not to one more.
    static func checking(_ check: ZeppAlarmEditor.WriteCheck, of record: SmartAlarmSlotRecord, isClockSet: Bool,
                         shortcutsSlot: UInt8?, at now: Date) -> SmartAlarmSlotRecord {
        var written = record
        if case .set(let alarm) = check.write, let shown = check.list.first(where: { $0.slot == alarm.slot }) {
            let isOld = !check.slotMatches && record.owned?.held?.alarm == SmartWakeStrapAlarm(shown)
            let new = SmartAlarmSlotRecord.Entry(alarm: SmartWakeStrapAlarm(shown), expires: record.owned?.sent?.expires)
            if !isOld { written.owned = SmartAlarmSlotRecord.Owned(slot: alarm.slot, held: new) }
        }
        var next = reading(check.list, of: written, isClockSet: isClockSet, shortcutsSlot: shortcutsSlot, at: now)
        // Another alarm changed along with it. Ours may be there, but that is nothing to call a success.
        if !check.otherSlotsUnchanged, next.wish.progress == .seen { next.wish.progress = .unconfirmed }
        return next
    }

    /// The one write that is missing, on the list that was just read. Ours is replaced where it is, so at every moment
    /// the strap holds the old alarm or the new one. No slot with anybody else's alarm is ever named.
    static func write(for record: SmartAlarmSlotRecord, on alarms: [ZeppAlarm]) -> Write? {
        guard record.isDue else { return nil }
        guard let wanted = record.wish.entry?.alarm else { return record.owned.map { .delete(slot: $0.slot) } }
        if let owned = record.owned { return .replace(wanted.inSlot(owned.slot)) }
        // The strap's list only takes new alarms switched on.
        guard wanted.isEnabled else { return nil }
        let used = Set(alarms.map(\.slot))
        return (0..<ZeppAlarm.slotCount).first { !used.contains($0) }.map { .add(wanted.inSlot($0)) }
    }

    /// Until when nothing may be written; nil: now. Nobody knows what a write does to an alarm that is going off, so
    /// the slot is left alone around the time of anything it holds, may hold, or is about to.
    static func quietUntil(_ record: SmartAlarmSlotRecord, at now: Date, calendar: Calendar) -> Date? {
        let entries = [record.owned?.held, record.owned?.sent, record.wish.entry].compactMap { $0 }
        var ends = entries.compactMap { (entry: SmartAlarmSlotRecord.Entry) -> Date? in
            var alarm = entry.alarm
            // The strap may switch one that rings once off as soon as it starts.
            if entry.expires != nil { alarm = SmartWakeStrapAlarm(minuteOfDay: alarm.minuteOfDay, weekdays: []) }
            let time = DateComponents(hour: alarm.hour, minute: alarm.minute, second: 0)
            guard let ring = calendar.nextDate(after: now.addingTimeInterval(-SmartAlarmLinkHold.quietAfter), matching: time,
                                               matchingPolicy: .nextTime),
                  now >= ring.addingTimeInterval(-SmartAlarmLinkHold.quietBefore),
                  alarm.goesOff(at: ring, calendar: calendar) else { return nil }
            return ring.addingTimeInterval(SmartAlarmLinkHold.quietAfter)
        }
        if let until = record.wish.quietUntil, until > now { ends.append(until) }
        return ends.max()
    }
}

// MARK: - On a connection

/// Keeps one alarm of ours on the strap.
///
/// Every write goes out on a list that was read right before it: the Zepp app may have filled the slot that was free.
/// A change that isn't confirmed is tried again by itself at the next connection or `check()`, and not before.
///
/// There can be two of these, the alarm and its rehearsal (`names`), each with its own slot and its own record. They
/// share the connection's one editor, which takes one write at a time, so their owner hands every event to both.
@MainActor
@Observable
final class SmartAlarmStrapSlot {
    enum State: Equatable, Sendable {
        /// Nothing wanted, nothing of ours stored.
        case none
        /// A change waits for the next connection, or for the strap to be done vibrating.
        case waitingForStrap
        /// On its way, until the strap's list confirms it.
        case saving
        /// The strap's own list had exactly this alarm at that time.
        case saved(checkedAt: Date)
        /// It was confirmed, and the strap's list now says otherwise.
        case changedElsewhere
        case noFreeSlot
        /// The strap didn't confirm the change, or leaves every read unanswered. `writeAgain()` tries once more.
        case notConfirmed
        /// No change can be made on this connection: the strap offers no alarms, or its list makes no sense.
        case unavailable
    }

    nonisolated static let main = "main"
    nonisolated static let rehearsal = "rehearsal"
    nonisolated static let names = [main, rehearsal]

    private(set) var state: State = .none
    /// What goes off on the strap, whatever is wanted meanwhile: ours, as its list last confirmed it. nil also when
    /// that can't be counted on: it rang already, the strap's clock couldn't be set, or a change went out and nobody
    /// knows what became of it.
    private(set) var held: SmartWakeStrapAlarm?
    /// A change is on its way to a connected strap, so `tick(at:)` is needed.
    private(set) var isWorking = false
    /// Called after every change of `state` or `held`.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    @ObservationIgnored private let name: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private var record: SmartAlarmSlotRecord {
        didSet { if record != oldValue { record.save(name, to: defaults) } }
    }

    // The rest is about this connection only.
    @ObservationIgnored private weak var strap: (any SmartAlarmStrap)?
    /// A write of ours is out.
    @ObservationIgnored private var isWriting = false
    /// One try for each wish, connection and `check()`: a strap that said no would say it again.
    @ObservationIgnored private var hasTried = false
    @ObservationIgnored private var wantsList = false
    @ObservationIgnored private var failedReads = 0
    @ObservationIgnored private var nextRead = Date.distantPast
    /// A strap busy with something else may let a read go by. This many in a row are worth saying.
    private static let readPause: TimeInterval = 15
    private static let failedReadsToSay = 3

    init(name: String = SmartAlarmStrapSlot.main, defaults: UserDefaults = .standard,
         clock: @escaping () -> Date = Date.init, calendar: @escaping () -> Calendar = { .current }) {
        self.name = name
        self.defaults = defaults
        self.clock = clock
        self.calendar = calendar
        record = SmartAlarmSlotRecord.load(name, from: defaults) ?? SmartAlarmSlotRecord()
        carryOn(at: clock())
    }

    // MARK: For everyone else who lists or plans alarms

    /// The slot that alarm holds on that strap.
    nonisolated static func slot(of name: String, strapID: String, defaults: UserDefaults = .standard) -> UInt8? {
        guard let record = SmartAlarmSlotRecord.load(name, from: defaults), record.strapID == strapID else { return nil }
        return record.owned?.slot
    }

    nonisolated static func ownedSlots(strapID: String, defaults: UserDefaults) -> Set<UInt8> {
        Set(names.compactMap { slot(of: $0, strapID: strapID, defaults: defaults) })
    }

    // MARK: For its owner

    /// The alarm the strap should hold; nil: none of ours. The same as before costs nothing. Another one is written as
    /// soon as the strap can take it, but not before `quietUntil`, and one that rings once not at all from `expires` on.
    func want(_ alarm: SmartWakeStrapAlarm?, quietUntil: Date?, expires: Date?) {
        let now = clock()
        var entry = alarm.map { SmartAlarmSlotRecord.Entry(alarm: $0, expires: expires) }
        if entry?.isOver(at: now) == true { entry = nil }
        if entry == record.wish.entry {
            record.wish.quietUntil = quietUntil
        } else {
            record.wish = SmartAlarmSlotRecord.Wish(entry: entry, quietUntil: quietUntil)
            startAfresh()
        }
        carryOn(at: now)
    }

    /// Reads the strap's list again. A change the strap didn't confirm gets another try with it.
    func check() {
        wantsList = true
        startAfresh()
        carryOn(at: clock())
    }

    /// The person tapped "Save again". The list is read first, as before every write: it may be there after all.
    func writeAgain() {
        switch record.wish.progress {
        case .taken, .gone, .unconfirmed, .noFreeSlot: record.wish.progress = .due
        case .due, .seen: break
        }
        check()
    }

    /// A connection that finished its setup.
    func attach(to strap: any SmartAlarmStrap) {
        if self.strap !== strap { isWriting = false }
        self.strap = strap
        if record.strapID != strap.identityID {
            let wish = SmartAlarmSlotRecord.Wish(entry: record.wish.entry, quietUntil: record.wish.quietUntil)
            record = SmartAlarmSlotRecord(strapID: strap.identityID, wish: wish)
        }
        check()
    }

    func detach() {
        strap = nil
        startAfresh()
        carryOn(at: clock())
    }

    /// About once a second while the app runs: waits that are over.
    func tick(at now: Date) { carryOn(at: now) }

    // MARK: What the strap says

    /// Setup has read the strap's alarms.
    func setupRead() {
        guard let alarms = strap?.alarmEditor?.alarms else { return }
        editorSaid(.listRead(alarms))
    }

    /// Every event of the editor, whoever asked for it: any list confirms our alarm or refutes it.
    func editorSaid(_ event: ZeppAlarmEditor.Event) {
        guard strap != nil else { return }
        let now = clock()
        // The editor has one write out at a time: while ours is, what it says about a write is about ours.
        let isOurs = isWriting
        switch event {
        case .listRead(let alarms):
            // Setup hands its list round twice. The second time ours may be out already, and isn't in that list.
            if !isOurs { take(alarms, at: now) }
        case .listUnreadable:
            wantsList = true
            failedReads += 1
            nextRead = now.addingTimeInterval(Self.readPause * Double(failedReads))
            carryOn(at: now)
        case .changedOnStrap:
            wantsList = true
            carryOn(at: now)
        case .writeAcknowledged:
            // From here on only the list counts, unless the wish is a newer one than the strap took.
            if isOurs, let sent = record.owned?.sent, sent == record.wish.entry { record.wish.progress = .taken }
        case .writeFailed, .writeUnverified:
            // The strap may have stored it all the same: its list tells.
            if isOurs { wantsList = true }
            isWriting = false
            carryOn(at: now)
        case .writeChecked(let check):
            isWriting = false
            take(check.list, answering: isOurs ? check : nil, at: now)
        }
    }

    /// A list the strap sent just now, and what follows from it.
    private func take(_ alarms: [ZeppAlarm], answering check: ZeppAlarmEditor.WriteCheck? = nil, at now: Date) {
        tidy(at: now)
        guard !record.isEmpty, let strapID = record.strapID, let editor = strap?.alarmEditor else { return show(at: now) }
        let shortcutsSlot = StrapWakeAlarmStore(defaults: defaults).managedSlot(strapID: strapID, alarms: alarms)
        if let check {
            record = SmartAlarmSlotPlanner.checking(check, of: record, isClockSet: editor.isTimeSet,
                                                    shortcutsSlot: shortcutsSlot, at: now)
        } else {
            record = SmartAlarmSlotPlanner.reading(alarms, of: record, isClockSet: editor.isTimeSet,
                                                   shortcutsSlot: shortcutsSlot, at: now)
        }
        wantsList = editor.isListStale
        failedReads = 0
        nextRead = .distantPast
        carryOn(at: now, with: alarms)
    }

    // MARK: Step by step

    private func startAfresh() {
        hasTried = false
        failedReads = 0
        nextRead = .distantPast
    }

    /// An alarm that rang once ends by itself, and taking it off the strap is a new thing to try.
    private func tidy(at now: Date) {
        let tidied = record.tidied(at: now)
        guard tidied != record else { return }
        record = tidied
        startAfresh()
    }

    private enum Access {
        case away
        /// Connected, without alarms.
        case unavailable
        case ready(any SmartAlarmStrap, ZeppAlarmEditor)
    }

    private var access: Access {
        guard let strap, strap.isLinkConnected else { return .away }
        guard let editor = strap.alarmEditor, editor.capabilities.isSupported(.alarms),
              editor.malformedList == nil else { return .unavailable }
        return .ready(strap, editor)
    }

    /// The next step, if there is one. Whatever can end a wait comes through here: the editor, the clock, a connection,
    /// a new wish.
    /// - Parameter alarms: the list the strap sent just now. Only then is anything written.
    private func carryOn(at now: Date, with alarms: [ZeppAlarm]? = nil) {
        defer { show(at: now) }
        tidy(at: now)
        guard case .ready(let strap, let editor) = access else {
            isWriting = false
            return
        }
        guard !record.isEmpty, !isWriting, !editor.isBusy else { return }
        let mayWrite = record.isDue && !hasTried && editor.isTimeSet && quietUntil(at: now) == nil
        if let alarms, !editor.isListStale {
            // What still waits now waits for the clock or for somebody, not for another list.
            if mayWrite, let write = SmartAlarmSlotPlanner.write(for: record, on: alarms) { send(write, to: strap) }
            return
        }
        let isClockNews = editor.isTimeSet && !record.isClockSet
        guard mayWrite || wantsList || isClockNews, now >= nextRead else { return }
        nextRead = now.addingTimeInterval(Self.readPause)
        strap.readAlarms()
    }

    private func quietUntil(at now: Date) -> Date? {
        SmartAlarmSlotPlanner.quietUntil(record, at: now, calendar: calendar())
    }

    private func send(_ write: SmartAlarmSlotPlanner.Write, to strap: any SmartAlarmStrap) {
        hasTried = true
        isWriting = true
        // The record comes first: an app that ends now must know its own alarm when it meets it again.
        let before = record.owned
        var owned = before ?? SmartAlarmSlotRecord.Owned(slot: write.slot)
        owned.sent = record.wish.entry
        owned.isInDoubt = true
        record.owned = owned
        let refusal: String?
        switch write {
        case .add(let alarm):
            refusal = strap.addAlarm(hour: alarm.hour, minute: alarm.minute, days: alarm.days, quiet: true)
        case .replace(let alarm):
            refusal = strap.replaceAlarm(alarm, quiet: true)
        case .delete(let slot):
            refusal = strap.deleteAlarm(slot: slot, quiet: true)
        }
        guard let refusal else { return }
        // Nothing was sent.
        isWriting = false
        record.owned = before
        helioLog.error("smart alarm: \(self.name, privacy: .public) not sent to the strap (\(refusal, privacy: .public))")
    }

    // MARK: What it shows

    private func show(at now: Date) {
        let next = status(at: now)
        var holds: SmartWakeStrapAlarm?
        if record.isClockSet, let owned = record.owned, let held = owned.held, !held.isOver(at: now),
           !owned.isInDoubt || next.isWorking { holds = held.alarm }
        if isWorking != next.isWorking { isWorking = next.isWorking }
        guard state != next.state || held != holds else { return }
        if state != next.state {
            // Without the time a list was read.
            let label = String(String(describing: next.state).prefix { $0 != "(" })
            helioLog.notice("smart alarm: \(self.name, privacy: .public) on the strap: \(label, privacy: .public)")
        }
        state = next.state
        held = holds
        onChange?()
    }

    private func status(at now: Date) -> (state: State, isWorking: Bool) {
        guard !record.isEmpty else { return (.none, false) }
        guard !isWriting else { return (.saving, true) }
        // As the list last showed it. A strap whose clock wasn't set may go off at any time.
        var asRead = State.waitingForStrap
        if let readAt = record.readAt, record.isClockSet { asRead = .saved(checkedAt: readAt) }
        switch record.wish.progress {
        case .gone:
            return (.changedElsewhere, false)
        case .unconfirmed:
            return (.notConfirmed, false)
        case .noFreeSlot:
            return (.noFreeSlot, false)
        case .seen:
            // Also when a later read fails: that takes nothing back, and the time says how old it is.
            return (asRead, false)
        case .due, .taken:
            // Changed and changed back again, the strap has had it all along.
            let isThere = record.isFulfilled(at: now)
            switch access {
            case .away:
                return (isThere ? asRead : .waitingForStrap, false)
            case .unavailable:
                return (isThere ? asRead : .unavailable, false)
            case .ready(_, let editor):
                // Tried, and the list read since doesn't have it. Or no list comes at all.
                if hasTried && !wantsList || failedReads >= Self.failedReadsToSay {
                    return (isThere ? asRead : .notConfirmed, false)
                }
                guard editor.isTimeSet else { return (.waitingForStrap, false) }
                let waits = record.isDue && !hasTried && quietUntil(at: now) != nil
                return (waits ? .waitingForStrap : .saving, true)
            }
        }
    }
}
