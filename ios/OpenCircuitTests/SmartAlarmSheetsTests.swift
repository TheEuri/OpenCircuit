import OpenCircuitKit
import SwiftUI
import XCTest
@testable import OpenCircuit

/// What the alarm's sheets work out before they draw: the line under the days, the counts of the last mornings, and
/// that every number in a sentence is still the rule's own.
@MainActor
final class SmartAlarmSheetsTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// 21 December 2026 is a Monday.
    private func day(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func clock(_ date: Date) -> String { SmartAlarmNotice.clock(date) }

    // MARK: Editing

    private let weekdays = SmartWakeSettings(isOn: true, weekdays: [2, 3, 4, 5, 6])

    private func line(_ draft: SmartWakeSettings, over saved: SmartWakeSettings? = nil, at now: Date) -> String {
        SmartAlarmDraft.coming(draft, over: saved ?? SmartWakeSettings(), at: now, calendar: calendar)
    }

    func testTheFirstAlarmTakesTheWakeTimeOfTheSleepSchedule() {
        let on = ManualSleepSchedule(enabled: true, bedMinutes: 1350, wakeMinutes: 390)
        let off = ManualSleepSchedule(enabled: false, bedMinutes: 1350, wakeMinutes: 390)
        var s = SmartAlarmSnapshot()
        XCTAssertEqual(SmartAlarmDraft.start(s, schedule: on).minuteOfDay, 390)
        XCTAssertEqual(SmartAlarmDraft.start(s, schedule: off).minuteOfDay, 420)
        XCTAssertEqual(SmartAlarmDraft.start(s, schedule: off).weekdays, [2, 3, 4, 5, 6])
        s.wasEverSaved = true
        s.settings = SmartWakeSettings(minuteOfDay: 555, windowMinutes: 30, weekdays: [1])
        XCTAssertEqual(SmartAlarmDraft.start(s, schedule: on), s.settings, "an alarm that exists stays as it is")
    }

    func testEveryTimeOfDayComesBackFromTheWheel() {
        for zone in ["America/New_York", "America/Sao_Paulo", "Europe/Lisbon", "Australia/Lord_Howe"] {
            var there = calendar
            there.timeZone = TimeZone(identifier: zone)!
            for minute in 0..<1440 {
                let date = SmartAlarmDraft.date(of: minute, calendar: there)
                XCTAssertEqual(SmartAlarmDraft.minuteOfDay(of: date, calendar: there), minute, zone)
            }
        }
    }

    func testTheWeekStartsWhereTheCalendarStartsIt() {
        var monday = calendar
        monday.firstWeekday = 2
        XCTAssertEqual(SmartAlarmDraft.week(calendar), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(SmartAlarmDraft.week(monday), [2, 3, 4, 5, 6, 7, 1])
        XCTAssertEqual(SmartAlarmDraft.daysText([1, 4], calendar: calendar), "Sun and Wed")
        XCTAssertEqual(SmartAlarmDraft.daysText([1, 4], calendar: monday), "Wed and Sun")
    }

    func testTheDaysInWords() {
        XCTAssertEqual(SmartAlarmDraft.daysText([], calendar: calendar), "Once")
        XCTAssertEqual(SmartAlarmDraft.daysText(Set(1...7), calendar: calendar), "Every day")
        XCTAssertEqual(SmartAlarmDraft.daysText(Set(2...6), calendar: calendar), "Weekdays")
        XCTAssertEqual(SmartAlarmDraft.daysText([1, 7], calendar: calendar), "Weekends")
        XCTAssertEqual(SmartAlarmDraft.daysText([1], calendar: calendar), "Sunday")
    }

    func testTheNextOneIsTonightsMorningOrTomorrows() {
        XCTAssertEqual(line(weekdays, at: day(21, 21, 12, 40)), "Weekdays. The next one is Tue, Dec 22, in 9 h 48 m.",
                       "as the clocks on the screen say it: from 21:12 to 7:00")
        XCTAssertEqual(line(weekdays, at: day(22, 0, 30)), "Weekdays. The next one is Tue, Dec 22, in 6 h 30 m.")
        XCTAssertEqual(line(weekdays, at: day(22, 6, 59, 30)), "Weekdays. The next one is Tue, Dec 22, in 1 m.")
    }

    func testATimeThatHasPassedTodayMovesToTheNextOfItsDays() {
        XCTAssertEqual(line(weekdays, at: day(22, 7)), "Weekdays. The next one is Wed, Dec 23, at \(clock(day(23, 7))).", "24 hours ahead")
        XCTAssertEqual(line(weekdays, at: day(22, 7, 1)), "Weekdays. The next one is Wed, Dec 23, in 23 h 59 m.")
        XCTAssertEqual(line(weekdays, at: day(25, 21)), "Weekdays. The next one is Mon, Dec 28, at \(clock(day(28, 7))).", "over the weekend")
    }

    func testWithoutDaysItGoesOffOnce() {
        var once = weekdays
        once.weekdays = []
        XCTAssertEqual(line(once, at: day(21, 21, 12)), "Once, Tue, Dec 22, in 9 h 48 m.")
        XCTAssertEqual(line(once, at: day(21, 5)), "Once, Mon, Dec 21, in 2 h.")
    }

    /// A skipped morning stays skipped while the time and the days stay; a new alarm skips nothing.
    func testASkippedMorningIsNotTheNextOne() {
        let saved = weekdays.skipped(day(22, 7))
        XCTAssertEqual(line(saved, over: saved, at: day(21, 21)), "Weekdays. The next one is Wed, Dec 23, at \(clock(day(23, 7))).")
        var later = saved
        later.minuteOfDay = 450
        XCTAssertEqual(line(later, over: saved, at: day(21, 21)), "Weekdays. The next one is Tue, Dec 22, in 10 h 30 m.")
    }

    /// On 8 March 2026 the clocks go from 2:00 to 3:00 in New York.
    func testAnHourThatSummerTimeSkips() {
        var early = weekdays
        early.weekdays = Set(1...7)
        early.minuteOfDay = 150
        XCTAssertEqual(line(early, at: day(7, 22, month: 3)), "Every day. The next one is Sun, Mar 8, in 4 h.", "the first moment after the gap")
        early.minuteOfDay = 420
        XCTAssertEqual(line(early, at: day(7, 22, month: 3)), "Every day. The next one is Sun, Mar 8, in 8 h.", "a short night")
    }

    func testAnAlarmThatIsOffIsShownAsItWillBe() {
        var off = weekdays
        off.isOn = false
        XCTAssertEqual(line(off, over: off, at: day(21, 21)), "Weekdays. The next one is Tue, Dec 22, in 10 h.")
    }

    func testTheIPhonesNoteTellsWhatItCanDoAndWhoWillAsk() {
        var s = SmartAlarmSnapshot()
        let question = "When you save, iOS asks for your permission."
        XCTAssertTrue(SmartAlarmDraft.phoneNote(rings: true, s).hasSuffix(question), "nothing else in the app asks for alarms")
        s.phoneIsRealAlarm = false
        XCTAssertFalse(SmartAlarmDraft.phoneNote(rings: true, s).contains(question), "a notification may be allowed already")
        s.phoneState = .notAllowed(.notAsked)
        XCTAssertTrue(SmartAlarmDraft.phoneNote(rings: true, s).hasSuffix(question))
        XCTAssertFalse(SmartAlarmDraft.phoneNote(rings: false, s).contains(question))
        s.wasEverSaved = true
        s.phoneIsRealAlarm = true
        s.phoneState = .ready
        XCTAssertFalse(SmartAlarmDraft.phoneNote(rings: true, s).contains(question))
    }

    // MARK: Numbers in sentences

    /// These texts name the numbers in words. Whoever changes the rule has to change them too.
    func testTheSentencesStillFitTheRule() {
        let rule = SmartAlarmHowSheet.rule
        XCTAssertEqual(rule.currentSpan, 10, "Compares the last 10 seconds with the 5 minutes before.")
        XCTAssertEqual(rule.baselineOldest - rule.baselineNewest, 300, "Compares the last 10 seconds with the 5 minutes before.")
        XCTAssertEqual(SmartAlarmHowSheet.jump, "8 to 12 bpm", "Sources & methods says it in words")
        XCTAssertEqual(SmartWakeNight.quietAfterArming, 20 * 60, "Never in the 20 minutes after you save the alarm.")
        XCTAssertEqual(SmartWakeSettings.windowChoices, [0, 15, 30], "Up to 15 min, Up to 30 min")
        XCTAssertEqual(SmartWakeSettings.defaultWindowMinutes, 15, "If your heart rate jumps in the 15 minutes before")
        XCTAssertEqual(SmartWakeSettings.defaultPhoneDelayMinutes, 2, "2 min after the strap, Two minutes later")
        for pattern in SmartWakePattern.allCases {
            XCTAssertLessThan(pattern.call.last?.end ?? .infinity, 60, "Once a morning, for less than a minute.")
        }
    }

    /// "Only on time" is not a time at which it can vibrate early.
    func testAnAlarmThatIsNeverEarlySaysNever() {
        let window = SmartAlarmSheetWindow(SmartAlarmHowSheet(settings: SmartWakeSettings(isOn: true, windowMinutes: 0, weekdays: Set(1...7))))
        XCTAssertTrue(window.words.contains("When it can vibrate early\nNever. As you chose."), window.words)
    }

    func testEachChoiceHasItsOwnCost() {
        XCTAssertEqual(SmartAlarmDraft.cost(windowMinutes: 0, at: "7:00"), "The strap vibrates at 7:00, never before.")
        XCTAssertTrue(SmartAlarmDraft.cost(windowMinutes: 15, at: "").contains("half of the mornings, for about 8 minutes"))
        XCTAssertTrue(SmartAlarmDraft.cost(windowMinutes: 30, at: "").contains("3 in 4 mornings, for about 18 minutes"))
        XCTAssertEqual(SmartWakeSettings.windowChoices.map(SmartAlarmDraft.choice), ["Only on time", "Up to 15 min", "Up to 30 min"])
    }

    /// The same checks as for the other topics, which run in a longer suite.
    func testTheSourceBehindTheAlarm() throws {
        let sources = HealthSources.all.filter { $0.topic == .smartAlarm }
        XCTAssertEqual(sources.count, 1)
        let source = try XCTUnwrap(sources.first)
        XCTAssertEqual(source.citations.map(\.url.absoluteString), ["https://doi.org/10.1093/sleep/zsz180"])
        XCTAssertTrue(source.citations[0].text.contains("(2019)"))
        XCTAssertTrue(source.method.contains("No study has shown"), "no promise")
        for word in ["diagnose", "detects", "apnea", "blood pressure", "medical-grade", "light sleep"] {
            XCTAssertFalse(source.method.lowercased().contains(word), word)
        }
    }

    // MARK: The test

    func testTheTimesOnShowAreThoseATestWouldTake() {
        for second in [0, 10, 44, 46, 59] {
            let now = day(21, 21, 15, second)
            let left = SmartAlarmTestSheet.planLasts(from: now)
            let plan = SmartAlarmRehearsal.plan(at: now)
            XCTAssertTrue((0...60).contains(left))
            XCTAssertEqual(SmartAlarmRehearsal.plan(at: now.addingTimeInterval(left - 0.5)), plan, "from second \(second)")
            XCTAssertNotEqual(SmartAlarmRehearsal.plan(at: now.addingTimeInterval(left + 0.05)), plan, "from second \(second)")
        }
    }

    // MARK: Past mornings

    private func morning(_ day: Int, month: Int = 12, window: Int = 15, _ change: (inout SmartWakeMorning) -> Void = { _ in }) -> SmartWakeMorning {
        var morning = SmartWakeMorning(deadline: self.day(day, 7, month: month), windowMinutes: window)
        change(&morning)
        return morning
    }

    private func early(_ day: Int, by minutes: Int, window: Int = 15) -> SmartWakeMorning {
        morning(day, window: window) {
            $0.calledAt = $0.deadline.addingTimeInterval(-60 * Double(minutes) + 20)
            $0.heardSeconds = 600
        }
    }

    private func waited(_ day: Int) -> SmartWakeMorning { morning(day) { $0.heardSeconds = 840 } }

    private func lost(_ day: Int, _ problem: SmartWakeProblem) -> SmartWakeMorning { morning(day) { $0.problem = problem } }

    func testTheMorningsAreCountedByWhatHappened() {
        let tally = SmartAlarmTally([
            early(22, by: 13), waited(21), lost(20, .noHeartRate), early(19, by: 4), lost(18, .strapAway), lost(17, .strapAway),
            morning(16) { $0.confirmedAt = $0.deadline.addingTimeInterval(-1800) }, morning(15, window: 0),
            morning(14) { $0.unansweredCalls = 2 },
        ])
        XCTAssertEqual(tally.early, 2)
        XCTAssertEqual(tally.minutesEarly, 9, "8.5, rounded")
        XCTAssertEqual(tally.waited, 1)
        XCTAssertEqual(tally.upFirst, 1)
        XCTAssertEqual(tally.onlyOnTime, 1)
        XCTAssertEqual(tally.notFollowed, 4)
        XCTAssertEqual(tally.problems, [.strapAway, .noHeartRate, .strapDidNotAnswer], "the commonest first, then the latest")
        XCTAssertNil(tally.battery, "never measured")
        XCTAssertEqual(SmartAlarmTally([]).minutesEarly, 0)
    }

    func testTheBatteryOfANightIsTheMedianOfThoseThatWereFollowed() {
        func night(_ day: Int, _ start: Int, _ end: Int) -> SmartWakeMorning {
            var night = waited(day)
            night.batteryAtStart = start
            night.batteryAtEnd = end
            return night
        }
        var away = lost(18, .strapAway)
        away.batteryAtStart = 90
        away.batteryAtEnd = 30
        XCTAssertEqual(SmartAlarmTally([night(22, 62, 54), night(21, 70, 61), night(20, 90, 60), away]).battery, 9)
        XCTAssertEqual(SmartAlarmTally([night(22, 62, 54), night(21, 70, 61)]).battery, 9, "8.5, rounded")
        XCTAssertEqual(SmartAlarmTally([night(22, 20, 100), night(21, 70, 61)]).battery, 9, "charged at night")
    }

    func testTheStripHasOnePlaceForEachDay() {
        let strip = SmartAlarmStrip([early(22, by: 13), waited(21), lost(19, .strapAway), waited(1), early(24, by: 2, window: 30)],
                                    until: day(22, 20), calendar: calendar)
        XCTAssertEqual(strip.marks.count, 28)
        XCTAssertEqual(strip.firstDay, day(25, 0, month: 11))
        XCTAssertEqual(strip.marks[27], .early(minutes: 13))
        XCTAssertEqual(strip.marks[26], .onTime)
        XCTAssertNil(strip.marks[25], "no alarm that day")
        XCTAssertEqual(strip.marks[24], .notFollowed)
        XCTAssertEqual(strip.marks[6], .onTime)
        XCTAssertEqual(strip.longest, 15, "what isn't shown doesn't count")

        // On 1 November the clocks go back: a day of 25 hours keeps its one place.
        let autumn = SmartAlarmStrip([morning(1, month: 11) { $0.heardSeconds = 840 }, morning(31, month: 10) { $0.heardSeconds = 840 }],
                                     until: day(2, 6, month: 11), calendar: calendar)
        XCTAssertEqual([autumn.marks[25], autumn.marks[26], autumn.marks[27]], [.onTime, .onTime, nil])
    }

    func testAPastMorningIsToldWithItsWeekday() {
        let called = morning(22) {
            $0.calledAt = self.day(22, 6, 47)
            $0.usualHeartRate = 52
            $0.risenHeartRate = 66
        }
        let story = SmartAlarmMornings.story(called, calendar: calendar)
        XCTAssertEqual(story.centre, .init(eyebrow: "Vibrated at", time: day(22, 6, 47), tail: "13 min early"))
        XCTAssertEqual(story.detail, "Your heart rate rose from 52 to 66 bpm.")
        XCTAssertEqual(story.dial.marks[47], .called)

        let others: [(SmartWakeMorning, String, String)] = [
            (waited(21), "No clear sign before", "Monday"),
            (lost(20, .strapAway), "The night wasn't followed", "Sunday"),
            (morning(19) { $0.confirmedAt = self.day(19, 6, 30) }, "You were up first", "Saturday"),
            (morning(18) { $0.unansweredCalls = 1 }, "The strap didn't answer", "Friday"),
            (morning(17, window: 0), "Only at the set time", "Thursday"),
        ]
        for (morning, headline, weekday) in others {
            let story = SmartAlarmMornings.story(morning, calendar: calendar)
            XCTAssertEqual(story.centre, .init(eyebrow: "Alarm for", time: morning.deadline, tail: weekday))
            XCTAssertEqual(story.headline?.text, headline)
            XCTAssertNotNil(story.detail)
            XCTAssertNil(story.action)
            XCTAssertFalse(story.dial.marks.contains(.phone), "nobody knows whether the iPhone was set that day")
            XCTAssertFalse(story.spoken.contains("today"))
        }
    }

    /// It also means a night that never began, for want of a strap: nobody closed the app.
    func testANightThatNeverBeganIsToldAsOnItsOwnPage() {
        XCTAssertEqual(SmartAlarmMornings.cause(.notRunning), SmartAlarmStory.reason(.notRunning, since: nil))
    }

    func testTheResultFitsTheEndOfARow() {
        XCTAssertEqual(SmartAlarmMornings.result(early(22, by: 13)), "Vibrated at \(clock(day(22, 6, 47, 20)))")
        XCTAssertEqual([waited(21), lost(20, .lowBattery), morning(17, window: 0)].map(SmartAlarmMornings.result),
                       ["Waited", "Not followed", "Only at the set time"])
        XCTAssertEqual(SmartAlarmMornings.day(waited(22), now: day(22, 20), calendar: calendar), "Today")
        XCTAssertEqual(SmartAlarmMornings.day(waited(21), now: day(22, 20), calendar: calendar), "Mon, Dec 21")
    }

    func testTheMinutesThatWereHeard() throws {
        let whole = try XCTUnwrap(SmartAlarmMornings.followed(waited(21)))
        XCTAssertEqual(whole.minutes, 14)
        XCTAssertEqual(whole.of, 15)
        let cut = try XCTUnwrap(SmartAlarmMornings.followed(morning(22) {
            $0.calledAt = self.day(22, 6, 47)
            $0.heardSeconds = 118
        }))
        XCTAssertEqual(cut.minutes, 2)
        XCTAssertEqual(cut.of, 2, "the window ended with the vibration")
        XCTAssertEqual(SmartAlarmMornings.followed(lost(20, .strapAway))?.minutes, 0)
        XCTAssertNil(SmartAlarmMornings.followed(morning(17, window: 0)))
        XCTAssertNil(SmartAlarmMornings.followed(morning(19) { $0.confirmedAt = self.day(19, 6, 30) }), "up before the window")
    }

    func testANightsRecordIsFoundByItsName() {
        let files = [day(22, 7), day(20, 7)].map { URL(fileURLWithPath: "/tmp/\(SmartAlarmNights.fileName($0))") }
        XCTAssertEqual(SmartAlarmMornings.file(of: waited(20), in: files), files[1])
        XCTAssertNil(SmartAlarmMornings.file(of: waited(21), in: files))
    }
}

/// A sheet in a window of its own, tall enough for all of its rows.
@MainActor
private final class SmartAlarmSheetWindow {
    static let width: CGFloat = 402
    private let window: UIWindow

    init<V: View>(_ view: V, dark: Bool = false, size: DynamicTypeSize = .large) {
        AccessibilityTestSupport.enableAutomation()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: Self.width, height: size.isAccessibilitySize ? 9000 : 2400))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene { window.windowScene = scene }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        pump(0.5)
    }

    func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The sheet is gone, as after a swipe down.
    func close() {
        window.rootViewController = UIViewController()
        window.isHidden = true
    }

    /// Everything VoiceOver could reach, top to bottom. Not inside a time wheel: it has thousands of rows, and
    /// `AccessibilityTestSupport` reads every one of them.
    var elements: [NSObject] { Self.elements(in: window) }

    static func elements(in root: NSObject) -> [NSObject] {
        var seen = Set<ObjectIdentifier>(), found: [NSObject] = []
        func walk(_ node: NSObject) {
            guard !(node is UIDatePicker), !(node is UIPickerView), !(node is UITableView),
                  seen.insert(ObjectIdentifier(node)).inserted else { return }
            found.append(node)
            if let view = node as? UIView { view.subviews.forEach(walk) }
            if let inside = node.accessibilityElements as? [NSObject] { inside.forEach(walk) }
            let count = node.accessibilityElementCount()
            guard count != NSNotFound, count > 0 else { return }
            for index in 0..<count { if let element = node.accessibilityElement(at: index) as? NSObject { walk(element) } }
        }
        walk(root)
        return found
    }

    /// What VoiceOver would read, each label followed by its value.
    var words: String { Self.words(elements) }

    static func words(_ elements: [NSObject]) -> String {
        elements.flatMap { [$0.accessibilityLabel, $0.accessibilityValue] }.compactMap { $0 }.joined(separator: "\n")
    }

    /// Buttons of that name, top to bottom.
    func buttons(_ label: String) -> [NSObject] {
        elements.filter { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
            .sorted { $0.accessibilityFrame.minY < $1.accessibilityFrame.minY }
    }

    func tap(_ label: String) -> Bool { buttons(label).contains { $0.accessibilityActivate() } }
}

/// The sheets themselves, in a window: every one draws all it has to say, in light and dark, with normal and with very
/// large text, and nothing reaches past the edges. Then the things a person must be able to rely on: Save saves, iOS
/// asks when it has to, and an answer arrives.
@MainActor
final class SmartAlarmSheetsHostedTests: XCTestCase {
    private struct Page {
        let id: String
        var state: SmartAlarmDemo.State = .evening
        let says: [String]
        var never: [String] = []
    }

    private var pages: [Page] {
        [
            Page(id: "smart-alarm-first-time", says: ["Wake up by", "At the set time", "A little earlier, if there's a sign", "Two minutes later", "What it won't do", "Choose the time"]),
            Page(id: "smart-alarm-edit", says: ["Sunday", "Every day. The next one is", "Vibrate early", "The iPhone goes off too", "Even in silent mode"]),
            Page(id: "smart-alarm-edit", state: .first, says: ["Weekdays. The next one is", "When you save, iOS asks for your permission."]),
            Page(id: "smart-alarm-test", says: ["Three minutes now", "Put the strap on", "After you start, lock the screen.", "Tap it a few times to stop it.", "Stop it like any alarm.", "Start", "Just feel the vibration"]),
            Page(id: "smart-alarm-test", state: .nothing, says: ["Keep the strap near the iPhone", "The iPhone stays silent, as it would at"], never: ["The iPhone goes off", "hear the iPhone"]),
            Page(id: "smart-alarm-test-alone", says: ["whether you feel the strap.", "The iPhone stays silent, as it would at"], never: ["The iPhone goes off", "hear the iPhone"]),
            Page(id: "smart-alarm-test-preparing", says: ["Saving the test on the strap…", "Cancel the test"]),
            Page(id: "smart-alarm-test-waiting", says: ["Lock the iPhone now", "and the iPhone goes off at", "Cancel the test"]),
            Page(id: "smart-alarm-test-waiting-alone", says: ["Lock the iPhone now", "The strap vibrates at"], never: ["the iPhone goes off"]),
            Page(id: "smart-alarm-test-failed", says: ["The strap didn't save the test", "Nothing will go off.", "Try again"]),
            Page(id: "smart-alarm-test-full", says: ["Delete an alarm from the strap", "The strap is full (10 alarms).", "See the strap's alarms", "Try again"], never: ["Keep it near the iPhone"]),
            Page(id: "smart-alarm-test-asking", says: ["How did it go?", "Did you feel the strap at", "Did you hear the iPhone at", "Yes", "No"]),
            Page(id: "smart-alarm-test-asking-alone", says: ["Did you feel the strap at", "Yes", "No"], never: ["Did you hear the iPhone", "If either one failed"]),
            Page(id: "smart-alarm-test-result", says: ["Both work", "You felt the strap and heard the iPhone.", "Done"]),
            Page(id: "smart-alarm-test-result-alone", says: ["The strap works", "You felt it vibrate.", "Done"]),
            Page(id: "smart-alarm-test-no-strap", says: ["Make the strap snug", "Test again"]),
            Page(id: "smart-alarm-test-no-phone", says: ["Turn the iPhone up", "Play it in 10 seconds", "Open Settings", "Test again"]),
            Page(id: "smart-alarm-how", says: ["Heart rate", "8 to 12 bpm", "About half of those times", "In AltStore", "It doesn't know your sleep stage", "Walch O"]),
            Page(id: "smart-alarm-mornings", says: ["Vibrated early", "Waited for the set time", "Not followed", "Typical use per night followed.", "Only you can tell", "Today"]),
            Page(id: "smart-alarm-morning", state: .morning, says: ["Vibrated at", "13 min early", "Your heart rate rose from 52 to 66 bpm.", "Minutes followed", "Share this night's record"]),
            Page(id: "smart-alarm-morning", state: .lost, says: ["The night wasn't followed", "The strap went out of reach"]),
        ]
    }

    private func check(dark: Bool, size: DynamicTypeSize) throws {
        for page in pages {
            UserDefaults.standard.set(page.state.rawValue, forKey: SmartAlarmDemo.stateKey)
            defer { UserDefaults.standard.removeObject(forKey: SmartAlarmDemo.stateKey) }
            let name = "\(page.id) \(page.state.rawValue) \(size)"
            let sheet = try XCTUnwrap(SmartAlarmDemo.sheet(page.id), name)
            let root = SmartAlarmDemo.bringsOwnNavigationStack(page.id) ? sheet : AnyView(NavigationStack { sheet })
            let window = SmartAlarmSheetWindow(root, dark: dark, size: size)
            let elements = window.elements, spoken = SmartAlarmSheetWindow.words(elements)
            for text in page.says { XCTAssertTrue(spoken.contains(text), "\(name) doesn't say \"\(text)\": \(spoken)") }
            for text in page.never { XCTAssertFalse(spoken.contains(text), "\(name) says \"\(text)\": \(spoken)") }
            for element in elements where element.accessibilityLabel?.isEmpty == false {
                let frame = element.accessibilityFrame
                guard !frame.isEmpty else { continue }
                XCTAssertTrue(frame.minX >= -1 && frame.maxX <= SmartAlarmSheetWindow.width + 1,
                              "\(name): \"\(element.accessibilityLabel ?? "")\" at \(frame)")
            }
            window.close()
        }
    }

    func testEverySheetSaysAllItHasToInLight() throws { try check(dark: false, size: .large) }

    func testEverySheetSaysAllItHasToInDarkWithVeryLargeText() throws { try check(dark: true, size: .accessibility5) }

    /// The edit sheet opens cleanly inside a full-screen cover hosted by a view with `@AppStorage` without firing
    /// `UserDefaults.didChangeNotification` (which would re-evaluate the host and stall presentation).
    func testEditSheetOpensInSheetAndFullScreenCover() throws {
        struct CoverHost: View {
            @AppStorage("units.temperature") private var tempUnit = ""
            @State private var shown = false
            var body: some View {
                Text(tempUnit)
                    .fullScreenCover(isPresented: $shown) {
                        SmartAlarmDemo.sheet("smart-alarm-edit")
                    }
                    .onAppear { shown = true }
            }
        }
        final class Counter: @unchecked Sendable { var count = 0 }
        let defaultsChanges = Counter()
        let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            defaultsChanges.count += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        AccessibilityTestSupport.enableAutomation()
        window.rootViewController = UIHostingController(rootView: CoverHost())
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene { window.windowScene = scene }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        XCTAssertEqual(defaultsChanges.count, 0, "opening the edit sheet must not post UserDefaults.didChangeNotification")
        let presented = try XCTUnwrap(window.rootViewController?.presentedViewController, "fullScreenCover presented")
        let spoken = SmartAlarmSheetWindow.words(SmartAlarmSheetWindow.elements(in: presented.view))
        XCTAssertTrue(spoken.contains("Alarm"), "title missing in \(spoken)")
        XCTAssertTrue(spoken.contains("Save"), "Save missing in \(spoken)")
        XCTAssertTrue(spoken.contains("Cancel"), "Cancel missing in \(spoken)")
        XCTAssertTrue(spoken.contains("Vibrate early"), "section missing in \(spoken)")
        window.rootViewController?.dismiss(animated: false)
        window.rootViewController = UIViewController()
        window.isHidden = true
    }

    // MARK: What the person relies on

    private final class Log {
        var saved: [SmartWakeSettings] = []
        var asked: [String] = []
        var answers: [[Bool?]] = []
    }

    private func recording(_ log: Log) -> SmartAlarmActions {
        var actions = SmartAlarmActions()
        actions.save = { log.saved.append($0) }
        actions.askForAlarms = { log.asked.append("alarms"); return .allowed }
        actions.askForNotices = { log.asked.append("notices"); return .allowed }
        actions.startRehearsal = { log.asked.append("start") }
        actions.answerRehearsal = { log.answers.append([$0, $1]) }
        return actions
    }

    /// One write, with the alarm on, and iOS's questions only once the sheet is gone: alarms first.
    func testSaveWritesOnceAndAsksAfterwards() {
        let log = Log()
        var made = SmartAlarmDemo.snapshot(.off)
        made.snapshot.settings.weekdays = Set(2...6)
        let window = SmartAlarmSheetWindow(SmartAlarmEditSheet(snapshot: made.snapshot, actions: recording(log), now: made.moment.now))
        XCTAssertTrue(window.tap("Saturday"), window.words)
        window.pump(0.3)
        XCTAssertTrue(log.saved.isEmpty, "nothing is written before Save")
        XCTAssertTrue(window.tap("Save"), window.words)
        window.pump(0.3)
        XCTAssertEqual(log.saved.count, 1)
        XCTAssertEqual(log.saved.first?.weekdays, Set(2...7))
        XCTAssertEqual(log.saved.first?.isOn, true, "whoever changes an alarm that is off wants it on")
        XCTAssertEqual(log.asked, [])
        window.close()
        window.pump(0.5)
        XCTAssertEqual(log.asked, ["alarms", "notices"])
    }

    func testCancelWritesAndAsksNothing() {
        let log = Log()
        let made = SmartAlarmDemo.snapshot(.evening)
        let window = SmartAlarmSheetWindow(SmartAlarmEditSheet(snapshot: made.snapshot, actions: recording(log), now: made.moment.now))
        XCTAssertTrue(window.tap("Saturday"))
        XCTAssertTrue(window.tap("Cancel"))
        window.close()
        window.pump(0.5)
        XCTAssertTrue(log.saved.isEmpty)
        XCTAssertEqual(log.asked, [])
    }

    private func openTest(_ log: Log, _ change: (inout SmartAlarmSnapshot, Date) -> Void) -> SmartAlarmSheetWindow {
        var made = SmartAlarmDemo.snapshot(.evening)
        change(&made.snapshot, made.moment.now)
        return SmartAlarmSheetWindow(SmartAlarmTestSheet(snapshot: made.snapshot, actions: recording(log), now: made.moment.now))
    }

    /// iOS asks for an iPhone that goes off in the morning, before the times are set. For one that stays silent it asks
    /// nothing.
    func testStartAsksForAlarmsOnlyWhenTheIPhoneIsPartOfTheTest() {
        for (rings, expected) in [(true, ["alarms", "start"]), (false, ["start"])] {
            let log = Log()
            let window = openTest(log) { snapshot, _ in snapshot.settings.phoneRings = rings }
            XCTAssertTrue(window.tap("Start"), window.words)
            window.pump(0.3)
            XCTAssertEqual(log.asked, expected)
            window.close()
        }
    }

    func testTheSecondAnswerSendsBoth() throws {
        let log = Log()
        let window = openTest(log) { $0.rehearsal = .asking(SmartAlarmRehearsal.plan(at: $1)) }
        XCTAssertTrue(try XCTUnwrap(window.buttons("Yes").first).accessibilityActivate())
        window.pump(0.8)
        XCTAssertTrue(log.answers.isEmpty, "one answer isn't both")
        XCTAssertTrue(try XCTUnwrap(window.buttons("No").last).accessibilityActivate())
        window.pump(0.8)
        XCTAssertEqual(log.answers, [[true, false]])
    }

    func testWithoutTheIPhoneOneAnswerIsAllOfThem() {
        let log = Log()
        let window = openTest(log) { $0.rehearsal = .asking(SmartAlarmRehearsal.plan(at: $1, withPhone: false)) }
        XCTAssertTrue(window.tap("Yes"), window.words)
        window.pump(0.8)
        XCTAssertEqual(log.answers, [[true, nil]])
    }
}
