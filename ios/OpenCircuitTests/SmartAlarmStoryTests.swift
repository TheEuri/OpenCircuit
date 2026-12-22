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

    private func day(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    /// Tuesday 22 December 2026, 7:00.
    private var deadline: Date { day(22, 7) }
    private func clock(_ date: Date) -> String { SmartAlarmNotice.clock(date) }

    /// Weekdays at seven, set on both devices, tested, on a quiet evening.
    private func evening() -> SmartAlarmSnapshot {
        var s = SmartAlarmSnapshot()
        s.wasEverSaved = true
        s.settings = SmartWakeSettings(isOn: true, weekdays: [2, 3, 4, 5, 6], armedAt: day(20, 12))
        s.next = SmartWakeOccurrence(deadline: deadline, windowMinutes: 15)
        s.strapState = .saved(checkedAt: day(21, 23, 12))
        s.strapHolds = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [2, 3, 4, 5, 6])
        s.strapCovers = true
        s.phoneState = .ready
        s.tonight = .following
        s.battery = 80
        s.isConnected = true
        s.link = .ready
        s.lastRehearsal = .init(at: day(20, 12), feltStrap: true, heardPhone: true)
        return s
    }

    private func tell(_ s: SmartAlarmSnapshot, at now: Date, isSettling: Bool = false) -> SmartAlarmStory {
        .tell(s, at: now, isSettling: isSettling, calendar: calendar)
    }

    private func tonight(isSettling: Bool = false, _ change: (inout SmartAlarmSnapshot) -> Void) -> SmartAlarmStory {
        var s = evening()
        change(&s)
        return tell(s, at: day(21, 23, 30), isSettling: isSettling)
    }

    /// The strap doesn't have the alarm.
    private func notOnTheStrap(_ state: SmartAlarmStrapSlot.State, holds: SmartWakeStrapAlarm? = nil)
        -> (inout SmartAlarmSnapshot) -> Void {
        { s in
            s.strapCovers = false
            s.strapState = state
            s.strapHolds = holds
        }
    }

    // MARK: Before the morning

    func testTheFirstTimeExplains() {
        let story = tell(SmartAlarmSnapshot(), at: day(21, 21))
        XCTAssertEqual(story.face, .firstTime)
        XCTAssertEqual(story.dial.marks[0], .strap(isSet: true))
        XCTAssertNil(story.card.time)
        XCTAssertTrue(story.rows.isEmpty)
        XCTAssertFalse(story.showsControls)
    }

    func testEverythingSetIsSaidOnceAndEachPartSaysHowItKnows() {
        let story = tonight { _ in }
        XCTAssertEqual(story.face, .evening)
        XCTAssertEqual(story.headline, .init(tone: .good, text: "All set for tomorrow"))
        XCTAssertNil(story.action)
        XCTAssertEqual(story.centre.time, deadline)
        XCTAssertEqual(story.centre.tail, "Tuesday", "after midnight, tomorrow could be misread")
        XCTAssertEqual(story.rows.map(\.line?.tone), [.good, .good, .good])
        XCTAssertEqual(story.rows[0].value, "\(clock(day(22, 6, 45))) – \(clock(day(22, 6, 58)))")
        XCTAssertTrue(story.rows[1].line?.text.contains(clock(day(21, 23, 12))) == true, "when it was checked")
        XCTAssertEqual(story.rows[2].value, clock(day(22, 7, 2)), "the iPhone comes second")
        XCTAssertNil(story.upCancels, "nobody gets up at half past eleven")
        XCTAssertEqual(story.card.word, "tomorrow")
        XCTAssertEqual(story.spoken, "Wake up by \(clock(deadline)), Tuesday. All set for tomorrow. Can vibrate from \(clock(day(22, 6, 45))).")
        XCTAssertEqual(tell(evening(), at: day(22, 0, 30)).headline?.text, "All set for today")
    }

    func testAnUntestedAlarmAsksForItsTestUntilTheFirstMorning() {
        let story = tonight { $0.lastRehearsal = nil }
        XCTAssertEqual(story.action, .test)
        XCTAssertEqual(story.headline?.tone, .quiet, "not all set yet, and no trouble either")
        XCTAssertNil(tonight {
            $0.lastRehearsal = nil
            $0.mornings = [SmartWakeMorning(deadline: self.day(21, 7), windowMinutes: 15)]
        }.action)
        let failed = SmartAlarmRehearsal.Answer(at: day(20, 12), feltStrap: false, heardPhone: true)
        XCTAssertEqual(tonight { $0.lastRehearsal = failed }.headline?.tone, .attention)
        XCTAssertEqual(tonight { $0.lastRehearsal = failed }.action, .test)
        var later = evening()
        later.lastRehearsal = failed
        later.next = SmartWakeOccurrence(deadline: day(29, 7), windowMinutes: 15)
        XCTAssertEqual(tell(later, at: day(28, 23)).headline?.tone, .good, "a week later it is no news any more")
    }

    /// Asked for only while there is time for it, and only for what goes off.
    func testTheTestThatIsAskedForFitsTheAlarm() {
        var s = evening()
        s.lastRehearsal = nil
        XCTAssertEqual(tell(s, at: day(22, 6, 10)).action, .test)
        let late = tell(s, at: day(22, 6, 20))
        XCTAssertNil(late.action)
        XCTAssertFalse(late.canTest)
        XCTAssertEqual(late.headline, .init(tone: .good, text: "All set for today"))

        // The strap alone was tried. Now the iPhone goes off too.
        s.lastRehearsal = .init(at: day(21, 12), feltStrap: true, heardPhone: nil)
        XCTAssertEqual(tell(s, at: day(21, 23)).action, .test)
        XCTAssertTrue(tell(s, at: day(21, 23)).detail?.contains("hear the iPhone") == true)
        s.settings.phoneRings = false
        XCTAssertNil(tell(s, at: day(21, 23)).action)
        s.lastRehearsal = nil
        XCTAssertFalse(tell(s, at: day(21, 23)).detail?.contains("iPhone") == true)
        XCTAssertEqual(tell(s, at: day(21, 23)).action, .test)
    }

    func testNothingSetAnywhereIsTheWorstNews() {
        func story(_ permission: SmartAlarmPhonePermission) -> SmartAlarmStory {
            tonight {
                self.notOnTheStrap(.waitingForStrap)(&$0)
                $0.phoneState = .notAllowed(permission)
                $0.isCharging = true
            }
        }
        XCTAssertEqual(story(.notAsked).headline, .init(tone: .attention, text: "Nothing will go off at \(clock(deadline))"))
        XCTAssertEqual(story(.notAsked).action, .allow)
        XCTAssertEqual(story(.denied).action, .openSettings, "iOS asks only once")
        XCTAssertTrue(story(.denied).detail?.contains("use alarms") == true)
        XCTAssertTrue(tonight {
            self.notOnTheStrap(.waitingForStrap)(&$0)
            $0.phoneState = .notAllowed(.denied)
            $0.phoneIsRealAlarm = false
        }.detail?.contains("send notifications") == true, "before iOS 26 there is no permission for alarms to look for")
    }

    func testWhileItIsSavedNothingIsClaimedAndNothingAlarms() {
        let story = tonight {
            self.notOnTheStrap(.saving)(&$0)
            $0.phoneState = .saving
        }
        XCTAssertEqual(story.headline?.tone, .quiet)
        XCTAssertFalse(story.rows.contains { $0.line?.tone == .attention })
        XCTAssertFalse(story.rows[1...].contains { $0.line?.tone == .good })
        XCTAssertEqual(story.dial.marks[0], .strap(isSet: false))
    }

    func testAnAlarmThatIsNotOnTheStrapSaysWhatTheStrapStillHas() {
        let old = SmartWakeStrapAlarm(minuteOfDay: 390, weekdays: [2, 3, 4, 5, 6])
        let story = tonight(notOnTheStrap(.waitingForStrap, holds: old))
        XCTAssertEqual(story.headline?.tone, .attention)
        XCTAssertTrue(story.detail?.contains(clock(day(22, 6, 30))) == true, "the strap would go off at the old time")
        XCTAssertEqual(story.rows[1].mark, .strapOff)
        XCTAssertEqual(story.rows[2].value, clock(deadline), "without the strap the iPhone doesn't wait")

        let states: [(SmartAlarmStrapSlot.State, SmartAlarmStory.Action?)] = [
            (.changedElsewhere, .storeOnStrapAgain), (.notConfirmed, .storeOnStrapAgain), (.noFreeSlot, .showStrapAlarms),
            (.unavailable, nil), (.waitingForStrap, nil)]
        for (state, action) in states {
            let story = tonight(notOnTheStrap(state))
            XCTAssertEqual(story.action, action, "\(state)")
            XCTAssertEqual(story.headline?.tone, .attention, "\(state)")
        }
    }

    /// The clocks change tonight, and the strap doesn't know yet.
    func testAStrapWithAClockThatWillBeWrongIsNoStrapThatIsSet() {
        let story = tonight {
            $0.strapCovers = false
            $0.strapClockIsOff = true
        }
        XCTAssertEqual(story.headline?.tone, .attention)
        XCTAssertTrue(story.detail?.contains("clock") == true)
        XCTAssertTrue(story.detail?.contains("iPhone goes off at \(clock(deadline))") == true, "it doesn't wait for the strap")
        XCTAssertTrue(story.rows[1].line?.text.contains("clock") == true)
        XCTAssertFalse(tonight {
            $0.strapCovers = false
            $0.strapClockIsOff = true
            $0.settings.phoneRings = false
        }.detail?.contains("iPhone") == true)
    }

    /// In the first seconds Bluetooth is still connecting: every visit in the evening would begin with a warning.
    func testAPageThatHasJustOpenedDoesNotCallAConnectingStrapTrouble() {
        let connecting: (inout SmartAlarmSnapshot) -> Void = {
            $0.tonight = .strapAway(since: nil)
            $0.isConnected = false
        }
        XCTAssertEqual(tonight(isSettling: true, connecting).headline?.tone, .good, "the strap holds the alarm all the same")
        XCTAssertEqual(tonight(isSettling: true, connecting).rows[0].line?.text, "Connecting…")
        XCTAssertEqual(tonight(connecting).headline?.tone, .attention)
        XCTAssertEqual(tonight(connecting).action, .reconnect)
        XCTAssertEqual(tonight(isSettling: true, notOnTheStrap(.waitingForStrap)).headline?.tone, .quiet)
    }

    func testAnIPhoneThatMayNotSoundIsSaidEvenWithTheStrapReady() {
        XCTAssertEqual(tonight { $0.phoneState = .notAllowed(.notAsked) }.action, .allow)
        XCTAssertEqual(tonight { $0.phoneState = .notAllowed(.denied) }.action, .openSettings)
        XCTAssertEqual(tonight { $0.phoneState = .failed }.action, .saveAgain)
        let chosen = tonight { $0.settings.phoneRings = false }
        XCTAssertEqual(chosen.headline?.tone, .good, "the person's own choice is no trouble")
        XCTAssertEqual(chosen.rows.last?.mark, .phoneOff)
        XCTAssertNotEqual(tonight { $0.phoneIsRealAlarm = false }.rows.last?.line?.tone, .good, "a notification can be muted")
    }

    func testOnTheChargerIsTroubleAtNightOnly() {
        let story = tonight { $0.isCharging = true }
        XCTAssertEqual(story.headline?.tone, .attention)
        XCTAssertTrue(story.detail?.contains("only the iPhone can wake you") == true)
        XCTAssertTrue(tonight {
            $0.isCharging = true
            $0.settings.phoneRings = false
        }.detail?.contains("nothing wakes you") == true, "never point at an iPhone that stays silent")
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
            XCTAssertEqual(story.dial.marks[0], .strap(isSet: true), "\(tonightNow)")
        }
    }

    func testTheConnectionsOwnTroubleComesWithItsOwnWayOut() {
        let states: [(HelioStatus.Kind, String, SmartAlarmStory.Action?)] = [
            (.bluetoothOff, "Turn on Bluetooth", nil), (.bluetoothDenied, "Allow Bluetooth in Settings", .openSettings),
            (.keyRejected, "Key rejected", .setUpStrap), (.strapBusy, "Strap busy", .setUpStrap)]
        for (link, title, action) in states {
            let story = tonight {
                $0.link = link
                $0.isConnected = false
                $0.tonight = .strapAway(since: nil)
            }
            XCTAssertEqual(story.headline, .init(tone: .attention, text: title))
            XCTAssertEqual(story.action, action, title)
            XCTAssertTrue(story.detail?.contains(clock(deadline)) == true, title)
        }
    }

    func testAnAlarmMadeTooLateSaysItWillNotVibrateEarly() {
        var s = evening()
        s.settings.armedAt = day(22, 6, 41)
        let story = tell(s, at: day(22, 6, 42))
        XCTAssertEqual(story.rows[0].line?.text, "Not this time: you just saved the alarm.")
        XCTAssertEqual(story.rows[0].mark, .windowOff)
        XCTAssertFalse(story.detail?.contains(clock(day(22, 6, 45))) == true, "it can't vibrate from then on")
        let inWindow = tell(s, at: day(22, 6, 50))
        XCTAssertEqual(inWindow.headline?.text, "Only at the set time", "it looks for nothing")
        XCTAssertEqual(inWindow.detail, "The strap vibrates at \(clock(deadline)), never before.")

        // Nor is it news afterwards that no sign was seen.
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.mornings = [record { $0.heardSeconds = 850 }]
        XCTAssertEqual(tell(s, at: day(22, 8)).face, .evening)
        s.settings.armedAt = day(22, 7, 30)
        XCTAssertEqual(tell(s, at: day(22, 8)).face, .morning, "saved after that morning, it says nothing about it")
    }

    func testAnAlarmThatIsNeverEarlyAsksForNothingOnlyThatNeeds() {
        let story = tonight {
            $0.next = SmartWakeOccurrence(deadline: self.deadline, windowMinutes: 0)
            $0.settings.windowMinutes = 0
            $0.tonight = .off
            $0.link = .bluetoothOff
            $0.isConnected = false
        }
        XCTAssertEqual(story.headline?.tone, .good, "the strap has it, and goes off without Bluetooth")
    }

    func testAStrapThatWasChargedALittleSaysWhatIsMissing() {
        let low = tonight {
            $0.tonight = .lowBattery
            $0.battery = 12
        }
        XCTAssertTrue(low.detail?.contains("Below 20%") == true)
        let almost = tonight {
            $0.tonight = .lowBattery
            $0.battery = 22
        }
        XCTAssertEqual(almost.headline?.text, "Charge the strap")
        XCTAssertTrue(almost.detail?.contains("from 25%") == true, "22 isn't below 20, and it isn't followed either")
    }

    func testGettingUpBeforeTheWindowCanBeSaidInTheLastHourAndAHalf() {
        XCTAssertNil(tell(evening(), at: day(22, 5, 20)).upCancels)
        let cancels = tell(evening(), at: day(22, 5, 35)).upCancels
        XCTAssertEqual(cancels, "Cancels the early vibration and the \(clock(day(22, 7, 2))) iPhone alarm. The strap still vibrates at \(clock(deadline)).")
    }

    func testInsideTheWindowItSaysWhatItIsDoing() {
        let story = tell(evening(), at: day(22, 6, 50))
        XCTAssertEqual(story.face, .searching)
        XCTAssertEqual(story.headline?.text, "Looking for a sign")
        XCTAssertNotNil(story.upCancels)
        XCTAssertEqual(story.card.word, "today")
        XCTAssertFalse(story.canEdit, "nobody changes it by accident now")
        XCTAssertFalse(story.canTest)
    }

    func testVibratingIsSaidOnlyOnceTheStrapHasAnswered() {
        var s = evening()
        s.tonight = .calling
        s.night = SmartWakeMorning(deadline: deadline, windowMinutes: 15)
        XCTAssertEqual(tell(s, at: day(22, 6, 47)).face, .searching)
        s.night?.calledAt = day(22, 6, 47)
        XCTAssertEqual(tell(s, at: day(22, 6, 47, 5)).headline?.text, "Vibrating…")
    }

    func testBetweenTheTwoAlarmsTheIPhoneIsNext() {
        let story = tell(evening(), at: day(22, 7, 1))
        XCTAssertEqual(story.face, .due)
        XCTAssertEqual(story.headline?.text, "The iPhone goes off at \(clock(day(22, 7, 2)))")
        XCTAssertEqual(story.rows.map(\.value), [clock(day(22, 7, 2))])
        XCTAssertEqual(story.upCancels, "Cancels the \(clock(day(22, 7, 2))) iPhone alarm.")
        XCTAssertNil(tell(evening(), at: day(22, 7, 3)).upCancels, "nothing left to cancel")
    }

    // MARK: Skipped, or off

    func testASkippedMorningSaysWhenTheNextOneIs() {
        let skip: (inout SmartAlarmSnapshot) -> Void = {
            $0.skipped = self.deadline
            $0.next = SmartWakeOccurrence(deadline: self.day(23, 7), windowMinutes: 15)
            $0.tonight = .later(from: self.day(22, 21))
        }
        let story = tonight(skip)
        XCTAssertEqual(story.face, .noneSoon)
        XCTAssertEqual(story.headline?.text, "No alarm tomorrow")
        XCTAssertTrue(story.detail?.contains("Wednesday") == true)
        XCTAssertEqual(story.action, .undo)
        XCTAssertEqual(story.dial, .off)
        XCTAssertTrue(story.showsControls)
    }

    func testASkipTheStrapHasNotConfirmedIsNoSilentMorning() {
        func story(_ state: SmartAlarmStrapSlot.State) -> SmartAlarmStory {
            tonight {
                $0.skipped = self.deadline
                $0.strapStillGoesOff = self.deadline
                $0.strapState = state
                $0.next = SmartWakeOccurrence(deadline: self.day(23, 7), windowMinutes: 15)
                $0.tonight = .later(from: self.day(22, 21))
            }
        }
        XCTAssertEqual(story(.saving).headline?.tone, .quiet, "it is on its way")
        XCTAssertEqual(story(.waitingForStrap).headline?.text, "The strap still vibrates at \(clock(deadline))")
        XCTAssertEqual(story(.waitingForStrap).action, .undo, "a skip can be taken back at any time")
        XCTAssertEqual(story(.notConfirmed).action, .storeOnStrapAgain)
    }

    /// The strap keeps its only day switched off until it is over: exactly what the skip asked for.
    func testSkippingTheOnlyDayOfTheWeekIsNoTrouble() {
        let story = tonight {
            $0.settings.weekdays = [3]
            $0.strapHolds = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3], isEnabled: false)
            $0.strapCovers = false
            $0.skipped = self.deadline
            $0.next = SmartWakeOccurrence(deadline: self.day(29, 7), windowMinutes: 15)
            $0.tonight = .later(from: self.day(28, 21))
        }
        XCTAssertEqual(story.headline, .init(text: "No alarm tomorrow"))
        XCTAssertEqual(story.action, .undo)
        XCTAssertTrue(story.detail?.contains("29") == true, "in a week: \"Tuesday\" would be taken for tomorrow")
        XCTAssertTrue(story.centre.tail.contains("29"))
        XCTAssertTrue(story.card.word.contains("29"))
    }

    /// "Every day" became "Weekdays" on a Friday evening, out of the strap's reach.
    func testADayTakenOutThatTheStrapStillHasIsSaid() {
        var s = evening()
        s.next = SmartWakeOccurrence(deadline: day(28, 7), windowMinutes: 15)
        s.tonight = .later(from: day(27, 21))
        s.strapState = .waitingForStrap
        s.strapHolds = SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: Set(1...7))
        s.strapStillGoesOff = day(26, 7)
        let friday = tell(s, at: day(25, 22))
        XCTAssertEqual(friday.headline, .init(tone: .attention, text: "The strap still vibrates at \(clock(deadline))"))
        XCTAssertNil(friday.action, "nothing was skipped")
        // Days before, a time alone would be taken for tomorrow's.
        XCTAssertEqual(tell(s, at: day(23, 22)).headline?.text, "Keep the strap near the iPhone")
    }

    func testAFreeWeekendIsNoAlarmTomorrow() {
        var s = evening()
        s.next = SmartWakeOccurrence(deadline: day(28, 7), windowMinutes: 15)
        s.tonight = .later(from: day(27, 21))
        let story = tell(s, at: day(25, 23))
        XCTAssertEqual(story.face, .noneSoon)
        XCTAssertNil(story.action, "nothing was skipped")
        XCTAssertEqual(story.card.word, "Monday")
    }

    func testTurnedOffIsNotTheFirstTime() {
        var s = SmartAlarmSnapshot()
        s.wasEverSaved = true
        let story = tell(s, at: day(21, 21))
        XCTAssertEqual(story.face, .off)
        XCTAssertEqual(story.dial, .off)
        XCTAssertNil(story.card.time)

        XCTAssertEqual(story.detail, "Nothing will vibrate or go off.")

        s.strapStillGoesOff = deadline
        s.strapState = .waitingForStrap
        XCTAssertEqual(tell(s, at: day(21, 21)).headline, .init(tone: .attention, text: "The strap still vibrates at \(clock(deadline))"))
        XCTAssertEqual(tell(s, at: day(21, 21)).card.word, "tomorrow")
        s.strapState = .saving
        XCTAssertEqual(tell(s, at: day(21, 21)).headline?.tone, .quiet)
        XCTAssertNil(tell(s, at: day(21, 21)).card.time)

        // The change went out and no list came back: nobody knows what the strap has.
        s.strapStillGoesOff = nil
        s.strapState = .waitingForStrap
        XCTAssertEqual(tell(s, at: day(21, 21)).detail, "Waiting for the strap to confirm.")
        s.strapState = .notConfirmed
        XCTAssertEqual(tell(s, at: day(21, 21)).action, .storeOnStrapAgain)
    }

    // MARK: The morning

    private func record(_ change: (inout SmartWakeMorning) -> Void) -> SmartWakeMorning {
        var morning = SmartWakeMorning(deadline: deadline, windowMinutes: 15)
        change(&morning)
        return morning
    }

    private var called: SmartWakeMorning {
        record {
            $0.calledAt = self.day(22, 6, 47, 40)
            $0.usualHeartRate = 52
            $0.risenHeartRate = 66
        }
    }

    func testAnEarlyVibrationSaysWhenWhyAndWhatIsLeft() {
        var s = evening()
        s.night = called
        s.tonight = .called(at: day(22, 6, 47, 40))
        let story = tell(s, at: day(22, 6, 52))
        XCTAssertEqual(story.face, .vibrated)
        XCTAssertEqual(story.centre.time, day(22, 6, 47, 40))
        XCTAssertEqual(story.centre.tail, "13 min early", "it reads 6:47, so it is thirteen minutes, not twelve")
        XCTAssertEqual(story.dial.marks[47], .called)
        XCTAssertEqual(story.detail, "Your heart rate rose from 52 to 66 bpm.")
        XCTAssertEqual(story.rows.map(\.value), [clock(deadline), clock(day(22, 7, 2))])
        XCTAssertEqual(story.upCancels, "Cancels the \(clock(day(22, 7, 2))) iPhone alarm. The strap still vibrates at \(clock(deadline)).")
        XCTAssertEqual(story.card.time, day(22, 6, 47, 40))
        XCTAssertEqual(story.card.spoken, "\(clock(day(22, 6, 47))) vibrated early. Your heart rate rose. 13 min before \(clock(deadline)).")
    }

    func testBeingUpQuietsTheIPhoneAndOffersTheStrapAsASecondTap() {
        var s = evening()
        var morning = called
        morning.confirmedAt = day(22, 6, 48)
        s.mornings = [morning]
        s.settings.phoneQuiet = deadline
        s.tonight = .over
        let story = tell(s, at: day(22, 6, 53))
        XCTAssertEqual(story.face, .up(strapToo: false))
        XCTAssertEqual(story.headline, .init(tone: .good, text: "The iPhone won't go off today"))
        XCTAssertEqual(story.rows.map(\.value), [clock(deadline)])
        XCTAssertEqual(story.quietStrap, "Don't vibrate at \(clock(deadline))")
        XCTAssertEqual(story.action, .undo)
        XCTAssertNil(story.upCancels)
        XCTAssertEqual(story.dial.marks[2], .quiet, "the iPhone's mark is gone")

        let after = tell(s, at: day(22, 7, 2, 30))
        XCTAssertTrue(after.rows.isEmpty)
        XCTAssertNil(after.action, "nothing left to take back")
    }

    func testNothingIsCalledSilentBeforeTheStrapHasConfirmed() {
        var s = evening()
        var morning = called
        morning.confirmedAt = day(22, 6, 48)
        s.mornings = [morning]
        s.settings.phoneQuiet = deadline
        s.settings.skipping = deadline
        s.skipped = deadline
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.strapStillGoesOff = deadline
        s.strapState = .saving
        let waiting = tell(s, at: day(22, 6, 53))
        XCTAssertEqual(waiting.face, .up(strapToo: true))
        XCTAssertEqual(waiting.headline?.text, "The iPhone won't go off today")
        XCTAssertEqual(waiting.detail, "Waiting for the strap to confirm.")
        XCTAssertEqual(waiting.rows.map(\.value), [clock(deadline)])
        XCTAssertNil(waiting.quietStrap)

        s.strapState = .waitingForStrap
        XCTAssertEqual(tell(s, at: day(22, 6, 53)).headline?.tone, .attention, "out of reach: it will vibrate")

        // Out of reach right after the change went out: nobody knows what it holds.
        s.strapStillGoesOff = nil
        let unknown = tell(s, at: day(22, 6, 53))
        XCTAssertEqual(unknown.headline?.text, "The iPhone won't go off today")
        XCTAssertEqual(unknown.detail, "Waiting for the strap to confirm.")
        XCTAssertTrue(unknown.rows.isEmpty)

        s.strapState = .saved(checkedAt: day(22, 6, 54))
        let done = tell(s, at: day(22, 6, 54))
        XCTAssertEqual(done.headline, .init(tone: .good, text: "Nothing else goes off today"))
        XCTAssertTrue(done.rows.isEmpty)
        XCTAssertEqual(done.action, .undo)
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
        XCTAssertEqual(lost.face, .morning)
        XCTAssertEqual(lost.headline?.text, "The night wasn't followed")
        XCTAssertTrue(lost.detail?.contains(clock(day(22, 3, 12))) == true)
        XCTAssertEqual(lost.dial.marks[30], .unheard(inWindow: false))
        XCTAssertEqual(lost.rowsTitle, "Next alarm")
        XCTAssertEqual(lost.rows.map(\.title), ["Tomorrow, Wednesday"])
        XCTAssertNotEqual(lost.headline?.tone, .attention, "it is over: nothing to do about it")
        XCTAssertTrue(lost.showsControls)
    }

    func testTheMorningGivesWayToTheNextAlarm() {
        var s = evening()
        s.mornings = [called]
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 15)
        s.tonight = .later(from: day(22, 21))
        XCTAssertEqual(tell(s, at: day(22, 11, 59)).face, .morning)
        XCTAssertEqual(tell(s, at: day(22, 12, 1)).face, .evening)
        // Skipping tomorrow over breakfast: the page answers that, with the way back.
        s.skipped = day(23, 7)
        s.next = SmartWakeOccurrence(deadline: day(24, 7), windowMinutes: 15)
        XCTAssertEqual(tell(s, at: day(22, 8)).headline?.text, "No alarm tomorrow")
        XCTAssertEqual(tell(s, at: day(22, 8)).action, .undo)
        s.skipped = nil
        s.settings.minuteOfDay = 480
        s.next = SmartWakeOccurrence(deadline: day(22, 8), windowMinutes: 15)
        XCTAssertEqual(tell(s, at: day(22, 7, 10)).face, .evening, "given another time: that one matters now")
        s.next = SmartWakeOccurrence(deadline: day(23, 7), windowMinutes: 0)
        s.mornings = [SmartWakeMorning(deadline: deadline, windowMinutes: 0)]
        XCTAssertEqual(tell(s, at: day(22, 8)).face, .evening, "told to wait for its time: nothing to tell")
    }

    // MARK: The dial

    func testTheDialPutsEachMinuteWhereTheClockHasIt() {
        let model = SmartAlarmDialModel(deadline: day(22, 6, 45), windowMinutes: 15, phoneAt: day(22, 6, 47), calendar: calendar)
        XCTAssertEqual(model.marks.count, 60)
        XCTAssertEqual(model.marks[45], .strap(isSet: true))
        XCTAssertEqual(model.marks[47], .phone)
        XCTAssertEqual(Array(model.marks[30...44]), Array(repeating: .window(usable: true), count: 15))
        XCTAssertEqual(model.marks[29], .quiet)
        XCTAssertEqual(model.label, .init(minute: 30, time: day(22, 6, 30)))
        XCTAssertNil(SmartAlarmDialModel(deadline: deadline, windowMinutes: 0, calendar: calendar).label)
        // Without a delay both share one mark.
        XCTAssertFalse(SmartAlarmDialModel(deadline: deadline, windowMinutes: 15, phoneAt: deadline, calendar: calendar).marks.contains(.phone))
    }

    func testTheDialHasEveryMarkAtEveryMinuteOfTheHour() {
        for minute in 0..<60 {
            for window in SmartWakeSettings.windowChoices {
                let at = day(22, 7, minute)
                let model = SmartAlarmDialModel(deadline: at, windowMinutes: window, phoneAt: at.addingTimeInterval(120), calendar: calendar)
                XCTAssertEqual(model.marks.count, 60)
                XCTAssertEqual(model.marks[minute], .strap(isSet: true))
                XCTAssertEqual(model.marks.filter { $0 == .window(usable: true) }.count, window)
                XCTAssertEqual(model.marks.filter { $0 == .phone }.count, 1)
                XCTAssertEqual(model.marks.indices.map(model.order).sorted(), Array(0..<60), "each has its turn")
                XCTAssertEqual(model.order(of: minute), 54)
            }
        }
    }

    func testTheDialShowsTheHourThatWasHeardUpToTheVibration() {
        var morning = called
        morning.minutes = (0..<60).map { $0 < 47 ? 50 : 0 }
        morning.minutes[46] = 66
        morning.minutes[20] = 0
        let model = SmartAlarmDialModel(deadline: deadline, windowMinutes: 15, phoneAt: day(22, 7, 2), record: morning,
                                        over: deadline, calendar: calendar)
        XCTAssertEqual(model.marks[47], .called)
        XCTAssertEqual(model.marks[46], .heard(0.8, inWindow: true))
        XCTAssertEqual(model.marks[19], .heard(0, inWindow: false))
        XCTAssertEqual(model.marks[20], .unheard(inWindow: false), "a gap stays a gap")
        XCTAssertEqual(model.marks[50], .unheard(inWindow: true), "nothing is followed after it")
        XCTAssertEqual(model.marks[0], .past)
        XCTAssertEqual(model.marks[2], .phone)
        XCTAssertEqual(model.label, .init(minute: 0, time: deadline))
    }

    func testInsideTheWindowOnlyMinutesThatAreOverChange() {
        var s = evening()
        var night = SmartWakeMorning(deadline: deadline, windowMinutes: 15)
        night.minutes = (0..<60).map { $0 < 50 ? 55 : 0 }
        s.night = night
        let dial = tell(s, at: day(22, 6, 50, 30)).dial
        XCTAssertEqual(dial.marks[49], .heard(0, inWindow: true))
        XCTAssertEqual(dial.marks[50], .window(usable: true), "that minute is still under way")
        XCTAssertEqual(dial.marks[55], .window(usable: true))
    }
}
