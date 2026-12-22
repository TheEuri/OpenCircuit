import Foundation
import OpenCircuitKit

/// What the smart wake alarm says right now, in words. The page, the card on two tabs and the tests all take it
/// from here, so they can't disagree.
///
/// It says what the app did and saw, never what that did to the person. When the alarm at the wake-up time is in
/// doubt, the headline is the thing to do about it. When only the early vibration can't happen, the detail adds
/// that the wake-up time stands.
struct SmartAlarmStory: Equatable {
    enum Face: Equatable, Sendable {
        /// Never saved: the explanation comes first.
        case firstTime
        case off
        /// On, but nothing goes off before the end of tomorrow.
        case noneSoon
        case evening
        /// Inside the window.
        case searching
        case vibrating
        /// The wake-up time has come; the iPhone is next.
        case due
        case vibrated
        /// The person said they are up. `strapToo`: they also asked the strap to stay quiet.
        case up(strapToo: Bool)
        /// What happened this morning, and the next alarm.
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
        var tail = ""
        /// Nothing goes off then, or not soon.
        var isDim = false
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
        /// iOS hasn't asked yet.
        case allow
        /// iOS was told no.
        case openSettings
        /// The strap needs its key, or is held by another phone: its own screen says what to do.
        case setUpStrap
        case saveAgain, storeOnStrapAgain, showStrapAlarms, reconnect, undo

        var title: String {
            switch self {
            case .test: return String(localized: "Test")
            case .allow: return String(localized: "Allow")
            case .openSettings: return String(localized: "Open Settings")
            case .setUpStrap: return String(localized: "Set Up Strap")
            case .reconnect: return String(localized: "Try again")
            case .saveAgain, .storeOnStrapAgain: return String(localized: "Save again")
            case .showStrapAlarms: return String(localized: "See the strap's alarms")
            case .undo: return String(localized: "Undo")
            }
        }
    }

    /// One time, one word, one line, one detail.
    struct Card: Equatable {
        /// nil: never set, or off. Then `detail` says what this alarm is.
        var time: Date?
        var word = ""
        var line: Line?
        var detail = ""

        /// The card as VoiceOver reads it.
        var spoken: String {
            SmartAlarmStory.sentences([time.map { "\(SmartAlarmNotice.clock($0)) \(word)" }, line?.text, detail])
        }
    }

    var face: Face
    var centre: Centre
    var headline: Line?
    var detail: String?
    var action: Action?
    /// The caption of the "I'm up" button: exactly what a tap cancels. nil: no button, there is nothing to cancel.
    var upCancels: String?
    /// The second tap, once the iPhone is quiet: "Don't vibrate at 7:00".
    var quietStrap: String?
    var rowsTitle = ""
    var rows: [Row] = []
    var footer: String?
    /// The switch, the test, the past mornings and the explanation.
    var showsControls = false
    /// From the start of the window until the iPhone went off nobody changes the alarm by accident.
    var canEdit = false
    /// A test needs the strap's alarms for three minutes: not right before the window.
    var canTest = false
    var dial: SmartAlarmDialModel
    var card = Card()

    /// The middle of the page as VoiceOver reads it.
    var spoken: String {
        let time = "\(centre.eyebrow) \(SmartAlarmNotice.clock(centre.time))"
        return Self.sentences([centre.tail.isEmpty ? time : "\(time), \(centre.tail)", headline?.text, detail ?? card.detail])
    }

    private static func sentences(_ parts: [String?]) -> String {
        parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { $0.hasSuffix(".") || $0.hasSuffix("…") ? $0 : $0 + "." }.joined(separator: " ")
    }

    // MARK: Limits of our own

    /// Someone who gets up shortly before the window can say so.
    static let upFrom: TimeInterval = 90 * 60
    static let noTestBeforeWindow: TimeInterval = 30 * 60
    /// The strap vibrates by itself when it falls to 20 percent (its manual says so), and that may wake the person.
    static let modestBattery = 30
    static let lowPhoneBattery = 20
    /// A failed test is worth repeating for this long.
    static let testCounts: TimeInterval = 7 * 86_400

    /// - Parameter isSettling: the page has just appeared and Bluetooth may still be connecting. A strap that isn't
    ///   there yet is no trouble then.
    static func tell(_ s: SmartAlarmSnapshot, at now: Date, isSettling: Bool = false, calendar: Calendar = .current) -> SmartAlarmStory {
        Teller(s: s, now: now, isSettling: isSettling, calendar: calendar).story
    }

    static func weekday(_ date: Date) -> String { date.formatted(.dateTime.weekday(.wide)) }

    /// "Monday". From a week on with its date: the weekday alone would be taken for this week's.
    static func day(_ date: Date, from now: Date, calendar: Calendar) -> String {
        SmartAlarmControls.days(from: now, to: date, calendar) < 7
            ? weekday(date) : date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

// MARK: - The teller

private struct Teller {
    let s: SmartAlarmSnapshot
    let now: Date
    let isSettling: Bool
    let calendar: Calendar

    private typealias Line = SmartAlarmStory.Line

    private func clock(_ date: Date) -> String { SmartAlarmNotice.clock(date) }
    private func days(to date: Date) -> Int { SmartAlarmControls.days(from: now, to: date, calendar) }
    private func day(_ date: Date) -> String { SmartAlarmStory.day(date, from: now, calendar: calendar) }

    private var strapIsSet: Bool { s.strapCovers }
    /// The strap's own list showed that it has just what was asked for. Only then may anything be called silent.
    private var strapHasConfirmed: Bool {
        switch s.strapState {
        case .none, .saved: return true
        case .waitingForStrap, .saving, .changedElsewhere, .notConfirmed, .noFreeSlot, .unavailable: return false
        }
    }
    private var phoneIsSet: Bool { s.settings.phoneRings && s.phoneState == .ready }
    private var isSaving: Bool {
        s.strapState == .saving || (s.settings.phoneRings && [.off, .saving].contains(s.phoneState))
    }

    // MARK: Which face

    private var face: SmartAlarmStory.Face {
        guard s.wasEverSaved else { return .firstTime }
        if let skipped = s.skipped, let last = s.mornings.first, last.confirmedAt != nil,
           calendar.isDate(last.deadline, inSameDayAs: skipped) { return .up(strapToo: true) }
        if let next = s.next {
            if s.settings.isPhoneQuiet(next.deadline, calendar: calendar) { return .up(strapToo: false) }
            if case .called = s.tonight { return .vibrated }
            // Trying isn't vibrating: only the strap's answer counts.
            if s.tonight == .calling, s.night?.calledAt != nil { return .vibrating }
            if now >= next.deadline { return .due }
            if next.windowMinutes > 0, now >= next.windowStart { return .searching }
        }
        if thisMorning != nil { return .morning }
        guard s.settings.isOn else { return .off }
        guard let next = s.next, days(to: next.deadline) <= 1 else { return .noneSoon }
        return .evening
    }

    /// The morning that is still the news: today's, until noon or for three hours, unless an alarm is still to come
    /// today or the next one was skipped just now. A morning that could only wait for its time is no news.
    private var thisMorning: SmartWakeMorning? {
        guard let last = s.mornings.first, now >= last.deadline, calendar.isDate(last.deadline, inSameDayAs: now),
              calendar.component(.hour, from: now) < 12 || now < last.deadline.addingTimeInterval(3 * 3600),
              s.next.map({ days(to: $0.deadline) > 0 }) ?? true, s.skipped == nil else { return nil }
        switch last.outcome {
        case .calledEarly, .wasUp: return last
        case .deadlineOnly: return nil
        case .waited, .couldNotFollow:
            return madeTooLate(for: .init(deadline: last.deadline, windowMinutes: last.windowMinutes)) ? nil : last
        }
    }

    var story: SmartAlarmStory {
        let face = self.face
        switch face {
        case .firstTime, .off: return withoutAlarm(face)
        case .noneSoon, .evening, .searching, .vibrating, .due: return s.next.map { coming($0, face) } ?? noneLeft
        case .vibrated, .up, .morning: return told(face)
        }
    }

    // MARK: No alarm

    private func withoutAlarm(_ face: SmartAlarmStory.Face) -> SmartAlarmStory {
        let time = calendar.date(bySettingHour: s.settings.hour, minute: s.settings.minute, second: 0, of: now) ?? now
        let card = SmartAlarmStory.Card(detail: String(
            localized: "Vibrates the strap at the time you set, or a little earlier if your heart rate jumps."))
        if face == .firstTime {
            // The picture of an alarm that is all set, for the explanation under it.
            let example = SmartAlarmDialModel(deadline: time, windowMinutes: s.settings.windowMinutes,
                                              phoneAt: time.addingTimeInterval(TimeInterval(s.settings.phoneDelayMinutes * 60)),
                                              calendar: calendar)
            return SmartAlarmStory(face: face, centre: .init(eyebrow: String(localized: "Wake up by"), time: time),
                                   dial: example, card: card)
        }
        var story = SmartAlarmStory(face: face, centre: .init(eyebrow: SmartAlarmStory.off, time: time, isDim: true),
                                    headline: Line(text: String(localized: "The alarm is off")),
                                    detail: String(localized: "Nothing will vibrate or go off."),
                                    showsControls: true, canEdit: true, canTest: true, dial: .off, card: card)
        if let time = s.strapStillGoesOff {
            // Turned off here, and the strap hasn't heard of it.
            let news = stillVibrates(at: time)
            story.headline = news.line
            story.detail = news.detail
            story.action = news.action
            if news.line.tone == .attention {
                story.card = .init(time: time, word: dayWord(time), line: news.line, detail: news.detail ?? "")
            }
        } else if s.strapState == .notConfirmed {
            story.headline?.tone = .attention
            story.detail = String(localized: "The strap didn't confirm it.")
            story.action = .storeOnStrapAgain
        } else if !strapHasConfirmed {
            story.detail = String(localized: "Waiting for the strap to confirm.")
        }
        return story
    }

    /// On, but every morning is skipped or spent. It can't last: the next look at the settings turns it off.
    private var noneLeft: SmartAlarmStory { withoutAlarm(.off) }

    private func time(_ alarm: SmartWakeStrapAlarm) -> Date {
        calendar.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: now) ?? now
    }

    // MARK: Before the wake-up time, and at it

    private func coming(_ next: SmartWakeOccurrence, _ face: SmartAlarmStory.Face) -> SmartAlarmStory {
        let verdict = self.verdict(next, face)
        let isDue = face == .due, isToday = days(to: next.deadline) == 0
        let eyebrow = isDue ? String(localized: "Alarm for")
            : next.windowMinutes > 0 ? String(localized: "Wake up by") : String(localized: "Wake up at")
        // Up to the window the weekday keeps "tomorrow" from being misread after midnight.
        let isMorning = isDue || face == .searching || face == .vibrating
        var story = SmartAlarmStory(
            face: face,
            centre: .init(eyebrow: eyebrow, time: next.deadline,
                          tail: isMorning ? String(localized: "today") : day(next.deadline), isDim: face == .noneSoon),
            headline: verdict.line, detail: verdict.detail, action: verdict.action,
            dial: face == .noneSoon ? .off : dial(next),
            card: .init(time: next.deadline, word: dayWord(next.deadline), line: verdict.cardLine ?? verdict.line,
                        detail: verdict.cardDetail ?? verdict.detail ?? ""))
        story.showsControls = face == .noneSoon || face == .evening
        story.canEdit = story.showsControls
        story.canTest = canTest(next)
        if isMorning || next.deadline.timeIntervalSince(now) <= SmartAlarmStory.upFrom { story.upCancels = upCancels(next) }
        switch face {
        case .noneSoon: break
        case .due:
            story.rowsTitle = String(localized: "Still to come")
            story.rows = stillToCome(next)
        default:
            story.rowsTitle = isToday ? String(localized: "Still to come") : String(localized: "Tonight")
            story.rows = [windowRow(next), strapRow(next), phoneRow].compactMap { $0 }
            story.footer = footer(next)
        }
        return story
    }

    private func dayWord(_ date: Date) -> String {
        switch days(to: date) {
        case 0: return String(localized: "today")
        case 1: return String(localized: "tomorrow")
        default: return day(date)
        }
    }

    private func dial(_ next: SmartWakeOccurrence) -> SmartAlarmDialModel {
        let isInWindow = now >= next.windowStart
        return SmartAlarmDialModel(deadline: next.deadline, windowMinutes: next.windowMinutes, strapIsSet: strapIsSet,
                                   windowIsUsable: windowIsUsable(next), phoneAt: s.phoneAt,
                                   record: isInWindow ? s.night : nil, over: isInWindow ? now : nil, calendar: calendar)
    }

    /// Nothing known now keeps the strap from vibrating before the wake-up time.
    private func windowIsUsable(_ next: SmartWakeOccurrence) -> Bool {
        guard next.windowMinutes > 0, !madeTooLate(for: next) else { return false }
        guard now >= next.nightStart else { return true }
        guard !s.isCharging, linkTrouble == nil else { return false }
        switch s.tonight {
        case .later, .starting, .following, .calling, .called, .over: return true
        case .strapAway(since: nil): return isSettling
        case .off, .notWorn, .noHeartRate, .strapAway, .lowBattery: return false
        }
    }

    /// It could still happen, or is happening.
    private func canStillVibrateEarly(_ next: SmartWakeOccurrence) -> Bool {
        if s.tonight == .calling { return true }
        if case .called = s.tonight { return false }
        return windowIsUsable(next) && now < next.lastCall && s.tonight != .over
    }

    /// What keeps the app from the strap although it may be near: the first thing to do then, and its button.
    private var linkTrouble: (title: String, action: SmartAlarmStory.Action?)? {
        switch s.link {
        case .bluetoothOff: return (String(localized: "Turn on Bluetooth"), nil)
        case .bluetoothDenied: return (String(localized: "Allow Bluetooth in Settings"), .openSettings)
        case .keyNeeded: return (HelioStatus.keyNeeded.title, .setUpStrap)
        case .keyRejected: return (HelioStatus.rejected.title, .setUpStrap)
        case .strapBusy: return (HelioStatus.busy.title, .setUpStrap)
        default: return nil
        }
    }

    /// Nobody is called right after making the alarm (`SmartWakeNight.quietAfterArming`), and the window ends first.
    private func madeTooLate(for next: SmartWakeOccurrence) -> Bool {
        s.settings.armedAt.map { $0 < next.deadline && $0.addingTimeInterval(SmartWakeNight.quietAfterArming) > next.lastCall } ?? false
    }

    private struct Verdict {
        var line: SmartAlarmStory.Line
        var detail: String?
        var action: SmartAlarmStory.Action?
        /// Shorter, where the card has no room for the whole of it.
        var cardLine: SmartAlarmStory.Line?
        var cardDetail: String?
    }

    private func attention(_ text: String, _ detail: String, _ action: SmartAlarmStory.Action? = nil, card: String? = nil) -> Verdict {
        Verdict(line: Line(tone: .attention, text: text), detail: detail, action: action, cardDetail: card)
    }

    /// The first thing that matters, most urgent first.
    private func verdict(_ next: SmartWakeOccurrence, _ face: SmartAlarmStory.Face) -> Verdict {
        let at = clock(next.deadline)
        if face == .due {
            let phone = s.phoneAt.flatMap { phoneIsSet && $0 > now ? clock($0) : nil }
            return Verdict(line: Line(text: phone.map { String(localized: "The iPhone goes off at \($0)") }
                                      ?? String(localized: "\(at), time to wake up")))
        }
        if face == .vibrating { return Verdict(line: Line(text: String(localized: "Vibrating…"))) }
        if let time = s.strapStillGoesOff { return stillVibrates(at: time) }
        if let trouble = settingTrouble(next, at: at) { return trouble }
        if now >= next.nightStart, let trouble = nightTrouble(next, at: at) { return trouble }
        let onTimeOnly = String(localized: "The strap vibrates at \(at), never before.")
        let canBeEarly = next.windowMinutes > 0 && !madeTooLate(for: next)
        if face == .searching {
            return canBeEarly ? Verdict(line: Line(text: String(localized: "Looking for a sign")), detail: String(localized: "Until \(at)."))
                : Verdict(line: Line(text: String(localized: "Only at the set time")), detail: onTimeOnly)
        }
        if let none = noAlarm(next, at: at, face) { return none }
        if let test = testTrouble(next) { return test }

        let line: String
        switch days(to: next.deadline) {
        case 0: line = String(localized: "All set for today")
        case 1: line = String(localized: "All set for tomorrow")
        default: line = String(localized: "All set for \(day(next.deadline))")
        }
        let detail: String
        if canBeEarly {
            detail = String(localized: "Can vibrate from \(clock(next.windowStart)).")
        } else if let phone = s.phoneAt {
            detail = String(localized: "The iPhone goes off at \(clock(phone))")
        } else {
            detail = onTimeOnly
        }
        return Verdict(line: Line(tone: .good, text: line), cardLine: Line(tone: .good, text: String(localized: "All set")), cardDetail: detail)
    }

    /// Nothing goes off tomorrow, or today: skipped, or a day without the alarm.
    private func noAlarm(_ next: SmartWakeOccurrence, at: String, _ face: SmartAlarmStory.Face) -> Verdict? {
        guard s.skipped != nil || face == .noneSoon else { return nil }
        let line: String
        switch s.skipped.map(days(to:)) ?? 1 {
        case 0: line = String(localized: "No alarm today")
        case 1: line = String(localized: "No alarm tomorrow")
        default: line = String(localized: "Skipping \(s.skipped.map(day) ?? "")")
        }
        return Verdict(line: Line(text: line),
                       detail: String(localized: "The next one is \(day(next.deadline)), at \(at)."),
                       action: s.skipped == nil ? nil : .undo, cardDetail: "")
    }

    /// Skipped, taken out or turned off, but the strap hasn't confirmed it, so it goes off all the same.
    private func stillVibrates(at time: Date) -> Verdict {
        // "At 7:00" would be taken for tomorrow. Of an alarm that is off there is no other.
        let isClear = days(to: time) <= 1 || !s.settings.isOn
        let line = String(localized: "The strap still vibrates at \(clock(time))")
        switch s.strapState {
        case .saving: return Verdict(line: Line(text: String(localized: "Saving to the strap…")))
        case .notConfirmed:
            return attention(isClear ? line : String(localized: "Save the alarm on the strap again"),
                             String(localized: "The strap didn't confirm it."), .storeOnStrapAgain)
        case .changedElsewhere:
            return attention(isClear ? line : String(localized: "Save the alarm on the strap again"),
                             String(localized: "Changed or deleted outside this screen."), .storeOnStrapAgain)
        case .unavailable:
            return attention(isClear ? line : String(localized: "Keep the strap near the iPhone"),
                             String(localized: "The strap isn't accepting alarms."), s.skipped == nil ? nil : .undo)
        case .none, .waitingForStrap, .saved, .noFreeSlot:
            if isSettling { return Verdict(line: Line(text: String(localized: "Connecting…"))) }
            let undo = s.skipped == nil ? nil : SmartAlarmStory.Action.undo
            return isClear ? attention(line, String(localized: "It isn't connected. The change applies as soon as it connects."), undo)
                : attention(String(localized: "Keep the strap near the iPhone"),
                            String(localized: "The strap still has the previous days. The change applies as soon as it connects."), undo)
        }
    }

    /// The alarm isn't, or isn't yet, where it has to be.
    private func settingTrouble(_ next: SmartWakeOccurrence, at: String) -> Verdict? {
        // Its only day is skipped, so the strap keeps it switched off until then: just what was asked for.
        if s.skipped != nil, !strapIsSet, case .saved = s.strapState { return nil }
        let saving = Verdict(line: Line(text: String(localized: "Saving to the strap…")))
        if !strapIsSet, s.strapClockIsOff {
            let iPhone = phoneIsSet ? s.phoneAt.map { " " + String(localized: "The iPhone goes off at \(clock($0))") + "." } : nil
            return attention(String(localized: "Keep the strap near the iPhone"),
                             String(localized: "Its clock has to change before the \(at) alarm. The app sets it while they're connected.") + (iPhone ?? ""))
        }
        if !strapIsSet, !phoneIsSet {
            if isSaving { return saving }
            if isSettling { return Verdict(line: Line(text: String(localized: "Connecting…"))) }
            let title = String(localized: "Nothing will go off at \(at)")
            if !s.settings.phoneRings {
                return attention(title, String(localized: "The alarm isn't on the strap yet, and the iPhone is set to stay silent. Keep the strap near the iPhone."),
                                 strapAction)
            }
            if case .notAllowed(let permission) = s.phoneState {
                return attention(title, s.phoneIsRealAlarm
                                 ? String(localized: "The alarm isn't on the strap yet, and iOS doesn't let OpenCircuit use alarms.")
                                 : String(localized: "The alarm isn't on the strap yet, and iOS doesn't let OpenCircuit send notifications."),
                                 permission == .denied ? .openSettings : .allow)
            }
            return attention(title, String(localized: "iOS didn't accept the alarm."), .saveAgain)
        }
        if s.settings.phoneRings, strapIsSet {
            let strapOnly = String(localized: "Without that the iPhone doesn't go off. The strap still vibrates at \(at).")
            switch s.phoneState {
            case .notAllowed(.denied):
                return attention(s.phoneIsRealAlarm ? String(localized: "Allow alarms in Settings") : String(localized: "Allow notifications in Settings"),
                                 strapOnly, .openSettings)
            case .notAllowed:
                return attention(String(localized: "Allow the iPhone alarm"), strapOnly, .allow)
            case .failed:
                return attention(String(localized: "Save the alarm again"),
                                 String(localized: "iOS didn't accept the iPhone alarm. The strap still vibrates at \(at)."), .saveAgain)
            case .off, .saving, .ready:
                break
            }
        }
        guard !strapIsSet else { return nil }
        let phone = clock(s.phoneAt ?? next.deadline)
        switch s.strapState {
        case .saving:
            return saving
        case .changedElsewhere:
            return attention(String(localized: "Save the alarm on the strap again"),
                             String(localized: "It was changed or deleted outside this screen. For now only the iPhone goes off, at \(phone)."),
                             .storeOnStrapAgain)
        case .notConfirmed:
            return attention(String(localized: "Save the alarm on the strap again"),
                             String(localized: "The strap didn't confirm it. For now only the iPhone goes off, at \(phone)."), .storeOnStrapAgain)
        case .noFreeSlot:
            return attention(String(localized: "Delete an alarm from the strap"),
                             String(localized: "It's full (10 alarms). For now only the iPhone goes off, at \(phone)."), .showStrapAlarms)
        case .unavailable:
            return attention(String(localized: "Only the iPhone goes off"), String(localized: "The strap isn't accepting alarms."))
        case .none, .waitingForStrap, .saved:
            if isSettling { return Verdict(line: Line(text: String(localized: "Connecting…"))) }
            let detail: String
            switch difference {
            case .time(let old):
                detail = String(localized: "The strap still has the \(old) alarm. The \(at) one applies as soon as it connects.")
            case .days:
                detail = String(localized: "The strap still has the previous days. The change applies as soon as it connects.")
            case nil:
                detail = String(localized: "The alarm isn't on the strap yet. For now only the iPhone goes off, at \(phone).")
            }
            return attention(String(localized: "Keep the strap near the iPhone"), detail)
        }
    }

    private var strapAction: SmartAlarmStory.Action? {
        switch s.strapState {
        case .changedElsewhere, .notConfirmed: return .storeOnStrapAgain
        case .noFreeSlot: return .showStrapAlarms
        case .none, .waitingForStrap, .saving, .saved, .unavailable: return nil
        }
    }

    /// Everything is set, and the night has begun. What could still go wrong?
    private func nightTrouble(_ next: SmartWakeOccurrence, at: String) -> Verdict? {
        let stillSet = String(localized: "The \(at) alarm is still set.")
        if s.isCharging {
            return attention(String(localized: "Put the strap on"),
                             s.settings.phoneRings ? String(localized: "While it's charging, only the iPhone can wake you.")
                                 : String(localized: "It's charging, and the iPhone is set to stay silent. Like this, nothing wakes you."),
                             card: String(localized: "It's charging."))
        }
        if next.windowMinutes > 0, let (title, action) = linkTrouble {
            let isBluetooth = s.link == .bluetoothOff || s.link == .bluetoothDenied
            return attention(title, isBluetooth ? String(localized: "Without it the strap can't vibrate early. The \(at) alarm is still set.")
                                 : stillSet, action, card: stillSet)
        }
        if let battery = s.battery, battery < SmartAlarmController.lowestBattery || s.tonight == .lowBattery {
            return attention(String(localized: "Charge the strap"), battery < SmartAlarmController.lowestBattery
                             ? String(localized: "It's at \(String(battery))%. Below 20% the app stops following, to leave battery for the \(at) alarm.")
                             : String(localized: "It's at \(String(battery))%. The app follows again from 25%, to leave battery for the \(at) alarm."),
                             card: stillSet)
        }
        switch s.tonight {
        case .notWorn:
            return attention(String(localized: "Put the strap on"),
                             String(localized: "It isn't reading your heart rate. If you're wearing it, make it snug. The \(at) alarm is still set."),
                             card: stillSet)
        case .strapAway(let since?), .noHeartRate(let since):
            return attention(String(localized: "Keep the strap near the iPhone"),
                             s.isConnected ? String(localized: "No heart rate since \(clock(since)). The \(at) alarm is still set.")
                                 : String(localized: "No contact since \(clock(since)). The \(at) alarm is still set."),
                             s.isConnected ? nil : .reconnect, card: stillSet)
        case .strapAway(since: nil):
            if isSettling { break }
            return attention(String(localized: "Keep the strap near the iPhone"),
                             String(localized: "They aren't connected. The \(at) alarm is still set."), .reconnect, card: stillSet)
        case .off, .later, .starting, .following, .lowBattery, .calling, .called, .over:
            break
        }
        guard now < next.windowStart else { return nil }
        if let battery = s.battery, battery < SmartAlarmStory.modestBattery {
            return attention(String(localized: "Charge the strap before bed"),
                             String(localized: "It's at \(String(battery))%. If it drops to 20% during the night, it vibrates by itself to warn you."), card: stillSet)
        }
        if phoneIsSet, let phone = s.phoneBattery, phone < SmartAlarmStory.lowPhoneBattery {
            return attention(String(localized: "Charge the iPhone"),
                             String(localized: "It's at \(String(phone))%. If it dies, only the strap vibrates, at \(at)."), card: stillSet)
        }
        return nil
    }

    private func canTest(_ next: SmartWakeOccurrence) -> Bool {
        next.windowStart.timeIntervalSince(now) > SmartAlarmStory.noTestBeforeWindow
    }

    /// Not tried yet, or it didn't work when it was. The first morning counts as a test too.
    private func testTrouble(_ next: SmartWakeOccurrence) -> Verdict? {
        guard canTest(next) else { return nil }
        guard let last = s.lastRehearsal, !last.isGood, now.timeIntervalSince(last.at) < SmartAlarmStory.testCounts else {
            // A test of the strap alone says nothing about an iPhone that goes off since.
            let isTested = s.lastRehearsal.map { $0.heardPhone != nil || !s.settings.phoneRings } ?? false
            guard !isTested, s.mornings.isEmpty else { return nil }
            return Verdict(line: Line(text: String(localized: "Saved. Not tested yet")),
                           detail: s.settings.phoneRings
                               ? String(localized: "It takes three minutes and shows whether you feel the strap and hear the iPhone.")
                               : String(localized: "It takes three minutes and shows whether you feel the strap."),
                           action: .test)
        }
        let detail: String
        switch (last.feltStrap, last.heardPhone != false) {
        case (false, false): detail = String(localized: "In the last test you didn't feel the strap or hear the iPhone.")
        case (false, true): detail = String(localized: "You didn't feel the strap in the last test. Make it snug first.")
        default: detail = String(localized: "You didn't hear the iPhone in the last test. Turn the volume up first.")
        }
        return attention(String(localized: "Test again"), detail, .test)
    }

    // MARK: The three rows

    private func windowRow(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Row? {
        guard next.windowMinutes > 0 else { return nil }
        let wear = Line(tone: .attention, text: String(localized: "Only if you're wearing the strap."))
        let near = Line(tone: .attention, text: String(localized: "Only with the strap near the iPhone."))
        let line: SmartAlarmStory.Line
        if madeTooLate(for: next) {
            line = Line(text: String(localized: "Not this time: you just saved the alarm."))
        } else if now >= next.nightStart, s.isCharging {
            line = wear
        } else if now >= next.nightStart, linkTrouble != nil {
            line = near
        } else {
            switch s.tonight {
            case .later(let from): line = Line(text: String(localized: "Starts following your night at \(clock(from))."))
            case .starting: line = Line(text: String(localized: "Waiting for the first reading."))
            case .following, .calling: line = Line(tone: .good, text: String(localized: "Following your night."))
            case .notWorn: line = wear
            case .strapAway(since: nil) where isSettling: line = Line(text: String(localized: "Connecting…"))
            case .strapAway, .noHeartRate: line = near
            case .lowBattery: line = Line(tone: .attention, text: String(localized: "Only with more battery."))
            case .off, .called, .over: return nil
            }
        }
        return .init(mark: windowIsUsable(next) ? .window : .windowOff, title: String(localized: "Can vibrate early"),
                     value: "\(clock(next.windowStart)) – \(clock(next.lastCall))", line: line)
    }

    private func strapRow(_ next: SmartWakeOccurrence) -> SmartAlarmStory.Row {
        .init(mark: strapIsSet ? .strap : .strapOff, title: String(localized: "The strap vibrates"),
              value: clock(next.deadline), line: strapLine)
    }

    private var strapLine: SmartAlarmStory.Line {
        switch s.strapState {
        case .saved(let checkedAt) where strapIsSet:
            let text = calendar.isDate(checkedAt, inSameDayAs: now)
                ? String(localized: "Saved on the strap. Checked at \(clock(checkedAt)).")
                : String(localized: "Saved on the strap. Checked on \(checkedAt.formatted(.dateTime.day().month(.wide))).")
            return Line(tone: .good, text: text)
        case .saving: return Line(text: String(localized: "Saving to the strap…"))
        case .changedElsewhere: return Line(tone: .attention, text: String(localized: "Changed or deleted outside this screen."))
        case .notConfirmed: return Line(tone: .attention, text: String(localized: "The strap didn't confirm it."))
        case .noFreeSlot: return Line(tone: .attention, text: String(localized: "The strap is full (10 alarms)."))
        case .unavailable: return Line(tone: .attention, text: String(localized: "The strap isn't accepting alarms."))
        case .none, .waitingForStrap, .saved:
            if s.strapClockIsOff { return Line(tone: .attention, text: String(localized: "Its clock has to change first.")) }
            if isSettling { return Line(text: String(localized: "Connecting…")) }
            switch difference {
            case .time(let old): return Line(tone: .attention, text: String(localized: "The strap still has the \(old) alarm."))
            case .days: return Line(tone: .attention, text: String(localized: "The strap still has the previous days."))
            case nil: return Line(tone: .attention, text: String(localized: "Not on the strap yet."))
            }
        }
    }

    private enum Difference { case time(String), days }

    /// How the alarm the strap still has differs from the one that is wanted; nil when it has none.
    private var difference: Difference? {
        guard let held = s.strapHolds else { return nil }
        return held.minuteOfDay == s.settings.minuteOfDay ? .days : .time(clock(time(held)))
    }

    private var phoneRow: SmartAlarmStory.Row? {
        guard let at = s.phoneAt else {
            return .init(mark: .phoneOff, title: String(localized: "The iPhone stays silent"),
                         line: Line(text: String(localized: "Only the strap, as you chose.")))
        }
        let line: SmartAlarmStory.Line
        switch s.phoneState {
        case .ready where s.phoneIsRealAlarm: line = Line(tone: .good, text: String(localized: "Even in silent mode or with a Focus on."))
        case .ready: line = Line(text: String(localized: "As a notification. Silent mode or a Focus can mute it."))
        case .off, .saving: line = Line(text: String(localized: "Saving on the iPhone…"))
        case .notAllowed: line = Line(tone: .attention, text: String(localized: "Not allowed yet."))
        case .failed: line = Line(tone: .attention, text: String(localized: "iOS didn't accept the alarm."))
        }
        return .init(mark: .phone, title: String(localized: "The iPhone goes off"), value: clock(at), line: line)
    }

    private func footer(_ next: SmartWakeOccurrence) -> String {
        var parts = [String(localized: "To stop the strap, tap it a few times.")]
        if s.settings.phoneRings { parts.append(String(localized: "That doesn't cancel the iPhone alarm.")) }
        if next.windowMinutes > 0 {
            parts.append(String(localized: "Keep the iPhone nearby and don't swipe OpenCircuit closed. Zepp can stay open."))
        }
        if s.isMuted {
            parts.append(String(localized: "Notifications are off, so there's no reminder in the evening and no “I'm up” button on the Lock Screen."))
        }
        return parts.joined(separator: " ")
    }

    // MARK: Being up

    /// Exactly what "I'm up" cancels: the early vibration and the iPhone, never the strap at the wake-up time.
    private func upCancels(_ next: SmartWakeOccurrence) -> String? {
        let phone = s.phoneAt.flatMap { phoneIsSet && $0 > now ? clock($0) : nil }
        let strap = strapIsSet && next.deadline > now ? clock(next.deadline) : nil
        switch (canStillVibrateEarly(next), phone, strap) {
        case let (true, phone?, strap?):
            return String(localized: "Cancels the early vibration and the \(phone) iPhone alarm. The strap still vibrates at \(strap).")
        case let (false, phone?, strap?):
            return String(localized: "Cancels the \(phone) iPhone alarm. The strap still vibrates at \(strap).")
        case let (_, phone?, nil):
            return String(localized: "Cancels the \(phone) iPhone alarm.")
        case let (true, nil, strap?):
            return String(localized: "Cancels the early vibration. The strap still vibrates at \(strap).")
        case (true, nil, nil), (false, nil, _):
            return nil
        }
    }

    private func stillToCome(_ next: SmartWakeOccurrence) -> [SmartAlarmStory.Row] {
        var rows: [SmartAlarmStory.Row] = []
        if strapIsSet, next.deadline > now {
            rows.append(.init(mark: .strap, title: String(localized: "The strap vibrates"), value: clock(next.deadline)))
        }
        if phoneIsSet, let at = s.phoneAt, at > now, !s.settings.isPhoneQuiet(next.deadline, calendar: calendar) {
            rows.append(.init(mark: .phone, title: String(localized: "The iPhone goes off"), value: clock(at)))
        }
        return rows
    }

    // MARK: What happened

    private func told(_ face: SmartAlarmStory.Face) -> SmartAlarmStory {
        let deadline = (face == .vibrated ? s.night?.deadline : nil) ?? s.mornings.first?.deadline ?? s.next?.deadline ?? now
        let morning = [s.night, s.mornings.first].compactMap { $0 }.first { $0.deadline == deadline }
            ?? SmartWakeMorning(deadline: deadline, windowMinutes: s.settings.windowMinutes)
        let at = clock(deadline), staysQuiet = face == .up(strapToo: true) && s.strapStillGoesOff == nil && strapHasConfirmed
        var story = SmartAlarmStory(
            face: face, centre: .init(eyebrow: String(localized: "Alarm for"), time: deadline, tail: String(localized: "today")),
            dial: SmartAlarmDialModel(deadline: deadline, windowMinutes: morning.windowMinutes, strapIsSet: !staysQuiet,
                                      phoneAt: morning.confirmedAt == nil ? phoneAt(after: deadline) : nil,
                                      record: morning, over: deadline, calendar: calendar),
            card: .init(time: deadline, word: String(localized: "at the set time")))

        switch morning.outcome {
        case .calledEarly(let time):
            let early = String(max(1, SmartAlarmDialModel.minutes(from: time, to: deadline)))
            story.centre = .init(eyebrow: String(localized: "Vibrated at"), time: time, tail: String(localized: "\(early) min early"))
            if let usual = morning.usualHeartRate, let risen = morning.risenHeartRate {
                story.detail = String(localized: "Your heart rate rose from \(String(usual)) to \(String(risen)) bpm.")
            }
            story.card = .init(time: time, word: String(localized: "vibrated early"), line: Line(text: String(localized: "Your heart rate rose")),
                               detail: String(localized: "\(early) min before \(at)."))
        case .wasUp(let time):
            story.headline = Line(text: String(localized: "You were up first"))
            story.detail = String(localized: "At \(clock(time)), before any vibration.")
        case .waited:
            story.headline = Line(text: String(localized: "No clear sign before"))
            story.detail = String(localized: "That's common. The \(at) alarm was still set.")
        case .deadlineOnly:
            story.headline = Line(text: String(localized: "Only at the set time"))
            story.detail = String(localized: "As you chose.")
        case .couldNotFollow(.strapDidNotAnswer):
            story.headline = Line(text: String(localized: "The strap didn't answer"))
            story.detail = String(localized: "OpenCircuit tried to make it vibrate early and got no answer.")
        case .couldNotFollow(let problem):
            let reason = SmartAlarmStory.reason(problem, since: morning.problemSince)
            story.headline = Line(text: String(localized: "The night wasn't followed"))
            story.detail = reason + " " + String(localized: "Only the \(at) alarm was left.")
            story.card.detail = reason
        }

        switch face {
        case .up(let strapToo): tellUp(&story, deadline: deadline, strapToo: strapToo)
        case .vibrated: tellVibrated(&story, deadline: deadline)
        default: tellNext(&story)
        }
        if case .up = face { story.card.line = story.headline }
        story.card.line = story.card.line ?? story.headline
        if story.card.detail.isEmpty { story.card.detail = story.detail ?? "" }
        return story
    }

    private func phoneAt(after deadline: Date) -> Date? {
        s.settings.phoneRings ? deadline.addingTimeInterval(s.phoneDelay) : nil
    }

    private func tellVibrated(_ story: inout SmartAlarmStory, deadline: Date) {
        guard let next = s.next else { return }
        story.upCancels = upCancels(next)
        story.rows = stillToCome(next)
        if !story.rows.isEmpty { story.rowsTitle = String(localized: "Still to come") }
        if deadline > now { story.footer = String(localized: "To sleep a little longer, do nothing.") }
    }

    private func tellUp(_ story: inout SmartAlarmStory, deadline: Date, strapToo: Bool) {
        // Taking it back only helps while something would still go off.
        story.action = (phoneAt(after: deadline) ?? deadline) > now ? .undo : nil
        story.card.detail = ""
        let at = clock(deadline)
        if strapToo, s.strapStillGoesOff == nil, strapHasConfirmed {
            story.headline = Line(tone: .good, text: String(localized: "Nothing else goes off today"))
            story.detail = nil
            return
        }
        if s.settings.phoneRings {
            story.headline = Line(tone: .good, text: String(localized: "The iPhone won't go off today"))
            story.detail = nil
        }
        if strapToo {
            let news = s.strapStillGoesOff.map(stillVibrates(at:))
            if let news, news.line.tone == .attention {
                story.headline = news.line
                story.detail = news.detail
                story.action = news.action ?? story.action
            } else {
                story.detail = String(localized: "Waiting for the strap to confirm.")
            }
        }
        guard deadline > now, strapToo ? s.strapStillGoesOff != nil : strapIsSet else { return }
        story.rowsTitle = String(localized: "Still to come")
        story.rows = [.init(mark: .strap, title: String(localized: "The strap vibrates"), value: at)]
        if !strapToo { story.quietStrap = String(localized: "Don't vibrate at \(at)") }
    }

    private func tellNext(_ story: inout SmartAlarmStory) {
        story.showsControls = true
        story.canEdit = true
        story.canTest = true
        guard let next = s.next else { return }
        let day = self.day(next.deadline)
        var line = strapLine
        if strapIsSet, s.settings.phoneRings, let phone = phoneRow?.line {
            if phoneIsSet, let at = s.phoneAt {
                line = Line(tone: .good, text: String(localized: "Saved on the strap. The iPhone goes off at \(clock(at))."))
            } else if phone.tone == .attention {
                line = phone
            }
        }
        story.rowsTitle = String(localized: "Next alarm")
        story.rows = [.init(mark: strapIsSet ? .strap : .strapOff, title: days(to: next.deadline) == 1 ? String(localized: "Tomorrow, \(day)") : day,
                            value: clock(next.deadline), line: line)]
    }
}

extension SmartAlarmStory {
    /// Of the alarm: other languages give the word a gender.
    static var off: String { String(localized: "smartAlarm.off", defaultValue: "Off") }

    /// Why a night wasn't followed.
    static func reason(_ problem: SmartWakeProblem, since: Date?) -> String {
        switch problem {
        case .strapAway:
            return since.map { String(localized: "The strap went out of reach at \(SmartAlarmNotice.clock($0)).") }
                ?? String(localized: "The strap was out of reach.")
        case .lowBattery: return String(localized: "The strap's battery was too low.")
        case .noHeartRate: return String(localized: "The strap wasn't reading your heart rate.")
        case .notRunning: return String(localized: "OpenCircuit didn't get to follow the night.")
        case .strapDidNotAnswer: return String(localized: "The strap didn't answer.")
        }
    }
}
