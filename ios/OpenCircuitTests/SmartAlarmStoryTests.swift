import OpenCircuitKit
import XCTest
@testable import OpenCircuit

/// What the alarm's card and screen say, state by state. The words themselves may change; what must not is which
/// fact wins, and that nothing is claimed that wasn't checked.
@MainActor
final class SmartAlarmStoryTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private func day(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Tuesday 22 December 2026, 7:00.
    private var deadline: Date { day(22, 7) }
    private func clock(_ date: Date) -> String { SmartAlarmNotice.clock(date) }

    /// Weekdays at seven, set on both devices, tested, on a quiet evening.
    private func evening() -> SmartAlarmSnapshot {
        var s = SmartAlarmSnapshot()
        s.settings = SmartWakeSettings(isOn: true, weekdays: [2, 3, 4, 5, 6], armedAt: day(20, 12))
        s.next = SmartWakeOccurrence(deadline: deadline, windowMinutes: 15)
        s.strapState = .saved(checkedAt: day(21, 23, 12))
        s.strapHolds = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [2, 3, 4, 5, 6])
        s.strapCovers = true
        s.phoneState = .ready
        s.tonight = .following
        s.battery = 80
        s.lastRehearsal = .init(at: day(20, 12), feltStrap: true, heardPhone: true)
        return s
    }

    private func tell(_ s: SmartAlarmSnapshot, at now: Date) -> SmartAlarmStory { .tell(s, at: now, calendar: calendar) }
    private func tonight(_ change: (inout SmartAlarmSnapshot) -> Void) -> SmartAlarmStory {
        var s = evening()
        change(&s)
        return tell(s, at: day(21, 23, 30))
    }

    // MARK: Before the morning

    func testTheFirstTimeExplains() {
        let story = tell(SmartAlarmSnapshot(), at: day(21, 21))
        XCTAssertEqual(story.scene, .first)
        XCTAssertEqual(story.dial.marks[0], .strap)
        XCTAssertNil(story.card.time)
        XCTAssertTrue(story.rows.isEmpty)
    }

    func testEverythingSetIsSaidOnceAndEachPartSaysHowItKnows() {
        let story = tonight { _ in }
        XCTAssertEqual(story.scene, .coming)
        XCTAssertEqual(story.headline, .init(tone: .good, text: "All set for tomorrow"))
        XCTAssertNil(story.action)
        XCTAssertEqual(story.centre.time, deadline)
        XCTAssertEqual(story.rows.map(\.line?.tone), [.good, .good, .good])
        XCTAssertEqual(story.rows[0].value, "\(clock(day(22, 6, 45))) – \(clock(day(22, 6, 58)))")
        XCTAssertTrue(story.rows[1].line?.text.contains(clock(day(21, 23, 12))) == true, "when it was checked")
        XCTAssertEqual(story.rows[2].value, clock(day(22, 7, 2)), "the iPhone comes second")
        XCTAssertNil(story.canSayUp, "nobody gets up at half past eleven")
        XCTAssertEqual(story.card.word, "tomorrow")
    }

    func testAnUntestedAlarmAsksForItsTest() {
        let story = tonight { $0.lastRehearsal = nil }
        XCTAssertEqual(story.action, .test)
        XCTAssertNotEqual(story.headline?.tone, .good, "not all set yet")
        let failed = tonight { $0.lastRehearsal = .init(at: deadline, feltStrap: false, heardPhone: true) }
        XCTAssertEqual(failed.headline?.tone, .attention)
        XCTAssertEqual(failed.action, .test)
    }

    func testNothingSetAnywhereIsTheWorstNews() {
        let story = tonight {
            $0.strapCovers = false
            $0.strapState = .waitingForStrap
            $0.strapHolds = nil
            $0.phoneState = .notAllowed
            $0.isCharging = true
        }
        XCTAssertEqual(story.headline, .init(tone: .attention, text: "Nothing will go off at \(clock(deadline))"))
        XCTAssertEqual(story.action, .allow)
    }

    func testWhileItIsSavedNothingIsClaimedAndNothingAlarms() {
        let story = tonight {
            $0.strapCovers = false
            $0.strapState = .saving
            $0.strapHolds = nil
            $0.phoneState = .saving
        }
        XCTAssertEqual(story.headline?.tone, .quiet)
        XCTAssertFalse(story.rows.contains { $0.line?.tone == .attention })
        XCTAssertFalse(story.rows[1...].contains { $0.line?.tone == .good })
    }

    func testAnAlarmThatIsNotOnTheStrapSaysWhatTheStrapStillHas() {
        let old = SmartWakeStrapAlarm(minuteOfDay: 390, weekdays: [2, 3, 4, 5, 6])
        let story = tonight {
            $0.strapCovers = false
            $0.strapState = .waitingForStrap
            $0.strapHolds = old
        }
        XCTAssertEqual(story.headline?.tone, .attention)
        XCTAssertTrue(story.detail?.contains(clock(day(22, 6, 30))) == true, "the strap would go off at the old time")
        XCTAssertEqual(story.rows[2].value, clock(deadline), "without the strap the iPhone doesn't wait")

        let states: [(SmartAlarmStrapSlot.State, SmartAlarmStory.Action?)] = [
            (.changedElsewhere, .storeOnStrapAgain), (.notConfirmed, .storeOnStrapAgain), (.noFreeSlot, .showStrapAlarms),
            (.unavailable, nil), (.waitingForStrap, nil)]
        for (state, action) in states {
            let story = tonight {
                $0.strapCovers = false
                $0.strapHolds = nil
                $0.strapState = state
            }
            XCTAssertEqual(story.action, action, "\(state)")
            XCTAssertNotEqual(story.headline?.tone, .good, "\(state)")
        }
    }

    func testAnIPhoneThatMayNotSoundIsSaidEvenWithTheStrapReady() {
        XCTAssertEqual(tonight { $0.phoneState = .notAllowed }.action, .allow)
        XCTAssertEqual(tonight { $0.phoneState = .failed }.action, .saveAgain)
        let chosen = tonight { $0.settings.phoneRings = false }
        XCTAssertEqual(chosen.headline?.tone, .good, "the person's own choice is no trouble")
        XCTAssertEqual(chosen.rows.last?.value, "")
        XCTAssertNotEqual(tonight { $0.phoneIsRealAlarm = false }.rows.last?.line?.tone, .good, "a notification can be muted")
    }

    func testOnTheChargerIsTroubleAtNightOnly() {
        XCTAssertEqual(tonight { $0.isCharging = true }.headline?.tone, .attention)
        var s = evening()
        s.isCharging = true
        s.tonight = .later(from: day(21, 21))
        XCTAssertEqual(tell(s, at: day(21, 15)).headline?.tone, .good, "it charges in the afternoon, as it should")
    }

    func testTheEarlyVibrationFailingLeavesTheWakeUpTimeStanding() {
        for (tonightNow, battery) in [(SmartAlarmTonight.strapAway(since: day(21, 22)), 80), (.notWorn(since: day(21, 22)), 80), (.lowBattery, 12)] {
            let story = tonight {
                $0.tonight = tonightNow
                $0.battery = battery
            }
            XCTAssertEqual(story.headline?.tone, .attention, "\(tonightNow)")
            XCTAssertTrue(story.detail?.contains(clock(deadline)) == true, "\(tonightNow): the wake-up time stands")
            XCTAssertEqual(story.rows.map(\.line?.tone), [.attention, .good, .good], "\(tonightNow)")
            XCTAssertEqual(story.dial.marks[50], .window(usable: false), "\(tonightNow)")
        }
    }

    func testAnAlarmMadeTooLateSaysItWillNotVibrateEarly() {
        var s = evening()
        s.settings.armedAt = day(22, 6, 41)
        let story = tell(s, at: day(22, 6, 42))
        XCTAssertEqual(story.rows[0].line?.text, "Not today: you just saved the alarm.")
    }

    func testInsideTheWindowItSaysWhatItIsDoing() {
        let story = tell(evening(), at: day(22, 6, 50))
        XCTAssertEqual(story.headline?.text, "Looking for a good moment")
        XCTAssertNotNil(story.canSayUp)
        XCTAssertEqual(story.card.word, "today")
    }

    func testASkippedMorningSaysWhenTheNextOneIs() {
        let story = tonight {
            $0.skipped = deadline
            $0.next = SmartWakeOccurrence(deadline: self.day(23, 7), windowMinutes: 15)
            $0.tonight = .later(from: self.day(22, 21))
        }
        XCTAssertEqual(story.headline?.text, "No alarm tomorrow")
        XCTAssertTrue(story.detail?.contains("Wednesday") == true)
        XCTAssertEqual(story.action, .undoSkip)
    }

    func testTurnedOffIsNotTheFirstTime() {
        var s = SmartAlarmSnapshot()
        s.lastRehearsal = .init(at: day(20, 12), feltStrap: true, heardPhone: true)
        let story = tell(s, at: day(21, 21))
        XCTAssertEqual(story.scene, .off)
        XCTAssertEqual(story.dial, .off)
    }

    // MARK: The morning

    private func record(_ change: (inout SmartWakeMorning) -> Void) -> SmartWakeMorning {
        var morning = SmartWakeMorning(deadline: deadline, windowMinutes: 15)
        change(&morning)
        return morning
    }

    private var called: SmartWakeMorning {
        record {
            $0.calledAt = self.day(22, 6, 47)
            $0.usualHeartRate = 52
            $0.risenHeartRate = 66
        }
    }

    func testAnEarlyVibrationSaysWhenWhyAndWhatIsLeft() {
        var s = evening()
        s.night = called
        s.tonight = .called(at: day(22, 6, 47))
        let story = tell(s, at: day(22, 6, 52))
        XCTAssertEqual(story.scene, .morning)
        XCTAssertEqual(story.centre.time, day(22, 6, 47))
        XCTAssertEqual(story.centre.tail, "13 min early")
        XCTAssertEqual(story.detail, "Your heart rate rose from 52 to 66 bpm.")
        XCTAssertEqual(story.rows.map(\.value), [clock(deadline), clock(day(22, 7, 2))])
        XCTAssertTrue(story.canSayUp?.contains(clock(deadline)) == true)
        XCTAssertEqual(story.card.time, day(22, 6, 47))
    }

    func testAfterSayingUpNothingIsPromisedThatTheStrapHasNotConfirmed() {
        var s = evening()
        s.mornings = [called]
        s.skipped = deadline
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.strapIgnoresSkip = true
        let waiting = tell(s, at: day(22, 6, 53))
        XCTAssertEqual(waiting.headline?.text, "The iPhone won't go off today")
        XCTAssertEqual(waiting.rows.map(\.value), [clock(deadline)])
        XCTAssertEqual(waiting.action, .undoSkip)
        XCTAssertNil(waiting.canSayUp)

        s.strapIgnoresSkip = false
        let done = tell(s, at: day(22, 6, 54))
        XCTAssertEqual(done.headline, .init(tone: .good, text: "Nothing else goes off today"))
        XCTAssertTrue(done.rows.isEmpty)
    }

    func testBetweenTheTwoAlarmsTheIPhoneCanStillBeCancelled() {
        var s = evening()
        s.mornings = [record { $0.heardSeconds = 900 }]
        s.tonight = .over
        let story = tell(s, at: day(22, 7, 1))
        XCTAssertEqual(story.headline?.text, "No clear sign before")
        XCTAssertEqual(story.rows.map(\.value), [clock(day(22, 7, 2))])
        XCTAssertEqual(story.canSayUp, "Cancels the iPhone alarm at \(clock(day(22, 7, 2))).")
    }

    func testEachKindOfMorningIsTold() {
        var s = evening()
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.tonight = .later(from: day(22, 21))
        func story(_ change: (inout SmartWakeMorning) -> Void) -> SmartAlarmStory {
            s.mornings = [record(change)]
            return tell(s, at: day(22, 8))
        }
        XCTAssertEqual(story { $0.heardSeconds = 850 }.headline?.text, "No clear sign before")
        XCTAssertEqual(story { $0.confirmedAt = self.day(22, 6, 30) }.headline?.text, "You were up first")
        XCTAssertEqual(story { $0.unansweredCalls = 1 }.headline?.text, "The strap didn't answer")
        let lost = story {
            $0.problem = .strapAway
            $0.problemSince = self.day(22, 3, 12)
        }
        XCTAssertEqual(lost.headline?.text, "The night wasn't followed")
        XCTAssertTrue(lost.detail?.contains(clock(day(22, 3, 12))) == true)
        XCTAssertEqual(lost.dial.marks[30], .unheard(inWindow: false))
        XCTAssertEqual(lost.rowsTitle, "Next alarm")
        XCTAssertEqual(lost.rows.map(\.title), ["Tomorrow, Wednesday"])
        XCTAssertNotEqual(lost.headline?.tone, .attention, "it is over: nothing to do about it")
    }

    func testTheMorningGivesWayToTheNextAlarm() {
        var s = evening()
        s.mornings = [called]
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.tonight = .later(from: day(22, 21))
        XCTAssertEqual(tell(s, at: day(22, 12, 59)).scene, .morning)
        XCTAssertEqual(tell(s, at: day(22, 13, 1)).scene, .coming)
        s.settings.minuteOfDay = 480
        s.next = SmartWakeOccurrence(deadline: day(22, 8), windowMinutes: 15)
        XCTAssertEqual(tell(s, at: day(22, 6, 55)).scene, .coming, "given another time: that one matters now")
    }

    // MARK: The dial

    func testTheDialPutsEachMinuteWhereTheClockHasIt() {
        let phone = day(22, 6, 47)
        let model = SmartAlarmDialModel(deadline: day(22, 6, 45), windowMinutes: 15, phoneAt: phone, calendar: calendar)
        XCTAssertEqual(model.marks.count, 60)
        XCTAssertEqual(model.marks[45], .strap)
        XCTAssertEqual(model.marks[47], .phone)
        XCTAssertEqual(Array(model.marks[30...44]), Array(repeating: .window(usable: true), count: 15))
        XCTAssertEqual(model.marks[29], .quiet)
        XCTAssertEqual(model.label, .init(minute: 30, time: day(22, 6, 30)))
        XCTAssertNil(SmartAlarmDialModel(deadline: deadline, windowMinutes: 0, calendar: calendar).label)
    }

    func testTheDialShowsTheHourThatWasHeardUpToTheVibration() {
        var morning = called
        morning.minutes = (0..<60).map { $0 < 47 ? 50 : 0 }
        morning.minutes[46] = 66
        let model = SmartAlarmDialModel(deadline: deadline, windowMinutes: 15, phoneAt: day(22, 7, 2), record: morning, isOver: true, calendar: calendar)
        XCTAssertEqual(model.marks[47], .called)
        XCTAssertEqual(model.marks[46], .heard(0.8, inWindow: true))
        XCTAssertEqual(model.marks[20], .heard(0, inWindow: false))
        XCTAssertEqual(model.marks[50], .unheard(inWindow: true), "nothing is followed after it")
        XCTAssertEqual(model.marks[0], .past)
        XCTAssertEqual(model.marks[2], .phone)
        XCTAssertEqual(model.label, .init(minute: 0, time: deadline))
    }
}
