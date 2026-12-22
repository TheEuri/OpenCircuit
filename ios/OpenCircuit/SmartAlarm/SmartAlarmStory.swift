import Foundation
import OpenCircuitKit

/// What the smart wake alarm says right now, in words. The card, the screen and the tests all take it from here,
/// so they can't disagree.
///
/// Two kinds of trouble stay apart. When the alarm at the wake-up time itself is in doubt, the headline says what
/// to do about it. When only the early vibration can't happen, that is said in its own row, and the wake-up time
/// stands.
struct SmartAlarmStory: Equatable {
    enum Scene: Equatable, Sendable {
        /// Never set: the explanation comes first.
        case first
        case off
        /// A wake-up time is coming, or is under way.
        case coming
        /// What happened this morning.
        case morning
    }

    enum Tone: Equatable, Sendable { case good, attention, quiet }

    struct Line: Equatable {
        var tone: Tone = .quiet
        var text: String
    }

    /// The words around the time in the middle of the dial.
    struct Centre: Equatable {
        var eyebrow: String
        var time: Date
        var tail: String
    }

    struct Row: Equatable, Identifiable {
        var mark: SmartAlarmMark.Kind
        var title: String
        var value = ""
        var line: Line?
        var id: String { title }
    }

    /// The one thing to do about the headline.
    enum Action: Equatable, Sendable {
        case test
        /// iOS hasn't asked yet, or was told no.
        case allow
        case saveAgain, storeOnStrapAgain, showStrapAlarms, undoSkip

        var title: String {
            switch self {
            case .test: return String(localized: "Test")
            case .allow: return String(localized: "Allow")
            case .saveAgain, .storeOnStrapAgain: return String(localized: "Save again")
            case .showStrapAlarms: return String(localized: "See the strap's alarms")
            case .undoSkip: return String(localized: "Undo")
            }
        }
    }

    /// The Sleep tab's card: one time, one word, one line, one detail.
    struct Card: Equatable {
        var time: Date?
        var word = ""
        var line: Line?
        var detail: String
    }

    var scene: Scene
    var centre: Centre
    var headline: Line?
    var detail: String?
    var action: Action?
    /// The button of the morning, and what pressing it cancels; nil when nothing is left to cancel.
    var canSayUp: String?
    var rowsTitle = ""
    var rows: [Row] = []
    var footer: String?
    var dial: SmartAlarmDialModel
    var card: Card

    // MARK: Limits of our own

    /// A morning is the news for this long. After that the next alarm is.
    static let morningLasts: TimeInterval = 6 * 3600
    /// "I'm up" is offered this long before the wake-up time.
    static let upFrom: TimeInterval = 3 * 3600
    /// Enough for a night, and still worth charging first.
    static let modestBattery = 30
    static let lowPhoneBattery = 20

    // MARK: Telling it

    static func tell(_ s: SmartAlarmSnapshot, at now: Date, calendar: Calendar = .current) -> SmartAlarmStory {
        let teller = Teller(s: s, now: now, calendar: calendar)
        if let morning = teller.morning { return teller.tell(morning) }
        if let next = s.next { return teller.tell(next) }
        return teller.tellOff()
    }

    /// "tomorrow" on a card, "Wednesday" when it is further away.
    static func dayWord(_ date: Date, at now: Date, calendar: Calendar) -> String {
        switch days(from: now, to: date, calendar) {
        case 0: return String(localized: "today")
        case 1: return String(localized: "tomorrow")
        default: return weekday(date)
        }
    }

    static func weekday(_ date: Date) -> String { date.formatted(.dateTime.weekday(.wide)) }

    fileprivate static func days(from now: Date, to date: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }
}

// MARK: - The teller

private struct Teller {
    let s: SmartAlarmSnapshot
    let now: Date
    let calendar: Calendar

    private func clock(_ date: Date) -> String { SmartAlarmNotice.clock(date) }
    private var strapIsSet: Bool { s.strapCovers }
    private var phoneIsSet: Bool { s.settings.phoneRings && s.phoneState == .ready }
    private var isSaving: Bool {
        s.strapState == .saving || (s.settings.phoneRings && [.off, .saving].contains(s.phoneState))
    }

    /// The morning that is still the news; nil when the next alarm is.
    var morning: SmartWakeMorning? {
        if let night = s.night, night.calledAt != nil { return night }
        guard let last = s.mornings.first, now < last.deadline.addingTimeInterval(SmartAlarmStory.morningLasts) else { return nil }
        // Given another time since: that one is the news.
        let set = calendar.dateComponents([.hour, .minute], from: last.deadline)
        guard (set.hour ?? 0) * 60 + (set.minute ?? 0) == s.settings.minuteOfDay else { return nil }
        // Before the wake-up time it is over only when the strap vibrated or the person was up.
        guard last.calledAt != nil || last.confirmedAt != nil || now >= last.deadline else { return nil }
        // Told never to vibrate early: such a morning is news only when the person ended it.
        return last.outcome == .deadlineOnly ? nil : last
    }

    // MARK: Off

    func tellOff() -> SmartAlarmStory {
        let isNew = s.settings.armedAt == nil && s.mornings.isEmpty && s.lastRehearsal == nil && !s.settings.isOn
        let time = calendar.date(bySettingHour: s.settings.hour, minute: s.settings.minute, second: 0, of: now) ?? now
        let card = SmartAlarmStory.Card(detail: String(
            localized: "Vibrates the strap at the time you set, or a little earlier if you're already stirring."))
        guard !isNew else {
            // The picture of an alarm, for the explanation beside it.
            let example = SmartAlarmDialModel(deadline: time, windowMinutes: s.settings.windowMinutes,
                                              phoneAt: time.addingTimeInterval(TimeInterval(s.settings.phoneDelayMinutes * 60)),
                                              calendar: calendar)
            return SmartAlarmStory(scene: .first, centre: .init(eyebrow: String(localized: "Wake up by"), time: time, tail: ""),
                                   dial: example, card: card)
        }
        return SmartAlarmStory(scene: .off, centre: .init(eyebrow: String(localized: "Alarm for"), time: time, tail: ""),
                               headline: .init(text: String(localized: "The alarm is off")),
                               detail: String(localized: "Nothing will vibrate or go off."), dial: .off, card: card)
    }

    // MARK: Before the wake-up time

    func tell(_ next: SmartWakeOccurrence) -> SmartAlarmStory {
        let isNight = now >= next.nightStart, isDue = now >= next.deadline
        let verdict = isDue ? due(next) : verdict(next)
        let windowIsUsable = !isNight || [.following, .starting, .calling].contains(s.tonight.kind)
        var story = SmartAlarmStory(
            scene: .coming,
            centre: .init(eyebrow: next.windowMinutes > 0 ? String(localized: "Wake up by") : String(localized: "Wake up at"),
                          time: next.deadline, tail: SmartAlarmStory.weekday(next.deadline)),
            headline: verdict.line, detail: verdict.detail, action: verdict.action,
            rowsTitle: isNight ? String(localized: "Tonight") : String(localized: "Next alarm"),
            rows: [windowRow(next), strapRow(next), phoneRow].compactMap { $0 },
            footer: footer,
            dial: SmartAlarmDialModel(deadline: next.deadline, windowMinutes: next.windowMinutes, windowIsUsable: windowIsUsable,
                                      phoneAt: s.phoneAt, record: now >= next.windowStart ? s.night : nil, calendar: calendar),
            card: .init(time: next.deadline, word: SmartAlarmStory.dayWord(next.deadline, at: now, calendar: calendar),
                        line: verdict.cardLine ?? verdict.line, detail: verdict.cardDetail ?? verdict.detail ?? ""))
        if now >= next.deadline.addingTimeInterval(-SmartAlarmStory.upFrom) { story.canSayUp = whatUpCancels(next.deadline) }
        return story
    }

    private struct Verdict {
        var line: SmartAlarmStory.Line
        var detail: String?
        var action: SmartAlarmStory.Action?
        /// Shorter, where the card has no room for the whole of it.
        var cardLine: SmartAlarmStory.Line?
        var cardDetail: String?

        static func attention(_ text: String, _ detail: String, _ action: SmartAlarmStory.Action? = nil,
                              card: String? = nil) -> Verdict {
            Verdict(line: .init(tone: .attention, text: text), detail: detail, action: action, cardDetail: card)
        }
    }

    /// The wake-up time has come, and nobody recorded this night.
    private func due(_ next: SmartWakeOccurrence) -> Verdict {
        Verdict(line: .init(text: String(localized: "\(clock(next.deadline)), time to wake up")))
    }

    /// The first thing that matters, most urgent first.
    private func verdict(_ next: SmartWakeOccurrence) -> Verdict {
        let at = clock(next.deadline)
        let stillSet = String(localized: "The \(at) alarm is still set.")
        if let trouble = settingTrouble(next, at: at) { return trouble }
        if now >= next.windowStart, [.following, .starting].contains(s.tonight.kind) {
            return Verdict(line: .init(text: String(localized: "Looking for a good moment")), detail: String(localized: "Until \(at)."))
        }
        if now >= next.nightStart, let trouble = nightTrouble(next, at: at, stillSet: stillSet) { return trouble }
        if let skipped = s.skipped {
            let title: String
            switch SmartAlarmStory.days(from: now, to: skipped, calendar) {
            case 0: title = String(localized: "No alarm today")
            case 1: title = String(localized: "No alarm tomorrow")
            default: title = String(localized: "Skipping \(SmartAlarmStory.weekday(skipped))")
            }
            return Verdict(line: .init(text: title),
                           detail: String(localized: "The next one is \(SmartAlarmStory.weekday(next.deadline)), at \(at)."),
                           action: .undoSkip)
        }
        if let test = testTrouble() { return test }

        let line: String
        switch SmartAlarmStory.days(from: now, to: next.deadline, calendar) {
        case 0: line = String(localized: "All set for today")
        case 1: line = String(localized: "All set for tomorrow")
        default: line = String(localized: "All set for \(SmartAlarmStory.weekday(next.deadline))")
        }
        return Verdict(line: .init(tone: .good, text: line), cardLine: .init(tone: .good, text: String(localized: "All set")),
                       cardDetail: next.windowMinutes > 0 ? String(localized: "Can vibrate from \(clock(next.windowStart)).")
                           : String(localized: "The strap vibrates at \(at), never before."))
    }

    /// The alarm isn't, or isn't yet, where it has to be.
    private func settingTrouble(_ next: SmartWakeOccurrence, at: String) -> Verdict? {
        let phoneIsWanted = s.settings.phoneRings
        if !strapIsSet, !phoneIsSet {
            if isSaving { return Verdict(line: .init(text: String(localized: "Saving to the strap…"))) }
            let title = String(localized: "Nothing will go off at \(at)")
            if !phoneIsWanted {
                return .attention(title, String(localized: "The alarm isn't on the strap yet, and the iPhone is set to stay silent. Keep the strap near the iPhone."),
                                  strapAction)
            }
            if s.phoneState == .notAllowed {
                return .attention(title, String(localized: "The alarm isn't on the strap yet, and iOS doesn't let OpenCircuit use alarms."), .allow)
            }
            return .attention(title, String(localized: "iOS didn't accept the alarm."), .saveAgain)
        }
        if phoneIsWanted, strapIsSet {
            if s.phoneState == .notAllowed {
                return .attention(String(localized: "Allow the iPhone alarm"),
                                  String(localized: "Without that the iPhone doesn't go off. The strap still vibrates at \(at)."), .allow)
            }
            if s.phoneState == .failed {
                return .attention(String(localized: "Save the alarm again"),
                                  String(localized: "iOS didn't accept the iPhone alarm. The strap still vibrates at \(at)."), .saveAgain)
            }
        }
        guard !strapIsSet else { return nil }
        let phone = clock(s.phoneAt ?? next.deadline)
        switch s.strapState {
        case .saving:
            return Verdict(line: .init(text: String(localized: "Saving to the strap…")))
        case .changedElsewhere:
            return .attention(String(localized: "Save the alarm on the strap again"),
                              String(localized: "It was changed or deleted outside this screen. Until then only the iPhone goes off, at \(phone)."),
                              .storeOnStrapAgain)
        case .notConfirmed:
            return .attention(String(localized: "Save the alarm on the strap again"),
                              String(localized: "The strap didn't confirm it. Until then only the iPhone goes off, at \(phone)."), .storeOnStrapAgain)
        case .noFreeSlot:
            return .attention(String(localized: "Delete an alarm from the strap"),
                              String(localized: "It's full (10 alarms). Until then only the iPhone goes off, at \(phone)."), .showStrapAlarms)
        case .unavailable:
            return Verdict(line: .init(text: String(localized: "Only the iPhone goes off")),
                           detail: String(localized: "This strap doesn't store alarms."))
        case .none, .waitingForStrap, .saved:
            let detail: String
            switch difference(next) {
            case .time(let old):
                detail = String(localized: "It still has the \(old) alarm. The \(at) one applies as soon as it connects.")
            case .days:
                detail = String(localized: "It still has the old days. The change applies as soon as it connects.")
            case nil:
                detail = String(localized: "The alarm isn't on it yet. Until then only the iPhone goes off, at \(phone).")
            }
            return .attention(String(localized: "Keep the strap near the iPhone"), detail)
        }
    }

    private var strapAction: SmartAlarmStory.Action? {
        switch s.strapState {
        case .changedElsewhere, .notConfirmed: return .storeOnStrapAgain
        case .noFreeSlot: return .showStrapAlarms
        case .none, .waitingForStrap, .saving, .saved, .unavailable: return nil
        }
    }

    /// Everything is set. What could still go wrong before the morning?
    private func nightTrouble(_ next: SmartWakeOccurrence, at: String, stillSet: String) -> Verdict? {
        if s.bluetoothIsOff {
            return .attention(String(localized: "Turn on Bluetooth"),
                              String(localized: "Without it the strap can't vibrate early. The \(at) alarm is still set."), card: stillSet)
        }
        if s.isCharging {
            return .attention(String(localized: "Put the strap on"),
                              String(localized: "It's charging. On the charger, only the iPhone can wake you."),
                              card: String(localized: "It's charging."))
        }
        if let battery = s.battery, battery < SmartAlarmController.lowestBattery {
            return .attention(String(localized: "Charge the strap"),
                              String(localized: "It's at \(String(battery))%. Below 20% the app stops following, to leave battery for the \(at) alarm."),
                              card: stillSet)
        }
        switch s.tonight {
        case .notWorn, .noHeartRate:
            return .attention(String(localized: "Put the strap on"),
                              String(localized: "It isn't reading your heart rate. If you're wearing it, make it snug. The \(at) alarm is still set."),
                              card: stillSet)
        case .strapAway(let since):
            let detail = since.map { String(localized: "No contact since \(clock($0)). The \(at) alarm is still set.") }
                ?? String(localized: "They aren't connected. The \(at) alarm is still set.")
            return .attention(String(localized: "Keep the strap near the iPhone"), detail, card: stillSet)
        case .off, .later, .starting, .following, .lowBattery, .calling, .called, .over:
            break
        }
        if let battery = s.battery, battery < SmartAlarmStory.modestBattery {
            return .attention(String(localized: "Charge the strap before bed"),
                              String(localized: "It's at \(String(battery))%. When it passes 20%, it vibrates by itself to warn you."), card: stillSet)
        }
        if phoneIsSet, let phone = s.phoneBattery, phone < SmartAlarmStory.lowPhoneBattery {
            return .attention(String(localized: "Charge the iPhone"),
                              String(localized: "It's at \(String(phone))%. If it dies, only the strap vibrates, at \(at)."), card: stillSet)
        }
        return nil
    }

    private func testTrouble() -> Verdict? {
        guard let last = s.lastRehearsal else {
            return Verdict(line: .init(text: String(localized: "Saved. Not tested yet")),
                           detail: String(localized: "It takes three minutes and shows whether it wakes you."), action: .test)
        }
        guard !last.isGood else { return nil }
        let detail: String
        switch (last.feltStrap, last.heardPhone) {
        case (false, false): detail = String(localized: "In the last test you didn't feel the strap or hear the iPhone.")
        case (false, true): detail = String(localized: "You didn't feel the strap in the last test. Make it snug first.")
        default: detail = String(localized: "You didn't hear the iPhone in the last test. Turn the volume up first.")
        }
        return .attention(String(localized: "Test again"), detail, .test)
    }

    // MARK: The three rows

    private func windowRow(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Row? {
        guard next.windowMinutes > 0 else { return nil }
        let line: SmartAlarmStory.Line
        switch s.tonight {
        case _ where madeTooLate(for: next):
            line = .init(text: String(localized: "Not today: you just saved the alarm."))
        case .later(let from):
            line = .init(text: String(localized: "Starts following the strap at \(clock(from))."))
        case .starting:
            line = .init(text: String(localized: "Waiting for the first reading."))
        case .following, .calling:
            line = .init(tone: .good, text: String(localized: "Following the strap."))
        case .notWorn, .noHeartRate:
            line = .init(tone: .attention, text: String(localized: "Only if you're wearing the strap."))
        case .strapAway:
            line = s.isCharging ? .init(tone: .attention, text: String(localized: "Only if you're wearing the strap."))
                                : .init(tone: .attention, text: String(localized: "Only with the strap near the iPhone."))
        case .lowBattery:
            line = .init(tone: .attention, text: String(localized: "Only with more battery."))
        case .off, .called, .over:
            return nil
        }
        return .init(mark: line.tone == .attention ? .windowOff : .window, title: String(localized: "Can vibrate early"),
                     value: "\(clock(next.windowStart)) – \(clock(next.lastCall))", line: line)
    }

    /// Nobody is called right after making the alarm (`SmartWakeNight.quietAfterArming`), and the window ends first.
    private func madeTooLate(for next: SmartWakeOccurrence) -> Bool {
        s.settings.armedAt.map { $0.addingTimeInterval(SmartWakeNight.quietAfterArming) > next.lastCall } ?? false
    }

    private func strapRow(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Row {
        .init(mark: .strap, title: String(localized: "The strap vibrates"), value: clock(next.deadline), line: strapLine(next))
    }

    private func strapLine(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Line {
        switch s.strapState {
        case .saved(let checkedAt) where strapIsSet:
            let text = calendar.isDate(checkedAt, inSameDayAs: now)
                ? String(localized: "Saved on the strap. Checked at \(clock(checkedAt)).")
                : String(localized: "Saved on the strap. Checked on \(checkedAt.formatted(.dateTime.day().month())).")
            return .init(tone: .good, text: text)
        case .saving: return .init(text: String(localized: "Saving to the strap…"))
        case .changedElsewhere: return .init(tone: .attention, text: String(localized: "Changed or deleted outside this screen."))
        case .notConfirmed: return .init(tone: .attention, text: String(localized: "The strap didn't confirm it."))
        case .unavailable: return .init(text: String(localized: "This strap doesn't store alarms."))
        case .none, .waitingForStrap, .noFreeSlot, .saved:
            switch difference(next) {
            case .time(let old): return .init(tone: .attention, text: String(localized: "The strap still has the \(old) alarm."))
            case .days: return .init(tone: .attention, text: String(localized: "The strap still has the old days."))
            case nil: return .init(tone: .attention, text: String(localized: "Not on the strap yet."))
            }
        }
    }

    private enum Difference { case time(String), days }

    /// How the alarm the strap still has differs from the one that is wanted; nil when it has none.
    private func difference(_ next: SmartWakeOccurrence) -> Difference? {
        guard let held = s.strapHolds else { return nil }
        guard held.minuteOfDay != s.settings.minuteOfDay else { return .days }
        let old = calendar.date(bySettingHour: held.minuteOfDay / 60, minute: held.minuteOfDay % 60, second: 0, of: next.deadline)
        return .time(clock(old ?? next.deadline))
    }

    private var phoneRow: SmartAlarmStory.Row? {
        guard let at = s.phoneAt else {
            return .init(mark: .phone, title: String(localized: "The iPhone stays silent"),
                         line: .init(text: String(localized: "Only the strap, as you chose.")))
        }
        let line: SmartAlarmStory.Line
        switch s.phoneState {
        case .ready where s.phoneIsRealAlarm:
            line = .init(tone: .good, text: String(localized: "Even in silent mode or with a Focus on."))
        case .ready:
            line = .init(text: String(localized: "As a notification. Silent mode or a Focus can mute it."))
        case .off, .saving:
            line = .init(text: String(localized: "Saving on the iPhone…"))
        case .notAllowed:
            line = .init(tone: .attention, text: String(localized: "Not allowed yet."))
        case .failed:
            line = .init(tone: .attention, text: String(localized: "iOS didn't accept the alarm."))
        }
        return .init(mark: .phone, title: String(localized: "The iPhone goes off"), value: clock(at), line: line)
    }

    private var footerForStrap: String { String(localized: "To stop the strap, tap it a few times.") }

    private var footer: String {
        var parts = [footerForStrap]
        if s.settings.phoneRings { parts.append(String(localized: "That doesn't cancel the iPhone alarm.")) }
        parts.append(String(localized: "Keep the iPhone nearby and don't swipe OpenCircuit closed. Zepp can stay open."))
        return parts.joined(separator: " ")
    }

    // MARK: The morning

    /// What "I'm up" still has to cancel for this wake-up time; nil when everything has gone off.
    private func whatUpCancels(_ deadline: Date) -> String? {
        let strap = strapIsSet && deadline > now ? clock(deadline) : nil
        let phone = s.phoneAt.flatMap { s.phoneState == .ready && $0 > now ? clock($0) : nil }
        switch (strap, phone) {
        case let (strap?, phone?): return String(localized: "Cancels the strap's alarm at \(strap) and the iPhone's at \(phone).")
        case let (strap?, nil): return String(localized: "Cancels the strap's alarm at \(strap).")
        case let (nil, phone?): return String(localized: "Cancels the iPhone alarm at \(phone).")
        case (nil, nil): return nil
        }
    }

    func tell(_ morning: SmartWakeMorning) -> SmartAlarmStory {
        let deadline = morning.deadline, at = clock(deadline)
        // Still this morning's alarm: the strap vibrated early, and the wake-up time is to come or just came.
        let isUnderWay = s.next?.deadline == deadline
        let isSkipped = s.skipped.map { calendar.isDate($0, inSameDayAs: deadline) } ?? false
        var story = SmartAlarmStory(
            scene: .morning, centre: .init(eyebrow: String(localized: "Alarm for"), time: deadline,
                                           tail: SmartAlarmStory.dayWord(deadline, at: now, calendar: calendar)),
            dial: SmartAlarmDialModel(deadline: deadline, windowMinutes: morning.windowMinutes,
                                      phoneAt: isSkipped ? nil : phoneAt(deadline), record: morning, isOver: true, calendar: calendar),
            card: .init(time: deadline, word: String(localized: "at the set time"), detail: ""))

        switch morning.outcome {
        case .calledEarly(let time):
            let early = String(max(1, Int((deadline.timeIntervalSince(time) / 60).rounded())))
            story.centre = .init(eyebrow: String(localized: "Vibrated at"), time: time, tail: String(localized: "\(early) min early"))
            if let usual = morning.usualHeartRate, let risen = morning.risenHeartRate {
                story.detail = String(localized: "Your heart rate rose from \(String(usual)) to \(String(risen)) bpm.")
            }
            story.card = .init(time: time, word: String(localized: "vibrated early"),
                               line: .init(text: String(localized: "Your heart rate rose")),
                               detail: String(localized: "\(early) min before \(at)."))
        case .wasUp(let time):
            story.headline = .init(text: String(localized: "You were up first"))
            story.detail = String(localized: "At \(clock(time)), before any vibration.")
        case .waited:
            story.headline = .init(text: String(localized: "No clear sign before"))
            story.detail = String(localized: "That's common. The \(at) alarm was still set.")
            story.card.detail = String(localized: "The night was followed to the end.")
        case .deadlineOnly:
            story.headline = .init(text: String(localized: "Only at the set time"))
            story.detail = String(localized: "As you chose.")
        case .couldNotFollow(.strapDidNotAnswer):
            story.headline = .init(text: String(localized: "The strap didn't answer"))
            story.detail = String(localized: "OpenCircuit tried to make it vibrate early and got no answer.")
        case .couldNotFollow(let problem):
            let reason = Self.reason(problem, since: morning.problemSince.map(clock))
            story.headline = .init(text: String(localized: "The night wasn't followed"))
            story.detail = reason + " " + String(localized: "Only the \(at) alarm was left.")
            story.card.detail = reason
        }
        if story.card.line == nil { story.card.line = story.headline }
        if story.card.detail.isEmpty { story.card.detail = story.detail ?? "" }

        if isSkipped {
            tellUp(&story, deadline: deadline)
        } else if isUnderWay, let cancels = whatUpCancels(deadline) {
            story.canSayUp = cancels
            story.rowsTitle = String(localized: "Still to come")
            story.rows = leftToday(deadline)
            story.footer = String(localized: "To sleep a little longer, do nothing.")
        } else if !isUnderWay, let next = s.next {
            story.rowsTitle = String(localized: "Next alarm")
            story.rows = [nextRow(next)]
        }
        return story
    }

    static func reason(_ problem: SmartWakeProblem, since: String?) -> String {
        switch problem {
        case .strapAway:
            return since.map { String(localized: "The strap went out of reach at \($0).") } ?? String(localized: "The strap was out of reach.")
        case .lowBattery: return String(localized: "The strap's battery was too low.")
        case .noHeartRate: return String(localized: "The strap wasn't reading your heart rate.")
        case .notRunning: return String(localized: "OpenCircuit didn't get to follow the strap.")
        case .strapDidNotAnswer: return String(localized: "The strap didn't answer.")
        }
    }

    private func phoneAt(_ deadline: Date) -> Date? {
        s.settings.phoneRings ? deadline.addingTimeInterval(TimeInterval(s.settings.phoneDelayMinutes * 60)) : nil
    }

    /// "I'm up" was pressed. The iPhone's alarm is gone at once; the strap's when the strap says so.
    private func tellUp(_ story: inout SmartAlarmStory, deadline: Date) {
        story.action = .undoSkip
        story.detail = nil
        guard s.strapIgnoresSkip else {
            story.headline = .init(tone: .good, text: String(localized: "Nothing else goes off today"))
            return
        }
        story.headline = .init(tone: .good, text: String(localized: "The iPhone won't go off today"))
        story.rowsTitle = String(localized: "Still to come")
        story.rows = [.init(mark: .strap, title: String(localized: "The strap vibrates"), value: clock(deadline),
                            line: .init(text: String(localized: "Waiting for the strap to confirm.")))]
    }

    private func leftToday(_ deadline: Date) -> [SmartAlarmStory.Row] {
        var rows: [SmartAlarmStory.Row] = []
        if strapIsSet, deadline > now {
            rows.append(.init(mark: .strap, title: String(localized: "The strap vibrates"), value: clock(deadline)))
        }
        if s.phoneState == .ready, let at = s.phoneAt, at > now {
            rows.append(.init(mark: .phone, title: String(localized: "The iPhone goes off"), value: clock(at)))
        }
        return rows
    }

    private func nextRow(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Row {
        let day = SmartAlarmStory.weekday(next.deadline)
        let isTomorrow = SmartAlarmStory.days(from: now, to: next.deadline, calendar) == 1
        var line = strapLine(next)
        if line.tone == .good, let phone = phoneRow?.line {
            if phoneIsSet, let at = s.phoneAt {
                line.text = String(localized: "Saved on the strap. The iPhone goes off at \(clock(at)).")
            } else if phone.tone == .attention {
                line = phone
            }
        }
        return .init(mark: .strap, title: isTomorrow ? String(localized: "Tomorrow, \(day)") : day, value: clock(next.deadline), line: line)
    }
}

extension SmartAlarmTonight {
    /// The state without its times.
    enum Kind { case off, later, starting, following, notWorn, noHeartRate, strapAway, lowBattery, calling, called, over }

    var kind: Kind {
        switch self {
        case .off: return .off
        case .later: return .later
        case .starting: return .starting
        case .following: return .following
        case .notWorn: return .notWorn
        case .noHeartRate: return .noHeartRate
        case .strapAway: return .strapAway
        case .lowBattery: return .lowBattery
        case .calling: return .calling
        case .called: return .called
        case .over: return .over
        }
    }
}
